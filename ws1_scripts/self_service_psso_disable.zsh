#!/usr/bin/env zsh

# script: self_service_psso_disable.zsh
# purpose: Workspace ONE Intelligent Hub self-service request: record the user's request as a flag in a preference
#    domain and immediately report it to UEM through the matching sensor. A Workspace ONE Intelligence workflow
#    acts on the reported sensor value server-side (here: remove the device tag that scopes Platform SSO).
#    Generic pattern; a new use case only changes the hardcoded settings below.
# requires: Workspace ONE Intelligent Hub (hubcli); macOS with /bin/zsh, /usr/bin/defaults and /usr/bin/jq.
# execution context: System (root). The flag lives in root's preference domain, which the sensor reads as root.
# UEM script variable (optional): GUIDE_URL, an https URL to a user guide; when set, the notification gets a
#    button that opens it in the user's default browser.
# related: ../ws1_sensors/self_service_psso.zsh (sensor) and self_service_psso_enable.zsh (reverse request, this folder)
# plan: dev-work/2026-12-01 self_service flag sensor and Intelligence workflow.md
#
# Exit codes: 0 flag recorded and reported to UEM; 1 precondition (not root, tool missing);
#   2 preference not written or not confirmed; 3 sensor trigger failed; 4 sensor result not confirmed.
# UEM reports exit code 0 as Executed and any nonzero exit code as Failed.


# HARDCODED VALUES ARE SET HERE
VERSION="2026-12-15 #1"
SCRIPT="self_service_psso_disable"

PREF_DOMAIN="io.codeskipper.self_service"  # organization reverse-DNS prefix; change if you must, and in that case in all three files
FLAG="psso_enable"
FLAG_VALUE="false"                      # true | false
SENSOR="self_service_psso"              # UEM sensor name, must match exactly

NOTIFY=1                                # 1 = tell the user through a Hub notification
NOTIFY_TITLE="Platform SSO"
NOTIFY_BUTTON="Open guide"              # label of the button that opens GUIDE_URL
GUIDE_URL="${GUIDE_URL:-}"              # set by the UEM operator as a script variable; empty = no button
NOTIFY_INFO="Your request was registered. It can take a while before Platform SSO is removed from this Mac."

HUBCLI="/usr/local/bin/hubcli"
DEFAULTS="/usr/bin/defaults"
JQ="/usr/bin/jq"

EXIT_OK=0
EXIT_PRECONDITION=1
EXIT_PREFERENCE=2
EXIT_TRIGGER=3
EXIT_UNCONFIRMED=4

setopt pipe_fail


# variable and function declarations

this_script="${0:a}"
this_script_name="${this_script:t:r}"
# WS1 runs scripts from a generated temp file so the derived name is meaningless there;
# use the hardcoded SCRIPT name unless run standalone from a terminal
[[ -t 0 ]] || this_script_name="$SCRIPT"

logfile="/tmp/${this_script_name}.log"

# write timestamp + message to logfile + stdout
function log() {
    local timestamp
    timestamp=$(/bin/date +%Y-%m-%d\ %H:%M:%S%z)
    print -r -- "$timestamp - $1" >> "$logfile"
    print -r -- "$1"
}

function is_root() {
    [[ $EUID -eq 0 ]]
}

# preference domain access, by domain name only (never by plist file path)
# args: key type value, for example: psso_enable -bool true
function pref_write() {
    "$DEFAULTS" write "$PREF_DOMAIN" "$1" "$2" "$3"
}

# prints the value; nonzero if the key is missing
function pref_read() {
    "$DEFAULTS" read "$PREF_DOMAIN" "$1" 2>/dev/null
}

function hub() {
    "$HUBCLI" "$@"
}

# https URL without spaces, quotes, backslashes, or other characters that could escape the button's script
function valid_guide_url() {
    [[ "$1" =~ '^https://[A-Za-z0-9._~:/?#@!&()*+,;=%-]+$' ]]
}

