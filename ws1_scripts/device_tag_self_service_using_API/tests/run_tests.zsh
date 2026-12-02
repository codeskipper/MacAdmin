#!/bin/zsh

# script: run_tests.zsh
# purpose: offline tests for ws1_scripts/device_tag_self_service_using_API/device_tag_self_service.zsh. Loads the script without running main,
#    replaces http_request with a stub that replays fixture responses in a strict expected order, and checks
#    exit codes, output, the requests made, and that secrets never reach output, logs, or process arguments.
# requires: none (no network, no UEM); macOS with /bin/zsh and /usr/bin/jq
# usage: zsh run_tests.zsh [-v] [name-filter]

HERE=${0:a:h}
SCRIPT_FILE=${DEVICE_TAG_SCRIPT:-${HERE:h}/device_tag_self_service.zsh}
FIX=$HERE/fixtures
TMP=$(/usr/bin/mktemp -d /tmp/device_tag_tests.XXXXXX)
trap '/bin/rm -rf "$TMP"' EXIT

verbose=0
[[ "$1" == -v ]] && { verbose=1; shift }
filter=${1:-}

SECRET='S3cr"et\with spaces&=+'
TOKEN="TEST-ACCESS-TOKEN-0123456789"
DEV=22222222-2222-2222-2222-222222222222
TAG=33333333-3333-3333-3333-333333333333
OG=11111111-1111-1111-1111-111111111111

# routes: "METHOD|url-regex|http-status|fixture-file|curl-exit-code"
R_TOKEN="POST|^https://test\.uemauth\.workspaceone\.com/connect/token$|200|token_ok.json"
R_DEVICE="GET|^https://as0000\.awmdm\.com/api/mdm/devices\?searchby=Serialnumber&id=TESTSERIAL01$|200|device_ok.json"
R_SEARCH="GET|/api/mdm/tags/search\?organization-group-uuid=${OG}&search_text=Self%20Service%20Test&page=0&page_size=500&tag_type=1&include_global_og_tags=false$|200|tags_search_one_match.json"
R_WITHOUT="GET|/api/mdm/devices/${DEV}/tags$|200|device_tags_without_target.json"
R_WITH="GET|/api/mdm/devices/${DEV}/tags$|200|device_tags_with_target.json"
R_POST="POST|/api/mdm/devices/${DEV}/tags/${TAG}$|201|"
R_DELETE="DELETE|/api/mdm/devices/${DEV}/tags/${TAG}$|204|"

typeset -a ROUTES
pass=0
failed=0

function base_env() {
    export WS1_API_URL="https://as0000.awmdm.com"
    export WS1_OAUTH_TOKEN_URL="https://test.uemauth.workspaceone.com/connect/token"
    export WS1_OAUTH_CLIENT_ID="test-client-id"
    export WS1_OAUTH_CLIENT_SECRET="$SECRET"
    export WS1_OG_UUID="$OG"
    export WS1_TAG_NAME="Self Service Test"
    export WS1_TAG_ACTION="add"
}

function stub_http_request() {
    local method=$1 url=$2 accept=$3 cfg=$4
    print -r -- "$method $url" >> "$TMP/calls"
    print -r -- "$accept" >> "$TMP/accepts"
    print -r -- "---"$'\n'"$cfg" >> "$TMP/configs"
    (( ++route_i ))
    local r=${ROUTES[route_i]:-}
    HTTP_STATUS=0
    HTTP_BODY=""
    if [[ -z "$r" ]]; then
        print -r -- "unexpected request: $method $url" >> "$TMP/stub_errors"
        HTTP_STATUS=599
        return 0
    fi
    local p=("${(@s:|:)r}")
    if [[ "$method" != "${p[1]}" || ! "$url" =~ ${p[2]} ]]; then
        print -r -- "expected ${p[1]} ${p[2]}, got: $method $url" >> "$TMP/stub_errors"
        HTTP_STATUS=599
        return 0
    fi
    [[ -n "${p[5]:-}" ]] && return ${p[5]}
    HTTP_STATUS=${p[3]}
    [[ -n "${p[4]:-}" ]] && HTTP_BODY=$(<"$FIX/${p[4]}")
    return 0
}

