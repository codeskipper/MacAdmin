#!/bin/zsh

# script: run_tests.zsh
# purpose: offline tests for the exchange_internet_account sensor (../sensors/exchange_internet_account.zsh).
#    The sensor is sourced without running main. For main, the user lookup is replaced by a stub returning a
#    synthetic home whose Accounts4.sqlite holds a minimal schema matching macOS 27.3, with property values stored
#    as plists. The user lookup itself is tested with stub scutil and defaults commands.
# requires: none (no root, no MDM); macOS with /bin/zsh, /usr/bin/sqlite3, /usr/bin/plutil and /usr/bin/xxd
# usage: zsh run_tests.zsh [-v]

HERE=${0:a:h}
SENSOR_FILE=${HERE:h}/sensors/exchange_internet_account.zsh
TMP=$(/usr/bin/mktemp -d /tmp/exchange_sensor_tests.XXXXXX)
trap '/bin/chmod -R u+rwx "$TMP" 2>/dev/null; /bin/rm -rf "$TMP"' EXIT

verbose=0
[[ "$1" == -v ]] && verbose=1
pass=0
failed=0
NOW=$(/bin/date +%s)


# --- helpers -------------------------------------------------------------------------------------------------

# prints a hex-encoded binary plist with "$objects" = ("$null", value), like a keyed archive of a scalar
function archive_hex() {
    local type=$1 value=$2 file=$TMP/archive.plist
    /bin/rm -f "$file"
    /usr/bin/plutil -create binary1 "$file"
    /usr/bin/plutil -insert '$objects' -array "$file"
    /usr/bin/plutil -insert '$objects' -string '$null' -append "$file"
    /usr/bin/plutil -insert '$objects' "-$type" "$value" -append "$file"
    /usr/bin/xxd -p "$file" | /usr/bin/tr -d '\n'
}

# creates home $1 with an accounts database; remaining arguments are SQL statements run after the schema
function make_home() {
    local home=$TMP/$1; shift
    /bin/mkdir -p "$home/Library/Accounts"
    /usr/bin/sqlite3 "$home/Library/Accounts/Accounts4.sqlite" "
        CREATE TABLE ZACCOUNTTYPE (Z_PK INTEGER PRIMARY KEY, ZIDENTIFIER VARCHAR);
        CREATE TABLE ZACCOUNT (Z_PK INTEGER PRIMARY KEY, ZACTIVE INTEGER, ZAUTHENTICATED INTEGER,
            ZACCOUNTTYPE INTEGER, ZIDENTIFIER VARCHAR, ZUSERNAME VARCHAR);
        CREATE TABLE ZDATACLASS (Z_PK INTEGER PRIMARY KEY, ZNAME BLOB);
        CREATE TABLE Z_2ENABLEDDATACLASSES (Z_2ENABLEDACCOUNTS INTEGER, Z_7ENABLEDDATACLASSES INTEGER);
        CREATE TABLE ZACCOUNTPROPERTY (Z_PK INTEGER PRIMARY KEY, ZOWNER INTEGER, ZKEY VARCHAR, ZVALUE BLOB);
        INSERT INTO ZACCOUNTTYPE VALUES (1, 'com.apple.account.Exchange'), (2, 'com.apple.account.IMAP');
        INSERT INTO ZDATACLASS VALUES (1, X'$(archive_hex string com.apple.Dataclass.Mail)'),
                                      (2, X'$(archive_hex string com.apple.Dataclass.Calendars)');
        $*" || print -u2 "make_home $home failed"
    print -r -- "$home"
}

# SQL for Exchange account $1 (active $2, authenticated $3) with JWKS date $4 seconds ago and enabled data classes $5...
function exchange_sql() {
    local pk=$1 active=$2 auth=$3 ago=$4; shift 4
    local dc
    print -r -- "INSERT INTO ZACCOUNT VALUES ($pk, $active, $auth, 1, 'UUID-$pk', 'someone@example.com');"
    print -r -- "INSERT INTO ZACCOUNTPROPERTY (ZOWNER, ZKEY, ZVALUE) VALUES
        ($pk, 'ExchangeJWKSCacheDate', X'$(archive_hex float $(( NOW - ago )).25)'),
        ($pk, 'ExchangeOAuthRefreshFailureCount', X'$(archive_hex integer 0)'),
        ($pk, 'ExchangeGraphMigrationMail', X'$(archive_hex integer 0)');"
    for dc; do
        print -r -- "INSERT INTO Z_2ENABLEDDATACLASSES VALUES ($pk, $dc);"
    done
}

# runs the sensor's main with DETAIL $1 and the user's home stubbed as $2 (empty: no user); prints its output
function run_sensor() {
    EXCHANGE_SENSOR_SOURCE_ONLY=1 /bin/zsh -c '
        source "$1" || exit 99
        logfile=$2; DETAIL=$3; test_home=$4
        function target_user() { [[ -n $test_home ]] && print -- testuser }
        function user_home() { print -r -- "$test_home" }
        main' _ "$SENSOR_FILE" "$TMP/sensor.log" "$1" "$2"
}

