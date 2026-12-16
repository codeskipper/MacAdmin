#!/bin/zsh

# script: run_tests.zsh
# purpose: offline tests for the self_service request scripts self_service_psso_enable.zsh and
#    self_service_psso_disable.zsh (in the repository root ws1_scripts/) and their sensor self_service_psso.zsh (in ws1_sensors/).
#    The scripts are sourced without running main; hubcli is replaced by a stub whose "sensors --trigger" runs the
#    real sensor, and "sensors --list --json" reports its last result. Preferences are written with the real
#    /usr/bin/defaults to a throwaway domain in the current user's preferences, deleted afterwards.
# requires: none (no root, no Hub, no UEM); macOS with /bin/zsh, /usr/bin/defaults and /usr/bin/jq
# usage: zsh run_tests.zsh [-v] [name-filter]

HERE=${0:a:h}
DIR=${HERE:h:h:h}
ENABLE_FILE=$DIR/ws1_scripts/self_service_psso_enable.zsh
DISABLE_FILE=$DIR/ws1_scripts/self_service_psso_disable.zsh
SENSOR_FILE=$DIR/ws1_sensors/self_service_psso.zsh
JQ=/usr/bin/jq
DEFAULTS=/usr/bin/defaults

TEST_DOMAIN="io.codeskipper.self_service.test$$"
TMP=$(/usr/bin/mktemp -d /tmp/self_service_tests.XXXXXX)
trap '"$DEFAULTS" delete "$TEST_DOMAIN" >/dev/null 2>&1; /bin/rm -rf "$TMP"' EXIT

verbose=0
[[ "$1" == -v ]] && { verbose=1; shift }
filter=${1:-}

pass=0
failed=0
skip=0
typeset -a errors
current=""
OUT=""
RC=0

TRIGGER_OK="Successfully executed the Sensor and reported the result to UEM."
TIME_BEFORE="Wed, 2 Dec 2026, 09:00:00"


# --- helpers -------------------------------------------------------------------------------------------------

function reset_state() {
    "$DEFAULTS" delete "$TEST_DOMAIN" >/dev/null 2>&1
    : > "$TMP/hub_calls"; : > "$TMP/log"; : > "$TMP/sensor_log"
    print -r -- "Unset" > "$TMP/sensor_value"
    print -r -- "$TIME_BEFORE" > "$TMP/sensor_time"
    print -r -- 0 > "$TMP/sensor_runs"
}

# run the real sensor against the test domain; prints its output
function run_sensor() {
    SELF_SERVICE_SOURCE_ONLY=1 /bin/zsh -c '
        source "$1" || exit 99
        PREF_DOMAIN=$2
        logfile=$3
        main' _ "$SENSOR_FILE" "$TEST_DOMAIN" "$TMP/sensor_log"
}