# run the script in a subshell; args: NAME=VALUE overrides (NAME= sets an empty value)
function run_script() {
    (
        base_env
        local kv
        for kv in "$@"; do
            export "$kv"
        done
        export DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1
        source "$SCRIPT_FILE"
        unset DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY
        logfile="$TMP/log"
        VERIFY_DELAY=0
        TAG_PAGE_SIZE=${TEST_PAGE_SIZE:-$TAG_PAGE_SIZE}
        route_i=0
        function local_serial() { print -r -- "${TEST_SERIAL-TESTSERIAL01}" }
        function macos_version() { print -r -- "${TEST_MACOS-26.1}" }
        function hub_version() { print -r -- "${TEST_HUB-26.04.0}" }
        functions[http_request]=$functions[stub_http_request]
        main
    )
}

function check() {
    local desc=$1; shift
    if "$@"; then return 0; fi
    errors+=("$desc")
    return 1
}

# args: name expected-exit output-regex [NAME=VALUE ...]; uses ROUTES
function t() {
    local name=$1 want_rc=$2 want_out=$3; shift 3
    [[ -n "$filter" && "$name" != *${~filter}* ]] && return 0
    local out rc errors=() calls=()
    : > "$TMP/calls"; : > "$TMP/accepts"; : > "$TMP/configs"; : > "$TMP/stub_errors"; : > "$TMP/log"
    out=$(run_script "$@" 2>&1)
    rc=$?
    calls=("${(@f)$(<"$TMP/calls")}")
    calls=(${calls:#})
    check "exit code $rc, expected $want_rc" [ "$rc" -eq "$want_rc" ]
    check "output does not match /$want_out/" eval '[[ "$out" =~ $want_out ]]'
    check "stub: $(<"$TMP/stub_errors")" [ ! -s "$TMP/stub_errors" ]
    check "${#calls} requests made, ${#ROUTES} expected" [ "${#calls}" -eq "${#ROUTES}" ]
    check "tag-deleting or system endpoint called" eval '! print -rl -- "${calls[@]}" | /usr/bin/grep -Eq "^DELETE .*/api/mdm/tags/|/api/system/"'
    check "log line without timestamp (PATH broken?)" eval '! /usr/bin/grep -Evq "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}[+-][0-9]{4} - " "$TMP/log"'
    check "secret or token leaked to output or log" eval '[[ "$out$(<"$TMP/log")" != *"$SECRET"* && "$out$(<"$TMP/log")" != *"$TOKEN"* ]]'
    if (( ${#errors} == 0 )); then
        (( pass++ ))
        print -r -- "ok   $name"
    else
        (( failed++ ))
        print -r -- "FAIL $name"
        print -rl -- "     - "${^errors}
        print -r -- "$out" | /usr/bin/sed 's/^/     | /'
        print -rl -- "     > "${^calls}
    fi
    (( verbose )) && print -r -- "$out" | /usr/bin/sed 's/^/     | /'
    return 0
}

print "Testing $SCRIPT_FILE"

# --- add
ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT $R_POST $R_WITH)
t add_assigns_tag 0 "Tag 'Self Service Test' added to this Mac"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH)
t add_already_present_is_noop 0 "already assigned.*nothing to do"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|400|error_already_associated.json" $R_WITH)
t add_race_already_associated_5299 0 "already associated.*added to this Mac"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT $R_POST $R_WITHOUT $R_WITHOUT $R_WITH)
t add_confirmed_after_delay 0 "added to this Mac"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT $R_POST $R_WITHOUT $R_WITHOUT $R_WITHOUT $R_WITHOUT)
t add_unconfirmed 7 "could not be confirmed"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|403|error_tag_not_accessible.json")
t add_tag_not_accessible_403 6 "adding tag failed: access denied \(HTTP 403\) \[8: Tag not accessible"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|400|error_bad_request.json")
t add_other_400_rejected 6 "adding tag failed: unexpected response \(HTTP 400\) \[Bad request"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|401|")
t add_unauthorized 4 "POST /api/mdm/devices/.*: authentication rejected \(HTTP 401\)"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|500|error_server.json")
t add_server_error_not_retried 6 "adding tag failed: server error \(HTTP 500\)"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT "POST|/tags/${TAG}$|0||28")
t add_timeout_not_retried 5 "POST /api/mdm/devices/.*: timed out"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT)
t add_dry_run 0 "Dry run: would add tag 'Self Service Test' to this Mac" WS1_DRY_RUN=1

