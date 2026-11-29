# Workspace ONE device tag self-service

## Plan

1. Create a dedicated OAuth role in the production Workspace ONE UEM tenant with only the permissions needed to look up devices and tags, inspect tag associations, and assign and unassign device tags. Verify the exact permission names and organization-group scope in the tenant before deployment.
2. Develop a self-contained macOS Python 3 script using the standard library, with `sensors/copilot_legacy_app_cleanup.zsh` as an example for structure, configuration, naming, and timestamped logging. Configure the API and OAuth settings, organization-group UUID, tag name, and action using UEM script variables.
3. Identify the local Mac, resolve it to one UEM device, find exactly one matching existing Device Tag, and add or remove the association. Check the resulting state and report failures or unconfirmed outcomes explicitly.
4. Verify the OAuth role's effective permissions with test devices and tags before distributing production credentials. Accept the residual endpoint risk of UEM script variables (see Security assessment); no canary test is planned.
5. Test with mocked API responses and validate the interpreter, TLS, proxies, UEM script size and timeout on a test Mac before a controlled production pilot. Publish separate self-service actions for adding and removing the configured tag to eligible, non-employee-owned devices.

### Omnissa documentation findings

The [macOS script documentation](https://docs.omnissa.com/macOS-Device-Management-VSaaS/AutomateScriptsmacOSDevices/) explicitly recommends UEM script variables to protect sensitive static data such as passwords and API keys. The documentation also describes dynamic UEM lookup values, direct variable references in Bash and Zsh, user or system execution contexts, and publishing scripts through the Intelligent Hub app catalog. Script assignment to employee-owned devices is not permitted.

To publish a self-service script, configure its app catalog customization and enable **Show in Hub** on its assignment. UEM reports an exit code of zero as **Executed** and a nonzero exit code as **Failed**. The documentation lists Intelligent Hub 20.10 and Workflow Engine 20.10 as requirements for macOS scripting; verify current requirements for the deployed versions.

The documentation was supplied by the administrator because the page returned HTTP 403 to the research tool. The excerpt does not specify the protection mechanism or its boundary against local administrators.

The administrator reports that the [Intelligent Hub for macOS release notes](https://docs.omnissa.com/workspace-one-intelligent-hub-for-macos-release-notes-VSaaS/WorkspaceONEIntelligenHubmacOS-ReleaseNotes/) list **HUBM-11957** as resolved in **Workspace ONE Intelligent Hub 26.04 (May 2026)**: script or sensor environment variables were not encrypted and were readable by normal users on macOS. The release notes could not be independently accessed from this research environment. Verify the deployed Hub version and the release notes before relying on the fix; the finding does not establish protection against administrators or exposure during execution.

### Implementation and deployment

- **Language:** Prefer Python over Zsh for structured JSON, HTTP error handling, pagination, and maintainable unit tests. MacAdmins Python is already deployed as a fleet standard. Use the standard library initially and document the supported Python version; avoid adding dependencies without a demonstrated need.
- **Interpreter:** Python 3 is a supported UEM script language, but which interpreter Hub selects has not been verified. On a test Mac, run a harmless UEM Python script in the intended execution context and record `sys.executable`, `sys.version`, and `ssl.OPENSSL_VERSION`; do not print environment variables or credentials. Verify standard-library availability, HTTPS certificate validation and proxy behavior, and retest after relevant Hub or runtime upgrades.
- **Runtime choice:** Prefer UEM's selected Python runtime if Omnissa confirms it is supported for scripts and its lifecycle meets operational requirements. Do not hardcode a Hub-internal path without a support guarantee. Otherwise, evaluate explicitly invoking the fleet-managed [MacAdmins Python](https://github.com/macadmins/python) from a small Zsh launcher; verify the installed version, architecture, path, and UEM invocation on target Macs. Do not assume a shebang controls UEM's interpreter selection.
- **Delivery:** Start with a self-contained UEM script rather than a macOS package. Verify the tenant's actual script size limits, upload behavior, runtime, and timeout; no size limit has yet been established. Consider a package only if measured limits, shared functionality, or future maintenance needs justify its separate deployment, versioning, and update process. Handle an absent or outdated package explicitly.
- **Packaged alternative:** If a launcher invokes a packaged program, never put credentials in the package or pass them in command-line arguments. Passing UEM variables through the environment is a possible approach, subject to the same accepted endpoint risk.

### Security assessment and validation

- **Current evidence:** Omnissa documents script variables as a way to protect sensitive static data, making them a supported choice for credentials. The reported HUBM-11957 resolution identifies a prior normal-user exposure affecting script or sensor environment variables; its details and fix have not been independently verified here. The administrator has observed that UEM scripts and variables are not directly readable on macOS, even as an administrator; this has not yet been independently verified for the planned configuration. A MacAdmins Slack participant reported that sensor content and variables are encrypted on the device; this is unverified and does not establish that self-service scripts use the same path. The supplied documentation does not establish how variables are stored, delivered, or exposed during execution. The remaining risk is accepted rather than tested.
- **Endpoint risk:** A shared client secret delivered to a Mac may be recoverable and does not provide device-bound authorization. Encryption at rest or protected delivery may reduce exposure, but do not by themselves establish protection during execution. If a secret or token is obtained, an API caller is not constrained by the script's local-device check; the effective OAuth role and organization-group scope determine what the caller can do.
- **Least privilege and impact:** Use a dedicated production OAuth role and the narrowest verified organization-group scope. Test whether access can be restricted to the intended tag and devices, and assess whether tag changes affect security-sensitive smart groups, policies, or application assignments. Limit credential distribution, establish rotation and revocation procedures, and monitor relevant API activity where supported.
- **Accepted risk:** The Omnissa documentation and Intelligent Hub release notes (HUBM-11957, resolved in Hub 26.04) state that script and sensor variables are encrypted and not readable by regular users on macOS. The project accepts the remaining risk, including possible exposure to local administrators or during execution, and does not plan a canary test. Require Hub 26.04 or later on target Macs, since earlier versions are affected by HUBM-11957. This does not make the secret a security boundary: anyone who recovers it is limited only by the OAuth role scope.
- **Role validation:** With a test-scoped OAuth client, two designated test devices, and test tags, verify allowed and denied device lookup, tag lookup, association inspection, assignment, and removal, including organization-group boundaries. Confirm whether the role can affect other devices or tags; do not rely on client-side checks as authorization. Avoid unauthorized production changes.
- **Omnissa confirmation (optional):** Ask support how script variables reach the interpreter and what protection is intended against local administrators. Record the answer and applicable UEM and Hub versions.
- **Architecture decision:** Prefer a server-side broker that authenticates the requesting device and authorizes only its permitted action, especially for security-sensitive tags. If direct API access is used, document the role validation results, effective role scope, and the accepted residual risk before production deployment.

## Prompt

Create a production-ready, self-contained macOS **Python 3 script** for Workspace ONE UEM self-service that adds or removes an existing Device Tag from the Mac on which it runs. Use the Python standard library initially and document the minimum supported Python version.

Use `sensors/copilot_legacy_app_cleanup.zsh` as the example for script structure, naming, configuration, and timestamped logging. It is a sensor, not an OAuth example: adapt its conventions for a Workspace ONE **script** without assuming it contains API authentication helpers.

### Configuration and security

- Accept settings through Workspace ONE UEM script variables: API base URL, OAuth token URL, OAuth client ID and secret, organization-group UUID, tag name, and action (`add` or `remove`). Omnissa documents script variables as a way to protect sensitive static data, including passwords and API keys. Document the exact variable names and how to configure them in UEM and read them from the Python environment.
- The production tenant will use a dedicated OAuth role with the least privileges needed. Identify the required operations and verify the exact role permissions and organization-group scope; do not assume permission names.
- Do not hardcode secrets or log credentials, bearer tokens, authorization headers, or sensitive response bodies. Use HTTPS with normal certificate validation and avoid exposing secrets in process arguments or temporary files.
- Explain that a client secret distributed to an endpoint may be recoverable and is not a security boundary. Note the HUBM-11957 resolution in Hub 26.04, require that Hub version, and record the accepted residual risk. Recommend a server-side broker with device-bound authorization for production where possible; if direct API access is used, specify least-privilege permissions and the residual risk. Do not claim that recovery or a particular UEM variable protection mechanism has been established without evidence.
- Fail clearly if required variables are missing or invalid. Never create or delete a tag.

### API behavior

- Consult the tenant's [Workspace ONE API Explorer](https://as1784.awmdm.com/api/help/Docs/Explore?urls.primaryName=MDM%20API%20V2#/TagsV2/TagsV2_AssignTagAsync) and its OpenAPI specification for the exact authentication flow, headers, device lookup, request and response schemas, and supported status codes. Do not invent undocumented behavior.
- Identify the local Mac by serial number, then resolve it to exactly one applicable UEM device. Fail safely on no match or ambiguity; do not allow a supplied device identifier to target another Mac.
- Search the specified organization group for the existing Device Tag. Follow pagination and require an exact, unambiguous name match. Account for tag visibility and organization-group scope.
- For assignment, use `POST /api/mdm/tags/{tagUuid}/devices`; for removal, use `DELETE` on the same path. Both operations take a JSON request body with the documented `BulkInput` structure. Do **not** use `DELETE /api/mdm/tags/{tagUuid}`, which deletes the tag itself.
- Handle already-assigned and already-unassigned states idempotently. Distinguish an accepted request from a confirmed state change, and verify the resulting association when the API supports it, accounting for pagination and eventual consistency. Report an unconfirmed outcome rather than claiming success prematurely.
- Handle HTTP and transport errors, timeouts, rate limits, malformed JSON, and authorization failures with useful, sanitized diagnostics and nonzero exit codes. Avoid unsafe retries of mutations.

The API specification describes the assignment payload as `{"BulkValues":{"Value":["<device identifier>"]}}`; confirm the identifier type and all headers against the tenant's documentation.

### Deliverables

1. The complete script, compatible with the macOS and Workspace ONE execution context you specify. Document its Python runtime requirement and verify which interpreter UEM selects; do not assume Hub's internal Python path is a supported interface. Document any other dependencies.
2. UEM setup instructions, required API permissions, example variable values using placeholders, and how to publish separate add/remove self-service actions with app catalog customization and **Show in Hub**. Note that scripts cannot be assigned to employee-owned devices and explain UEM's zero/nonzero exit status reporting.
3. A safe test plan, including mocked API responses for both actions, pagination, duplicate matches, already-present/absent tags, authentication failures, and unsuccessful or unconfirmed updates. Include interpreter selection, HTTPS certificate validation, proxy behavior, UEM script size and timeout checks, and role-scope validation described above. Do not make live changes during testing unless explicitly authorized.
