# Workspace ONE device tag self-service

`ws1_scripts/device_tag_self_service_using_API/device_tag_self_service.zsh` adds or removes one existing Workspace ONE UEM Device Tag on the Mac it runs on. Publish it as two Intelligent Hub self-service actions: one adds the tag, the other removes it. Plan and findings: [`dev-work/2026-11-26 Workspace ONE device tag self-service.md`](../../dev-work/2026-11-26%20Workspace%20ONE%20device%20tag%20self-service.md).

| File | Purpose |
| --- | --- |
| `device_tag_self_service.zsh` | Device script uploaded to UEM (self-contained, about 19 KB) |
| `launcher.zsh` | Probe and test launcher for a disposable, enrolled test Mac (keychain settings, dry run by default) |
| `tests/run_tests.zsh` | Offline tests with fixture responses; no network or tenant needed |
| `tests/fixtures/` | Fixture responses; **synthetic**, built from the tenant OpenAPI schemas until replaced by sanitized probe recordings |

## Requirements

- macOS 26 or later; uses only `/bin/zsh`, `/usr/bin/curl`, and `/usr/bin/jq` (part of macOS) by absolute path, plus `ioreg`, `awk`, `sw_vers`, and `defaults` from the base system. It does not use Homebrew or Python and fails clearly if a tool is missing.
- Workspace ONE Intelligent Hub **26.04 or later** (fix for HUBM-11957, see [Security](#security)); the script refuses to run on older Hub versions.
- A Workspace ONE UEM OAuth client with a dedicated least-privilege role (see [API operations and role](#api-operations-and-role)).
- Network access over HTTPS to the API server and the OAuth token URL. Redirects are not followed and only HTTPS is allowed (`--proto =https`, TLS 1.2 or later).

## What the script does

1. Checks tools, the macOS version, and the Hub version, then reads and validates the script variables. It copies the secrets into non-exported shell variables and removes them from the environment, so `curl` and `jq` never inherit them.
2. Reads the serial number locally (`ioreg`). If `WS1_DEVICE_SERIAL` is configured, the script requires it to match the local serial; an unresolved `{DeviceSerialNumber}` is an error.
3. Gets an OAuth `client_credentials` token. The client ID and secret are sent form-encoded via `curl --config -` on standard input.
4. Resolves the serial with MDM v1 `GET /api/mdm/devices?searchby=Serialnumber&id=<serial>` and requires all of the following:
   - the returned `SerialNumber` matches the local serial;
   - `Uuid` is valid;
   - `Platform` is `AppleOsX`;
   - `EnrollmentStatus` is `Enrolled`;
   - `Ownership` is `C` or `S` (not employee-owned);
   - `LocationGroupId.Uuid` is in the allowed organization groups.
5. Searches MDM v2 `GET /api/mdm/tags/search` (Device tags, `tag_type=1`) in `WS1_OG_UUID` and follows pagination. It requires exactly one tag whose name matches exactly and refuses system tags. It reports names that differ only in case.
6. Reads the device's tags with MDM v1 `GET /api/mdm/devices/{uuid}/tags`. If the device is already in the desired state, the script exits `0` without changing anything.
7. Changes the association with MDM v1 `POST` or `DELETE /api/mdm/devices/{device_uuid}/tags/{tag_uuid}` (single device, no body):
   - `201` and `204` count as accepted.
   - `400` with errorCode `5299` (already associated) or `5300` (not associated) counts as already in the desired state.
   - Anything else is a failure.

   The script never retries a change. It never calls tag-creating or tag-deleting endpoints.
8. Verifies the result by re-reading the device's tags up to 4 times, 5 seconds apart. If the expected state never appears, the script reports the change as unconfirmed (exit `7`) instead of claiming success.

Errors are reported as sanitized single lines: the operation, the HTTP status, and the API `errorCode` and `message` (truncated). Response bodies, tokens, and credentials are never logged. Output goes to standard output and to `/tmp/device_tag_self_service.log`.

### Exit codes

UEM reports exit code `0` as **Executed** and any nonzero exit code as **Failed**.

| Code | Meaning |
| --- | --- |
| 0 | Tag added or removed and confirmed, already in the desired state, or dry run |
| 1 | Configuration or precondition: missing or invalid variable, tool, macOS, or Hub version |
| 2 | Device identification: serial unreadable or mismatched, device not found, wrong platform, enrollment, ownership, or organization group |
| 3 | Tag lookup: not found, ambiguous, system tag, or organization group not accessible |
| 4 | Authentication or authorization: token request failed, `401`, or `403` on a read |
| 5 | API, transport, or response: DNS, connection, TLS, timeout, `429`, `5xx` on reads, or malformed JSON |
| 6 | Tag change rejected by the API (for example `403` errorCode `8`, "Tag not accessible to device") |
| 7 | Change accepted but not confirmed; check the device in UEM before retrying |

## UEM setup

### 1. OAuth client and role

1. Create a dedicated admin role containing only the API permissions needed for the operations below (**Accounts > Administrators Admin Roles**), and an OAuth client (**Groups & Settings > Configurations > OAuth Client Management**) assigned to that role at the narrowest organization group that contains the target devices and the tag.
2. Create a separate **test** OAuth client with the same role for probing, so probes also validate the role. Never reuse it in production.
3. Note the token URL for your region (format `https://<region>.uemauth.workspaceone.com/connect/token`; take the exact URL from the console or Omnissa documentation).

#### API operations and role

| Operation | Endpoint | Accept |
| --- | --- | --- |
| Look up device by serial | `GET /api/mdm/devices?searchby=Serialnumber&id=…` | `application/json;version=1` |
| Search Device Tags | `GET /api/mdm/tags/search` | `application/json;version=2` |
| Read device tags | `GET /api/mdm/devices/{uuid}/tags` | `application/json;version=1` |
| Associate tag | `POST /api/mdm/devices/{device_uuid}/tags/{tag_uuid}` | `application/json;version=1` |
| Dissociate tag | `DELETE /api/mdm/devices/{device_uuid}/tags/{tag_uuid}` | `application/json;version=1` |

The OpenAPI specifications do not name the role permissions these endpoints require. Select the matching device read and tag read/assign permissions in the role editor, and **verify** them by probing: every operation above must succeed, while tag create, edit, and delete operations and actions outside the scope must be denied (see [Role validation](#role-validation)). Record the exact permission names once verified.

### 2. Scripts

Create **two** scripts (**Resources > Scripts > Add > macOS**) from the same file: for example "Add tag <name>" with `WS1_TAG_ACTION=add` and "Remove tag <name>" with `WS1_TAG_ACTION=remove`.

- **Language:** Zsh. **Execution context:** System. **Timeout:** start with 180 seconds and validate. The script finishes in seconds normally, but each request may take up to 30 seconds and verification adds up to 15 seconds.
- **Variables** (Bash and Zsh scripts reference them directly as `$NAME`):

| Variable | Required | Example value (placeholder) |
| --- | --- | --- |
| `WS1_API_URL` | yes | `https://asXXXX.awmdm.com` |
| `WS1_OAUTH_TOKEN_URL` | yes | `https://<region>.uemauth.workspaceone.com/connect/token` |
| `WS1_OAUTH_CLIENT_ID` | yes | `<client id>` |
| `WS1_OAUTH_CLIENT_SECRET` | yes | `<client secret>` |
| `WS1_OG_UUID` | yes | `<organization group UUID>` used for the tag search |
| `WS1_TAG_NAME` | yes | `<exact tag name>`, max 64 characters |
| `WS1_TAG_ACTION` | yes | `add` or `remove` |
| `WS1_DEVICE_SERIAL` | recommended | `{DeviceSerialNumber}` lookup value; must match the local serial (verify the Variables tab offers it) |
| `WS1_DEVICE_OG_UUIDS` | optional | comma-separated organization group UUIDs the device may be in; default `WS1_OG_UUID`. List child organization groups here if devices live below the tag's organization group |
| `WS1_INCLUDE_GLOBAL_OG_TAGS` | optional | `true` or `false` (default); include tags defined at the Global organization group |
| `WS1_TENANT_CODE` | optional | only if probing shows `aw-tenant-code` is required with OAuth |
| `WS1_DRY_RUN` | no | `1` for read-only runs; leave unset in production |

To find the organization group UUID, read it from the device lookup response (`LocationGroupId.Uuid`) during a read-only probe, or from the organization group details in the console.

### 3. Self-service publishing

1. On each script, configure the **App Catalog customization** (name, description, icon). For example: "Adds this Mac to <purpose>; takes effect after the next UEM evaluation."
2. Assign each script to a smart group of eligible devices and enable **Show in Hub** on the assignment, or it will not appear in Intelligent Hub.
3. Scripts cannot be assigned to employee-owned devices. The script also refuses devices whose ownership is not `C` or `S`.
4. Users see **Executed** or **Failed** according to the exit code. The script's output and `/tmp/device_tag_self_service.log` on the Mac contain the reason.

## Security

- **The client secret is not a security boundary.** Anyone who recovers it from an endpoint can call the API with the full rights of the OAuth role in its organization-group scope, without the script's local-device checks. The role and scope are the real limits; keep them minimal and validated.
- Omnissa documents script variables as the way to protect sensitive static data such as passwords and API keys. Intelligent Hub 26.04 resolved **HUBM-11957** ("Script or Sensor Environment Variables are not encrypted and are readable by normal users on macOS"). Neither source establishes how variables are protected against local administrators or during execution. The project accepts this residual risk (no canary test is planned) and requires Hub 26.04 or later.
- **Recommended for production where possible:** a server-side broker that authenticates the requesting device and authorizes only its permitted action, so that no API credential reaches endpoints. Use direct API access only with a validated least-privilege role, and document the role validation results and accepted risk.
- Assess what the tag controls. If its smart groups drive security-sensitive policies or apps, self-service tagging lets any eligible user, or anyone holding the secret, opt devices in or out.
- **Rotation:** Keep the secret only in the UEM script variables and in the test launcher keychain. To rotate it, update both scripts' variables and revoke the old secret. Monitor API activity for the client where supported.
- **Implementation safeguards:**
  - Secrets and the bearer token reach `curl` only through `--config -` on standard input, written with the `print` builtin. They never appear in process arguments, here-documents, or temporary files, and are not passed to `jq` as arguments.
  - JSON values are read with `jq`; query values are URL-encoded with `jq @uri`.
  - TLS certificate validation is always on. Apple's curl uses SecureTransport and the macOS trust store, so a TLS-inspection CA trusted in the System keychain works without CA files.

## Testing

### Offline tests

```zsh
zsh ws1_scripts/device_tag_self_service_using_API/tests/run_tests.zsh        # all tests
zsh ws1_scripts/device_tag_self_service_using_API/tests/run_tests.zsh -v tag # verbose, names matching *tag*
```

The runner loads the script with `DEVICE_TAG_SELF_SERVICE_SOURCE_ONLY=1`, replaces the single HTTP function `http_request` with a stub, and replays fixture responses in a strict expected order. Any unexpected or missing request fails the test. Every case also checks:

- exit code and output;
- that no tag-deleting or `/api/system/` endpoint is called;
- that the client secret and token never appear in output or the log;
- that every log line has a timestamp.

The cases cover:

- add and remove, already present or absent, and the `5299`/`5300` races;
- delayed confirmation and unconfirmed outcomes;
- rejected changes (`400`, `401`, `403` errorCode `8`, `404`, `500`, timeout), with no retries;
- dry run;
- pagination, duplicate, missing, case-only, and system-tag matches, the global-organization-group flag, organization group not found, `429`, malformed JSON, and URL encoding;
- device not found, serial, ownership, enrollment, platform, organization group, and UUID mismatches;
- `{DeviceSerialNumber}` match, mismatch, and unresolved value; unreadable local serial;
- token failures (`401` `invalid_client`, malformed response, untrusted TLS certificate, DNS failure);
- invalid configuration, and macOS or Hub versions that are too old;
- request construction: `Accept` versions, bearer and `aw-tenant-code` headers, form-encoded secret;
- the real `http_request` run against a fake `curl`, proving that secrets are absent from `curl`'s arguments and environment;
- a round trip through the real `curl` to a local listener, proving the curl config quoting sends the exact secret;
- static rules: no `--insecure`, no here-documents, no secrets passed to `jq`, tools called by absolute path.

### Probing with the launcher

Run on a **disposable test Mac enrolled** in the intended organization group, with the intended ownership type and smart groups, as the logged-in admin user. The script then identifies its own serial as in production; there is no option to target another device.

```zsh
cd ws1_scripts/device_tag_self_service_using_API
./launcher.zsh --show                                         # stored settings, secret masked (length + SHA-256 prefix)
./launcher.zsh add "<test tag>"                               # dry run: token, device, tag search, association (read-only)
./launcher.zsh --record ~/ws1_probe/add add "<test tag>"      # dry run, saving sanitized responses
./launcher.zsh --apply add "<test tag>"                       # only with explicit authorization; asks to type APPLY
./launcher.zsh --reset WS1_OAUTH_CLIENT_SECRET                # re-prompt one setting (e.g. after rotation)
```

- **Keychain:** Settings (`WS1_API_URL`, `WS1_OAUTH_TOKEN_URL`, `WS1_OAUTH_CLIENT_ID`, `WS1_OAUTH_CLIENT_SECRET`, `WS1_OG_UUID`) are stored in a dedicated keychain, `~/Library/Keychains/ws1_device_tag_test.keychain-db` (service `ws1_device_tag_self_service_test`). The keychain password is prompted by `security`, and items are written through `security -i` on standard input. No password is passed as a command-line argument. The launcher prompts for any missing setting, hiding secret input.
- **Recording:** `--record` keeps responses with `umask 077`. It never records the token response body, and it redacts serial numbers, UDIDs, MAC addresses, names, user and e-mail data, host names, network info, and any key containing "token" or "secret". **Review recordings manually** before replacing the synthetic fixtures with them.
- Use [Bruno](https://github.com/euc-dev/ws1-uem-apis) from the admin Mac for interactive exploration of single endpoints.
- **Cleanup:** Wiping the test Mac is cleanup, not revocation. Rotate or revoke the test client secret if it could have been exposed, delete the launcher keychain, and remove any test tag associations or the test device record.

### Probe and validation checklist

**Read-only probes (test client):**

- [ ] Token request works, and the token lifetime (`expires_in`) is recorded.
- [ ] Device lookup by serial returns `Platform`, `Ownership`, `EnrollmentStatus`, and `LocationGroupId.Uuid` with the values the script expects. If they differ, adjust `EXPECTED_PLATFORM`, `EXPECTED_ENROLLMENT_STATUS`, and `ALLOWED_OWNERSHIP`.
- [ ] Behavior with duplicate serial records (for example after re-enrollment) is recorded.
- [ ] Tag search returns the test tag, `total` and pagination behave as expected (test with a small page size via Bruno), and the effect of `include_global_og_tags` is understood.
- [ ] Device tags `GET` returns `{"tags":[…]}`. The response when the device has no tags (`200` with an empty list, or `204`) is recorded.
- [ ] Whether `aw-tenant-code` is required with OAuth is known (the script sends it only if `WS1_TENANT_CODE` is set).
- [ ] Rate-limit responses, if encountered, are recorded.

**Changes (explicitly authorized, test devices and test tags only):**

- [ ] `--apply add`, repeated: the second run reports "already assigned" without a `POST`.
- [ ] `--apply remove`, repeated, with the same check. The time until the change is visible is recorded (the script polls for up to 15 seconds).
- [ ] The `5299`/`5300` responses are observed via Bruno by calling `POST`/`DELETE` twice. It is confirmed that a bodiless `POST` is accepted (the script sends `Content-Length: 0` with `Content-Type: application/json`).

<a id="role-validation"></a>**Role validation:**

- [ ] With the test client, all operations above succeed on test devices and tags.
- [ ] Tag create, update, and delete, device and tag operations outside the organization-group scope, and unrelated APIs are **denied**.
- [ ] Whether the role can be restricted to specific tags is known; record the result and the effective scope.

**On-device validation (UEM-delivered script on the test Mac):**

- [ ] `/usr/bin/curl --version` and `/usr/bin/jq --version` are recorded in the System context, and rechecked after macOS upgrades.
- [ ] The Hub version is 26.04 or later. Variables resolve, including `{DeviceSerialNumber}`.
- [ ] TLS inspection: with the inspection CA trusted for SSL in the System keychain, the token and API calls succeed. Without it (or with an untrusted CA), the script exits `5` with "TLS certificate not trusted".
- [ ] Proxy: it is verified whether Apple's curl in the UEM System context uses the system proxy configuration; this is **unverified**. curl honors the `https_proxy` and `all_proxy` environment variables, which the UEM context may not set. The script is tested with and without the corporate proxy.
- [ ] Script upload accepts the full script (about 19 KB), the runtime is within the configured timeout, and the Hub catalog shows both actions with **Show in Hub**.
- [ ] A user without admin rights cannot read the variables or the script while it is idle or running (evidence for the accepted risk, not a guarantee).

Only then start a controlled production pilot with the production OAuth client.