# --- remove
ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH $R_DELETE $R_WITHOUT)
t remove_unassigns_tag 0 "Tag 'Self Service Test' removed from this Mac" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT)
t remove_already_absent_is_noop 0 "not assigned.*nothing to do" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH "GET|/api/mdm/devices/${DEV}/tags$|204|")
t remove_no_tags_204_is_noop 0 "not assigned.*nothing to do" WS1_TAG_ACTION=Remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH "DELETE|/tags/${TAG}$|400|error_not_associated.json" $R_WITHOUT)
t remove_race_not_associated_5300 0 "not associated.*removed from this Mac" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH $R_DELETE $R_WITH $R_WITH $R_WITH $R_WITH)
t remove_unconfirmed 7 "could not be confirmed" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH "DELETE|/tags/${TAG}$|400|error_already_associated.json")
t remove_other_400_rejected 6 "removing tag failed: unexpected response \(HTTP 400\) \[5299" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH "DELETE|/tags/${TAG}$|404|")
t remove_rejected_404 6 "removing tag failed: not found \(HTTP 404\)" WS1_TAG_ACTION=remove

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH)
t remove_dry_run 0 "Dry run: would remove tag 'Self Service Test' from this Mac" WS1_TAG_ACTION=remove WS1_DRY_RUN=1

# --- tag search
P0="GET|/api/mdm/tags/search\?.*&page=0&page_size=2&.*$|200|tags_search_page0.json"
P1="GET|/api/mdm/tags/search\?.*&page=1&page_size=2&.*$|200|tags_search_page1.json"
ROUTES=($R_TOKEN $R_DEVICE $P0 $P1 $R_WITH)
t tag_search_follows_pagination 0 "Tag: 'Self Service Test' UUID ${TAG}.*already assigned" TEST_PAGE_SIZE=2

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|200|tags_search_duplicate.json")
t tag_duplicate_exact_match 3 "2 Device Tags named 'Self Service Test' found; refusing"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|200|tags_search_none.json")
t tag_not_found 3 "no Device Tag named 'Self Service Test' found"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|200|tags_search_case_only.json")
t tag_case_only_match 3 "differs only in case: self service test"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|200|tags_search_system_tag.json")
t tag_system_tag_refused 3 "is a system tag"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?.*include_global_og_tags=true$|200|tags_search_one_match.json" $R_WITH)
t tag_search_global_og_flag 0 "nothing to do" WS1_INCLUDE_GLOBAL_OG_TAGS=TRUE

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|404|")
t tag_search_og_not_found 3 "organization group not found or not accessible"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|429|error_rate_limited.json")
t tag_search_rate_limited 5 "rate limited \(HTTP 429\)"

ROUTES=($R_TOKEN $R_DEVICE "GET|/tags/search\?|200|malformed.html")
t tag_search_malformed_json 5 "tag search returned malformed JSON"

ROUTES=($R_TOKEN $R_DEVICE "GET|search_text=A%26B%3DC%2FD%20%C3%A9&|200|tags_search_none.json")
t tag_name_is_url_encoded 3 "no Device Tag named 'A&B=C/D é' found" WS1_TAG_NAME='A&B=C/D é'