# hubcli stub. Behavior is controlled by globals:
#   HUB_LIST      normal | absent (sensor never listed) | absent_before | duplicate | malformed | not_root
#   HUB_TRIGGER   normal | rc (exit 1) | unassigned (exit 1, output observed 2026-12-02) |
#                 message (exit 0 without success message) | no_run (succeeds, sensor not run)
#   HUB_STALE     1 = trigger does not change lastExecutedTime
#   HUB_NOTIFY_RC exit code of notify
function stub_hub() {
    print -r -- "$*" >> "$TMP/hub_calls"
    case "$1 $2" in
        "sensors --trigger")
            [[ "$3" == "self_service_psso" ]] || { print -r -- "Sensor not found"; return 1 }
            case ${HUB_TRIGGER:-normal} in
                rc)      print -r -- "Failed to execute the Sensor."; return 1 ;;
                unassigned)
                    print -r -- "Couldn't find the sensor locally, fetching from UEM..."
                    print -r -- "Error: 7502 - Could not find Sensor with name or identifier = $3"
                    return 1 ;;
                message) print -r -- "Something unexpected"; return 0 ;;
            esac
            if [[ ${HUB_TRIGGER:-normal} != no_run ]]; then
                run_sensor > "$TMP/sensor_value"
                local n=$(( $(<"$TMP/sensor_runs") + 1 ))
                print -r -- $n > "$TMP/sensor_runs"
                [[ ${HUB_STALE:-0} == 1 ]] || print -r -- "Wed, 2 Dec 2026, 10:00:0$n" > "$TMP/sensor_time"
            fi
            print -r -- "$TRIGGER_OK"
            return 0
            ;;
        "sensors --list")
            local runs=$(<"$TMP/sensor_runs") include=1 copies=1
            case ${HUB_LIST:-normal} in
                malformed) print -r -- "not json"; return 0 ;;
                not_root)  print -r -- "Error : This command must be run as root"; return 1 ;;
                absent)    include=0 ;;
                absent_before) (( runs == 0 )) && include=0 ;;
                duplicate) copies=2 ;;
            esac
            "$JQ" -n --arg t "$(<"$TMP/sensor_time")" --arg v "$(<"$TMP/sensor_value")" \
                --argjson inc $include --argjson copies $copies '
                [{name: "hub_version", description: "Hub version", lastExecutedTime: $t, resultValue: "26.08.0"}]
                + (if $inc == 1 then [range($copies) | {name: "self_service_psso", description: "test",
                    lastExecutedTime: $t, resultValue: $v}] else [] end)'
            return 0
            ;;
        "notify -t")
            return ${HUB_NOTIFY_RC:-0}
            ;;
    esac
    print -r -- "stub: unexpected hubcli call: $*" >&2
    return 1
}

# args: file [NAME=VALUE ...]; assignments are applied after sourcing, so they can override settings
function run_request() {
    local file=$1; shift
    (
        SELF_SERVICE_SOURCE_ONLY=1 source "$file" || exit 99
        unset SELF_SERVICE_SOURCE_ONLY
        PREF_DOMAIN=$TEST_DOMAIN
        HUBCLI=/usr/bin/true
        logfile=$TMP/log
        function is_root() { return 0 }
        functions[hub]=$functions[stub_hub]
        local kv
        for kv in "$@"; do
            typeset -g "$kv"
        done
        [[ -n "${TEST_OVERRIDE:-}" ]] && eval "$TEST_OVERRIDE"
        main
    )
}

function begin() {
    current=$1
    errors=()
    [[ -n "$filter" && "$current" != *${~filter}* ]] && { current=""; return 1 }
    reset_state
    return 0
}

function fail() { errors+=("$1") }

# args: file expected-rc output-regex [NAME=VALUE ...]
function run_expect() {
    local file=$1 want_rc=$2 want_out=$3; shift 3
    OUT=$(run_request "$file" "$@" 2>&1)
    RC=$?
    (( RC == want_rc )) || fail "exit code $RC, expected $want_rc"
    [[ "$OUT" =~ $want_out ]] || fail "output does not match /$want_out/"
    if [[ -s "$TMP/log" ]] && /usr/bin/grep -Evq '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}[+-][0-9]{4} - ' "$TMP/log"; then
        fail "log line without timestamp"
    fi
}

function pref() { "$DEFAULTS" read "$TEST_DOMAIN" "$1" 2>/dev/null }

function expect_pref() {
    local got
    got=$(pref "$1")
    [[ "$got" == "$2" ]] || fail "preference $1 is '$got', expected '$2'"
}

function expect_no_pref() {
    pref "$1" >/dev/null && fail "preference $1 exists"
}

# args: regex matched against one hubcli call line
function expect_hub() {
    /usr/bin/grep -Eq -- "$1" "$TMP/hub_calls" || fail "hubcli call /$1/ not made"
}

function expect_no_hub() {
    /usr/bin/grep -Eq -- "$1" "$TMP/hub_calls" && fail "hubcli call /$1/ made"
}

