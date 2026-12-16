# self-service request scripts and sensor

Generic pattern for self-service requests on Macs managed with Workspace ONE: a Hub catalog script records the user's request as a flag in a preference domain and immediately reports it to UEM through a sensor; a Workspace ONE Intelligence workflow acts on the sensor value server-side. No API credentials are delivered to the Mac.

First use case: enabling Platform SSO (PSSO). Plan and open questions: `dev-work/2026-12-01 self_service flag sensor and Intelligence workflow.md`.

**Status (2026-12-04):** the basics work in both directions on a test Mac. Next, test with a wider scope before production. When the approach moves to production, the components move from this `dev-work/` folder to the root `ws1_scripts/` and `ws1_sensors/` folders.

## Components

| Component | File or object | Notes |
| --- | --- | --- |
| Request script | `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service_psso_enable.zsh` | Sets `psso_enable` to `true` |
| Reverse request script | `dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service_psso_disable.zsh` | Same code, sets `psso_enable` to `false`; for the generic pattern and testing, not offered to users for PSSO (one-way transition) |
| Sensor | `dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service_psso.zsh` | UEM sensor name `self_service_psso` |
| Preference domain | `io.codeskipper.self_service` | Root's preferences, addressed by name with `/usr/bin/defaults` |
| Device tag | `macOS_self_service_psso` | Scopes the PSSO configuration |
| Intelligence workflows | `macOS_self_service_psso_add_tag`, `macOS_self_service_psso_remove_tag` | Configured in Intelligence |

The `io.codeskipper` prefix in `PREF_DOMAIN` can stay as it is for other organizations. Change it only if you must, and then in all three files; the tests check that the three values match. On Macs already in use, a changed domain starts out `Unset` (existing requests are not carried over), and the updated sensor must reach the Macs (see the Hub sync note under UEM configuration).

Naming: underscores only, with the action last (`enable`/`disable` for scripts and the flag key, `add_tag`/`remove_tag` for workflows). Renamed 2026-12-03 from `self_service-enable-psso.zsh`, `self_service-disable-psso.zsh`, `self_service-psso.zsh`, and flag key `enable_psso`. Update the UEM scripts and upload the new sensor code; Macs that only have the old `enable_psso` key report `Unset` until they make a new request. Workflow and tag names are not matched by the scripts, so they can differ without causing failures.

## How the request script works

1. Checks that it runs as root and that `/usr/local/bin/hubcli`, `/usr/bin/defaults`, and `/usr/bin/jq` exist.
2. Records the sensor's current `lastExecutedTime` from `hubcli sensors --list --json`.
3. Writes the flag (Boolean) and metadata to the preference domain and reads the flag back:
   - `psso_enable_changed` (Date, UTC)
   - `psso_enable_requested_by` (console user)
   - `psso_enable_script_version`
4. Runs `hubcli sensors --trigger self_service_psso`, which runs the sensor and reports its result to UEM, and requires exit `0` and the message "Successfully executed".
5. Confirms with `hubcli sensors --list --json` that the sensor reports `True` (or `False`) with a new `lastExecutedTime`.
6. Optionally shows a Hub notification (`NOTIFY=1`); a failed notification is logged but does not fail the request. If the `GUIDE_URL` script variable is set, the notification gets an **Open guide** button (`NOTIFY_BUTTON`) whose `hubcli notify -b` action runs `/usr/bin/open '<GUIDE_URL>'` in the user's session, opening the URL in the default browser. The URL must start with `https://` and must not contain spaces, quotes, backslashes, `$`, or backticks; otherwise the URL is ignored and logged, and the notification is shown without the button.

Exit codes:

| Code | Meaning |
| --- | --- |
| 0 | Flag recorded and reported to UEM |
| 1 | Precondition: not root, tool missing, or invalid `FLAG_VALUE` |
| 2 | Preference not written or not confirmed |
| 3 | Sensor trigger failed |
| 4 | Sensor result not confirmed |

