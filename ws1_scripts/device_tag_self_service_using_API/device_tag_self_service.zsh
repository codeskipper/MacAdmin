#!/usr/bin/env zsh

# script: device_tag_self_service.zsh
# purpose: Workspace ONE UEM self-service script that adds or removes one existing Device Tag on the Mac it runs on.
#    The Mac identifies itself by its locally read serial number, resolves that to exactly one UEM device,
#    finds exactly one existing Device Tag by name, and associates or dissociates it. Never creates or deletes tags.
# requires: Workspace ONE UEM REST API (OAuth client credentials) and Workspace ONE Intelligent Hub 26.04 or later
#    (script variables, HUBM-11957 fix); macOS 26 or later with /bin/zsh, /usr/bin/curl and /usr/bin/jq.
# execution context: System (root) recommended; the script itself needs no root privileges.
# documentation: ws1_scripts/device_tag_self_service_using_API/device_tag_self_service.md
#
# UEM script variables (referenced directly as environment variables):
#   WS1_API_URL                 required  https://asXXXX.awmdm.com  (API server, without /api)
#   WS1_OAUTH_TOKEN_URL         required  https://<region>.uemauth.workspaceone.com/connect/token
#   WS1_OAUTH_CLIENT_ID         required  OAuth client ID
#   WS1_OAUTH_CLIENT_SECRET     required  OAuth client secret
#   WS1_OG_UUID                 required  organization group UUID used for the tag search
#   WS1_TAG_NAME                required  exact name of the existing Device Tag (max 64 characters)
#   WS1_TAG_ACTION              required  add | remove
#   WS1_DEVICE_SERIAL           optional  lookup value {DeviceSerialNumber}; must match the local serial if set
#   WS1_DEVICE_OG_UUIDS         optional  comma-separated organization group UUIDs the device must be in
#                                         (default: WS1_OG_UUID)
#   WS1_INCLUDE_GLOBAL_OG_TAGS  optional  true | false (default false)
#   WS1_TENANT_CODE             optional  aw-tenant-code header, only if the tenant requires it with OAuth
#   WS1_DRY_RUN                 optional  1 = read-only: resolve device and tag, report what would change
#
# Exit codes: 0 done, already in the desired state, or dry run; 1 configuration or precondition;
#   2 device identification; 3 tag lookup; 4 authentication or authorization; 5 API, transport or response;
#   6 tag change rejected; 7 change accepted but not confirmed.
# UEM reports exit code 0 as Executed and any nonzero exit code as Failed.


# HARDCODED VALUES ARE SET HERE
VERSION="2026-11-30 #1"
SCRIPT="device_tag_self_service"

MIN_MACOS_VERSION="26"
MIN_HUB_VERSION="26.04"
HUB_APP="/Applications/Workspace ONE Intelligent Hub.app"

# expected device record values (v1 Device model); verify against recorded probe fixtures
EXPECTED_PLATFORM="AppleOsX"
EXPECTED_ENROLLMENT_STATUS="Enrolled"
ALLOWED_OWNERSHIP=(C S)     # C corporate-dedicated, S corporate-shared; E (employee-owned) is refused

TAG_TYPE_DEVICE=1
TAG_PAGE_SIZE=500           # API maximum
TAG_MAX_PAGES=20
CONNECT_TIMEOUT=10
MAX_TIME=30
VERIFY_ATTEMPTS=4           # read-only checks after a change, for eventual consistency
VERIFY_DELAY=5

CURL="/usr/bin/curl"
JQ="/usr/bin/jq"

EXIT_OK=0
EXIT_CONFIG=1
EXIT_DEVICE=2
EXIT_TAG=3
EXIT_AUTH=4
EXIT_API=5
EXIT_CHANGE=6
EXIT_UNCONFIRMED=7

setopt pipe_fail
autoload -Uz is-at-least


# variable and function declarations