# Hub notification, with a button that opens GUIDE_URL in the user's default browser when it is set and valid.
# Hub runs the button's -b script in the user's session when clicked (see ws1_scripts/managed_device_registration_notifier.zsh)
function notify_user() {
    local -a args=(-t "$NOTIFY_TITLE" -i "$NOTIFY_INFO")
    if [[ -n "$GUIDE_URL" ]]; then
        if valid_guide_url "$GUIDE_URL"; then
            args+=(-a "$NOTIFY_BUTTON" -b "/usr/bin/open '$GUIDE_URL'")
        else
            log "GUIDE_URL ignored: must be an https URL without spaces, quotes, or shell special characters"
        fi
    fi
    hub notify "${args[@]}" >/dev/null 2>&1
}

function console_user() {
    /usr/bin/stat -f %Su /dev/console 2>/dev/null
}

function utc_now() {
    /bin/date -u '+%Y-%m-%d %H:%M:%S +0000'
}

# prints "<lastExecutedTime>\t<resultValue>" for $SENSOR; nonzero unless exactly one sensor matches
function sensor_state() {
    local json
    json=$(hub sensors --list --json 2>/dev/null) || return 1
    print -r -- "$json" | "$JQ" -er --arg n "$SENSOR" '
        [.[]? | select(.name == $n)]
        | if length == 1 then .[0] | "\(.lastExecutedTime // "")\t\(.resultValue // "")"
          else error("expected one sensor named \($n), found \(length)") end' 2>/dev/null
}

function main() {
    local expected_flag expected_sensor before after result out rc

    case $FLAG_VALUE in
        true)  expected_flag=1; expected_sensor="True" ;;
        false) expected_flag=0; expected_sensor="False" ;;
        *)     log "Configuration error: FLAG_VALUE must be true or false"; return $EXIT_PRECONDITION ;;
    esac

    log "$this_script_name $VERSION: request $FLAG=$FLAG_VALUE"

    if ! is_root; then
        log "Must run as root (UEM execution context: System)"
        return $EXIT_PRECONDITION
    fi
    local tool
    for tool in "$HUBCLI" "$DEFAULTS" "$JQ"; do
        if [[ ! -x "$tool" ]]; then
            log "Required tool missing: $tool"
            return $EXIT_PRECONDITION
        fi
    done

    # previous run time, to prove the trigger produced a new result; empty if the sensor never ran
    before=$(sensor_state)
    before=${before%%$'\t'*}

    if ! pref_write "$FLAG" -bool "$FLAG_VALUE" \
        || ! pref_write "${FLAG}_changed" -date "$(utc_now)" \
        || ! pref_write "${FLAG}_requested_by" -string "$(console_user)" \
        || ! pref_write "${FLAG}_script_version" -string "$VERSION"; then
        log "Could not write preference domain $PREF_DOMAIN"
        return $EXIT_PREFERENCE
    fi
    if [[ "$(pref_read "$FLAG")" != "$expected_flag" ]]; then
        log "Preference $PREF_DOMAIN $FLAG not confirmed"
        return $EXIT_PREFERENCE
    fi
    log "Recorded $FLAG=$FLAG_VALUE in $PREF_DOMAIN"

    out=$(hub sensors --trigger "$SENSOR" 2>&1)
    rc=$?
    if (( rc != 0 )) || [[ "$out" != *"Successfully executed"* ]]; then
        log "Sensor $SENSOR trigger failed (exit $rc): ${out//$'\n'/ }"
        return $EXIT_TRIGGER
    fi
    log "Sensor $SENSOR triggered and reported to UEM"

    if ! result=$(sensor_state); then
        log "Sensor $SENSOR result not readable from hubcli"
        return $EXIT_UNCONFIRMED
    fi
    after=${result%%$'\t'*}
    result=${result#*$'\t'}
    if [[ "$result" != "$expected_sensor" ]]; then
        log "Sensor $SENSOR reports '$result', expected '$expected_sensor'"
        return $EXIT_UNCONFIRMED
    fi
    if [[ -n "$before" && "$after" == "$before" ]]; then
        log "Sensor $SENSOR last run time did not change ($after)"
        return $EXIT_UNCONFIRMED
    fi
    log "Sensor $SENSOR reports $result (run $after)"

    if [[ "$NOTIFY" == 1 ]]; then
        notify_user || log "Notification not shown"
    fi
    return $EXIT_OK
}

# tests source this file with SELF_SERVICE_SOURCE_ONLY=1 to load the functions without running them
if [[ "${SELF_SERVICE_SOURCE_ONLY:-0}" == 1 ]]; then
    return 0
fi
main "$@"
exit $?