function finish() {
    [[ -z "$current" ]] && return
    if (( ${#errors} == 0 )); then
        (( ++pass ))
        (( verbose )) && print -r -- "ok    $current"
    else
        (( ++failed ))
        print -r -- "FAIL  $current"
        local e
        for e in "${errors[@]}"; do print -r -- "      - $e"; done
        print -r -- "      output: ${OUT//$'\n'/$'\n'              }"
        [[ -s "$TMP/hub_calls" ]] && print -r -- "      hubcli calls: ${$(<"$TMP/hub_calls")//$'\n'/; }"
    fi
    current=""
}

function sensor_case() {
    local name=$1 want=$2 setup=$3
    begin "sensor: $name" || return
    [[ -n "$setup" ]] && eval "$setup"
    OUT=$(run_sensor 2>&1)
    RC=$?
    (( RC == 0 )) || fail "sensor exit code $RC, expected 0"
    [[ "$OUT" == "$want" ]] || fail "sensor output '$OUT', expected '$want'"
    /usr/bin/grep -Eq "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}[+-][0-9]{4} - ${want}\$" "$TMP/sensor_log" \
        || fail "sensor log line missing"
    finish
}


# --- preconditions -------------------------------------------------------------------------------------------

for f in "$ENABLE_FILE" "$DISABLE_FILE" "$SENSOR_FILE"; do
    [[ -r "$f" ]] || { print -r -- "missing $f"; exit 1 }
done
[[ -x "$JQ" && -x "$DEFAULTS" ]] || { print -r -- "requires $JQ and $DEFAULTS"; exit 1 }


# --- static checks -------------------------------------------------------------------------------------------

if begin "static: syntax"; then
    for f in "$ENABLE_FILE" "$DISABLE_FILE" "$SENSOR_FILE"; do
        /bin/zsh -n "$f" 2>"$TMP/err" || fail "${f:t}: $(<"$TMP/err")"
    done
    finish
fi

if begin "static: enable and disable differ only in name, value, and wording"; then
    diffs=$(/usr/bin/diff "$ENABLE_FILE" "$DISABLE_FILE" | /usr/bin/grep -E '^[<>]' \
        | /usr/bin/grep -Ev '^[<>] (# script: |#    acts on the reported|# related: |SCRIPT=|FLAG_VALUE=|NOTIFY_INFO=)')
    [[ -z "$diffs" ]] || fail "unexpected differences: ${diffs//$'\n'/; }"
    finish
fi

if begin "static: shared settings match"; then
    function setting() { /usr/bin/sed -nE "s/^$2=\"([^\"]*)\".*/\\1/p" "$1" }
    for key in PREF_DOMAIN FLAG; do
        a=$(setting "$ENABLE_FILE" $key); b=$(setting "$DISABLE_FILE" $key); c=$(setting "$SENSOR_FILE" $key)
        [[ -n "$a" && "$a" == "$b" && "$a" == "$c" ]] || fail "$key differs: '$a' '$b' '$c'"
    done
    s=$(setting "$ENABLE_FILE" SENSOR)
    /usr/bin/grep -q "^# UEM sensor: name $s," "$SENSOR_FILE" || fail "sensor header does not name UEM sensor '$s'"
    [[ "$(setting "$ENABLE_FILE" FLAG_VALUE)" == true && "$(setting "$DISABLE_FILE" FLAG_VALUE)" == false ]] \
        || fail "FLAG_VALUE not true/false in enable/disable"
    finish
fi

if begin "static: preference domain by name only, no plist files"; then
    for f in "$ENABLE_FILE" "$DISABLE_FILE" "$SENSOR_FILE"; do
        /usr/bin/grep -nE '\.plist|Library/Preferences|PlistBuddy|plutil' "$f" >/dev/null \
            && fail "${f:t} references plist files"
    done
    finish
fi


# --- request script ------------------------------------------------------------------------------------------

if begin "enable: records flag, triggers sensor, confirms True"; then
    run_expect "$ENABLE_FILE" 0 'Sensor self_service_psso reports True \(run Wed, 2 Dec 2026, 10:00:01\)'
    expect_pref psso_enable 1
    [[ "$("$DEFAULTS" read-type "$TEST_DOMAIN" psso_enable)" == "Type is boolean" ]] || fail "flag is not a Boolean"
    [[ "$("$DEFAULTS" read-type "$TEST_DOMAIN" psso_enable_changed)" == "Type is date" ]] || fail "changed is not a date"
    expect_pref psso_enable_requested_by "$(/usr/bin/stat -f %Su /dev/console)"
    expect_pref psso_enable_script_version "$(/usr/bin/sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ENABLE_FILE")"
    expect_hub '^sensors --trigger self_service_psso$'
    expect_hub '^notify -t Platform SSO -i .*set up on this Mac'
    [[ "$(<"$TMP/sensor_runs")" == 1 ]] || fail "sensor ran $(<"$TMP/sensor_runs") times"
    finish
fi

if begin "disable: records flag, triggers sensor, confirms False"; then
    run_expect "$DISABLE_FILE" 0 'Sensor self_service_psso reports False'
    expect_pref psso_enable 0
    expect_hub '^notify -t Platform SSO -i .*removed from this Mac'
    finish
fi

if begin "enable after disable: flag overwritten"; then
    run_request "$DISABLE_FILE" >/dev/null 2>&1
    run_expect "$ENABLE_FILE" 0 'reports True \(run Wed, 2 Dec 2026, 10:00:02\)'
    expect_pref psso_enable 1
    finish
fi

if begin "enable twice: idempotent"; then
    run_request "$ENABLE_FILE" >/dev/null 2>&1
    run_expect "$ENABLE_FILE" 0 'reports True \(run Wed, 2 Dec 2026, 10:00:02\)'
    finish
fi

if begin "enable: sensor never ran before"; then
    run_expect "$ENABLE_FILE" 0 'reports True' HUB_LIST=absent_before
    finish
fi

if begin "enable: NOTIFY=0 shows no notification"; then
    run_expect "$ENABLE_FILE" 0 'reports True' NOTIFY=0
    expect_no_hub '^notify'
    finish
fi

if begin "enable: no GUIDE_URL shows no button"; then
    run_expect "$ENABLE_FILE" 0 'reports True' GUIDE_URL=
    expect_hub '^notify -t Platform SSO -i [^-]*set up on this Mac\.$'
    finish
fi

if begin "enable: GUIDE_URL adds a button that opens it"; then
    run_expect "$ENABLE_FILE" 0 'reports True' 'GUIDE_URL=https://example.com/guides/psso?lang=en&v=2#start'
    expect_hub "^notify -t .* -a Open guide -b /usr/bin/open 'https://example\.com/guides/psso\?lang=en&v=2#start'\$"
    finish
fi

for bad in "http://example.com" "https://example.com/a b" "https://example.com/'; touch /tmp/x; '" \
    'https://example.com/$(id)' 'https://example.com/`id`' 'https://example.com/a"b' 'https://example.com/a\b' \
    "https://example.com/a"$'\n'"b" "https://"; do
    if begin "enable: invalid GUIDE_URL ignored: ${bad//$'\n'/\\n}"; then
        run_expect "$ENABLE_FILE" 0 'GUIDE_URL ignored' "GUIDE_URL=$bad"
        expect_hub '^notify -t Platform SSO -i '
        expect_no_hub ' -a | -b '
        [[ "$OUT" =~ 'reports True' ]] || fail "request did not complete"
        finish
    fi
done

if begin "enable: notification failure does not fail the request"; then
    run_expect "$ENABLE_FILE" 0 'Notification not shown' HUB_NOTIFY_RC=1
    finish
fi

if begin "precondition: not root"; then
    run_expect "$ENABLE_FILE" 1 'Must run as root' 'TEST_OVERRIDE=function is_root() { return 1 }'
    expect_no_pref psso_enable
    [[ -s "$TMP/hub_calls" ]] && fail "hubcli called"
    finish
fi

if begin "precondition: hubcli missing"; then
    run_expect "$ENABLE_FILE" 1 'Required tool missing: /nonexistent/hubcli' HUBCLI=/nonexistent/hubcli
    expect_no_pref psso_enable
    finish
fi

if begin "precondition: invalid FLAG_VALUE"; then
    run_expect "$ENABLE_FILE" 1 'FLAG_VALUE must be true or false' FLAG_VALUE=yes
    expect_no_pref psso_enable
    finish
fi

if begin "preference: write fails"; then
    run_expect "$ENABLE_FILE" 2 'Could not write preference domain' 'TEST_OVERRIDE=function pref_write() { return 1 }'
    expect_no_hub '^sensors --trigger'
    finish
fi

if begin "preference: read-back mismatch"; then
    run_expect "$ENABLE_FILE" 2 'not confirmed' 'TEST_OVERRIDE=function pref_read() { print 0 }'
    expect_no_hub '^sensors --trigger'
    finish
fi

if begin "trigger: nonzero exit"; then
    run_expect "$ENABLE_FILE" 3 'trigger failed \(exit 1\): Failed to execute the Sensor\.' HUB_TRIGGER=rc
    expect_pref psso_enable 1
    expect_no_hub '^notify'
    finish
fi

if begin "trigger: sensor not assigned in UEM (hubcli error 7502)"; then
    run_expect "$DISABLE_FILE" 3 'trigger failed \(exit 1\): Couldn.t find the sensor locally, fetching from UEM\.\.\. Error: 7502 - Could not find Sensor with name or identifier = self_service_psso' HUB_TRIGGER=unassigned
    expect_pref psso_enable 0
    expect_no_hub '^notify'
    finish
fi

if begin "trigger: exit 0 without success message"; then
    run_expect "$ENABLE_FILE" 3 'trigger failed \(exit 0\): Something unexpected' HUB_TRIGGER=message
    finish
fi

if begin "trigger: wrong sensor name"; then
    run_expect "$ENABLE_FILE" 3 'trigger failed' SENSOR=self_service_other
    finish
fi

if begin "confirm: sensor not listed"; then
    run_expect "$ENABLE_FILE" 4 'result not readable' HUB_LIST=absent
    expect_no_hub '^notify'
    finish
fi

if begin "confirm: sensor listed twice"; then
    run_expect "$ENABLE_FILE" 4 'result not readable' HUB_LIST=duplicate
    finish
fi

if begin "confirm: malformed list output"; then
    run_expect "$ENABLE_FILE" 4 'result not readable' HUB_LIST=malformed
    finish
fi

if begin "confirm: list refused (not root)"; then
    run_expect "$ENABLE_FILE" 4 'result not readable' HUB_LIST=not_root
    finish
fi

if begin "confirm: sensor reports a different value"; then
    run_expect "$ENABLE_FILE" 4 "reports 'Unset', expected 'True'" HUB_TRIGGER=no_run
    finish
fi

if begin "confirm: last run time unchanged"; then
    print -r -- "True" > "$TMP/sensor_value"
    run_expect "$ENABLE_FILE" 4 'last run time did not change' HUB_STALE=1
    finish
fi


# --- sensor --------------------------------------------------------------------------------------------------

sensor_case "unset" "Unset" ""
sensor_case "true" "True" '"$DEFAULTS" write "$TEST_DOMAIN" psso_enable -bool true'
sensor_case "false" "False" '"$DEFAULTS" write "$TEST_DOMAIN" psso_enable -bool false'
sensor_case "string value is invalid" "Invalid" '"$DEFAULTS" write "$TEST_DOMAIN" psso_enable -string true'
sensor_case "integer value is invalid" "Invalid" '"$DEFAULTS" write "$TEST_DOMAIN" psso_enable -int 1'
sensor_case "other keys only" "Unset" '"$DEFAULTS" write "$TEST_DOMAIN" psso_enable_changed -string x'


print -r -- "$pass passed, $failed failed"
(( failed == 0 ))