this_script="${0:a}"
this_script_name="${this_script:t:r}"
# WS1 runs scripts from a generated temp file so the derived name is meaningless there;
# use the hardcoded SCRIPT name unless run standalone from a terminal
[[ -t 0 ]] || this_script_name="$SCRIPT"

logfile="/tmp/${this_script_name}.log"

HTTP_STATUS=0
HTTP_BODY=""
ACCESS_TOKEN=""

# write timestamp + message to logfile + stdout
function log() {
    local timestamp
    timestamp=$(date +%Y-%m-%d\ %H:%M:%S%z)
    print -r -- "$timestamp - $1" >> "${logfile}" 2>/dev/null
    print -r -- "$1"
}

function fail() {
    log "Error: $2"
    exit "$1"
}

# quote a value for a curl config file line
function cfg_quote() {
    local v=$1
    v=${v//\\/\\\\}
    v=${v//\"/\\\"}
    print -r -- "\"$v\""
}

# The only function that talks HTTP; tests replace it with a fixture stub.
# args: method url accept extra_config
#   extra_config: curl config lines (may hold secrets); passed to curl on stdin, never as process arguments
# sets HTTP_STATUS and HTTP_BODY; returns curl's exit code
function http_request() {
    local method=$1 url=$2 accept=$3 extra_config=$4
    local cfg out rc
    HTTP_STATUS=0
    HTTP_BODY=""
    cfg="request = $(cfg_quote "$method")
url = $(cfg_quote "$url")
header = $(cfg_quote "Accept: $accept")
${extra_config}"
    out=$(print -r -- "$cfg" | "$CURL" --config - --silent --proto '=https' --tlsv1.2 \
        --connect-timeout "$CONNECT_TIMEOUT" --max-time "$MAX_TIME" --write-out '\n%{http_code}' 2>/dev/null)
    rc=$?
    (( rc == 0 )) || return $rc
    HTTP_STATUS=${out##*$'\n'}
    HTTP_BODY=${out%$'\n'*}
    [[ "$out" == *$'\n'* ]] || HTTP_BODY=""
    return 0
}

function curl_error_text() {
    case $1 in
        1) print -r -- "unsupported protocol (HTTPS required)" ;;
        5) print -r -- "could not resolve proxy" ;;
        6) print -r -- "could not resolve host" ;;
        7) print -r -- "could not connect" ;;
        28) print -r -- "timed out" ;;
        35) print -r -- "TLS handshake failed" ;;
        51|58|60|77|83|90|91) print -r -- "TLS certificate not trusted or invalid" ;;
        52|56) print -r -- "connection dropped" ;;
        *) print -r -- "curl error $1" ;;
    esac
}

# run jq on the last response body; only non-secret values may be passed as jq arguments
function jq_body() {
    print -r -- "$HTTP_BODY" | "$JQ" "$@" 2>/dev/null
}

# sanitized, single-line error summary from an API or OAuth error body
function error_summary() {
    local s
    s=$(jq_body -r 'if type == "object" then
            [(.errorCode // .error // empty | tostring), (.message // .error_description // empty | tostring)]
            | map(select(length > 0)) | join(": ")
        else empty end')
    s=${s//[$'\r\n\t']/ }
    print -r -- "${s[1,200]}"
}

function http_failure_text() {
    local s
    s=$(error_summary)
    case $HTTP_STATUS in
        401) print -rn -- "authentication rejected (HTTP 401)" ;;
        403) print -rn -- "access denied (HTTP 403)" ;;
        404) print -rn -- "not found (HTTP 404)" ;;
        429) print -rn -- "rate limited (HTTP 429)" ;;
        5??) print -rn -- "server error (HTTP $HTTP_STATUS)" ;;
        *) print -rn -- "unexpected response (HTTP $HTTP_STATUS)" ;;
    esac
    [[ -n "$s" ]] && print -rn -- " [$s]"
    print
}

