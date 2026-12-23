# Agent instructions

Guidance for coding agents working in this repository of macOS admin scripts and sensors. Most of them are MDM-agnostic; some depend on Workspace ONE UEM (WS1) and its Intelligent Hub. See [MDM dependency](#mdm-dependency) before applying WS1-specific guidance.

## Repository layout

- `scripts/` – MDM-agnostic scripts run as root by an MDM, a launch daemon, or a self-service catalog; `scripts/experimental/` for unfinished work.
- `sensors/` – MDM-agnostic inventory scripts whose standard output is the reported value: WS1 sensors, usable as Jamf Pro extension attributes or similar in other tools with output adapted (for example Jamf's `<result>…</result>` wrapper).
- `ws1_scripts/` and `ws1_sensors/` – Scripts and sensors that depend on, or are written for, Workspace ONE UEM or Intelligent Hub. New WS1-specific scripts belong in `ws1_scripts/`; supporting files (documentation, launchers, tests) go in a subfolder named after the script or approach. A multi-part solution may keep all its components, including its sensor, in that folder.
- `dev-work/` – Dated plans and prompts (`YYYY-MM-DD <topic>.md`). Keep plans current when findings change, and separate verified facts from unverified reports. Work-in-progress solutions live here in their own folders, such as `dev-work/device_tag_self_service_using_API/`, until they are ready to move to `ws1_scripts/` (or `scripts/`). Inside such a folder, `ws1_scripts/` and `ws1_sensors/` subfolders mirror the root folders, so each file's destination is clear.
- Use feature branches (for example `feature/<topic>`) and descriptive commit messages.

## MDM dependency

Classification based on what the code actually calls, as of 2026-11-29. Mentions of WS1 or Intelligent Hub only as an example launcher do not make a script WS1-specific.

**WS1-specific** (requires Workspace ONE UEM or Intelligent Hub; kept in `ws1_scripts/`, or in `dev-work/` while work in progress):

| File | Dependency |
| --- | --- |
| `ws1_scripts/managed_device_registration_leave.zsh` | Hub's bundled `AadRegistrationTool` and `/usr/local/bin/hubcli notify` |
| `ws1_scripts/managed_device_registration_status.zsh` | Hub's bundled `AadRegistrationTool` and `hubcli notify` |
| `ws1_scripts/managed_device_registration_notifier.zsh` | Hub feature-flag plist under `/Library/Application Support/AirWatch/Data/`, `AadRegistrationTool`, and `hubcli notify` |
| `dev-work/device_tag_self_service_using_API/device_tag_self_service.zsh` | UEM REST API (OAuth client credentials) and Intelligent Hub 26.04+ script variables; launcher, tests, and documentation in the same folder |
| `ws1_scripts/self_service_psso_enable.zsh`, `ws1_scripts/self_service_psso_disable.zsh`, `ws1_sensors/self_service_psso.zsh` | Request scripts use `hubcli sensors --trigger`/`--list --json` and `hubcli notify` to record a request flag in a preference domain and report it through the `self_service_psso.zsh` sensor (code only reads the preference domain), whose value an Intelligence workflow acts on; in production since 2026-12-16; tests and documentation in `ws1_scripts/self_service/` |
| `ws1_scripts/dummy.zsh` | No dependency in code, but its purpose is WS1-specific: an uninstall script that prevents removal of WS1 macOS native apps when they go out of scope |

**WS1-oriented, agnostic code** (kept in `ws1_sensors/` because they are written for WS1; their `# requires:` lines state that the code itself is agnostic):

| File | Note |
| --- | --- |
| `ws1_sensors/copilot_legacy_app_cleanup.zsh` | Code is agnostic (runs as root, no WS1 calls); written for the Munki engine embedded in Intelligent Hub, and its script-name fallback assumes WS1 running scripts from a temporary file. Useful with any Munki-based deployment. |
| `ws1_sensors/pkg_version.zsh` | Expects `pkg_id` from a WS1 script variable; any tool that sets that environment variable works (or re-enable `pkg_id="$1"`). |
| `ws1_sensors/pkginfo.zsh` | Takes `pkg_id` from `$1`; comments describe the WS1 variable alternative. |

**MDM-agnostic:** `scripts/console_user_demote.zsh`, `scripts/console_user_promote.zsh`, `scripts/erase_assist_launcher.zsh` (these three mention Intelligent Hub only as one possible self-service launcher), `scripts/switch_script.zsh`, `scripts/xcode_command_line_tools_install.zsh`, `scripts/experimental/*`, `sensors/battery_charge_limit.zsh`, `sensors/defender_*.zsh`, `sensors/snow_lm_*.zsh`, `sensors/uptime.zsh`, and, while work in progress, `dev-work/exchange_internet_account/sensors/exchange_internet_account.zsh` (with its probe and tests in the same folder; needs privacy access to the console user's `~/Library/Accounts`).

Rules:

- Place files by intended platform: WS1-specific and WS1-oriented files in `ws1_scripts/` or `ws1_sensors/`, everything else in `scripts/` or `sensors/`. Move files with `git mv` when they are reclassified.
- Keep agnostic scripts agnostic: do not add WS1 calls (`hubcli`, Hub paths, UEM API) to them. Put MDM-specific behavior in a separate script or make it optional and detected at run time.
- State the dependency in the header of new or changed scripts, for example `# requires: Workspace ONE Intelligent Hub (hubcli)` or `# requires: none (MDM-agnostic)`, and update the tables above when adding, removing, or reclassifying files.
- Apply the WS1 and UEM API sections below only to WS1-specific work. Prefer generic wording in agnostic scripts, naming WS1 only as an example.

## Script conventions

Follow `ws1_sensors/copilot_legacy_app_cleanup.zsh` as the reference for structure, naming, configuration, and logging:

- `#!/usr/bin/env zsh`, a header comment with `script:` (in sensors, `sensor:`) and `purpose:`, the expected execution context (for example root), and the MDM dependency.
- File names use underscores only (no hyphens) with the action word last, for example `self_service_psso_enable.zsh`; a sensor's file name equals its UEM sensor name.
- Hardcoded settings at the top, including `VERSION` and `SCRIPT`.
- WS1 runs scripts and sensors from a generated temporary file, so `${0:a}` is meaningless there; use the hardcoded `SCRIPT` name unless running interactively.
- A `log()` function writing timestamped lines to `/tmp/<script>.log` and plain messages to standard output.
- Exit codes: return `0` on success and nonzero on failure. WS1 reports exit code `0` as **Executed** and any nonzero exit code as **Failed**; sensors should normally exit `0` and report state through their output.
- Address preferences with `defaults` by domain name, never by `.plist` path: `man defaults` warns that a future major release will only operate on preference domains.
- Target the macOS versions stated in the relevant plan; for new API scripts, macOS 26 or later, using only built-in tools invoked by absolute path (`/bin/zsh`, `/usr/bin/curl`, `/usr/bin/jq`). Fail clearly if a required tool is missing. Do not depend on Homebrew or a Python runtime.

## Workspace ONE UEM facts (verified 2026-11-29)

Applies to WS1-specific scripts and to deploying any script through WS1.

- **Scripts** ([macOS scripts documentation](https://docs.omnissa.com/macOS-Device-Management-VSaaS/AutomateScriptsmacOSDevices/)): Bash, Python 3, or Zsh; user or system execution context; configurable timeout. Variables are documented as a way to protect sensitive static data such as passwords and API keys, and can also hold UEM lookup values. In Bash/Zsh, reference variables directly as `$name`. Scripts cannot be assigned to employee-owned devices.
- **Self-service:** Configure the script's App Catalog customization and enable **Show in Hub** on the assignment, or it will not appear in Intelligent Hub.
- **HUBM-11957**, resolved in Intelligent Hub for macOS 26.04 ([release notes](https://docs.omnissa.com/workspace-one-intelligent-hub-for-macos-release-notes-VSaaS/WorkspaceONEIntelligenHubmacOS-ReleaseNotes/)): "Script or Sensor Environment Variables are not encrypted and are readable by normal users on macOS." Require Hub 26.04 or later for scripts that receive secrets. This does not establish protection against local administrators or during execution; a secret delivered to an endpoint is not a security boundary.
- **Lookup values** ([Lookup Values](https://docs.omnissa.com/WorkspaceONE-UEM-Managing-Devices-VSaaS/LookupValues/)): include `{DeviceSerialNumber}`, `{DeviceUid}`, `{SecureDeviceUdid}`, `{DeviceFriendlyName}`, `{DeviceReportedName}`, `{EnrollmentUser}`, `{EnrollmentUserId}`, and `{OrganizationGroup}`. No lookup value provides the device UUID or numeric device ID used by the REST API. Not every value is available on every console screen; verify what the script Variables tab offers.

## Intelligent Hub and Intelligence findings (verified on a test Mac, 2026-12-02 to 2026-12-04)

- **Sensor names** ([Collect Data with Sensors](https://docs.omnissa.com/macOS-Device-Management-VSaaS/CollectDatawithSensorsmacOSDevices/)): start with a lowercase letter, followed by alphanumerics or underscores, 2–64 characters. The console rejects hyphens.
- **`hubcli sensors`** (needs root): `--trigger <name>` runs a sensor and reports the result to UEM (exit `0`); an unknown or unassigned sensor fails with error `7502` and exit `1`. `--list --json` returns `name`, `description`, `lastExecutedTime`, and `resultValue`; filter with `jq` on `.name`.
- **Cached sensor code:** after changing a sensor in UEM, Hub keeps running the old code until `sudo /usr/local/bin/hubcli sync` (about a minute).
- **Intelligence workflow filters** only offer sensor values that devices have already reported. Report each needed value once from a test Mac before building filters, and prefer `EQUALS <value>` over `NOT EQUAL TO`, which also matches unset or invalid values.
- Details and timings: `dev-work/2026-12-01 self_service flag sensor and Intelligence workflow.md`.

## Workspace ONE UEM REST API

- Use the tenant's API Explorer and OpenAPI specifications as the authority: `https://as1784.awmdm.com/api/help/Docs/<spec>` (for example `mdmv1`, `mdmv2`, `mdmv3`, `systemv1`). Do not invent endpoints, schemas, headers, or status codes.
- Authenticate with an OAuth `client_credentials` token (form-encoded request to the tenant's token URL) and send `Authorization: Bearer <token>` with an explicit `Accept: application/json;version=<n>` matching the endpoint's API version. Verify whether `aw-tenant-code` is required with OAuth.
- **Identifying the local Mac:** Read the serial number locally from macOS and treat it as authoritative. Resolve it with MDM v1 `GET /api/mdm/devices?searchby=Serialnumber&id=<serial>`; the response includes `Uuid`, `Id`, `SerialNumber`, `Platform`, `Ownership`, `EnrollmentStatus`, and `LocationGroupId`. Fail on no match, ambiguity, or a serial mismatch. A `{DeviceSerialNumber}` variable may serve as a cross-check, never as proof of identity. Never let a supplied identifier target another device in production code.
- **Device tags:**
  - Search: MDM v2 `GET /api/mdm/tags/search` (`organization-group-uuid`, `search_text`, `page`, `page_size`, `tag_type=1` for Device, `include_global_og_tags`). Follow pagination and require exactly one exact name match.
  - Inspect: MDM v1 `GET /api/mdm/devices/{uuid}/tags`; MDM v2 `GET /api/mdm/tags/{tagUuid}/devices`.
  - Change one device: MDM v1 `POST`/`DELETE /api/mdm/devices/{device_uuid}/tags/{tag_uuid}` (no request body).
  - Bulk alternatives: MDM v2 `POST`/`DELETE /api/mdm/tags/{tagUuid}/devices` with `{"BulkValues":{"Value":[...]}}` (identifier type unconfirmed); MDM v1 `POST /api/mdm/tags/{tagid}/adddevices` and `/removedevices` with numeric device IDs.
  - **Never** call tag-deleting endpoints: `DELETE /api/mdm/tags/{tagUuid}`, `DELETE /api/mdm/tags/{tagId}`, or `DELETE /api/system/groups/{ogid}/tags/{tagid}`.
- Handle already-present and already-absent states idempotently, verify the resulting state, and report unconfirmed outcomes instead of claiming success. Do not retry mutations automatically.
- Reference examples: Omnissa's [`euc-dev/ws1-uem-apis`](https://github.com/euc-dev/ws1-uem-apis) (`docs/bruno.md`, "Find Devices and Apply Tag") and the Tech Zone [Postman/Bruno collection article](https://techzone.omnissa.com/resource/getting-started-workspace-one-uem-api-postman-collection).

## Security rules for scripts handling secrets

- Never hardcode secrets or log credentials, bearer tokens, `Authorization` headers, or sensitive response bodies.
- Keep secrets out of process arguments, which other local users can see. Pass credentials and headers to curl with `curl --config -` on standard input, written with `print -r --`. Do not use here-documents or here-strings for secrets (Zsh may write them to temporary files), and never pass secrets to `jq --arg`.
- Build JSON with `jq -n --arg` for non-secret values, never by string concatenation; URL-encode query values.
- Use HTTPS with normal certificate validation; never use `-k`/`--insecure`. Apple's curl uses the macOS trust store, so corporate TLS-inspection CAs trusted in the System keychain work without per-script CA bundles.
- Use `--connect-timeout`, `--max-time`, and `--fail-with-body` or explicit status capture; check every curl and jq exit status, enable `pipe_fail`, and emit sanitized diagnostics with nonzero exit codes.
- Use dedicated least-privilege OAuth roles with the narrowest organization-group scope; validate allowed and denied operations rather than relying on client-side checks.

## Probing and testing

- Isolate HTTP calls behind one function so tests can stub it with fixture responses. Build fixtures from sanitized responses recorded during read-only probes (remove tokens, serial numbers, user names, and other personal data).
- Probe the tenant from the admin Mac or from a dedicated enrolled test Mac that can be wiped afterwards, never from production endpoints:
  - **Bruno** with the `euc-dev/ws1-uem-apis` collection for interactive exploration from the admin Mac.
  - **Launcher scripts** following [`equinor/AutoPkg-WS1-example`](https://github.com/equinor/AutoPkg-WS1-example) (`autopkg_tools_launcher_car.zsh`, `scripts/experimental/ws1_sensor_upload.py`): secrets in a dedicated keychain, exported as the same variable names UEM supplies; dry run by default with an explicit `--apply` for changes; secrets masked and validated only by length and SHA-256 fingerprint. Do not copy that example's passing of passwords as `security` command-line arguments; let `security` prompt instead.
- Run the launcher on the enrolled test Mac so the script identifies its own serial number as in production. Keep any target-override option out of production code.
- Use a test-scoped OAuth client. Probe read-only first. Make live changes only when explicitly authorized, and only on designated test devices and tags. Wiping the test Mac is cleanup, not revocation: rotate or revoke the test client secret if it could have been exposed.

## Fetching Omnissa documentation

- Search the local copy in `dev-work/reference/omnissa-docs/` first (`INDEX.md`, Markdown pages under `pages/`, refreshed with `fetch.zsh`); it is not committed, so it may be absent.
- `docs.omnissa.com` may return HTTP 403 to web-fetch tools; `curl -L -A 'Mozilla/5.0' <url>` has worked. Discover page URLs from `https://docs.omnissa.com/sitemap.xml` and `https://techzone.omnissa.com/sitemap.xml`.
- The tenant's OpenAPI specifications can be downloaded without authentication from `https://as1784.awmdm.com/api/help/Docs/<spec>`.
- Cite the source and access date for findings, and mark anything not independently verified.