# --- device identification
ROUTES=($R_TOKEN "GET|/api/mdm/devices\?searchby=Serialnumber&id=TESTSERIAL01$|404|device_not_found.json")
t device_not_found 2 "no UEM device found"

for variant in 'SerialNumber="OTHERSERIAL1"|serial does not match' 'Ownership="E"|ownership .E. is not allowed' \
    'EnrollmentStatus="Unenrolled"|enrollment status is .Unenrolled.' 'Platform="Apple"|platform is .Apple.' \
    'LocationGroupId.Uuid="99999999-9999-9999-9999-999999999999"|organization group .Test OG. is not allowed' \
    'Uuid=null|no valid UUID'; do
    /usr/bin/jq ".${variant%%|*}" "$FIX/device_ok.json" > "$FIX/.variant.json"
    ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|200|.variant.json")
    t "device_refused_${${variant%%=*}//./_}" 2 "${variant#*|}"
done
/bin/rm -f "$FIX/.variant.json"

ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH)
t device_in_allowed_child_og 0 "nothing to do" WS1_DEVICE_OG_UUIDS="99999999-9999-9999-9999-999999999999, $OG"

/usr/bin/jq '.LocationGroupName=null' "$FIX/device_ok.json" > "$FIX/.variant.json"
ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|200|.variant.json" $R_SEARCH $R_WITH)
t device_null_trailing_field 0 "nothing to do"
/usr/bin/jq '.LocationGroupName="Line1\nLine2"' "$FIX/device_ok.json" > "$FIX/.variant.json"
ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|200|.variant.json")
t device_unexpected_record 5 "device lookup returned an unexpected record"
/bin/rm -f "$FIX/.variant.json"

ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|200|malformed.html")
t device_malformed_json 5 "device lookup returned malformed JSON"

ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|401|")
t device_lookup_unauthorized 4 "authentication rejected \(HTTP 401\)"

ROUTES=($R_TOKEN "GET|/api/mdm/devices\?|403|error_access_denied.json")
t device_lookup_forbidden 4 "access denied \(HTTP 403\) \[Access denied"

ROUTES=()
t serial_lookup_value_mismatch 2 "WS1_DEVICE_SERIAL does not match" WS1_DEVICE_SERIAL=OTHERSERIAL1
ROUTES=()
t serial_lookup_value_unresolved 2 "lookup value was not resolved" 'WS1_DEVICE_SERIAL={DeviceSerialNumber}'
ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH)
t serial_lookup_value_match 0 "nothing to do" WS1_DEVICE_SERIAL=testserial01
ROUTES=()
t local_serial_unreadable 2 "could not read a valid local serial" TEST_SERIAL=

# --- authentication
ROUTES=("POST|/connect/token$|401|token_invalid_client.json")
t token_invalid_client 4 "OAuth token request: authentication rejected \(HTTP 401\) \[invalid_client\]"
ROUTES=("POST|/connect/token$|200|malformed.html")
t token_malformed 4 "did not contain a usable access token"
ROUTES=("POST|/connect/token$|0||60")
t token_tls_untrusted 5 "OAuth token request: TLS certificate not trusted"
ROUTES=("POST|/connect/token$|0||6")
t token_dns_failure 5 "could not resolve host"

