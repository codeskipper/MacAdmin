#!/bin/zsh

# script: launcher.zsh
# purpose: probe and test launcher for ws1_scripts/device_tag_self_service_using_API/device_tag_self_service.zsh on a disposable, enrolled test Mac.
#    Reads settings and the test OAuth client from a dedicated keychain (prompting for missing items), exports
#    them under the same names as the UEM script variables, and runs the device script. Dry run (read-only) by
#    default; --apply makes the change after confirmation. --record saves sanitized responses for test fixtures.
# requires: Workspace ONE UEM test tenant access with a test-scoped OAuth client; the device script's own
#    requirements (macOS 26+, Intelligent Hub 26.04+) on the Mac it runs on. Run as the logged-in admin user.
# usage: launcher.zsh [--apply] [--record DIR] [--include-global-og-tags] add|remove "<tag name>"
#        launcher.zsh --show            show stored settings (secrets masked)
#        launcher.zsh --reset NAME      delete one stored setting so it is prompted for again
# Follows the keychain-launcher pattern of equinor/AutoPkg-WS1-example, but never passes passwords as
# command-line arguments: security prompts for the keychain password, and items are written via `security -i`
# on standard input.

VERSION="2026-11-30 #1"
SCRIPT="device_tag_self_service_launcher"

LAUNCHER=${0:a}
HERE=${LAUNCHER:h}
DEVICE_SCRIPT=${HERE}/device_tag_self_service.zsh
KEYCHAIN="$HOME/Library/Keychains/ws1_device_tag_test.keychain-db"
SERVICE="ws1_device_tag_self_service_test"
SETTINGS=(WS1_API_URL WS1_OAUTH_TOKEN_URL WS1_OAUTH_CLIENT_ID WS1_OAUTH_CLIENT_SECRET WS1_OG_UUID)
SECRET_SETTINGS=(WS1_OAUTH_CLIENT_SECRET)

setopt pipe_fail

function log() {
    print -r -- "$(date +%H:%M:%S) $1"
}

function die() {
    log "Error: $1"
    exit 1
}

function usage() {
    /usr/bin/sed -n '/^# usage:/,/^# Follows/p' "$LAUNCHER" | /usr/bin/sed -e 's/^# \{0,1\}//' -e '/^Follows/d'
    exit 2
}

# length and short SHA-256 fingerprint; the value goes to shasum on stdin only
function mask() {
    local fp
    fp=$(print -rn -- "$1" | /usr/bin/shasum -a 256 | /usr/bin/cut -c1-12)
    print -r -- "set (${#1} chars, sha256 ${fp}...)"
}

function ensure_keychain() {
    if [[ ! -f "$KEYCHAIN" ]]; then
        log "Creating dedicated keychain $KEYCHAIN (you will be prompted for a new keychain password)"
        /usr/bin/security create-keychain "$KEYCHAIN" || die "could not create keychain"
        /usr/bin/security set-keychain-settings -l -u -t 3600 "$KEYCHAIN"
    fi
    if ! /usr/bin/security show-keychain-info "$KEYCHAIN" >/dev/null 2>&1; then
        log "Unlocking $KEYCHAIN"
        /usr/bin/security unlock-keychain "$KEYCHAIN" || die "could not unlock keychain"
    fi
}

function read_item() {
    /usr/bin/security find-generic-password -s "$SERVICE" -a "$1" -w "$KEYCHAIN" 2>/dev/null
}

# store a value without exposing it in process arguments: the command is passed to `security -i` on stdin
function store_item() {
    local name=$1 value=$2
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    print -r -- "add-generic-password -U -s \"$SERVICE\" -a \"$name\" -w \"$value\" \"$KEYCHAIN\"" | /usr/bin/security -i >/dev/null \
        || die "could not store $name"
}

function load_settings() {
    local name value
    for name in $SETTINGS; do
        value=$(read_item "$name")
        if [[ -z "$value" ]]; then
            if (( ${SECRET_SETTINGS[(Ie)$name]} )); then
                read -rs "value?Enter $name (input hidden): " </dev/tty; print
            else
                read -r "value?Enter $name: " </dev/tty
            fi
            [[ -n "$value" && "$value" != *[$'\r\n']* ]] || die "$name must be a non-empty single line"
            store_item "$name" "$value"
            value=$(read_item "$name")
        fi
        typeset -g "$name=$value"
    done
}

function show_settings() {
    local name
    for name in $SETTINGS; do
        if [[ -z "${(P)name}" ]]; then
            log "  $name: not set"
        elif (( ${SECRET_SETTINGS[(Ie)$name]} )); then
            log "  $name: $(mask "${(P)name}")"
        else
            log "  $name: ${(P)name}"
        fi
    done
}

