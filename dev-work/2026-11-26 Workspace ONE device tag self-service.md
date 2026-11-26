# Workspace ONE device tag self-service

## Plan

1. Create a dedicated OAuth role in the production Workspace ONE UEM tenant with only the permissions needed to look up devices and tags, inspect tag associations, and assign and unassign device tags. Verify the exact permission names and organization-group scope in the tenant before deployment.
2. Develop a macOS zsh script, using `sensors/copilot_legacy_app_cleanup.zsh` as the example for structure, configuration, naming, and timestamped logging. Configure the API and OAuth settings, organization-group UUID, tag name, and action using UEM script variables.
3. Identify the local Mac, resolve it to one UEM device, find exactly one matching existing Device Tag, and add or remove the association. Check the resulting state and report failures or unconfirmed outcomes explicitly.
4. Validate variable handling on a dedicated test Mac using a fake canary, and verify the OAuth role's effective permissions with test devices and tags before distributing production credentials.
5. Test with mocked API responses before a controlled production pilot. Publish separate self-service actions for adding and removing the configured tag.

### Security assessment and validation

- **Current evidence:** The administrator has observed that UEM scripts and variables are not directly readable on macOS, even as an administrator. This has not yet been independently verified for the planned configuration. Accessible documentation did not establish how macOS script variables are stored, delivered, or exposed during execution. Treat credential recovery as a risk to assess, not a confirmed finding.
- **Endpoint risk:** A shared client secret delivered to a Mac may be recoverable and does not provide device-bound authorization. Encryption at rest or protected delivery may reduce exposure, but do not by themselves establish protection during execution. If a secret or token is obtained, an API caller is not constrained by the script's local-device check; the effective OAuth role and organization-group scope determine what the caller can do.
- **Least privilege and impact:** Use a dedicated production OAuth role and the narrowest verified organization-group scope. Test whether access can be restricted to the intended tag and devices, and assess whether tag changes affect security-sensitive smart groups, policies, or application assignments. Limit credential distribution, establish rotation and revocation procedures, and monitor relevant API activity where supported.
- **Test Mac:** Deploy a harmless test script with a unique fake canary variable, using the same UEM variable type, execution context, and delivery method planned for production. Have it confirm that the variable is present without displaying it, and keep it running briefly. As a standard user and separately as an authorized administrator/root, inspect the identified test process, accessible arguments and environment, associated temporary script artifacts, and relevant Hub logs and script output during and after execution. Record only whether the canary was visible, where, and at which privilege level, along with macOS, Hub, and UEM versions. Do not collect real credentials or unrelated data, and do not deliberately expose the canary through command-line arguments or disk writes. An unreadable artifact alone does not establish whether its contents are encoded or encrypted. A negative test does not prove that the credential cannot be recovered.
- **Role validation:** With a test-scoped OAuth client, two designated test devices, and test tags, verify allowed and denied device lookup, tag lookup, association inspection, assignment, and removal, including organization-group boundaries. Confirm whether the role can affect other devices or tags; do not rely on client-side checks as authorization. Avoid unauthorized production changes.
- **Omnissa confirmation:** Ask support whether macOS script variables are encrypted in transit and at rest, how they reach the interpreter, whether values can appear in process arguments or logs, and what protection is intended against local administrators. Record the answer and applicable UEM and Hub versions.
- **Architecture decision:** Prefer a server-side broker that authenticates the requesting device and authorizes only its permitted action, especially for security-sensitive tags. If direct API access is used, document the test results, effective role scope, residual risk, and risk acceptance before production deployment.

## Prompt

Create a production-ready macOS **zsh script** for Workspace ONE UEM self-service that adds or removes an existing Device Tag from the Mac on which it runs.

Use `sensors/copilot_legacy_app_cleanup.zsh` as the example for script structure, naming, configuration, and timestamped logging. It is a sensor, not an OAuth example: adapt its conventions for a Workspace ONE **script** without assuming it contains API authentication helpers.

### Configuration and security

- Accept settings through Workspace ONE UEM script variables: API base URL, OAuth token URL, OAuth client ID and secret, organization-group UUID, tag name, and action (`add` or `remove`). Document the exact variable names and how to configure them in UEM.
- The production tenant will use a dedicated OAuth role with the least privileges needed. Identify the required operations and verify the exact role permissions and organization-group scope; do not assume permission names.
- Do not hardcode secrets or log credentials, bearer tokens, authorization headers, or sensitive response bodies. Use HTTPS with normal certificate validation and avoid exposing secrets in process arguments or temporary files.
- Explain that a client secret distributed to an endpoint may be recoverable and is not a security boundary. Recommend a server-side broker with device-bound authorization for production where possible; if direct API access is used, specify least-privilege permissions and the residual risk. Do not claim that recovery or a particular UEM variable protection mechanism has been established without evidence.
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

1. The complete script, compatible with the macOS and Workspace ONE execution context you specify. Do not assume optional tools such as `jq` or Python are installed; document any actual dependencies.
2. UEM setup instructions, required API permissions, example variable values using placeholders, and how to publish separate add/remove self-service actions.
3. A safe test plan, including mocked API responses for both actions, pagination, duplicate matches, already-present/absent tags, authentication failures, and unsuccessful or unconfirmed updates. Include the fake-canary endpoint checks and role-scope validation described above. Do not make live changes during testing unless explicitly authorized.
