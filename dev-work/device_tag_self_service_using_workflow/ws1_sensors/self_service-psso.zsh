#!/usr/bin/env zsh

# sensor: self_service-psso.zsh
# purpose: sensor reporting the self-service request flag enable_psso from the self_service preference domain,
#    set by self_service-enable-psso.zsh and self_service-disable-psso.zsh in ../ws1_scripts/. A Workspace ONE
#    Intelligence workflow adds or removes the Platform SSO device tag based on this value.
# requires: none in code (reads a preference domain); written for Workspace ONE UEM sensors, triggered on demand
#    by the request scripts through Workspace ONE Intelligent Hub (hubcli sensors --trigger).
# execution context: System (root); the flag lives in root's preference domain.
# UEM sensor: name self_service_psso, language Zsh, execution context System, return type String.
# plan: dev-work/2026-12-01 self_service flag sensor and Intelligence workflow.md
#
# Sensor output, one line:
#   "True"     request to enable
#   "False"    request to disable
#   "Unset"    no request recorded; workflows take no action
#   "Invalid"  the key exists but is not a Boolean; workflows take no action
# Always exits 0; the state is reported through the output.


# HARDCODED VALUES ARE SET HERE
VERSION="2026-12-03 #1"
SCRIPT="self_service-psso"

PREF_DOMAIN="io.codeskipper.self_service"  # organization reverse-DNS prefix; change if you must, and in that case in all three files
FLAG="enable_psso"

DEFAULTS="/usr/bin/defaults"


# variable and function declarations

this_script="${0:a}"
this_script_name="${this_script:t:r}"
# WS1 runs scripts/sensors from a generated temp file so the derived name is meaningless there;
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

# preference domain access, by domain name only (never by plist file path)
function pref_type() {
    "$DEFAULTS" read-type "$PREF_DOMAIN" "$1" 2>/dev/null
}

function pref_read() {
    "$DEFAULTS" read "$PREF_DOMAIN" "$1" 2>/dev/null
}

function main() {
    local type value
    # log file only: standard output must stay the bare sensor value
    print -r -- "$(/bin/date +%Y-%m-%d\ %H:%M:%S%z) - $SCRIPT $VERSION reading $PREF_DOMAIN $FLAG" >> "$logfile"
    if ! type=$(pref_type "$FLAG"); then
        log "Unset"
        return 0
    fi
    if [[ "$type" != "Type is boolean" ]]; then
        log "Invalid"
        return 0
    fi
    value=$(pref_read "$FLAG")
    case $value in
        1) log "True" ;;
        0) log "False" ;;
        *) log "Invalid" ;;
    esac
    return 0
}

# tests source this file with SELF_SERVICE_SOURCE_ONLY=1 to load the functions without running them
if [[ "${SELF_SERVICE_SOURCE_ONLY:-0}" == 1 ]]; then
    return 0
fi
main "$@"
exit 0