# runs inside the device script's shell (record mode): save sanitized responses, never token responses
function record_response() {
    local method=$1 url=$2 rc=$3 n file endpoint
    (( record_n++ ))
    n=${(l:2::0:)record_n}
    endpoint=${${url#*://*/}%%\?*}
    file="$RECORD_DIR/${n}_${method}_${${endpoint//[^A-Za-z0-9]/_}[1,80]}.json"
    if [[ "$url" == "$token_url" ]]; then
        print -r -- "$n $method token endpoint -> curl $rc, HTTP $HTTP_STATUS (body not recorded)" >> "$RECORD_DIR/index.txt"
        return
    fi
    print -r -- "$n $method /${endpoint} -> curl $rc, HTTP $HTTP_STATUS, ${file:t}" >> "$RECORD_DIR/index.txt"
    print -r -- "$HTTP_BODY" | "$JQ" --arg serial "$serial" '
        def redact_keys: "^(SerialNumber|Udid|MacAddress|Imei|EasId|AssetNumber|DeviceFriendlyName|DeviceReportedName|UserName|UserEmailAddress|PhoneNumber|HostName|LocalHostName|ComputerSID|EnrollmentUserUuid|WifiSsid|.*[Tt]oken.*|.*[Ss]ecret.*)$";
        walk(if type == "object" then
                with_entries(if (.key | test(redact_keys)) then .value = "REDACTED"
                    elif (.key | test("^(DeviceNetworkInfo|DeviceCellularNetworkInfo)$")) then .value = []
                    else . end)
             elif type == "string" and ($serial | length) > 0 then gsub($serial; "REDACTED"; "i")
             else . end)' > "$file" 2>/dev/null \
        || print -r -- "(non-JSON body of ${#HTTP_BODY} bytes not recorded)" > "$file"
}

action=""
tag_name=""
apply=0
record_dir=""
include_global=false
while (( $# )); do
    case $1 in
        --apply) apply=1 ;;
        --record) [[ -n "${2:-}" ]] || usage; record_dir=${2:a}; shift ;;
        --include-global-og-tags) include_global=true ;;
        --show) ensure_keychain; for n in $SETTINGS; do typeset -g "$n=$(read_item $n)"; done; show_settings; exit 0 ;;
        --reset) [[ -n "${2:-}" ]] && (( ${SETTINGS[(Ie)$2]} )) || die "--reset needs one of: ${SETTINGS[*]}"
                 ensure_keychain; /usr/bin/security delete-generic-password -s "$SERVICE" -a "$2" "$KEYCHAIN" >/dev/null && log "Deleted $2"; exit $? ;;
        add|remove) [[ -z "$action" ]] || usage; action=$1 ;;
        -h|--help) usage ;;
        -*) usage ;;
        *) [[ -z "$tag_name" && -n "$action" ]] || usage; tag_name=$1 ;;
    esac
    shift
done
[[ -n "$action" && -n "$tag_name" ]] || usage
[[ -f "$DEVICE_SCRIPT" ]] || die "device script not found: $DEVICE_SCRIPT"

log "${SCRIPT} version ${VERSION}"
ensure_keychain
load_settings
log "Settings from $KEYCHAIN:"
show_settings
log "  WS1_TAG_ACTION: $action"
log "  WS1_TAG_NAME: $tag_name"
log "  WS1_INCLUDE_GLOBAL_OG_TAGS: $include_global"

if (( apply )); then
    log "APPLY mode: this will ${action} tag '${tag_name}' on THIS Mac in the tenant at ${WS1_API_URL}."
    read -r "confirm?Type APPLY to continue: " </dev/tty
    [[ "$confirm" == APPLY ]] || die "not confirmed"
    dry_run=0
else
    log "Dry run (read-only); add --apply to make the change"
    dry_run=1
fi

export WS1_API_URL WS1_OAUTH_TOKEN_URL WS1_OAUTH_CLIENT_ID WS1_OAUTH_CLIENT_SECRET WS1_OG_UUID
export WS1_TAG_ACTION=$action WS1_TAG_NAME=$tag_name WS1_INCLUDE_GLOBAL_OG_TAGS=$include_global WS1_DRY_RUN=$dry_run

if [[ -z "$record_dir" ]]; then
    /bin/zsh "$DEVICE_SCRIPT"
    rc=$?
else
    umask 077
    /bin/mkdir -p "$record_dir" || die "could not create $record_dir"
    log "Recording sanitized responses to $record_dir (review before committing as fixtures)"
    (
        RECORD_DIR=$record_dir
        record_n=0
        export DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1
        source "$DEVICE_SCRIPT"
        unset DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY
        functions[http_request_real]=$functions[http_request]
        function http_request() {
            local rc
            http_request_real "$@"
            rc=$?
            record_response "$1" "$2" $rc
            return $rc
        }
        main
    )
    rc=$?
fi
log "Device script exit code: $rc"
exit $rc