# --- configuration and preconditions
ROUTES=()
t config_missing_variables 1 "missing script variables: WS1_OAUTH_CLIENT_SECRET WS1_TAG_NAME" WS1_OAUTH_CLIENT_SECRET= WS1_TAG_NAME=
t config_invalid_action 1 "WS1_TAG_ACTION must be add or remove" WS1_TAG_ACTION=toggle
t config_http_api_url 1 "WS1_API_URL must be https" WS1_API_URL=http://as0000.awmdm.com
t config_api_url_with_path 1 "WS1_API_URL must be https" WS1_API_URL=https://as0000.awmdm.com/other
t config_http_token_url 1 "WS1_OAUTH_TOKEN_URL must be an https" WS1_OAUTH_TOKEN_URL=http://test.uemauth.workspaceone.com/connect/token
t config_og_not_uuid 1 "WS1_OG_UUID is not a UUID" WS1_OG_UUID=1234
t config_device_og_not_uuid 1 "WS1_DEVICE_OG_UUIDS contains" WS1_DEVICE_OG_UUIDS=1234
t config_tag_name_too_long 1 "exceeds 64 characters" WS1_TAG_NAME=${(l:65::x:)}
t config_secret_newline 1 "must not contain line breaks" WS1_OAUTH_CLIENT_SECRET=$'a\nb'
t config_dry_run_invalid 1 "WS1_DRY_RUN must be 0 or 1" WS1_DRY_RUN=yes
t hub_too_old 1 "Intelligent Hub 26.04 or later required \(found 25.10.1\)" TEST_HUB=25.10.1
t hub_missing 1 "Intelligent Hub 26.04 or later required \(found none\)" TEST_HUB=
t macos_too_old 1 "macOS 26 or later required \(found 15.7\)" TEST_MACOS=15.7
ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITH)
t api_url_trailing_api_accepted 0 "nothing to do" WS1_API_URL=https://as0000.awmdm.com/api/

# --- request construction (headers, versions, secrets)
function test_request_construction() {
    [[ -n "$filter" && request_construction != *${~filter}* ]] && return 0
    local errors=()
    ROUTES=($R_TOKEN $R_DEVICE $R_SEARCH $R_WITHOUT $R_POST $R_WITH)
    : > "$TMP/calls"; : > "$TMP/accepts"; : > "$TMP/configs"; : > "$TMP/stub_errors"
    run_script WS1_TENANT_CODE=test-tenant-code >/dev/null 2>&1
    local accepts=("${(@f)$(<"$TMP/accepts")}") configs=$(<"$TMP/configs")
    check "Accept versions ${accepts[*]}" [ "${accepts[*]}" = "application/json application/json;version=1 application/json;version=2 application/json;version=1 application/json;version=1 application/json;version=1" ]
    check "bearer header missing" eval '[[ $(print -r -- "$configs" | /usr/bin/grep -c "^header = \"Authorization: Bearer ${TOKEN}\"$") -eq 5 ]]'
    check "tenant code header missing" eval '[[ $(print -r -- "$configs" | /usr/bin/grep -c "^header = \"aw-tenant-code: test-tenant-code\"$") -eq 5 ]]'
    check "client secret not form-encoded in token request" eval '[[ "$configs" == *"data-urlencode = \"client_secret=S3cr\\\"et\\\\with spaces&=+\""* ]]'
    check "secret sent outside the token request" eval '[[ $(print -r -- "$configs" | /usr/bin/grep -c "client_secret") -eq 1 ]]'
    report request_construction
}

# real http_request with a fake curl: secrets must be on stdin only, never in argv or the environment
function test_http_request_argv() {
    [[ -n "$filter" && http_request_keeps_secrets_off_argv != *${~filter}* ]] && return 0
    local errors=()
    cat > "$TMP/fake_curl" <<'EOF'
#!/bin/zsh
print -rl -- "$@" > "${0:h}/curl_argv"
/usr/bin/env > "${0:h}/curl_env"
cat > "${0:h}/curl_stdin"
printf '{"access_token":"TEST-ACCESS-TOKEN-0123456789"}\n200'
EOF
    /bin/chmod +x "$TMP/fake_curl"
    (
        base_env
        export DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1
        source "$SCRIPT_FILE"
        logfile="$TMP/log"
        CURL="$TMP/fake_curl"
        read_configuration
        get_token
        [[ "$ACCESS_TOKEN" == "$TOKEN" ]] || print "token not parsed" >> "$TMP/stub_errors"
        api_call GET "/api/mdm/devices/x/tags" 1
    ) > /dev/null 2>&1
    local curl_args=$(<"$TMP/curl_argv") env=$(<"$TMP/curl_env") stdin=$(<"$TMP/curl_stdin")
    check "secret in curl argv" eval '[[ "$curl_args" != *S3cr* ]]'
    check "token in curl argv" eval '[[ "$curl_args" != *"$TOKEN"* ]]'
    check "secret or token in curl environment" eval '[[ "$env" != *S3cr* && "$env" != *"$TOKEN"* ]]'
    check "curl argv lacks --config - / --proto =https" eval '[[ "$curl_args" == *$'"'"'--config\n-'"'"'* && "$curl_args" == *$'"'"'--proto\n=https'"'"'* ]]'
    check "insecure TLS option used" eval '[[ "$curl_args" != *--insecure* && "$curl_args" != *$'"'"'\n-k'"'"'* ]]'
    check "bearer header not on stdin" eval '[[ "$stdin" == *"Authorization: Bearer $TOKEN"* ]]'
    report http_request_keeps_secrets_off_argv
}

