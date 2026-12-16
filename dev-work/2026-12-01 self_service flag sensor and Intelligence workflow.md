# self_service flag sensor and Intelligence workflow

A generic pattern for self-service requests on managed Macs: a Hub catalog script records the user's request as a flag in a preference domain and immediately triggers a sensor; the sensor reports the flag to Workspace ONE UEM; a Workspace ONE Intelligence workflow acts on the reported value server-side, for example by adding or removing a device tag. Suggested by Omnissa engineers as an alternative to `dev-work/device_tag_self_service_using_API/device_tag_self_service.zsh` (see `2026-11-26 Workspace ONE device tag self-service.md`); no API credentials are delivered to endpoints.

**Example use case (first implementation):** enabling Platform SSO (PSSO) on a Mac that does not have it yet. The request sets the flag `psso_enable`, and the workflow adds the device tag that scopes the PSSO configuration to the Mac.

## Naming

All components start with `self_service`, followed by the use case and then the action, so the action is last and easy to tell apart, and further use cases can follow the same pattern: `enable` or `disable` for the scripts and the flag key, `add_tag` or `remove_tag` for the workflows. The device tag and the Intelligence workflows are additionally prefixed with the platform, `macOS_`, to match the client's naming convention. All names use underscores only, no hyphens (decided 2026-12-03), so repository files, UEM sensor names (UEM rejects hyphens in sensor names, verified 2026-12-02), device tags, workflows, and preference keys share one form. Names of Intelligence workflows and device tags are not interpreted by a shell or matched by the scripts, so a deviation there causes no failure (administrator, 2026-12-04); the script, sensor, and flag key names must match exactly.

**Renamed 2026-12-03:** previously `self_service-enable-psso.zsh`, `self_service-disable-psso.zsh`, `self_service-psso.zsh`, flag key `enable_psso`, tag `macOS_self_service-psso`, and workflows `macOS_self_service-psso-add-tag` and `macOS_self_service-psso-remove-tag`. Quoted logs and command output from earlier test runs below keep the old names. The UEM scripts and sensor code must be updated to match; a Mac that recorded the old `enable_psso` key reports `Unset` until it makes a new request. The add workflow was renamed `macOS_self_service_psso_add_tag` (2026-12-04); the tenant tag is still `macOS_self_service-psso`.

| Component | Generic pattern | PSSO example |
| --- | --- | --- |
| Request script (Hub catalog item) | `ws1_scripts/self_service_<use_case>_<action>.zsh` | `self_service_psso_enable.zsh` |
| Reverse request script (per use case; tested, but not offered for PSSO) | `ws1_scripts/self_service_<use_case>_<reverse action>.zsh` | `self_service_psso_disable.zsh` |
| Sensor | `ws1_sensors/self_service_<use_case>.zsh` | `self_service_psso.zsh` (UEM sensor name `self_service_<use_case>`, for example `self_service_psso`) |
| Preference domain | `<org reverse DNS>.self_service` | `io.codeskipper.self_service` |
| Flag key | `<use_case>_<action>` | `psso_enable` |
| Device tag | `macOS_self_service_<use_case>` | `macOS_self_service_psso` |
| Intelligence workflows | `macOS_self_service_<use_case>_add_tag`, `macOS_self_service_<use_case>_remove_tag` | `macOS_self_service_psso_add_tag`, `macOS_self_service_psso_remove_tag` |

## Plan

