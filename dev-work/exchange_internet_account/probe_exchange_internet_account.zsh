#!/usr/bin/env zsh
# script:   probe_exchange_internet_account.zsh
# purpose:  Read-only probe for designing the exchange_internet_account sensor.
#           Dumps the Internet Accounts database schema (Accounts4.sqlite), the
#           Exchange account rows with their enabled services (data classes) and
#           property key names, related Mail, Calendar and Contacts folders, and
#           Exchange configuration profile payloads. User names are reduced to
#           a short SHA-256 fingerprint; property values are never printed.
# context:  Run from a Terminal allowed to read ~/Library/Accounts (Full Disk
#           Access or a narrower privacy grant). Mail, Calendars and Contacts
#           folders are protected separately; sections without access say so. As a user: probes that user.
#           With sudo: probes every user in /Users. Or name users as arguments.
# requires: none (MDM-agnostic); built-in /usr/bin/sqlite3
# usage:    zsh probe_exchange_internet_account.zsh [user ...]

emulate -L zsh
setopt pipe_fail no_nomatch extended_glob

VERSION="0.1"
SCRIPT="probe_exchange_internet_account.zsh"
SQLITE="/usr/bin/sqlite3"
ACCOUNTS_DB="Library/Accounts/Accounts4.sqlite"
EXCHANGE_TYPE="com.apple.account.Exchange"
APPLE_EPOCH=978307200
USERS_ROOT=${USERS_ROOT:-/Users}   # override for tests only

[[ -x $SQLITE ]] || { print -u2 "$SCRIPT: $SQLITE missing"; exit 2; }

fingerprint() {
    [[ -n $1 ]] || { print -- "(empty)"; return; }
    print -rn -- "$1" | /usr/bin/shasum -a 256 | /usr/bin/cut -c1-10
}

# Queries the database copy named by the caller's $db.
q() { "$SQLITE" -readonly -separator ' | ' "$db" "$@" 2>&1; }

section() { print -- "\n=== $1 ==="; }

# Property values are keyed archives. Only these non-sensitive flags, counters
# and dates are decoded; everything else stays hidden.
DECODE_KEYS=(
    ExchangeGraphCapability ExchangeGraphMigrationMail ExchangeGraphMigrationContacts
    ExchangeGraphMigrationExchangeSync ExchangeBasicAccountMigrationStatus
    ExchangeOAuthVersion ExchangeOAuthRefreshFailureCount ExchangeOAuthRefreshFirstFailureTime
    ExchangeJWKSCacheDate DAExchangeOAuthJWKSDataCacheDate ESExchangePasswordPromptDate
    ExchangeVerifiedEnterpriseAccount ExchangeOAuthOnPremKey ASLastKnownProtocolVersion
    ASAccountMailNumberOfPastDaysToSync kMCCCategoryIsNonPersonalAccountKey
    userEnrollmentAccount isChildDelegate shouldNeverUseSyncableCredential
)

# Prints the scalar values in a keyed archive (hex in $1), skipping archiver metadata.
decode_archive() {
    local file=$2/value.plist
    print -rn -- "$1" | /usr/bin/xxd -r -p > "$file" || { print -- "(undecodable)"; return; }
    /usr/bin/plutil -p "$file" 2>/dev/null |
        /usr/bin/sed -nE '/"\$objects"/,/^  \]/p' |
        /usr/bin/grep -vE '\$objects|^  \]|\$null|NS[A-Z][A-Za-z]+|=> \{|^ +\}|"\$class' |
        /usr/bin/sed -E 's/^ *[0-9]+ => //' | /usr/bin/paste -sd ' ' -
    /bin/rm -f "$file"
}