# runs the sensor's target_user with stub scutil reporting console user $1 and stub defaults reporting
# lastUserName $2 (empty: not set); prints its output
function run_target_user() {
    print -r -- "#!/bin/zsh
print '<dictionary> {'
[[ -n '$1' ]] && print '  Name : $1'
print '}'" > "$TMP/scutil"
    print -r -- "#!/bin/zsh
[[ -n '$2' ]] && print -- '$2' || exit 1" > "$TMP/defaults"
    /bin/chmod +x "$TMP/scutil" "$TMP/defaults"
    EXCHANGE_SENSOR_SOURCE_ONLY=1 /bin/zsh -c '
        source "$1" || exit 99
        logfile=$2; SCUTIL=$3/scutil; DEFAULTS=$3/defaults
        target_user' _ "$SENSOR_FILE" "$TMP/sensor.log" "$TMP"
}

function check() {
    local name=$1 expected=$2 actual=$3
    if [[ $actual == $~expected ]]; then
        (( pass++ ))
        (( verbose )) && print -r -- "ok    $name: $actual"
    else
        (( failed++ ))
        print -r -- "FAIL  $name"
        print -r -- "      expected: $expected"
        print -r -- "      actual:   $actual"
    fi
}


# --- tests ---------------------------------------------------------------------------------------------------

day=86400

check "console user" "alice" "$(run_target_user alice bob)"
check "login window: last logged-in user" "bob" "$(run_target_user loginwindow bob)"
check "no console user: last logged-in user" "bob" "$(run_target_user "" bob)"
check "no console or last user" "" "$(run_target_user loginwindow "")"
check "no user" "none" "$(run_sensor 1 "")"

/bin/mkdir -p "$TMP/no_accounts"
check "no accounts folder" "none" "$(run_sensor 1 "$TMP/no_accounts")"

h=$(make_home imap_only "INSERT INTO ZACCOUNT VALUES (1, 1, 1, 2, 'UUID-1', 'x');")
check "only an IMAP account" "none" "$(run_sensor 1 "$h")"

h=$(make_home active "$(exchange_sql 5 1 1 3600 1 2)")
check "active account, detail" "active \[active on auth Calendars+Mail jwks=0d fail=0 graph=0/\?/\?\]" "$(run_sensor 1 "$h")"
check "active account, bare" "active" "$(run_sensor 0 "$h")"

h=$(make_home stale "$(exchange_sql 5 1 1 $(( 20 * day )) 1)")
check "stale JWKS date" "configured \[configured on auth Mail jwks=20d fail=0 *\]" "$(run_sensor 1 "$h")"

h=$(make_home no_services "$(exchange_sql 5 1 1 3600)")
check "no services enabled" "configured \[configured on auth none jwks=0d *\]" "$(run_sensor 1 "$h")"

h=$(make_home switched_off "$(exchange_sql 5 0 1 3600 1)")
check "account switched off" "configured \[configured off auth Mail *\]" "$(run_sensor 1 "$h")"

h=$(make_home signed_out "$(exchange_sql 5 1 0 3600 1)")
check "account signed out" "configured \[configured on unauth Mail *\]" "$(run_sensor 1 "$h")"

h=$(make_home no_jwks "INSERT INTO ZACCOUNT VALUES (5, 1, 1, 1, 'UUID-5', 'x'); INSERT INTO Z_2ENABLEDDATACLASSES VALUES (5, 1);")
check "no JWKS property" "configured \[configured on auth Mail jwks=\?d fail=\? graph=\?/\?/\?\]" "$(run_sensor 1 "$h")"

locked=$(make_home locked "$(exchange_sql 5 1 1 3600 1)")
/bin/chmod 000 "$locked/Library/Accounts"
check "unreadable accounts folder" "unreadable" "$(run_sensor 1 "$locked")"

h2=$(make_home two_accounts "$(exchange_sql 5 0 1 3600 1)" "$(exchange_sql 6 1 1 3600 2)")
check "one of two accounts active" "active \[configured off *\] \[active on auth Calendars *\]" "$(run_sensor 1 "$h2")"

corrupt=$TMP/corrupt
/bin/mkdir -p "$corrupt/Library/Accounts"
print -r -- "not a database" > "$corrupt/Library/Accounts/Accounts4.sqlite"
check "corrupt database" "unreadable" "$(run_sensor 1 "$corrupt")"

before=$(/sbin/md5 -q "$h/Library/Accounts/Accounts4.sqlite")
run_sensor 1 "$h" >/dev/null
check "live database unchanged" "$before" "$(/sbin/md5 -q "$h/Library/Accounts/Accounts4.sqlite")"
check "no user names in log" "0" "$(/usr/bin/grep -c 'someone@' "$TMP/sensor.log")"
leftovers=( /tmp/exchange_internet_account.??????(N) )
check "temporary folder removed" "0" "$#leftovers"

print -r -- "$pass passed, $failed failed"
(( failed == 0 ))
