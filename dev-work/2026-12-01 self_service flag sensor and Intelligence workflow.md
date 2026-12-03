# self_service flag sensor and Intelligence workflow

A generic pattern for self-service requests on managed Macs: a Hub catalog script records the user's request as a flag in a preference domain and immediately triggers a sensor; the sensor reports the flag to Workspace ONE UEM; a Workspace ONE Intelligence workflow acts on the reported value server-side, for example by adding or removing a device tag. Suggested by Omnissa engineers as an alternative to `dev-work/device_tag_self_service_using_API/device_tag_self_service.zsh` (see `2026-11-26 Workspace ONE device tag self-service.md`); no API credentials are delivered to endpoints.

**Example use case (first implementation):** enabling Platform SSO (PSSO) on a Mac that does not have it yet. The request sets the flag `enable_psso`, and the workflow adds the device tag that scopes the PSSO configuration to the Mac.

## Naming

All components start with `self_service`, followed by the action and the use case, so further use cases can follow the same pattern. The device tag and the Intelligence workflows are additionally prefixed with the platform, `macOS_`, to match the client's naming convention. Repository files use hyphens after the `self_service` prefix; UEM sensor names must use underscores instead, because UEM rejects hyphens in sensor names (verified 2026-12-02); UEM device tag names accept uppercase and lowercase letters, digits, hyphens, and underscores (administrator, 2026-12-03), so the tag `macOS_self_service-psso` is valid; other UEM object names may follow the repository names unless they turn out to have the same restriction.

| Component | Generic pattern | PSSO example |
| --- | --- | --- |
| Request script (Hub catalog item) | `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service-<action>-<use_case>.zsh` | `self_service-enable-psso.zsh` |
| Reverse request script (optional) | `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service-<reverse action>-<use_case>.zsh` | `self_service-disable-psso.zsh` |
| Sensor | `dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service-<use_case>.zsh` | `self_service-psso.zsh` (UEM sensor name `self_service_<use_case>`, for example `self_service_psso`, because UEM sensor names cannot contain hyphens) |
| Preference domain | `<org reverse DNS>.self_service` | `io.codeskipper.self_service` |
| Flag key | `<action>_<use_case>` | `enable_psso` |
| Device tag | `macOS_self_service-<use_case>` | `macOS_self_service-psso` |
| Intelligence workflows | `macOS_self_service-<use_case>-add-tag`, `macOS_self_service-<use_case>-remove-tag` | `macOS_self_service-psso-add-tag`, `macOS_self_service-psso-remove-tag` |

## Plan

1. Create the request script `self_service-enable-psso.zsh` that writes the `enable_psso` flag and its metadata to the `self_service` preference domain and triggers the sensor with `hubcli`. Optionally create `self_service-disable-psso.zsh` for opting out. Publish them as Hub catalog items.
2. Create the sensor `self_service-psso.zsh` that reads the flag from the preference domain and prints `True`, `False`, or `Unset`.
3. Create the Intelligence workflows `macOS_self_service-psso-add-tag` and, if opting out is offered, `macOS_self_service-psso-remove-tag`, using the Workspace ONE UEM connector.
4. Verify the open questions below on a test Mac and with a test tag before a pilot.

### Status (2026-12-03)

Steps 1 and 2 are implemented and tested offline. Steps 3 and 4 work end to end for adding the tag on a test Mac; the remove workflow and Hub self-service runs remain.

- **Scripts:** `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service-enable-psso.zsh` and `self_service-disable-psso.zsh` (version `2026-12-02 #1`), identical except for name, `FLAG_VALUE`, and wording. Exit codes: `0` recorded and reported, `1` precondition, `2` preference, `3` trigger, `4` sensor result not confirmed.
- **Sensor:** `dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service-psso.zsh`, UEM name `self_service_psso`; outputs `True`, `False`, `Unset`, or `Invalid` (key present but not a Boolean, checked with `defaults read-type`).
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
- **End to end on the test Mac (2026-12-03):** the enable script, uploaded to UEM and assigned to the test Mac, ran during a Hub sync at 11:25:51, triggered the sensor, and confirmed True; the UEM console then showed `self_service_psso` as True, and the Intelligence workflow `macOS_self_service-psso-add-tag` added the tag `macOS_self_service-psso` to the test Mac (reported by the administrator at 11:32, so within about six minutes of the sensor report). So a UEM-run script can trigger the sensor, Intelligence receives the sensor value, and the licence includes the **Add Tag to Device** action.
- **Not yet run:** the scripts as Hub catalog items (self-service); the remove workflow; re-triggering after True → False → True; exact workflow run times from the Intelligence workflow history.

## Flow

```
Hub catalog item                        Sensor self_service-psso            UEM -> Intelligence
 self_service-enable-psso --writes--> preference domain <--reads-- True/False/Unset --> workflow
   then: hubcli sensors --trigger self_service_psso -------------> reported to UEM      add/remove tag
```

## Components

### Preference domain

Persist flags and metadata with the macOS preferences system (CFPreferences) through `/usr/bin/defaults`, addressing the domain by name, never by a plist file path, and never creating or editing plist files directly. According to what Apple has shared (reported by the administrator), `defaults` remains available for preference domains, while its plist file manipulation features move to another tool.