mtime() { /usr/bin/stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$1" 2>/dev/null; }

probe_user() {
    local user=$1 home=$USERS_ROOT/$1
    local src=$home/$ACCOUNTS_DB tmp f

    print -- "\n##### user fingerprint $(fingerprint "$user") #####"
    if ! /bin/ls "$home/Library/Accounts" >/dev/null 2>&1; then
        print -- "cannot list ~/Library/Accounts: absent, or grant Full Disk Access to this Terminal"
        return 1
    fi
    [[ -f $src ]] || { print -- "no $ACCOUNTS_DB"; return 0; }

    # Work on a copy (with WAL) so the live database is never opened.
    tmp=$(/usr/bin/mktemp -d /tmp/probe_exchange.XXXXXX) || return 1
    for f in "$src" "$src-wal" "$src-shm"; do
        [[ -f $f ]] || continue
        /bin/cp -p "$f" "$tmp/" || { print -- "copy failed: ${f:t}"; /bin/rm -rf "$tmp"; return 1; }
    done
    local db=$tmp/${src:t}
    print -- "database modified: $(mtime "$src"), wal present: $([[ -f $src-wal ]] && print yes || print no)"

    section "tables"
    q "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;"

    section "columns of account tables"
    local t
    for t in $(q "SELECT name FROM sqlite_master WHERE type='table' AND (name LIKE 'ZACCOUNT%' OR name LIKE '%DATACLASS%' OR name = 'Z_PRIMARYKEY') ORDER BY name;"); do
        print -- "-- $t: $(q "SELECT group_concat(name, ', ') FROM pragma_table_info('$t');")"
    done

    section "account counts by type"
    q "SELECT t.ZIDENTIFIER, count(*) FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON a.ZACCOUNTTYPE = t.Z_PK GROUP BY t.ZIDENTIFIER ORDER BY t.ZIDENTIFIER;"

    section "Exchange accounts"
    local rows
    rows=$(q "SELECT a.Z_PK, a.ZIDENTIFIER, ifnull(a.ZACTIVE,''), ifnull(a.ZAUTHENTICATED,''),
                ifnull(a.ZPARENTACCOUNT,''), ifnull(a.ZOWNINGBUNDLEID,''),
                ifnull(datetime(a.ZDATE + $APPLE_EPOCH, 'unixepoch'),''), ifnull(a.ZUSERNAME,'')
              FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON a.ZACCOUNTTYPE = t.Z_PK
              WHERE t.ZIDENTIFIER = '$EXCHANGE_TYPE';")
    local -a fields exchange_pks exchange_uuids
    local line
    if [[ -z $rows ]]; then
        print -- "none"
    elif [[ $rows == (#i)*error* ]]; then
        print -- "$rows"
    else
        for line in ${(f)rows}; do
            fields=( "${(@s: | :)line}" )
            exchange_pks+=$fields[1]
            exchange_uuids+=$fields[2]
            print -- "pk=$fields[1] uuid=$fields[2] active=$fields[3] authenticated=$fields[4] parent=$fields[5] owner=$fields[6] created=$fields[7] user_fp=$(fingerprint "$fields[8]") domain_fp=$(fingerprint "${fields[8]#*@}")"
        done
    fi

    if (( $#exchange_pks )); then
        local pks=${(j:,:)exchange_pks}

        section "accounts linked to Exchange accounts (parent or child)"
        q "SELECT a.Z_PK, t.ZIDENTIFIER, ifnull(a.ZACTIVE,''), ifnull(a.ZPARENTACCOUNT,''), ifnull(a.ZOWNINGBUNDLEID,'')
           FROM ZACCOUNT a JOIN ZACCOUNTTYPE t ON a.ZACCOUNTTYPE = t.Z_PK
           WHERE a.ZPARENTACCOUNT IN ($pks)
              OR a.Z_PK IN (SELECT ZPARENTACCOUNT FROM ZACCOUNT WHERE Z_PK IN ($pks));"

        section "ZACCOUNT columns mentioning MANAG, SYNC, DATE, MODIF or VISIB (type:value or type:length)"
        local col
        for col in $(q "SELECT name FROM pragma_table_info('ZACCOUNT') WHERE name LIKE '%MANAG%' OR name LIKE '%SYNC%' OR name LIKE '%DATE%' OR name LIKE '%MODIF%' OR name LIKE '%VISIB%';"); do
            print -- "-- $col: $(q "SELECT group_concat(Z_PK || '=' || typeof($col) || ':' || ifnull(CASE WHEN typeof($col) IN ('integer','real') THEN $col ELSE length($col) END, ''), ', ') FROM ZACCOUNT WHERE Z_PK IN ($pks);")"
        done

        section "data classes (services) per Exchange account"
        local jt acc_col dc_col
        for jt in $(q "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'Z\_%DATACLASSES' ESCAPE '\\';"); do
            acc_col=$(q "SELECT name FROM pragma_table_info('$jt') WHERE name LIKE '%ACCOUNTS';")
            dc_col=$(q "SELECT name FROM pragma_table_info('$jt') WHERE name LIKE '%DATACLASSES';")
            print -- "-- $jt ($acc_col -> $dc_col)"
            [[ -n $acc_col && -n $dc_col ]] || continue
            for line in ${(f)"$(q "SELECT j.$acc_col, hex(d.ZNAME) FROM $jt j JOIN ZDATACLASS d ON j.$dc_col = d.Z_PK
                                  WHERE j.$acc_col IN ($pks) ORDER BY 1, 2;")"}; do
                fields=( "${(@s: | :)line}" )
                print -- "$fields[1] | $(decode_archive "$fields[2]" "$tmp")"
            done
        done

        section "property keys per Exchange account (values not shown)"
        q "SELECT ZOWNER, ZKEY, typeof(ZVALUE), length(ZVALUE) FROM ZACCOUNTPROPERTY
           WHERE ZOWNER IN ($pks) ORDER BY ZOWNER, ZKEY;"

        section "decoded values of allowlisted flag and date properties"
        local pk key value
        for pk in $exchange_pks; do
            for key in $DECODE_KEYS; do
                value=$(q "SELECT hex(ZVALUE) FROM ZACCOUNTPROPERTY WHERE ZOWNER = $pk AND ZKEY = '$key' AND length(ZVALUE) < 1024 LIMIT 1;")
                [[ -n $value && $value != (#i)*error* ]] || continue
                value=$(decode_archive "$value" "$tmp")
                # Values that look like Unix timestamps get a readable UTC date.
                [[ $value == <1000000000-2000000000>(|.<->) ]] &&
                    value+=" ($(/bin/date -u -r ${value%.*} '+%Y-%m-%d %H:%M:%S UTC'))"
                print -- "$pk | $key | $value"
            done
        done
    fi

    /bin/rm -rf "$tmp"
    probe_files "$home" $exchange_uuids
}

probe_files() {
    local home=$1; shift
    local uuid d
    local -a newest

    section "Mail folders"
    if ! /bin/ls "$home/Library/Mail" >/dev/null 2>&1; then
        print -- "cannot list ~/Library/Mail (absent, or no Full Disk Access)"
    else
        for d in $home/Library/Mail/V<->(N/); do
            local -a subdirs=( $d/*(N/) )
            print -- "-- ${d:t}: $#subdirs folders"
            for uuid in "$@"; do
                if [[ -d $d/$uuid ]]; then
                    newest=( $d/$uuid/**/*(N.om[1]) )
                    print -- "   $uuid: folder modified $(mtime $d/$uuid), newest file $(mtime ${newest[1]:-$d/$uuid})"
                else
                    print -- "   $uuid: no folder"
                fi
            done
        done
    fi

    section "Calendar folders (*.exchange)"
    local -a cals=( $home/Library/Calendars/*.exchange(N/) )
    if ! /bin/ls "$home/Library/Calendars" >/dev/null 2>&1; then
        print -- "cannot list ~/Library/Calendars (absent, or no access)"
    elif (( ! $#cals )); then
        print -- "none"
    fi
    for d in $cals; do
        newest=( $d/**/*(N.om[1]) )
        print -- "${d:t}: folder modified $(mtime $d), newest file $(mtime ${newest[1]:-$d})"
    done

    section "Contacts sources"
    local sources="$home/Library/Application Support/AddressBook/Sources"
    local -a srcs=( $sources/*(N/) )
    if ! /bin/ls "$sources" >/dev/null 2>&1; then
        print -- "cannot list AddressBook/Sources (absent, or no access)"
        return 0
    fi
    print -- "$#srcs source folders"
    for uuid in "$@"; do
        [[ -d $sources/$uuid ]] && print -- "   $uuid: present"
    done
}

print -- "$SCRIPT $VERSION on macOS $(/usr/bin/sw_vers -productVersion) ($(/usr/bin/sw_vers -buildVersion)), sqlite $("$SQLITE" --version | /usr/bin/cut -d' ' -f1), running as $(/usr/bin/id -un)"

typeset -a users
if (( $# )); then
    users=( "$@" )
elif (( EUID == 0 )); then
    users=( $USERS_ROOT/*(N/:t) )
    users=( ${users:#Shared} )
else
    users=( $USER )
fi

for u in $users; do
    probe_user "$u"
done

section "Exchange configuration profile payloads"
/usr/bin/profiles show -type configuration 2>&1 |
    /usr/bin/grep -Ei 'com\.apple\.eas\.account|exchange' |
    /usr/bin/sed -E 's/[[:alnum:]._%+-]+@[[:alnum:].-]+/<email>/g' || print -- "none visible to $(/usr/bin/id -un)"

section "processes mentioning exchange or ews"
/bin/ps -axo comm= | /usr/bin/grep -Ei '/[^/]*exchange[^/]*$|/ews[^/]*$' | /usr/bin/sort -u || print -- "none"

exit 0