# authenticated API call; args: method endpoint accept_version [extra_config]
function api_call() {
    local method=$1 endpoint=$2 version=$3 extra=$4 rc
    local cfg="header = $(cfg_quote "Authorization: Bearer $ACCESS_TOKEN")"
    [[ -n "$tenant_code" ]] && cfg+=$'\n'"header = $(cfg_quote "aw-tenant-code: $tenant_code")"
    [[ -n "$extra" ]] && cfg+=$'\n'"$extra"
    http_request "$method" "${api_url}${endpoint}" "application/json;version=${version}" "$cfg"
    rc=$?
    (( rc == 0 )) || fail $EXIT_API "$method ${endpoint%%\?*}: $(curl_error_text $rc)"
    case $HTTP_STATUS in
        401) fail $EXIT_AUTH "$method ${endpoint%%\?*}: $(http_failure_text)" ;;
        403) [[ "$method" == GET ]] && fail $EXIT_AUTH "$method ${endpoint%%\?*}: $(http_failure_text)" ;;
        429) fail $EXIT_API "$method ${endpoint%%\?*}: $(http_failure_text)" ;;
    esac
    return 0
}

function uri_encode() {
    "$JQ" -rn --arg v "$1" '$v | @uri'
}

function is_uuid() {
    [[ "$1" =~ '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$' ]]
}

function local_serial() {
    /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | /usr/bin/awk -F'"' '/"IOPlatformSerialNumber"/ {print $4; exit}'
}

function macos_version() {
    /usr/bin/sw_vers -productVersion 2>/dev/null
}

function hub_version() {
    /usr/bin/defaults read "${HUB_APP}/Contents/Info" CFBundleShortVersionString 2>/dev/null
}

function check_preconditions() {
    local tool v
    for tool in /bin/zsh "$CURL" "$JQ"; do
        [[ -x "$tool" ]] || fail $EXIT_CONFIG "required tool missing: $tool"
    done
    v=$(macos_version)
    [[ -n "$v" ]] && is-at-least "$MIN_MACOS_VERSION" "$v" || fail $EXIT_CONFIG "macOS ${MIN_MACOS_VERSION} or later required (found ${v:-unknown})"
    v=$(hub_version)
    [[ -n "$v" ]] && is-at-least "$MIN_HUB_VERSION" "$v" || fail $EXIT_CONFIG "Intelligent Hub ${MIN_HUB_VERSION} or later required (found ${v:-none})"
}

