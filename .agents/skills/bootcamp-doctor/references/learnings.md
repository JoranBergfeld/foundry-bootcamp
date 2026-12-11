# Bootcamp doctor: learnings

Moved from `SKILL.md`. Section references such as "Known causes" and "A few labs: quick check" are in [`scripts.md`](scripts.md); "Prerequisites" is in [`SKILL.md`](../SKILL.md#prerequisites).

## Learnings (December 2026 event, ~355 labs)

### Who is who
- **Events are management groups.** Each MicroHack event is one `mh-lab-*` management group: its lab subscriptions sit directly under it, and so does the subscription with its `rg-ai-platform`. Map labs to events and platforms with Resource Graph (`properties.managementGroupAncestorsChain[0]` of each subscription) instead of keeping a list by hand. On 11 December 2026 that gave 4 events of 100, 100, 100 and 75 labs, plus a fifth with only 0660.
- **Foundry participant:** the user Owner of a `rg-labuser-NNNN` group that holds a `foundry-bootcamp-*` account. The group number is the user number (`labuser-NNNN@<tenant>`). The console's `hacker-NNN` name does **not** match it (hacker-921 is `labuser-0480`; the earlier hacker-555 → `0555` was an unverified assumption): ask for the `labuser-NNNN` UPN.
- **Not every labuser is a Foundry participant.** User number ranges don't map to bootcamps: data bootcamp users have Reader on their lab group and `rg-agentic-data-lab05-*`. Always discover participants from the resources; never assume a range.
- **Labs keep arriving during the event.** Seven appeared while fixes were running. Rerun detection before you report, and again later.

### Azure limits to plan for
| Limit | Hit when | Response |
|---|---|---|
| 800 resources per ARM template | 6 viewer roles × ~130 participants in `ai-platform.bicep` | Batch into nested modules of 100 (`ai-platform-viewers.bicep`); Pester asserts batch × roles ≤ 800 |
| 4,000 role assignments per subscription | Platform subscription at ~350 participants: per participant 3 project-identity roles + 6 viewer + 3 telemetry, plus inherited ones | Prefer resource-group scope over per-resource roles. Per participant now: Reader on `rg-ai-platform`, Foundry Viewer, AI Gateway Developer, Log Analytics Reader, 3 telemetry roles. Next step, if needed: one Entra group |

To check the budget, list `/subscriptions/{platform}/providers/Microsoft.Authorization/roleAssignments` and group by scope and role. `RoleAssignmentLimitExceeded` means the subscription is full.

### Where the truth is
- **Role assignments:** ARM `roleAssignments?api-version=2022-04-01`, one call per subscription in parallel (follow `nextLink`). Resource Graph `authorizationresources` lags behind and misses assignments: it reported a complete user as broken.
- **Resources:** Resource Graph is current enough. It returns 429 under load, so retry.
- **Foundry content (agents, datasets, toolboxes):** data plane only. Management-group Owner gets 403 there (see Prerequisites).

### Speed
- **Run independent doctor scripts side by side, but keep it moderate.** Start `check-labs.ps1` and the read-only detectors together (for example as `Start-Job` or separate background shells), and fix independent platforms concurrently: at most about 3 platform fixes, and per-script throttles of 12–24 rather than the maximum. A full sweep of 378 labs with 5 detectors at once took about 10 minutes. Higher fan-out mostly buys 429s and connection resets from Resource Graph and ARM.
- **When asked to prioritize a range** (for example labs 0500–0610), run the same scripts with `-Only` or `-ResourceGroup` for that range first, while the full sweep runs in the background.
- **Plain ARM REST in `ForEach-Object -Parallel`, using the az CLI token, for everything bulk.** For example, 676 lab deployments, 767 role grants, and 1,044 deletions each took a few minutes.
- **Az cmdlets are slow at this scale.** `deploy-ai-platform.ps1` grants the telemetry roles one at a time with `New-AzRoleAssignment` (about 10 per minute), which blocks the `ready` tag for over an hour. When it hangs, grant the roles in parallel over REST, stop the job, and set the `rg-ai-platform` tags `ai-platform-state=ready` and `ai-platform-telemetry=enabled` yourself.
- **The platform job's token expires after about an hour** (`ExpiredAuthenticationToken`), often while it is still granting those telemetry roles. On 10 December 2026 this hit all three platforms after `ai-platform` had succeeded. Set the two tags above, then rerun `fix-lab6-ai-platform.ps1 -Fix` with the same scope. It now treats the platform as reused and grants the missing telemetry roles over REST.
- **The platform deployment takes about 16 minutes** (swedencentral). Labs can be fixed as soon as deployment `ai-platform` succeeds.
- **Use a targeted detector for a known fault and `check-labs.ps1` for discovery.** One Resource Graph query for the mcp-time image took 4 s for 376 labs. A full `check-labs.ps1` sweep took 220 s without data-plane access and 818 s with it, because the Foundry checks add 6 projects × several GETs per lab. Rerun only the targeted detector after a fix.
- **Roll out in widening rings: 1 lab, then the 3–5 known-broken ones, then everything.** For mcp-time, the trial on 0518, the 3 broken labs and the 374-lab rollout took about 30 minutes in total. The rings caught nothing new, but each ring is cheap insurance.
- **Rerun only the missing step, not all of `deploy-lab.ps1`.** A full rerun takes 7–16 minutes per lab and can trip the lab3 guards. If only lab5 or cost telemetry is missing, call `provision-lab5.ps1 -Outputs <core outputs + Region>` or `Sync-LabCostTelemetry`. That function isn't exported, so call it as `& (Get-Module Lab5Deployment) { … }`.
- **`fix-lab-rerun.ps1` at throttle 4:** expect about 1 in 8 labs to hit a transient error (a 60-second HttpClient timeout creating a toolbox, a connection reset, or az MSAL `msal_token_cache.bin.lockfile` contention between parallel az processes). Rerun just those; each attempt is idempotent. The token shim retries 6 times with backoff and runs with `Set-StrictMode -Off`, because `deploy-lab.ps1`'s StrictMode applies inside it.
- **After every rerun, the labs need the SupportCalls seed and the MCR mcp-time image.** A rerun doesn't seed `SupportCalls` (#98), and a core rerun puts the mcp-time image back on Docker Hub (#96). `fix-lab-rerun.ps1` now runs `fix-support-calls-seed.ps1 -Fix` and `fix-mcp-image.ps1 -Fix` on the labs that succeeded (`-SkipFollowUp` turns this off).
- **Hand tokens to parallel validators.** With 12 az processes each fetching tokens, the MSAL lock pushed every token call to about 60 s and stalled the run. `validate-labs.ps1` fetches one token per audience up front and passes them in as `READINESS_TOKEN_*` variables: about 100 s per lab, 275 labs in 26 minutes at throttle 12. The tokens last 60–90 minutes, so split longer runs.
- **Hung reruns:** on 0622 the worker `pwsh` (`<OutDir>\run-lab.ps1`) had no child process (`az`, `azd` or `bicep`) and an unchanged log for 30+ minutes, after "Functions MCP connection synchronized". `fix-lab-rerun.ps1` now has a watchdog: after `-IdleTimeoutMinutes` (default 25) with no log growth and no child process, it stops the worker's process tree and reports the lab as `Hung`. Rerun it with a fresh `-OutDir`. The log is buffered and can lag the real progress, so a running `azd` or `az` child counts as activity.
- **Checking a few labs fast:** use `check-lab.ps1` (see A few labs: quick check).
- **A failed lab4 hosted-agent build can't be fixed by a rerun.** `provision-lab4.ps1` reuses the lowest existing version and throws if it failed. The version list can show `active` while the version's own GET shows `failed`. Delete the agent (`DELETE {project endpoint}/agents/<name>?api-version=v1`), then rerun. This happened on 0636 (Oryx build `CodeError`).

### Working alongside others
- **Re-check before you act.** Several people and agent sessions fix the same event, so the state can change within an hour: the 40 failed AI Search services were replaced by a parallel session and the core reruns were done by Joran. Rerun the detectors first and compare them with the last `LOG.md` entry.
- **Find out who is working on a lab from the Activity Log:** `az monitor activity-log list -g <rg> --subscription <sub> --offset 3h`, then read `caller` on `Microsoft.Resources/deployments/write` (for example `mhh-<alias>@…` is a MicroHack console user). The REST `eventtypes/management/values` URL returned 404.
- **Skip labs with a deployment running, or one finished in the last ~15 minutes.** The `fix-*` scripts must not race someone else's ARM deployment.
- **A `bootcamp-core` rerun reverts every in-place resource patch.** On 11 December 2026, 15 labs went back to the Docker Hub image within an hour. Fix the template first (#96), or rerun the patch detector after each wave of core reruns, and tell whoever is rerunning core.
- **Check that a fleet fix covered every event.** The SupportCalls seed sweep on 11 December 2026 covered events 2–4 only, which left 97 labs in the other events unseeded until a single-lab check found it. Afterwards, count the labs *without* the `DoctorFixed` tag in Resource Graph across all `rg-labuser-*` groups, not just the event you were working on.
- **Shared working tree:** another session may hold uncommitted edits on the same branch. Run `git status` before every commit and `git add` only your own files, never `git add -A`.

### Detector precision
- **Derive expected names from the repository, not from memory.** `check-labs.ps1` expected the lab4 agents `demo-agent-*` after the repo had renamed them `support-agent-*`, which produced false positives on every lab with data-plane access. When a finding hits almost every verified lab, suspect the detector first.
- **The health check of a scale-to-zero app includes a cold start of about 30 s.** Use a 150-second timeout and probe twice before calling it down: after a successful fix, a single probe reported `0315` down.
- **Resource Graph lags a fix by 1–2 minutes.** Wait about 90 s before re-detecting, or a fixed lab still shows as affected.
- **Classify by explicit categories, not by keyword regexes over issue text.** For example, "knowledge" matches both a missing lab5 knowledge base and a missing search connection.
- **Pull public images from MCR, not Docker Hub.** Anonymous Docker Hub pulls hit HTTP 429 at event scale, and a scale-to-zero app pulls on every cold start. `mcr.microsoft.com/mirror/docker/library/<image>` mirrors only some tags, so list them via `https://mcr.microsoft.com/v2/<repo>/tags/list`.
- **The readiness validator drifts too.** On 11 December 2026 `Readiness.psm1` failed every lab on 5 checks the labs met:
  - subscription Reader, which is removed by design;
  - lab4 `demo-agent-*`, which had been renamed;
  - the knowledge-source `<redacted>` connection string;
  - a hardcoded dataset row count (6, where the answer key has 8);
  - and it fetched a new token per request, at 215 s per lab.

  Fixed in PR #97. Trial it on one lab and read each failure before you trust a fleet-wide run.
- **Manifest keys are case-sensitive.** `ConvertFrom-Json -AsHashtable` keeps JSON keys case-sensitive, so `$source.Name` on key `name` throws under StrictMode. On 11 December 2026 this made the lab5 knowledge check, and the 3 agent checks that depend on it, error on every lab in #117 before merge. Use the manifest's exact casing; `LabExpectations.Tests.ps1` checks member access on iterated manifest items.
- **Expected names come from one manifest.** `check-labs.ps1` and `Readiness.psm1` both read `labautomation/validation/lab-expectations.json` (#110). To add or rename an expected artifact, edit the manifest, not either script. `tests/provisioning/LabExpectations.Tests.ps1` checks it against `foundry-core.bicep` and the provisioning scripts.
- **Run the validator from the LF worktree** (`-ValidationRoot <lf worktree>\labautomation\validation`). From a CRLF checkout, lab3 `KB-BIL-003` reports "differs in size" (#100).
- **HTTP 401 `PermissionDenied` on a single-item GET is not a lab fault when the list call works.** With Foundry User, `GET …/datasets/<name>/versions/1` and `GET …/evaluationrules/<id>` returned 401, while `…/datasets` and `…/evaluationrules` listed both items (0520). Confirm with the list call before you call a dataset or rule missing.
- **Group validator failures by check plus the start of the detail, and print the lab list next to each.** Faults that hit every lab, partial labs (dozens of checks on the same ~15 labs), and transients (one lab each, "An error occurred while sending the request" or a cascading "property … cannot be found") separate at a glance.
- **A 401 spread across every event is your token, not the labs.** A 403 means a missing role; a 401 on labs that passed earlier means the token expired mid-run. `check-labs.ps1` now rechecks 401 labs with fresh tokens; for other scripts, rerun only the affected labs before reporting them.
- **"Ready" means every check, on every lab, in every event.** Report counts out of the full total (for example 375/376) from `status-table.ps1`, never from a sample or one event.

- **One-lab triage, find the event first.** The lab subscription's `mh-lab-*` management-group ancestor is the event; its platform subscription is the one in the same management group that holds `rg-ai-platform` (Resource Graph `resourcecontainers`, `properties.managementGroupAncestorsChain`). `fix-lab6-ai-platform.ps1` refuses to run when several events are visible until you pass `-PlatformSubscriptionId` and `-LabSubscriptionId`.
- **Validator 403s concentrated in one event mean your data roles are missing there, not that the labs are broken.** On 11 December 2026, rg-labuser-0491 (event 1) showed 8 errors; the organizer only held data roles in events 2–4. Search Index Data Reader and Storage Blob Data Reader at the lab subscription made it fully ready; both took about 2 minutes on a serverless Search service. Since then the doctor grants these once at tenant root at the start of the day (`grant-organizer-data-roles.ps1 -Fix`): per-subscription and per-event grants left gaps (58 assignments, still one event uncovered); four at tenant root cover everything and were effective in under a minute.

### ARM behaviour
- **409 `DeploymentActive` on a retried PUT** means ARM already accepted the first one. Poll it; don't fail.
- **409 `RoleAssignmentExists`:** the same principal, role and scope already exist under a different assignment name. Templates name assignments `guid(scope, principal, role)`, so a grant made by hand blocks the template deployment that comes later. Either let the template make the grant, or delete the manual assignment before the doctor redeploys it.
- **Deleting a narrower role that a broader one covers loses no access.** For example, Reader on a resource is redundant once the user has Reader on its resource group. This is how the platform subscription got back below its limit.

### Activity Log noise (not a fault)
- **`accounts/listkeys/action` BadRequest "Failed to list key. disableLocalAuth is set to be true"** is expected. It made up 99% of participant failures in the first three sessions: about 10k calls from 154 users. Almost all come from the Foundry portal (appid `cb2ff863-…`), which polls for keys. The labs are keyless by design (`disableLocalAuth: true` in `foundry-core.bicep`). The same users kept working through labs 1–3, and 130 of them had no other failure. Ignore these errors, and the `projects/listKeys` and `connections/listSecrets` failures with the same cause.
- **Off-script errors seen in lab 1** were not platform faults. Participants created their own Foundry resources (policy denies West Europe), clicked Publish to Teams (`Microsoft.BotService` is not registered; step 5 is look-only), or created Logic Apps (keyless storage). Point participants back to the lab steps.

### PowerShell and az gotchas
- **`az ... --query "[?...]"` breaks in PowerShell** because of the az cmd wrapper ("was unexpected at this time"). Use `-o json | ConvertFrom-Json` and filter in PowerShell.
- **`Set-StrictMode`:** wrap result sets in `@()` (a single result or none has no `.Count`). Check optional properties with `PSObject.Properties['x']`; a resource group without tags has no `tags` property at all.
- **Runspaces and `pwsh -File` children** don't inherit functions or tokens. Use `scripts/DoctorCommon.psm1` (`Get-DoctorToken`, `Invoke-DoctorRest`/`Invoke-DoctorArm`: refresh under 10 minutes left, retry 429/5xx, refresh once on 401, never retry 403). In a runspace: `$d = $using:doctor; Import-Module $d.ModulePath; Use-DoctorShare $d` with `$doctor = Get-DoctorShare` outside, so all workers share one token cache.
- **`pwsh -File x.ps1 -ResourceGroup a,b` passes one string `'a,b'`,** not two. `validate-labs.ps1` then silently checked 0 labs. Every doctor script now splits its list parameters (`ResourceGroup`, `Only`, `Lab`, `LabSubscriptionId`, `SubscriptionId`) on commas right after `param`; keep that line in new scripts.
- **The KQL word `missing` is reserved.** Don't use it as a column name.
- **`az.cmd` hangs silently on a multi-line argument,** such as here-string KQL passed to `az graph query`. Flatten it first: `-replace '\s*\r?\n\s*', ' '`.
- **Graph CAE challenge (`TokenCreatedWithOutdatedPolicies`)** on `az ad …`: an `az login` in another console doesn't help, because this process keeps the cached Graph token. To get your own object ID, decode the `oid` claim of the ARM token (`az account get-access-token`) instead of calling `az ad signed-in-user show`.
- **Grant data-plane roles for yourself at resource-group or subscription scope.** Storage Table Data Reader at management-group scope took 45+ minutes to take effect; at subscription scope it took a few minutes.
- **`ForEach-Object -Parallel -AsJob` with `Receive-Job -Keep`** gives the results so far without stopping the job. `Watch-DoctorJob` (`scripts/doctor-progress.ps1`) builds the minute-by-minute progress on this.
- **`Start-ThreadJob` runs 5 jobs by default and queues the rest as `NotStarted`.** Pass `-ThrottleLimit`, and wait on `NotStarted` and `Running`, not only `Running`.
- **A function that returns an empty array returns `$null`.** Return `, @(...)` when "none found" and "not checked" must differ.

### Known gaps (not automated yet)
- **Telemetry roles are not checked by the doctor.** Participants need Monitoring Reader, Monitoring Data Reader and Log Analytics Reader on `ai_appi-<platform appi>_*_managed`. Grant them by REST for new participants.
- **Partially provisioned labs:** repair them with `fix-lab-rerun.ps1` (about 115 labs were partial on 10 December 2026). It reruns the full `deploy-lab.ps1`, so it can't fix labs whose core is broken (see Core redeploy, AI Search). Structural fix, resuming at the failed step: #106.
- **Organizer data-plane access is granted by hand,** per event and per subscription, and has to be cleaned up afterwards. Structural fix, a read-only organizer group set at provisioning: #107.
- **Container Apps environment stuck in `Failed`:** a core rerun is rejected at preflight (`InvalidTemplateDeployment` on `Microsoft.App/managedEnvironments`). `az resource list` shows it as `Succeeded`; `az containerapp env show` shows the real `Failed` state. With approval, delete the environment (it holds no apps), then rerun. If the new one fails with `ManagedEnvironmentCapacityHeavyUsageError`, the region is out of ACA capacity. 0660 was the only lab in swedencentral (all others uksouth); the template places the environment in the lab's region, so the only options are to retry later or move the lab (#92 has the proposal for a fallback region).
- **Don't rerun the MicroHack global hook after the doctor has deployed the platform.** Its name suffix may differ (see Known causes).
