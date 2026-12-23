#!/usr/bin/env zsh

# sensor: exchange_internet_account.zsh
# purpose: sensor reporting whether the console user has an Exchange account in System Settings > Internet Accounts,
#    and whether it looks in active use. When nobody is logged in, the last logged-in user is checked instead, so
#    the value does not flip between runs. Reads the user's Internet Accounts database
#    (~/Library/Accounts/Accounts4.sqlite) from a temporary copy; never opens the live database.
#    Other local users (for example hidden admin accounts) are not checked.
# requires: none (MDM-agnostic); built-in /usr/bin/sqlite3, /usr/bin/plutil and /usr/bin/xxd.
# execution context: System (root). ~/Library/Accounts is protected by macOS privacy controls (TCC), even for root:
#    the process running the sensor needs Full Disk Access or the narrower access to ~/Library/Accounts.
# UEM sensor: name exchange_internet_account, language Zsh, execution context System, return type String.
# plan: dev-work/2026-12-23 exchange_internet_account sensor.md
#
# Sensor output starts with the state:
#   "active"      an Exchange account is on, signed in, has a service (Mail, Calendars, ...) enabled, and its
#                 ExchangeJWKSCacheDate is at most ACTIVE_DAYS days old
#   "configured"  an Exchange account exists, but not all of the above apply
#   "unreadable"  the accounts database could not be read (no privacy access, or an error; see the log)
#   "none"        no Exchange account found, or no console or last logged-in user
# With DETAIL=1 (pilot) the state is followed by one bracketed entry per Exchange account:
#   "active [active on auth Calendars+Mail jwks=0d fail=0 graph=0/0/0] [configured off auth Mail ...]"
#   on/off: ZACTIVE; auth/unauth: ZAUTHENTICATED; enabled services;
#   jwks: days since ExchangeJWKSCacheDate; fail: ExchangeOAuthRefreshFailureCount;
#   graph: ExchangeGraphMigrationMail/Contacts/ExchangeSync. Unknown values show as "?".
# Always exits 0; the state is reported through the output.


# HARDCODED VALUES ARE SET HERE
VERSION="2026-12-23 #1"
SCRIPT="exchange_internet_account"

DETAIL=1            # pilot: 1 appends per-account details; 0 reports the bare state (for Intelligence filters)
ACTIVE_DAYS=14      # ExchangeJWKSCacheDate age limit for "active"

ACCOUNTS_DB="Library/Accounts/Accounts4.sqlite"
EXCHANGE_TYPE="com.apple.account.Exchange"

SQLITE="/usr/bin/sqlite3"
PLUTIL="/usr/bin/plutil"
XXD="/usr/bin/xxd"
DSCL="/usr/bin/dscl"
SCUTIL="/usr/sbin/scutil"
DEFAULTS="/usr/bin/defaults"
# lastUserName lives in the system-wide loginwindow domain, which defaults can only address by this path
LOGINWINDOW_DOMAIN="/Library/Preferences/com.apple.loginwindow"


# variable and function declarations

setopt pipe_fail
zmodload zsh/datetime

this_script="${0:a}"
this_script_name="${this_script:t:r}"
# WS1 runs scripts/sensors from a generated temp file so the derived name is meaningless there;
# use the hardcoded SCRIPT name unless run standalone from a terminal
[[ -t 0 ]] || this_script_name="$SCRIPT"

logfile="/tmp/${this_script_name}.log"
tmp=""

# write timestamp + message to logfile + stdout
function log() {
    local timestamp
    timestamp=$(/bin/date +%Y-%m-%d\ %H:%M:%S%z)
    print -r -- "$timestamp - $1" >> "$logfile"
    print -r -- "$1"
}

# log file only: standard output must stay the bare sensor value
function note() {
    print -r -- "$(/bin/date +%Y-%m-%d\ %H:%M:%S%z) - $1" >> "$logfile"
}

# prints the console user, or the last logged-in user when nobody is logged in; prints nothing if neither is known
function target_user() {
    local user
    user=$(print "show State:/Users/ConsoleUser" | "$SCUTIL" 2>/dev/null | /usr/bin/awk '/Name :/ { print $3 }')
    if [[ -z $user || $user == (loginwindow|root|_mbsetupuser) ]]; then
        user=$("$DEFAULTS" read "$LOGINWINDOW_DOMAIN" lastUserName 2>/dev/null)
        [[ -n $user ]] && note "no console user; using the last logged-in user"
    fi
    [[ -z $user || $user == (loginwindow|root|_mbsetupuser) ]] || print -r -- "$user"
}