UEM shows `0` as **Executed** and any other code as **Failed**. Exit `0` does not mean that Intelligence has received the value or that the tag was changed. The log is written to `/tmp/self_service_psso_enable.log` (or `_disable.log`).

## Sensor output

The sensor always exits `0` and prints one line:

| Output | Meaning |
| --- | --- |
| `True` | Enable was requested |
| `False` | Disable was requested |
| `Unset` | No request recorded |
| `Invalid` | The key exists but is not a Boolean |

Workflows act only on `True` and `False`. The sensor logs to `/tmp/self_service_psso.log`.

## UEM configuration

- **Sensor:**
  - Name `self_service_psso`; the name must match `SENSOR` in the request scripts. UEM does not accept hyphens in sensor names; all components of this pattern use underscores only.
  - After changing the sensor code in UEM, run `sudo /usr/local/bin/hubcli sync` on a test Mac and wait about a minute: `hubcli sensors --trigger` otherwise keeps running the old code stored on the Mac (verified 2026-12-03). Update the sensor before the request scripts that depend on it.
  - Language Zsh, execution context System, return type String; paste `dev-work/device_tag_self_service_using_workflow/ws1_sensors/self_service_psso.zsh`.
  - Assign it to the eligible smart group, with a Schedule or Event trigger as a fallback.
- **Scripts:** one script per request file, with language Zsh and execution context System.
  - Optional: on the Variables tab, add `GUIDE_URL` with the https URL of the user guide, which the notification button opens.
  - Configure the App Catalog customization.
  - Assign to eligible, non-employee-owned Macs with **Show in Hub** enabled. For the enable request, exclude Macs that already have the `macOS_self_service_psso` tag.
- **Intelligence:**
  - Workflow filter values come from values collected from devices; report `True` and `False` once from a test Mac before creating the workflow filters (see [Intelligence workflows](#intelligence-workflows)).
  - `macOS_self_service_psso_add_tag`: sensor `True` and tag absent → **Add Tag to Device**.
  - `macOS_self_service_psso_remove_tag`: sensor `False` and tag present → **Remove Tag from Device**. Reverse direction, tested for the generic pattern; not used in production for PSSO.

## Adding a use case

Copy the request scripts and the sensor, renaming them `self_service_<use_case>_<action>.zsh` and `self_service_<use_case>.zsh`. Then change only the hardcoded settings:

- request scripts: `SCRIPT`, `FLAG`, `SENSOR`, and the notification texts (`NOTIFY_TITLE`, `NOTIFY_INFO`, `NOTIFY_BUTTON`);
- sensor: `SCRIPT`, `FLAG`, and the header line `# UEM sensor: name ...`.

Then copy and adapt the tests.

## Testing

Offline tests (no root, no Hub, no UEM). They use a throwaway preference domain in the current user's preferences and a `hubcli` stub whose trigger runs the real sensor:

```zsh
zsh dev-work/device_tag_self_service_using_workflow/tests/run_tests.zsh -v
```

On a test Mac, as root, after the sensor is assigned in UEM:

```zsh
sudo /usr/local/bin/hubcli sensors --trigger self_service_psso; echo "exit $?"   # before any request: Unset
sudo /bin/zsh dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service_psso_enable.zsh; echo "exit $?"            # expect exit 0
sudo /usr/local/bin/hubcli sensors --list --json | /usr/bin/jq '.[] | select(.name == "self_service_psso")'
/usr/bin/defaults read io.codeskipper.self_service                                   # as the user: domain not found
sudo /bin/zsh dev-work/device_tag_self_service_using_workflow/ws1_scripts/self_service_psso_disable.zsh; echo "exit $?"           # expect exit 0, sensor False
sudo /usr/bin/defaults delete io.codeskipper.self_service                            # cleanup
```

Before the sensor exists in UEM, `hubcli` prints "Couldn't find the sensor locally, fetching from UEM..." and "Error: 7502 - Could not find Sensor with name or identifier = self_service_psso" and exits `1` (test Mac, 2026-12-02). The request scripts then have already written the flag, log the error, and exit `3`.
