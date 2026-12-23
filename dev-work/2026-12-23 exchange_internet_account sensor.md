# 2026-12-23 exchange_internet_account sensor

Goal: an MDM-agnostic sensor (`sensors/exchange_internet_account.zsh`) that reports whether a user has an Exchange account in System Settings > Internet Accounts, and whether it is in active use. Motivation: Microsoft blocks Exchange Web Services (EWS) in Exchange Online from October 2026, with full shutdown in 2027 ([Exchange Team blog, 2026-02-05](https://techcommunity.microsoft.com/blog/exchange/exchange-online-ews-your-time-is-almost-up/4492361), accessed 2026-12-23).

## Verified

- `~/Library/Accounts` is TCC-protected: listing it or opening `Accounts4.sqlite` from a Terminal without Full Disk Access fails with "Operation not permitted" / "authorization denied" (admin Mac, macOS 27.3, 2026-12-23). Running as root is not enough.
- macOS 27.3 offers a narrower privacy grant than Full Disk Access: allowing PyCharm access to `~/Library/Accounts` was enough to read the database. Mail (`~/Library/Mail`) and Contacts (`AddressBook/Sources`) stayed unreadable with that grant; `~/Library/Calendars` was readable. Whether an MDM privacy (PPPC) profile can deliver this narrower grant is unknown.

### Probe results on the admin Mac (macOS 27.3, 2026-12-23, two Exchange accounts added by hand)

- Schema: `ZACCOUNT` columns include `ZACTIVE`, `ZAUTHENTICATED`, `ZVISIBLE`, `ZACCOUNTTYPE`, `ZPARENTACCOUNT`, `ZDATE` (real, Apple epoch), `ZACCOUNTDESCRIPTION`, `ZAUTHENTICATIONTYPE`, `ZCREDENTIALTYPE`, `ZIDENTIFIER` (UUID), `ZMODIFICATIONID`, `ZOWNINGBUNDLEID`, `ZUSERNAME`, `ZDATACLASSPROPERTIES`. No column mentions management.
- Services: `Z_2ENABLEDDATACLASSES` (enabled) and `Z_2PROVISIONEDDATACLASSES` (available) join to `ZDATACLASS`, whose `ZNAME` is a keyed archive containing, for example, `com.apple.Dataclass.Mail`. The `Z_<n>` numbers come from Core Data and may differ between macOS versions, so discover them from `pragma_table_info`.
- Both accounts have `ZOWNINGBUNDLEID = com.apple.Internet-Accounts-Settings.extension`, which may identify accounts added by hand in System Settings. Compare with a profile-installed account.
- `ZACCOUNTPROPERTY` values are keyed archives (decode with `xxd -r -p` and `plutil -p`). Non-sensitive ones of interest:
  - `ExchangeGraphCapability = 1`, `ExchangeGraphMigrationMail/Contacts/ExchangeSync = 0`, `ExchangeBasicAccountMigrationStatus = 2`: Apple tracks migration from EWS to Microsoft Graph per account. What the values mean is unknown.
  - `ExchangeJWKSCacheDate`: Unix timestamp, refreshed today on both accounts. This is a candidate activity signal.
  - `ExchangeOAuthRefreshFailureCount` and `ExchangeOAuthRefreshFirstFailureTime`: candidate signals for a failing account.
  - `kMCCCategoryIsNonPersonalAccountKey = 1` and `userEnrollmentAccount = false`: meaning unknown; compare with a profile-installed account.
  - Account 22 also has older `DA*`/`AS*` (ActiveSync) keys, including `ASLastKnownProtocolVersion = 16.1`. It may have started as an ActiveSync account.
- `exchangesyncd` runs from `/System/Library/PrivateFrameworks/ExchangeSync.framework`.
- `profiles show -type configuration` showed no Exchange payloads, as expected for hand-added accounts.
- `/System/Library/PrivateFrameworks/ExchangeSync.framework/Versions/Current/exchangesyncd` runs on the admin Mac (whether it runs without an Exchange account is unknown).
- The probe script works against a synthetic database and does not print user names or property values.

## From public sources (not yet verified on our Macs)

- Accounts live in `~/Library/Accounts/Accounts4.sqlite`: `ZACCOUNT` joined to `ZACCOUNTTYPE`, with Exchange as `ZIDENTIFIER = 'com.apple.account.Exchange'`; columns `ZACTIVE`, `ZAUTHENTICATED`, `ZUSERNAME`, `ZDATE` (Apple epoch), `ZPARENTACCOUNT`, `ZIDENTIFIER`, `ZOWNINGBUNDLEID`. Sources: `ydkhatri/mac_apt` `plugins/inetaccounts.py`, `abrignoni/DLEAPP`, `fleetdm/fleet` `orbit/pkg/table/apple_accounts/apple_accounts.go` (copies the database and WAL before reading it with `/usr/bin/sqlite3`).

## Decisions

- We do not deploy an Exchange configuration profile (confirmed by the user, 2026-12-23), so every Exchange account found was added by hand. The sensor does not need to tell manual and profile-installed accounts apart and does not check `profiles`. Revisit this if an Exchange payload is ever deployed.
- Workspace ONE Macs here have one end-user account (user, 2026-12-23); other MDMs may allow more. The sensor checks only the console user, like other WS1 sensors we use. This stays MDM-agnostic (`scutil`) and skips hidden local admin accounts. When nobody is logged in, it checks the last logged-in user (`lastUserName` in `/Library/Preferences/com.apple.loginwindow`) so the value does not flip between runs. With fast user switching, only the user in front is checked.

## Open questions

1. Whether `ExchangeJWKSCacheDate` advances only while Mail or Calendar is actually used, or also in the background; compare with an account whose services are switched off.
2. Whether the Exchange account UUID matches Mail (`~/Library/Mail/V10/<UUID>`) and Contacts source folders. This needs Full Disk Access, or the matching narrower grants, to check. Avoid needing it if the database alone gives a good enough activity signal.
3. Answered: Intelligent Hub's sensor runner can read `~/Library/Accounts` with the existing "Intelligent Hub Settings" profile (see the pilot results).

## Probe

Run `dev-work/exchange_internet_account/probe_exchange_internet_account.zsh` on the test Mac after adding an Exchange account, from a Terminal allowed to read `~/Library/Accounts` (`sudo` probes all users). Review the output before sharing it: the account UUIDs are kept so that folders can be matched.

## Proposed sensor output

`none`, `configured`, `active`, or `unreadable` (no access to `~/Library/Accounts`), for the console user (or the last logged-in user). Proposed rules, to be confirmed by the pilot:

- `configured`: at least one `com.apple.account.Exchange` row.
- `active`: such an account with `ZACTIVE = 1`, `ZAUTHENTICATED = 1`, at least one enabled data class (Mail, Calendars, Contacts, Reminders or Notes) and an `ExchangeJWKSCacheDate` within the last N days.

## Pilot on test Macs through UEM

Sensor: `dev-work/exchange_internet_account/sensors/exchange_internet_account.zsh` (MDM-agnostic). Tests: `zsh dev-work/exchange_internet_account/tests/run_tests.zsh -v` (offline, synthetic databases).

- UEM sensor: name `exchange_internet_account`, language Zsh, execution context System, return type String. Assign it to a small group of test Macs only.
- `DETAIL=1` (pilot) appends one entry per Exchange account, for example `active [active on auth Calendars+Mail jwks=0d fail=0 graph=0/0/0]`. Set `DETAIL=0` for production so that Intelligence filters see only the bare state. `ACTIVE_DAYS=14` is a first guess.
- Before the pilot: the existing profile "Intelligent Hub Settings/V_1" already allows `SystemPolicyAllFiles` (Full Disk Access) for `/Library/Application Support/AirWatch/hubd`, `airwatchd`, `com.ws1.hub.mac`/`com.vmware.hub.mac`, Hub's Munki `managedsoftwareupdate` and `/Library/Application Support/Workflow/workflowd` (verified with `sudo profiles show -output stdout-xml` on the admin Mac, 2026-12-23). `hubd` runs as root, so it most likely runs System-context sensors, but that is not verified. `awcmd` and `hubflagd` also run as root and are not in that profile. No new privacy profile should be needed; if the pilot reports `unreadable`, check the unified log for privacy (TCC) denials to find the process that needs access.
- Use the pilot to answer:
  - Open question 1: on a test Mac, switch off all services of an Exchange account and watch whether `jwks` keeps resetting to `0d`. Also compare Macs where Mail or Calendar is never opened.
  - Open question 3: answered, see below.
  - Whether the detailed value fits in the UEM sensor value (length limit unknown) when a Mac has several accounts or users.
- Verified locally (admin Mac, macOS 27.3, as the user from PyCharm, 2026-12-23): output `active` for both accounts, run time about 0.8 s, no names in the output or log, live database unchanged.
- Verified through UEM (test Mac, macOS 27.3, 2026-12-23): Hub's sensor run reported `active [active on auth Calendars+Contacts+Mail+Notes+Reminders jwks=0d fail=0 graph=?/?/?]`, so the runner can read the database without a new privacy profile. A manual root run shortly afterwards, and a later `hubcli sensors --trigger`, both reported `graph=0/0/0`. The `ExchangeGraphMigration*` properties were therefore missing at first and written later; the cause (for example a recently added or re-authenticated account) is not verified. Treat `graph=?` as possibly temporary, not as an error.
- Verified through UEM (test Mac, macOS 26.7.3, 2026-12-23): `configured [configured on unauth none jwks=1029d fail=? graph=?/?/?]`. The schema queries work on macOS 26, and a dormant account (switched on but not signed in, no services enabled, last token refresh about 2.8 years ago) is correctly reported as `configured`. `ExchangeOAuthRefreshFailureCount` and the `ExchangeGraphMigration*` properties are absent on that account.
- macOS 26.7.3 is the oldest build in the fleet (2026-12-23), so the oldest and newest released builds in use are now covered.