# copy settings into non-exported shell variables so child processes (curl, jq) do not inherit secrets
function read_configuration() {
    local name missing=()
    for name in WS1_API_URL WS1_OAUTH_TOKEN_URL WS1_OAUTH_CLIENT_ID WS1_OAUTH_CLIENT_SECRET WS1_OG_UUID WS1_TAG_NAME WS1_TAG_ACTION; do
        [[ -n "${(P)name}" ]] || missing+=($name)
    done
    (( ${#missing} == 0 )) || fail $EXIT_CONFIG "missing script variables: ${missing[*]}"

    api_url=${WS1_API_URL%/}
    api_url=${api_url%/api}
    token_url=$WS1_OAUTH_TOKEN_URL
    client_id=$WS1_OAUTH_CLIENT_ID
    client_secret=$WS1_OAUTH_CLIENT_SECRET
    tenant_code=${WS1_TENANT_CODE:-}
    og_uuid=${WS1_OG_UUID:l}
    tag_name=$WS1_TAG_NAME
    action=${WS1_TAG_ACTION:l}
    expected_serial=${WS1_DEVICE_SERIAL:-}
    device_og_uuids=(${(s:,:)${${WS1_DEVICE_OG_UUIDS:-$WS1_OG_UUID}:l}//[[:space:]]/})
    include_global=${${WS1_INCLUDE_GLOBAL_OG_TAGS:-false}:l}
    dry_run=${WS1_DRY_RUN:-0}
    unset WS1_OAUTH_CLIENT_SECRET WS1_TENANT_CODE
    typeset +x WS1_OAUTH_CLIENT_ID

    [[ "$api_url" =~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?$' ]] || fail $EXIT_CONFIG "WS1_API_URL must be https://<host> (got: $WS1_API_URL)"
    [[ "$token_url" =~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?/[^[:space:]]*$' ]] || fail $EXIT_CONFIG "WS1_OAUTH_TOKEN_URL must be an https:// URL"
    [[ "$client_id$client_secret$tenant_code" != *[$'\r\n']* ]] || fail $EXIT_CONFIG "credentials must not contain line breaks"
    is_uuid "$og_uuid" || fail $EXIT_CONFIG "WS1_OG_UUID is not a UUID"
    for name in $device_og_uuids; do
        is_uuid "$name" || fail $EXIT_CONFIG "WS1_DEVICE_OG_UUIDS contains a value that is not a UUID"
    done
    [[ "$action" == (add|remove) ]] || fail $EXIT_CONFIG "WS1_TAG_ACTION must be add or remove (got: $WS1_TAG_ACTION)"
    (( ${#tag_name} <= 64 )) || fail $EXIT_CONFIG "WS1_TAG_NAME exceeds 64 characters"
    [[ "$tag_name" != *[$'\r\n']* ]] || fail $EXIT_CONFIG "WS1_TAG_NAME must not contain line breaks"
    [[ "$include_global" == (true|false) ]] || fail $EXIT_CONFIG "WS1_INCLUDE_GLOBAL_OG_TAGS must be true or false"
    [[ "$dry_run" == (0|1) ]] || fail $EXIT_CONFIG "WS1_DRY_RUN must be 0 or 1"
}

function identify_local_mac() {
    serial=$(local_serial)
    serial=${serial:u}
    [[ "$serial" =~ '^[A-Z0-9]{8,20}$' ]] || fail $EXIT_DEVICE "could not read a valid local serial number"
    if [[ -n "$expected_serial" ]]; then
        [[ "$expected_serial" != *\{*\}* ]] || fail $EXIT_DEVICE "WS1_DEVICE_SERIAL lookup value was not resolved by UEM"
        [[ "${expected_serial:u}" == "$serial" ]] || fail $EXIT_DEVICE "WS1_DEVICE_SERIAL does not match the local serial number"
    fi
}

function get_token() {
    local cfg rc
    cfg="header = \"Content-Type: application/x-www-form-urlencoded\"
data = \"grant_type=client_credentials\"
data-urlencode = $(cfg_quote "client_id=$client_id")
data-urlencode = $(cfg_quote "client_secret=$client_secret")"
    http_request POST "$token_url" "application/json" "$cfg"
    rc=$?
    (( rc == 0 )) || fail $EXIT_API "OAuth token request: $(curl_error_text $rc)"
    [[ "$HTTP_STATUS" == 200 ]] || fail $EXIT_AUTH "OAuth token request: $(http_failure_text)"
    ACCESS_TOKEN=$(jq_body -er 'if type == "object" and (.access_token | type) == "string" then .access_token else empty end')
    HTTP_BODY=""
    [[ -n "$ACCESS_TOKEN" && "$ACCESS_TOKEN" != *[[:space:]\"\\]* ]] || fail $EXIT_AUTH "OAuth token response did not contain a usable access token"
}

function resolve_device() {
    local values
    api_call GET "/api/mdm/devices?searchby=Serialnumber&id=$(uri_encode "$serial")" 1
    case $HTTP_STATUS in
        200) ;;
        404) fail $EXIT_DEVICE "no UEM device found for this Mac's serial number" ;;
        *) fail $EXIT_API "device lookup: $(http_failure_text)" ;;
    esac
    jq_body -e 'type == "object"' >/dev/null || fail $EXIT_API "device lookup returned malformed JSON"
    values=("${(@f)$(jq_body -r '(.SerialNumber // ""), (.Uuid // ""), (.Platform // ""), (.EnrollmentStatus // ""),
        (.Ownership // ""), (.LocationGroupId.Uuid // ""), (.LocationGroupName // ""), "end"' )}")
    (( ${#values} == 8 )) && [[ "${values[8]}" == end ]] || fail $EXIT_API "device lookup returned an unexpected record"
    local d_serial=${values[1]:u} d_platform=${values[3]} d_enroll=${values[4]} d_owner=${values[5]}
    device_uuid=${values[2]:l}
    device_og_uuid=${values[6]:l}
    device_og_name=${values[7]}

    [[ "$d_serial" == "$serial" ]] || fail $EXIT_DEVICE "device record serial does not match this Mac"
    is_uuid "$device_uuid" || fail $EXIT_DEVICE "device record has no valid UUID"
    [[ "$d_platform" == "$EXPECTED_PLATFORM" ]] || fail $EXIT_DEVICE "device platform is '${d_platform:-unknown}', expected $EXPECTED_PLATFORM"
    [[ "$d_enroll" == "$EXPECTED_ENROLLMENT_STATUS" ]] || fail $EXIT_DEVICE "device enrollment status is '${d_enroll:-unknown}'"
    (( ${ALLOWED_OWNERSHIP[(Ie)$d_owner]} )) || fail $EXIT_DEVICE "device ownership '${d_owner:-unknown}' is not allowed"
    (( ${device_og_uuids[(Ie)$device_og_uuid]} )) || fail $EXIT_DEVICE "device organization group '${device_og_name:-unknown}' is not allowed"
    log "Device: UUID $device_uuid in organization group ${device_og_name:-$device_og_uuid}"
}

function find_tag() {
    local page=0 total=-1 seen=0 count query matches=() all_ci=()
    local enc_name
    enc_name=$(uri_encode "$tag_name")
    while (( page < TAG_MAX_PAGES )); do
        query="organization-group-uuid=${og_uuid}&search_text=${enc_name}&page=${page}&page_size=${TAG_PAGE_SIZE}"
        query+="&tag_type=${TAG_TYPE_DEVICE}&include_global_og_tags=${include_global}"
        api_call GET "/api/mdm/tags/search?${query}" 2
        case $HTTP_STATUS in
            200) ;;
            404) fail $EXIT_TAG "tag search: $(http_failure_text); organization group not found or not accessible" ;;
            *) fail $EXIT_API "tag search: $(http_failure_text)" ;;
        esac
        jq_body -e 'type == "object" and ((.tags // []) | type) == "array"' >/dev/null || fail $EXIT_API "tag search returned malformed JSON"
        count=$(jq_body -r '(.tags // []) | length')
        total=$(jq_body -r '.total // -1')
        matches+=("${(@f)$(jq_body -r --arg n "$tag_name" '(.tags // [])[] | select(.name == $n) | "\(.uuid)\t\(.system_tag // false)\t\(.organization_group_name // "")"')}")
        all_ci+=("${(@f)$(jq_body -r --arg n "${tag_name:l}" '(.tags // [])[] | select((.name // "" | ascii_downcase) == $n) | .name')}")
        (( seen += count ))
        (( count == 0 || count < TAG_PAGE_SIZE )) && break
        (( total >= 0 && seen >= total )) && break
        (( page++ ))
    done
    (( page < TAG_MAX_PAGES )) || fail $EXIT_TAG "tag search exceeded ${TAG_MAX_PAGES} pages"
    matches=(${matches:#})
    all_ci=(${all_ci:#})
    if (( ${#matches} == 0 )); then
        (( ${#all_ci} )) && fail $EXIT_TAG "no Device Tag named exactly '$tag_name' (differs only in case: ${(j:, :)all_ci})"
        fail $EXIT_TAG "no Device Tag named '$tag_name' found"
    fi
    (( ${#matches} == 1 )) || fail $EXIT_TAG "${#matches} Device Tags named '$tag_name' found; refusing ambiguous match"
    local fields=("${(@ps:\t:)matches[1]}")
    tag_uuid=${fields[1]:l}
    is_uuid "$tag_uuid" || fail $EXIT_API "tag search returned an invalid tag UUID"
    [[ "${fields[2]}" == false ]] || fail $EXIT_TAG "'$tag_name' is a system tag; refusing to change it"
    log "Tag: '$tag_name' UUID $tag_uuid (organization group ${fields[3]:-unknown})"
}

# sets has_tag to yes or no
function device_has_tag() {
    has_tag=""
    api_call GET "/api/mdm/devices/${device_uuid}/tags" 1
    case $HTTP_STATUS in
        200) ;;
        204) has_tag=no; return ;;
        *) fail $EXIT_API "device tag check: $(http_failure_text)" ;;
    esac
    jq_body -e 'type == "object" and ((.tags // []) | type) == "array"' >/dev/null || fail $EXIT_API "device tag check returned malformed JSON"
    if jq_body -e --arg t "$tag_uuid" 'any((.tags // [])[]; (.uuid // "" | ascii_downcase) == $t)' >/dev/null; then
        has_tag=yes
    else
        has_tag=no
    fi
}

function verify_state() {
    local want=$1 attempt=1
    while (( attempt <= VERIFY_ATTEMPTS )); do
        (( attempt > 1 )) && sleep "$VERIFY_DELAY"
        device_has_tag
        [[ "$has_tag" == "$want" ]] && return 0
        (( attempt++ ))
    done
    return 1
}

function change_tag() {
    local endpoint="/api/mdm/devices/${device_uuid}/tags/${tag_uuid}" code want
    if [[ "$action" == add ]]; then
        want=yes
        api_call POST "$endpoint" 1 $'header = "Content-Type: application/json"\ndata-binary = ""'
        code=$(jq_body -r '.errorCode // empty')
        case "$HTTP_STATUS:$code" in
            201:*) log "Add request accepted" ;;
            400:5299) log "UEM reports the tag is already associated" ;;
            *) fail $EXIT_CHANGE "adding tag failed: $(http_failure_text)" ;;
        esac
    else
        want=no
        api_call DELETE "$endpoint" 1
        code=$(jq_body -r '.errorCode // empty')
        case "$HTTP_STATUS:$code" in
            204:*) log "Remove request accepted" ;;
            400:5300) log "UEM reports the tag is not associated" ;;
            *) fail $EXIT_CHANGE "removing tag failed: $(http_failure_text)" ;;
        esac
    fi
    verify_state $want || fail $EXIT_UNCONFIRMED "request accepted but the change could not be confirmed yet; check the device in UEM before retrying"
}

function main() {
    log "${SCRIPT} version ${VERSION}"
    check_preconditions
    read_configuration
    identify_local_mac
    log "Action: ${action} tag '${tag_name}'$( (( dry_run )) && print -rn -- ' (dry run)')"
    get_token
    resolve_device
    find_tag

    device_has_tag
    if [[ "$action" == add && "$has_tag" == yes ]]; then
        log "Tag '${tag_name}' is already assigned to this Mac; nothing to do"
        exit $EXIT_OK
    elif [[ "$action" == remove && "$has_tag" == no ]]; then
        log "Tag '${tag_name}' is not assigned to this Mac; nothing to do"
        exit $EXIT_OK
    fi
    if (( dry_run )); then
        log "Dry run: would ${action} tag '${tag_name}' $( [[ $action == add ]] && print to || print from ) this Mac"
        exit $EXIT_OK
    fi
    change_tag
    if [[ "$action" == add ]]; then
        log "Tag '${tag_name}' added to this Mac"
    else
        log "Tag '${tag_name}' removed from this Mac"
    fi
    exit $EXIT_OK
}


# main code starts here
# tests source this file with DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1 to load the functions without running them
if [[ "${DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY:-0}" == 1 ]]; then
    return 0 2>/dev/null
fi
main "$@"