# the generated curl config must reproduce the exact secret when parsed by the real curl
function test_curl_config_roundtrip() {
    [[ -n "$filter" && curl_config_roundtrip != *${~filter}* ]] && return 0
    local errors=() port=$(( 20000 + RANDOM % 20000 ))
    /usr/bin/nc -l 127.0.0.1 $port > "$TMP/received" 2>/dev/null &
    local nc_pid=$!
    sleep 0.3
    (
        export DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1
        source "$SCRIPT_FILE"
        print -r -- "url = $(cfg_quote "http://127.0.0.1:$port/connect/token")
data = \"grant_type=client_credentials\"
data-urlencode = $(cfg_quote "client_secret=$SECRET")" | /usr/bin/curl --config - --silent --max-time 2 >/dev/null 2>&1
    )
    kill $nc_pid 2>/dev/null; wait $nc_pid 2>/dev/null
    local expected="client_secret=$(/usr/bin/jq -rn --arg v "$SECRET" '$v|@uri')"
    expected=${expected//\%20/+}
    check "curl did not send the exact secret" eval '[[ "$(<"$TMP/received")" == *"$expected"* ]]'
    report curl_config_roundtrip
}

function test_static_rules() {
    [[ -n "$filter" && static_rules != *${~filter}* ]] && return 0
    local errors=() src
    src=$(/usr/bin/grep -v '^ *#' "$SCRIPT_FILE")
    check "insecure curl option present" eval '! print -r -- "$src" | /usr/bin/grep -Eq -- "--insecure|curl[^|]* -k( |$)"'
    check "tag-deleting endpoint present" eval '! print -r -- "$src" | /usr/bin/grep -Eq "/api/system/|api_call DELETE \"/api/mdm/tags"'
    check "secret passed to jq --arg" eval '! print -r -- "$src" | /usr/bin/grep -Eq -- "--arg [a-z]+ \"\\\$(client_secret|ACCESS_TOKEN|tenant_code)"'
    check "here-document or here-string used" eval '! print -r -- "$src" | /usr/bin/grep -Eq "<<"'
    check "unqualified tool call" eval '! print -r -- "$src" | /usr/bin/grep -Eq "(^|[|;&] *)(curl|jq|ioreg|awk|sw_vers|defaults) "'
    report static_rules
}

function report() {
    if (( ${#errors} == 0 )) && [[ ! -s "$TMP/stub_errors" ]]; then
        (( pass++ )); print -r -- "ok   $1"
    else
        (( failed++ )); print -r -- "FAIL $1"; print -rl -- "     - "${^errors}; [[ -s "$TMP/stub_errors" ]] && /usr/bin/sed 's/^/     ! /' "$TMP/stub_errors"
    fi
    : > "$TMP/stub_errors"
}

test_request_construction
test_http_request_argv
test_curl_config_roundtrip
test_static_rules

print "\n$pass passed, $failed failed"
(( failed == 0 ))