# prints the home folder of user $1, or nothing
function user_home() {
    local home
    home=$("$DSCL" . -read "/Users/$1" NFSHomeDirectory 2>/dev/null) || return 0
    home=${home#NFSHomeDirectory: }
    [[ -d $home ]] && print -r -- "$home"
}

# queries the database copy named by the caller's $db
function q() {
    "$SQLITE" -readonly -separator '|' "$db" "$1"
}

# prints the scalar in a keyed archive given as hex, or "?" if it cannot be decoded
function archive_value() {
    local file=$tmp/value.plist value
    [[ -n $1 ]] || { print -- "?"; return; }
    if print -rn -- "$1" | "$XXD" -r -p > "$file" &&
        value=$("$PLUTIL" -extract '$objects.1' raw -o - "$file" 2>/dev/null); then
        print -r -- "$value"
    else
        print -- "?"
    fi
}

# prints the decoded value of property $2 of account $1, or "?"
function property() {
    archive_value "$(q "SELECT hex(ZVALUE) FROM ZACCOUNTPROPERTY WHERE ZOWNER = $1 AND ZKEY = '$2' AND length(ZVALUE) < 1024 LIMIT 1;")"
}

# prints the enabled services of account $1 joined with "+", or "none"; returns 1 if the schema is unexpected
function enabled_services() {
    local jt acc_col dc_col hex
    local -a names
    # Core Data numbers the join table and its columns (Z_2ENABLEDDATACLASSES on macOS 27.3); look them up
    jt=$(q "SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Z\_%ENABLEDDATACLASSES' ESCAPE '\\' LIMIT 1;") || return 1
    [[ -n $jt ]] || return 1
    acc_col=$(q "SELECT name FROM pragma_table_info('$jt') WHERE name LIKE '%ENABLEDACCOUNTS';") || return 1
    dc_col=$(q "SELECT name FROM pragma_table_info('$jt') WHERE name LIKE '%ENABLEDDATACLASSES';") || return 1
    [[ -n $acc_col && -n $dc_col ]] || return 1
    for hex in ${(f)"$(q "SELECT hex(d.ZNAME) FROM $jt j JOIN ZDATACLASS d ON j.$dc_col = d.Z_PK WHERE j.$acc_col = $1;")"}; do
        names+=${$(archive_value "$hex")#com.apple.Dataclass.}
    done
    if (( $#names )); then
        print -r -- ${(j:+:)${(o)names}}
    else
        print -- "none"
    fi
}

# prints one line per Exchange account in home $1:
#   "<state> on|off auth|unauth <services> jwks=<days>d fail=<n> graph=<mail>/<contacts>/<sync>"
# returns 1 if the accounts database exists but cannot be read
function probe_home() {
    local home=$1
    local dir=$home/${ACCOUNTS_DB:h} src=$home/$ACCOUNTS_DB f
    local db rows line pk active auth services jwks age fail state graph
    local -a fields

    [[ -d $dir ]] || return 0
    if ! /bin/ls "$dir" >/dev/null 2>&1; then
        note "cannot list $dir (no privacy access)"
        return 1
    fi
    [[ -f $src ]] || return 0

    /bin/rm -f "$tmp"/${src:t}(N) "$tmp"/${src:t}-*(N)
    for f in "$src" "$src-wal" "$src-shm"; do
        [[ -f $f ]] || continue
        /bin/cp "$f" "$tmp/" || { note "copy of ${f:t} failed"; return 1; }
    done
    db=$tmp/${src:t}

    if ! rows=$(q "SELECT a.Z_PK, ifnull(a.ZACTIVE, 0), ifnull(a.ZAUTHENTICATED, 0)
                   FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON a.ZACCOUNTTYPE = t.Z_PK
                   WHERE t.ZIDENTIFIER = '$EXCHANGE_TYPE' ORDER BY a.Z_PK;" 2>>"$logfile"); then
        note "query failed"
        return 1
    fi

    for line in ${(f)rows}; do
        fields=( "${(@s:|:)line}" )
        pk=$fields[1]; active=$fields[2]; auth=$fields[3]
        services=$(enabled_services "$pk") || services="?"
        jwks=$(property "$pk" ExchangeJWKSCacheDate)
        age="?"
        [[ $jwks == <->(|.<->) ]] && age=$(( (EPOCHSECONDS - ${jwks%.*}) / 86400 ))
        fail=$(property "$pk" ExchangeOAuthRefreshFailureCount)
        graph="$(property "$pk" ExchangeGraphMigrationMail)/$(property "$pk" ExchangeGraphMigrationContacts)/$(property "$pk" ExchangeGraphMigrationExchangeSync)"

        state="configured"
        if [[ $active == 1 && $auth == 1 && $services != (none|\?) && $age == <-> ]] && (( age <= ACTIVE_DAYS )); then
            state="active"
        fi
        [[ $active == 1 ]] && active="on" || active="off"
        [[ $auth == 1 ]] && auth="auth" || auth="unauth"
        print -r -- "$state $active $auth $services jwks=${age}d fail=$fail graph=$graph"
    done
    return 0
}

function main() {
    local user home rows entry state="none"
    local -a details

    note "$SCRIPT $VERSION starting"
    if ! tmp=$(/usr/bin/mktemp -d "/tmp/${SCRIPT}.XXXXXX"); then
        note "mktemp failed"
        log "unreadable"
        return 0
    fi

    user=$(target_user)
    home=${user:+$(user_home "$user")}
    if [[ -z $home ]]; then
        note "no console or last logged-in user with a home folder"
    elif rows=$(probe_home "$home"); then
        for entry in ${(f)rows}; do
            case $entry in
                active*) state="active"; details+="[$entry]" ;;
                configured*) [[ $state == active ]] || state="configured"; details+="[$entry]" ;;
            esac
        done
    else
        state="unreadable"
    fi
    /bin/rm -rf "$tmp"

    note "home=$home state=$state ${(j: :)details}"
    if (( DETAIL )) && (( $#details )); then
        log "$state ${(j: :)details}"
    else
        log "$state"
    fi
    return 0
}

# tests source this file with EXCHANGE_SENSOR_SOURCE_ONLY=1 to load the functions without running them
if [[ "${EXCHANGE_SENSOR_SOURCE_ONLY:-0}" == 1 ]]; then
    return 0
fi
main "$@"
exit 0