1. Create the request script `self_service_psso_enable.zsh` that writes the `psso_enable` flag and its metadata to the `self_service` preference domain and triggers the sensor with `hubcli`. Also create `self_service_psso_disable.zsh` for the reverse direction. Publish the request script as a Hub catalog item.
2. Create the sensor `self_service_psso.zsh` that reads the flag from the preference domain and prints `True`, `False`, or `Unset`.
3. Create the Intelligence workflows `macOS_self_service_psso_add_tag` and `macOS_self_service_psso_remove_tag`, using the Workspace ONE UEM connector.
4. Verify the open questions below on a test Mac and with a test tag before a pilot, and map the timing of each stage (see [Timing map](#timing-map)).

**Directions.** The PSSO transition is one direction only: users are offered the enable request, not the disable request, and the remove workflow is not needed in production for PSSO. The generic self-service pattern with device tags must work in both directions, so the disable script and the remove workflow are kept and tested on test Macs with the PSSO example (decided 2026-12-03).

### Status (2026-12-16)

In production. The administrator tested manually on several Macs and found no issues; the PSSO enable request is now being made available to more users. The components were moved with `git mv` from `dev-work/device_tag_self_service_using_workflow/` to `ws1_scripts/self_service_psso_enable.zsh`, `ws1_scripts/self_service_psso_disable.zsh`, and `ws1_sensors/self_service_psso.zsh`; documentation and tests are in `ws1_scripts/self_service/`. Paths in the dated status entries below refer to the old location.

### Status (2026-12-04)

The basics work in both directions on a test Mac. Next, test with a wider scope (more test devices, and later a pilot group) before production. When the approach moves to production, move the components with `git mv` from `dev-work/device_tag_self_service_using_workflow/` to the root `ws1_scripts/` and `ws1_sensors/`, and update `AGENTS.md` accordingly.

### Status (2026-12-03)

Steps 1 and 2 are implemented and tested offline. Steps 3 and 4 work end to end for adding the tag on a test Mac; the remove workflow and Hub self-service runs remain.

- **Scripts:** `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service_psso_enable.zsh` and `self_service_psso_disable.zsh` (version `2026-12-03 #2`, renamed; sensor also `2026-12-03 #2`), identical except for name, `FLAG_VALUE`, and wording. Exit codes: `0` recorded and reported, `1` precondition, `2` preference, `3` trigger, `4` sensor result not confirmed.
- **Sensor:** `dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service_psso.zsh`, UEM name `self_service_psso`; outputs `True`, `False`, `Unset`, or `Invalid` (key present but not a Boolean, checked with `defaults read-type`).
- **Layout:** the request scripts are in `ws1_scripts/` and the sensor in `ws1_sensors/` inside the approach folder, mirroring the repository root. If this approach is chosen, move them with `git mv` to the root `ws1_scripts/` and `ws1_sensors/`.
- **Preference domain:** `io.codeskipper.self_service` (decided 2026-12-03, replacing the placeholder `com.example.self_service` used in the 2026-12-02 tests below); the prefix may stay for other organizations; change it only if you must, and then in all three files.
- **Documentation:** `dev-work/device_tag_self_service_using_workflow/self_service.md` (UEM configuration, adding a use case, test steps).
- **Tests:** `dev-work/device_tag_self_service_using_workflow/tests/run_tests.zsh`, 32 offline cases using real `/usr/bin/defaults` on a throwaway user domain and a `hubcli` stub whose trigger runs the real sensor. Four deliberate code mutations were each detected.
- **Verified locally (non-root):** the request script refuses to run without root (exit `1`) and writes nothing; the sensor prints `Unset`; `defaults write -bool`/`-date` and `read-type` work by domain name; a missing key makes `defaults read` exit `1`; a standard user cannot list `/var/root/Library/Preferences`.
- **On a test Mac (2026-12-02):** before the sensor existed in UEM, `--trigger self_service_psso` failed with error `7502` and exit `1`. After the sensor was created and assigned, the same command printed "Successfully executed the Sensor and reported the result to UEM." and exited `0` (see Verified facts). `hubcli sensors --list --json` then showed `resultValue` `Unset` with `lastExecutedTime` "Wed, 2 Dec 2026, 20:00:33", as expected before any request. The listed `description` contained the sensor's `purpose:` header lines including their `#    ` continuation prefixes; whether UEM copied it from the script or it was pasted is not known.
- **Enable request on the test Mac (2026-12-02):** `sudo /bin/zsh .../ws1_scripts/self_service-enable-psso.zsh` logged the request, "Recorded enable_psso=true in com.example.self_service", "Sensor self_service_psso triggered and reported to UEM", and "Sensor self_service_psso reports True (run Wed, 2 Dec 2026, 20:07:25)", and exited `0`. The Hub notification appeared.
  - `sudo defaults read com.example.self_service` showed `enable_psso = 1`, `enable_psso_changed = "2026-12-02 19:07:25 +0000"` (UTC), `enable_psso_requested_by` (the console user), and `enable_psso_script_version = "2026-12-02 #1"`.
  - Without `sudo`, listing `/var/root/Library/Preferences/` failed with "Permission denied" (exit `1`), so a standard user cannot read root's preferences.
  - The UEM console showed `self_service_psso` as `True` for the test Mac.
- **Disable request on the test Mac (2026-12-02):** `sudo /bin/zsh .../ws1_scripts/self_service-disable-psso.zsh` logged "Recorded enable_psso=false in com.example.self_service" and "Sensor self_service_psso reports False (run Wed, 2 Dec 2026, 20:11:42)", and exited `0`. Its Hub notification showed the "removed" text, distinct from the enable notification's "set up" text. A manual `hubcli notify` with the same title "Platform SSO" and new text showed the new text, so Hub does not reuse notifications by title.
  - The UEM console showed `self_service_psso` as `False` for the test Mac as soon as the page was reloaded, so the device-to-UEM part of the delay is negligible.
- **End to end on the test Mac (2026-12-03):** the enable script, uploaded to UEM and assigned to the test Mac, ran during a Hub sync at 11:25:51, triggered the sensor, and confirmed True; the UEM console then showed `self_service_psso` as True, and the Intelligence workflow `macOS_self_service_psso_add_tag` added the tag `macOS_self_service_psso` to the test Mac (reported by the administrator at 11:32, so within about six minutes of the sensor report). So a UEM-run script can trigger the sensor, Intelligence receives the sensor value, and the licence includes the **Add Tag to Device** action.
- **Remove direction from Hub (2026-12-03):** started by the administrator from the Hub catalog on the test Mac, `self_service_psso_disable` set the flag to False, the sensor confirmed False, the Hub notification appeared for the user as expected (so `hubcli notify` works from a Hub-run script), and the workflow `macOS_self_service_psso_remove_tag` (history source "Workspace ONE UEM → Device Sensors") ran **Remove Tag from Device**, completed at 12:54, and removed the tag. Both directions of the generic pattern therefore work. Timings are in the [timing map](#timing-map).
- **Second add from Hub (2026-12-03 13:02):** after the add at 11:26 and the remove at 12:54, the enable script started from the Hub catalog set True, the Hub notification appeared, and the add workflow ran again at 13:03 and put the tag back. An Automatic workflow therefore acts again on a device it acted on before (True → False → True). Timings are in the [timing map](#timing-map).
- **Not yet run:** more timing runs; T6–T8 with a real profile assignment.

## Flow

```
Hub catalog item                        Sensor self_service_psso            UEM -> Intelligence
 self_service_psso_enable --writes--> preference domain <--reads-- True/False/Unset --> workflow
   then: hubcli sensors --trigger self_service_psso -------------> reported to UEM      add/remove tag
```

## Components

### Preference domain

Persist flags and metadata with the macOS preferences system (CFPreferences) through `/usr/bin/defaults`, addressing the domain by name, never by a plist file path, and never creating or editing plist files directly. `defaults` remains available for preference domains, while its general plist manipulation features move to another tool (Apple's warning in `man defaults`, see Verified facts).

- Domain: `<org reverse DNS>.self_service`, addressed by name. The request script and the sensor both run as root (System context), so they share root's preference domain; standard users can neither change nor read it. Use a domain that is not managed by a configuration profile, because managed preferences override values written locally.
- Keys per flag, prefixed with the flag name so several use cases share the domain:
  - `psso_enable` (Boolean): the request.
  - `psso_enable_changed` (Date, UTC): when it was last set.
  - `psso_enable_requested_by` (String): console user at the time of the request.
  - `psso_enable_script_version` (String): `VERSION` of the request script.
- Access the domain only through two small functions (`pref_write` and `pref_read`) in the script and sensor. They call `/usr/bin/defaults write|read <domain> <key>`, which keeps the domain name and tool invocation in one place. Going through the preferences system also keeps the `cfprefsd` cache consistent, which direct file edits do not.

### Request script (`ws1_scripts/self_service_psso_enable.zsh`)

- Header: `# requires: Workspace ONE Intelligent Hub (hubcli)`. Structure, `VERSION`, `SCRIPT`, and `log()` follow `ws1_sensors/copilot_legacy_app_cleanup.zsh`.
- Hardcoded settings at the top: preference domain, flag key (`psso_enable`), value (`true`), and sensor name. The reverse `self_service_psso_disable.zsh` (generic pattern and testing; not offered for PSSO) is the same code with value `false`, so a new use case only changes these settings.
- System execution context. Steps: write the flag and metadata with `pref_write`, read them back with `pref_read` to confirm, run `/usr/local/bin/hubcli sensors --trigger <sensor name>`, confirm with `hubcli sensors --list --json` that the sensor's `resultValue` matches the request and its `lastExecutedTime` changed, and optionally tell the user through `/usr/local/bin/hubcli notify` that the change may take a while.
- Exit `0` only when the flag and the sensor's local result were confirmed and the trigger succeeded. Otherwise exit nonzero, so that UEM shows **Failed**. A successful trigger reports the result to UEM immediately (see Verified facts); it does not confirm that Intelligence has received the value or run the workflow.
- PSSO example: assign only to eligible, non-employee-owned Macs that do not have PSSO yet (for example a smart group excluding the `macOS_self_service_psso` tag), with **Show in Hub** enabled.

Sketch (not final; `pref_write` and `pref_read` wrap `/usr/bin/defaults` with the domain name):

```zsh
pref_write "$FLAG" -bool "$VALUE"
pref_write "${FLAG}_changed" -date "$(/bin/date -u '+%Y-%m-%d %H:%M:%S +0000')"
pref_write "${FLAG}_requested_by" -string "$(/usr/bin/stat -f %Su /dev/console)"
pref_write "${FLAG}_script_version" -string "$VERSION"
[[ $(pref_read "$FLAG") == $EXPECTED ]] || { log "flag not confirmed"; exit 1; }
/usr/local/bin/hubcli sensors --trigger "$SENSOR" || { log "sensor trigger failed"; exit 1; }
result=$(/usr/local/bin/hubcli sensors --list --json | /usr/bin/jq -er --arg n "$SENSOR" \
  '[.[] | select(.name == $n)] | if length == 1 then .[0].resultValue else error("sensor not found once") end') \
  || { log "sensor result not readable"; exit 1; }
[[ $result == $EXPECTED_SENSOR_VALUE ]] || { log "sensor reports '$result'"; exit 1; }
```

### Sensor (`ws1_sensors/self_service_psso.zsh`)

- Zsh, runs as root (System context), value type String; always exits `0`. Running as root is required to read root's preference domain.
- Prints `True` or `False` from the `psso_enable` key, or `Unset` when the key is missing. The third state stops workflows from acting on Macs that never made a request.
- Assign the sensor to the same smart group as the script. Besides the `hubcli` trigger, add a Schedule or Event trigger as a fallback, so that the value still reaches UEM if an immediate trigger fails.
- The sensor name in UEM must match exactly the name the script passes to `--trigger`.

Sketch:

```zsh
case $(pref_read psso_enable) in 1) print True;; 0) print False;; *) print Unset;; esac
exit 0
```

### Intelligence workflows

- **`macOS_self_service_psso_add_tag`:**
  - Trigger: automatic.
  - Filter: sensor `self_service_psso` equals `True` AND device tags contain none of the PSSO tag. Platform and ownership are not filtered in the workflow; the sensor is assigned only to eligible Macs, so only they report a value.
  - Action: Workspace ONE UEM **Add Tag to Device**.
- **`macOS_self_service_psso_remove_tag`** (reverse direction; tested for the generic pattern, not offered to users for PSSO):
  - Filter: sensor equals `False` AND device tags contain the PSSO tag.
  - Action: **Remove Tag from Device**.
- Because the filters check the current tags, the workflows are idempotent and do not fire again on every sensor report. `Unset` triggers no action.
- Test with a dedicated test tag and test devices before switching to the production tag.

**As configured in the tenant (add workflow, Overview page, administrator's screenshots, 2026-12-04):**

| Setting | Value |
| --- | --- |
| Path and name | Workspace › Freestyle › `macOS_self_service_psso_add_tag` |
| State | Enabled; Last Run shown |
| 1. Data Source | Workspace ONE UEM → Device Sensors Data |
| 2. Trigger Settings | Automatic ("Actions run on incoming data matching Trigger Rules.") |
| 3. Trigger Rules | 2 filters: `self_service_psso` **EQUALS** `True` **AND** `Device Tags` **CONTAINS NONE OF** `(macOS_self_service-psso)` |
| Action | Workspace ONE UEM → **Add Tag to Device**; Tag UUID (tenant-specific, not recorded); Tag name `macOS_self_service-psso` |

The sensor appears in the filter editor under its UEM name with the String value `True`. The second filter was added on 2026-12-04; the earlier end-to-end runs used only the sensor filter, so idempotency with the tag filter is still to be observed on the next run.

**As configured in the tenant (remove workflow, Overview page, administrator's screenshot, 2026-12-04):**

| Setting | Value |
| --- | --- |
| Path and name | Workspace › Freestyle › `macOS_self_service_psso_remove_tag` |
| State | Enabled; Last Run shown |
| 1. Data Source | Workspace ONE UEM → Device Sensors Data |
| 2. Trigger Settings | Automatic |
| 3. Trigger Rules | 2 filters: `Device Tags` **CONTAINS ALL OF** `(macOS_self_service-psso)` **AND** `self_service_psso` **NOT EQUAL TO** `True` |
| Action | Workspace ONE UEM → **Remove Tag from Device** (tag details not expanded in the screenshot; presumably the same tag) |

**Deviation, to fix:** `NOT EQUAL TO True` also matches `Unset`, `Invalid`, and possibly devices without a sensor value, so the workflow would remove the tag from Macs that never asked to disable, including Macs tagged manually (for example test or pilot Macs moved to PSSO by an administrator). Change filter 2 to `self_service_psso` **EQUALS** `False`, so that only an explicit disable request removes the tag. Whether Intelligence evaluates devices without any value for the sensor against `NOT EQUAL TO` is unverified.

The filter editor only offers values already collected from devices (administrator, 2026-12-04), so `False` can only be selected once a device reports it. Procedure with one test Mac: run the disable request (the current remove workflow then removes the tag, which is correct for a disable), wait until `False` is offered in the value list, change filter 2 to `EQUALS False`, save, reopen to confirm the value stayed, then run the enable request to restore the tag (another timing run). New use cases need the same: report each value once from a test Mac before building the workflow filters.

### Timing map

Purpose: tell users how long a request takes, and give support a stage-by-stage checklist when a request seems stuck. Measure both directions (add and remove tag) on a test Mac, at least three runs each, and record the time of every stage.

| Stage | Event | Where to read the time |
| --- | --- | --- |
| T0 | User starts the request in Hub | Hub catalog item; note the clock time (no Hub timestamp known yet) |
| T1 | Script starts and records the flag | `/tmp/self_service_<use_case>_<action>.log` ("request" and "Recorded" lines) |
| T2 | Sensor triggered and reported to UEM | Same log ("triggered and reported"); `lastExecutedTime` in `hubcli sensors --list --json`; `/tmp/self_service_<use_case>.log` |
| T3 | Value visible in UEM | Device details › Sensors in the UEM console (reload) |
| T4 | Workflow run in Intelligence | The workflow's run history in Intelligence (start and end time) |
| T5 | Tag on (or off) the device in UEM | Device details › Tags, or the tag's device list |
| T6 | Smart group membership changes | Groups & Settings › Groups › Assignment Groups › the tag-based smart group › Devices |
| T7 | Profile installed (or removed) on the Mac | UEM device Troubleshooting log; on the Mac, System Settings › Device Management or `sudo /usr/bin/profiles show` (whether it shows an install date is unverified) |
| T8 | User sees the result (for PSSO: the registration prompt) | Note the clock time |

Measured so far (add direction, 2026-12-03, one run): T1 11:25:51; T2 11:26:30 (the trigger took about 40 seconds because a Hub sync was running); T3 directly after T2 (2026-12-02 runs: visible on reload); T5 at most about six minutes after T2 (reported at 11:32; exact T4 not yet read from the workflow history). T6–T8 not measured.

Measured (remove direction, 2026-12-03, one dry run without profile changes):

| Stage | Time | Note |
| --- | --- | --- |
| T0 | 12:54 | Started from the Hub catalog; noted by the administrator to the minute; the script log starts at 12:53:45, so T0 is about 12:53–12:54 |
| T1 | 12:53:45–12:53:46 | `self_service-disable-psso 2026-12-03 #1`, flag recorded |
| T2 | 12:53:46 (sensor run), 12:53:56 (trigger returned) | Sensor log shows version `2026-12-03 #1` reading `io.codeskipper.self_service`, result False; the script exited after confirming False |
| T3 | 12:53 | UEM shows sensor times to the minute |
| T4 | 12:54 | Workflow history: source "Workspace ONE UEM → Device Sensors", action **Remove Tag from Device**, one entry ACTIVE and one COMPLETED, both 12:54 (minute resolution) |
| T5 | not shown | The tag was removed; the UEM console showed no timestamp for the tag change |
| T6–T8 | not applicable | Dry run: no profile assignment depended on the tag |

Measured (add direction from the Hub catalog, 2026-12-03 13:02, second add on the same Mac after the remove above):

| Stage | Time | Note |
| --- | --- | --- |
| T0 | 13:02 | Started from the Hub catalog; noted to the minute |
| T1 | 13:02:53–13:02:54 | `self_service-enable-psso 2026-12-02 #1` (UEM still has the previous version; same code apart from `VERSION`), flag recorded |
| T2 | 13:02:54 (sensor run), 13:03:04 (trigger returned) | Sensor `2026-12-03 #1` reported True; the script confirmed True |
| T3 | 13:02 | UEM showed True |
| T4 | 13:03 | Add workflow ran |
| T5 | not shown | The tag was back on the Mac; no timestamp shown |

The Hub notification appeared. After this run the enable script in UEM was updated to `2026-12-03 #1`.

In both Hub runs the trigger took 10 seconds and the workflow ran within about a minute of T2. In the remove run, the whole chain from request to tag change took about one minute, much faster than the first add run (at most about six minutes, during a Hub sync with a just-updated sensor). More runs are needed before giving users a figure.

### Console paths and options (documentation, accessed 2026-12-03)

Sources: [Freestyle Orchestrator (Intelligence)](https://docs.omnissa.com/Intelligence/IntelFreestyle/), [Workspace ONE UEM integration and actions](https://docs.omnissa.com/Intelligence/IntelWorkspaceONEUEM/), [Supported Data Categories by Integration](https://docs.omnissa.com/Intelligence/IntelSupportedDataCategories/), [Freestyle Orchestrator for UEM](https://docs.omnissa.com/Freestyle-Orchestrator-guide-VSaaS/freestyle-orchestrator/), and [conditions in Freestyle Orchestrator for UEM](https://docs.omnissa.com/Freestyle-Orchestrator-guide-VSaaS/define-action-on-resources-using-condition/). Not yet checked in the tenant.

- **Intelligence workflow (planned route):**
  - Path: in Intelligence, **Workspace › Freestyle › General › Add Workflow**. The Workspace ONE UEM data source and workflow connector must be registered first (Integrations; OAuth client credentials or basic authentication).
  - Data: the UEM category **Device Sensors** is snapshot data, supported in Reports, Dashboards, and Freestyle, for macOS and Windows.
  - Trigger settings: **Automatic** acts on incoming events and can optionally run on existing data when saved; **Schedule** and **Manual** use the reports data warehouse, and their **Run** button is limited to once per hour per workflow. Documented caveats: for Automatic, the workflow "executes only for new targets that haven't been included in a previous run", and frequently changing attributes (such as Device Last Seen) are ignored. Test whether a device that goes True → False → True triggers the add workflow again.
  - UEM connector actions include **Add Tag to Device**, **Remove Tag from Device**, **Install Profile**, **Remove Profile**, **Run Script**, and **Send Push Notification**. Limits: 10 actions per workflow, 100 workflows per organization.
- **Assignment groups:** no Intelligence UEM action adds a device to a smart group or assignment group, or removes it. Two documented-action routes:
  - Tag-based: the workflow adds or removes the tag, and a smart group whose criteria include the tag is the assignment group of the PSSO profile (the planned design). Verified in practice (administrator, 2026-12-03): a tag and a smart group filtering on it are used to transition test Macs to PSSO. The same smart group is excluded from the assignment group of the existing SSO profiles (without PSSO), so one tag change moves a Mac from the old profiles to the PSSO profile.
  - Smart group criteria cannot use sensor values, so the tag is required. The documented Criteria options are Organization Group, User Group, Ownership, Tags ("filters devices according to device tags"), Platform and Operating System, OEM & Model, Model (Legacy), Enterprise OEM Version, Management Type, Enrollment Category, Additions, and Exclusions ([Smart Groups](https://docs.omnissa.com/WorkspaceONE-UEM-Console-Basics-VSaaS/SmartGroups/), accessed 2026-12-03). This matches what the administrator sees in the console.
  - Direct: the workflow uses **Install Profile** or **Remove Profile** for the PSSO profile itself. Not suitable for the PSSO transition (administrator, 2026-12-03): existing Macs receive SSO profiles without PSSO through an assignment group, and that group must exclude the Macs moving to PSSO, which needs group membership, not a per-device profile action. The profile would also need Assignment Type Optional or Auto and an existing assignment that includes the device.
- **Freestyle Orchestrator in the UEM console (alternative):**
  - Path: **Orchestration › Freestyle › Freestyle Orchestrator › New**; choose the platform and the smart groups, then add steps.
  - Supports a sensor condition (String operators include Equals, Contains, Does Not Include) followed by resources: applications, profiles, or scripts. Requires Workspace ONE Advanced, Enterprise, or Desktop Essentials for scripts and sensors; SaaS only.
  - **Re-evaluate Condition** (off by default) re-runs the whole workflow every 4 hours. No tag or group actions are documented, and removing a profile when the condition becomes false is not documented, so it fits enabling only and would act within hours rather than immediately.

## Comparison with the API script

- **No endpoint secrets:** the OAuth client and its accepted residual risk (HUBM-11957, local administrators) disappear. The tag permission stays with the server-side UEM connector.
- **Less device code:** no serial lookup, tag search, or association API calls on the Mac.
- **Reusable:** further self-service requests only need a new flag key, request script, sensor, and workflow that follow the naming pattern.
- **Auditability:** workflow history in Intelligence, plus the `_changed` and `_requested_by` metadata in the preference domain.
- **Trade-off:** the result is asynchronous. The script can confirm only that the request was recorded and reported, not that the tag was applied.

## Verified facts

- `hubcli sensors --help` in Intelligent Hub for macOS 26.08.0 (admin Mac, 2026-12-01):
  - Usage: `hubcli sensors [--list] | [--trigger <sensor name or identifier>]`.
  - `--trigger` "Triggers the provided sensor and reports the result to UEM".
  - `--list` with `--json` lists sensor values.
- The administrator successfully ran `sudo hubcli sensors --trigger <sensor_name>` (2026-12-01). A System-context UEM script runs as root, so `sudo` is not needed there.
- Triggering reports to UEM immediately: `sudo /usr/local/bin/hubcli sensors --trigger battery_charge_limit` printed "Successfully executed the Sensor and reported the result to UEM." (administrator's Mac, 2026-12-02). On the test Mac, after `self_service_psso` was created and assigned in UEM, `sudo /usr/local/bin/hubcli sensors --trigger self_service_psso` printed the same message and exited `0` (2026-12-02). The request scripts require both.
- Unknown or unassigned sensor (test Mac, 2026-12-02): `sudo /usr/local/bin/hubcli sensors --trigger self_service_psso` before the sensor existed in UEM printed "Couldn't find the sensor locally, fetching from UEM..." and "Error: 7502 - Could not find Sensor with name or identifier = self_service_psso", and exited `1`. Hub looks up a sensor that is not known locally in UEM, so a sensor need not be synced to the Mac before the first trigger (to confirm once it is assigned). The request scripts treat this as a trigger failure (exit `3`); an offline test uses this exact output.
- **Updated sensor code needs a Hub sync** (test Mac, 2026-12-03): after the sensor's `PREF_DOMAIN` was changed in UEM, `hubcli sensors --trigger self_service_psso` still ran the old code stored on the Mac; a test writing `False` to the old domain `com.example.self_service` made the triggered sensor report False. After `sudo /usr/local/bin/hubcli sync` (prints "Sync started.") and about a minute, the trigger ran the new code and reported True. During that sync the request script assigned to the test Mac in UEM also ran and showed its Hub notification, which it only does after the sensor reports the expected value. Logs: the UEM-run `self_service-enable-psso` (version `2026-12-02 #1`, already using `io.codeskipper.self_service`) recorded the flag at 11:25:51, its `--trigger` returned at 11:26:30 (about 40 seconds, during the sync), and it confirmed True; the sensor log showed `self_service-psso 2026-12-03 #1 reading io.codeskipper.self_service enable_psso` and True, so the version line identifies the sensor code Hub runs. Where Hub stores sensor code on the Mac is unknown: a root `grep` for `PREF_DOMAIN="` under `/Library/Application Support/AirWatch` found nothing.
- `hubcli sensors --list --json` (Hub 26.08.0, admin Mac, 2026-12-02):
  - Must run as root; otherwise it prints "Error : This command must be run as root" and exits `1`.
  - Returns a JSON array of objects with `name`, `description`, `lastExecutedTime` (local time without time zone, for example `Wed, 2 Dec 2026, 09:43:36`), and `resultValue` (String).
  - Lists the sensors assigned to the Mac. All 21 sensor names on the admin Mac use lowercase letters, digits, and underscores; UEM's sensor form rejects a hyphen in the name and accepts underscores (administrator, 2026-12-02).
  - Tested filter for one sensor: `jq -er --arg n <sensor> '[.[] | select(.name == $n)] | if length == 1 then .[0].resultValue else error("sensor not found once") end'`.
- **Device tag names** accept uppercase and lowercase letters, digits, hyphens, and underscores (administrator, 2026-12-03).
- **Sensor names (documented):** "The name must start with a lowercase letter followed by alpha-numeric characters and underscores. The name must be between 2 and 64 characters." ([Collect Data with Sensors for macOS Devices](https://docs.omnissa.com/macOS-Device-Management-VSaaS/CollectDatawithSensorsmacOSDevices/), New Sensor › General › Name; page updated 2026-11-17, local copy `dev-work/reference/omnissa-docs/pages/macOS-Device-Management-VSaaS/CollectDatawithSensorsmacOSDevices.md` downloaded 2026-12-03). This matches the console rejecting hyphens (2026-12-02); `self_service_psso` complies.
- **`defaults` and plist files:** `man defaults` (DESCRIPTION, where a domain may be given as a path to a plist file) states verbatim: "WARNING: The defaults command will be changed in an upcoming major release to only operate on preferences domains. General plist manipulation utilities will be folded into a different command-line program." Checked on the admin Mac, macOS 27.2.1 (2026-12-04); also mirrored on [SS64](https://ss64.com/mac/defaults.html) and discussed on [Scripting OS X](https://scriptingosx.com/2018/02/defaults-the-plist-killer/) (2018), so the warning has stood for years without the change. The scripts address the domain by name only, so they stay within what `defaults` will keep supporting.

## Unverified, to confirm on a test Mac and tenant

- **Sensor reporting:**
  - Timing of each stage in both directions, see [Timing map](#timing-map); so far about six minutes at most (add, during a Hub sync) and about one minute (remove), 2026-12-03.
  - Exit status of `--trigger` on other failures (for example no network). Success exits `0` and an unknown sensor exits `1` (both verified).
  - Whether `--trigger` runs a sensor that is assigned in UEM but not yet synced to the Mac, given that Hub fetches unknown sensors from UEM.
  - Whether `--trigger` works for a sensor whose UEM trigger type is Schedule or Event only.
  - The execution context of the UEM scripts (expected System). A Hub catalog run of the disable script triggered the sensor successfully (2026-12-03).
- **UEM names:**
  - Whether UEM accepts uppercase letters after the first character of a sensor name, as the documented rule ("alpha-numeric") suggests; this pattern uses lowercase only, so it does not matter here.
- **Intelligence:**
  - Change filter 2 of `macOS_self_service_psso_remove_tag` from `NOT EQUAL TO True` to `EQUALS False` (see [Intelligence workflows](#intelligence-workflows)). Both workflows are recorded (2026-12-04).