- Domain: `<org reverse DNS>.self_service`, addressed by name. The request script and the sensor both run as root (System context), so they share root's preference domain; standard users can neither change nor read it. Use a domain that is not managed by a configuration profile, because managed preferences override values written locally.
- Keys per flag, prefixed with the flag name so several use cases share the domain:
  - `enable_psso` (Boolean): the request.
  - `enable_psso_changed` (Date, UTC): when it was last set.
  - `enable_psso_requested_by` (String): console user at the time of the request.
  - `enable_psso_script_version` (String): `VERSION` of the request script.
- Access the domain only through two small functions (`pref_write` and `pref_read`) in the script and sensor. They call `/usr/bin/defaults write|read <domain> <key>`, which keeps the domain name and tool invocation in one place. Going through the preferences system also keeps the `cfprefsd` cache consistent, which direct file edits do not.

### Request script (`dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service-enable-psso.zsh`)

- Header: `# requires: Workspace ONE Intelligent Hub (hubcli)`. Structure, `VERSION`, `SCRIPT`, and `log()` follow `ws1_sensors/copilot_legacy_app_cleanup.zsh`.
- Hardcoded settings at the top: preference domain, flag key (`enable_psso`), value (`true`), and sensor name. The optional `self_service-disable-psso.zsh` is the same code with value `false`, so a new use case only changes these settings.
- System execution context. Steps: write the flag and metadata with `pref_write`, read them back with `pref_read` to confirm, run `/usr/local/bin/hubcli sensors --trigger <sensor name>`, confirm with `hubcli sensors --list --json` that the sensor's `resultValue` matches the request and its `lastExecutedTime` changed, and optionally tell the user through `/usr/local/bin/hubcli notify` that the change may take a while.
- Exit `0` only when the flag and the sensor's local result were confirmed and the trigger succeeded. Otherwise exit nonzero, so that UEM shows **Failed**. A successful trigger reports the result to UEM immediately (see Verified facts); it does not confirm that Intelligence has received the value or run the workflow.
- PSSO example: assign only to eligible, non-employee-owned Macs that do not have PSSO yet (for example a smart group excluding the `macOS_self_service-psso` tag), with **Show in Hub** enabled.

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

### Sensor (`dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service-psso.zsh`)

- Zsh, runs as root (System context), value type String; always exits `0`. Running as root is required to read root's preference domain.
- Prints `True` or `False` from the `enable_psso` key, or `Unset` when the key is missing. The third state stops workflows from acting on Macs that never made a request.
- Assign the sensor to the same smart group as the script. Besides the `hubcli` trigger, add a Schedule or Event trigger as a fallback, so that the value still reaches UEM if an immediate trigger fails.
- The sensor name in UEM must match exactly the name the script passes to `--trigger`.

Sketch:

```zsh
case $(pref_read enable_psso) in 1) print True;; 0) print False;; *) print Unset;; esac
exit 0
```

### Intelligence workflows

- **`macOS_self_service-psso-add-tag`:**
  - Trigger: automatic.
  - Filter: sensor `self_service_psso` equals `True` AND device tags do not contain `macOS_self_service-psso`, plus platform macOS and corporate ownership.
  - Action: Workspace ONE UEM **Add Tag to Device**.
- **`macOS_self_service-psso-remove-tag`** (only if opting out is offered):
  - Filter: sensor equals `False` AND device tags contain `macOS_self_service-psso`.
  - Action: **Remove Tag from Device**.
- Because the filters check the current tags, the workflows are idempotent and do not fire again on every sensor report. `Unset` triggers no action.
- Test with a dedicated test tag and test devices before switching to the production tag.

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

## Unverified, to confirm on a test Mac and tenant

- **Sensor reporting:**
  - Exact delay from the UEM report to the workflow run; the first end-to-end test took at most about six minutes (2026-12-03).
  - Exit status of `--trigger` on other failures (for example no network). Success exits `0` and an unknown sensor exits `1` (both verified).
  - Whether `--trigger` runs a sensor that is assigned in UEM but not yet synced to the Mac, given that Hub fetches unknown sensors from UEM.
  - Whether `--trigger` works for a sensor whose UEM trigger type is Schedule or Event only.
  - The execution context of the UEM-assigned script that triggered the sensor successfully on 2026-12-03 (expected System); a Hub catalog run is still to be tested.
- **UEM names:**
  - Other UEM sensor naming restrictions (uppercase, digits, length). Hyphens are rejected and underscores accepted (verified).
- **Intelligence:**
  - **Remove Tag from Device** (Workflows and **Add Tag to Device** work, 2026-12-03).
  - Record the working trigger rule for `macOS_self_service-psso-add-tag` (how the Device Sensors category and the String value appear in the editor).
  - Whether an Automatic workflow fires again for a device it acted on before (True → False → True).
- **Preferences:**
  - Source of Apple's statement that `defaults` stays available for preference domains while plist file manipulation moves to another tool.
  - On a test Mac: that a value written by name in the request script (root) is read back by the sensor (root), and is not readable by a standard user.
