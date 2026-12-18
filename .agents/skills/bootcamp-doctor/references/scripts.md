# Bootcamp doctor: scripts in depth

Moved from `SKILL.md`. The procedure lives in [`SKILL.md`](../SKILL.md); the fault catalog in [`scripts/faults.json`](../scripts/faults.json). `scripts/doctor.ps1` runs these scripts for you; this page is for when you run or change one directly. Paths are relative to the skill folder.

## Capability table (per script)

| Capability | Script | Fixes |
|---|---|---|
| Auth preflight (run first) | `scripts/preflight-auth.ps1` | Nothing; read-only. Proves ARM, Graph, Foundry, Search and Storage tokens work and prints the `az login --scope` command for any that don't |
| Organizer data roles | `scripts/grant-organizer-data-roles.ps1 -ManagementGroup <id>` | With approval, grant only at the selected event |
| Capacity preflight (before an event) | `scripts/preflight-capacity.ps1` | Nothing; read-only. Per subscription and region (`-SubscriptionId` or `-ManagementGroup`, `-Region`): model quota vs `labsPerSubscription` × capacity from `lab-config.json`, AI Search and Container Apps environment quota, role assignments vs 4,000. Prints OK/AT-RISK, exits 1 on risk. ACA regional capacity (#92) is not queryable |
| A few labs, quick check | `scripts/check-lab.ps1` | Nothing; read-only. All detectors and the readiness validator for a few named labs (number, `labuser-NNNN` login or resource group), in parallel, in about a minute |
| All labs, check | `scripts/check-labs.ps1` | Nothing; read-only. Finds every gap between each lab and what `deploy-lab.ps1` provisions, on the control and data plane, so you know which `fix-*` to run or write |
| Lab 3 dataset downloads | `scripts/test-lab3-dataset.ps1` | Read-only dataset metadata, Foundry-issued SAS downloads and answer-key checks; current caller only, not participant portal preview. See below |
| Lab 6, AI Gateway | `scripts/fix-lab6-ai-platform.ps1` | Missing platform (`rg-ai-platform`: central Foundry and its catalog models, AI Gateway, telemetry); missing lab6 connections `ai-platform-models` / `ai-platform-learn`; missing gateway roles of each lab6 project identity; missing read-only roles of participants on the platform |
| Core redeploy | `scripts/fix-core-redeploy.ps1` | Labs whose `bootcamp-core` deployment `Failed` or was `Canceled` (transient ARM errors: "empty or invalid content" on a project, AI Search ending `Failed`, internal errors, Container Apps capacity). Resubmits the template and parameters ARM recorded for that lab, incrementally. Does not rerun lab3/lab4/lab5 provisioning |
| AI Search failures | `scripts/fix-search-replace.ps1` | Detect failed Search services only |
| Partial labs | `scripts/fix-lab-rerun.ps1` | Labs where core succeeded but the hook stopped before lab3, lab4 or lab5 (no evals toolbox, knowledge base, cost control or cost telemetry, and no credentials). Reruns `deploy-lab.ps1` per lab, a few at a time, and saves the credentials |
| MCP time image (#96) | `scripts/fix-mcp-image.ps1` | mcp-time `/healthz` unreachable, revision `ImagePullBackOff`: Docker Hub's anonymous pull limit (429) on `python:3.12.12-slim`, pulled again on every scale-from-zero. Detects in seconds (`at-risk` = Docker Hub image; `-ProbeHealth` for actually down). `-Fix` switches only the image to the MCR mirror `python:3.11-slim`, 10 at a time with progress, then re-detects. A core rerun reverts it, so rerun this afterwards |
| Subscription Reader | `scripts/fix-subscription-reader.ps1` | Removes the direct subscription `Reader` that MicroHack grants participants on their lab subscription after `deploy-lab.ps1` has already removed it |
| Status table | `scripts/status-table.ps1` | Nothing; read-only. Runs every detector across all labs in parallel and writes one ✅/❌ row per lab (`status.md`, `status.csv`), with ready counts per event. About 15 minutes for 376 labs |
| Readiness validation | `scripts/validate-labs.ps1` | Nothing; read-only. Runs the repo's `labautomation/validation/Test-AllLabs.ps1` (the strict readiness contract) for many labs in parallel, with progress each minute, per-lab JSON and `summary.json`. About 60 s per lab; 275 labs at throttle 12 take about 25 minutes. Use it for the final verdict, and `check-labs.ps1` for fast triage |
| Lab 5 call seed (#98) | `scripts/fix-support-calls-seed.ps1` | Empty `SupportCalls` table: the Function seeds lazily on its first MCP call, which provisioning skips. Detects in about 20 s for 275 labs (Table REST). `-Fix` makes one MCP `list_calls` call per lab (throttle 10, about 7 minutes for 275), re-reads the table and tags `DoctorFixed=support-calls-seed`. Only inserts. Run it after every `fix-lab-rerun.ps1`, because a rerun doesn't seed either |
| Project storage | `scripts/fix-project-storage.ps1` | Missing Storage Blob Data Contributor for project identities on the lab storage account; without it, portal File Search uploads fail |
| Participant telemetry (#81) | `scripts/fix-participant-telemetry.ps1` | Missing Monitoring Metrics Publisher for the participant on the lab's Application Insights; without it, saving portal trace annotations fails (401/403). **The rollout needs approval** |

Later capabilities (lab3 evals toolbox, lab5 knowledge base, ...) are added as further `scripts/fix-*.ps1` with the same shape: detect, then `-Fix`, then tag the repaired resource groups `DoctorFixed=<lab>`.

## Lab 3: dataset preview fails with "Failed to fetch from blob"

Incident and remaining reproduction gap: [#131](https://github.com/JoranBergfeld/foundry-bootcamp/issues/131).
Run auth preflight first. From PowerShell 7 at the repository root:

```powershell
& .\.agents\skills\bootcamp-doctor\scripts\test-lab3-dataset.ps1 -ManagementGroup mh-lab-<event> |
    Export-Csv .\lab3-datasets.csv -NoTypeInformation
```

Omit `-ManagementGroup` to check all accessible, provisioned Foundry bootcamp labs,
or pass `-ResourceGroup rg-labuser-0637,rg-labuser-0435`. This is a standalone diagnostic,
not a `doctor.ps1` fault: it cannot yet reproduce the portal preview request.
It performs dataset GET, POST credentials (temporary SAS retrieval, no dataset writes)
and GET of each returned blob reference, comparing against the reviewed answer key.
SAS values and response bodies stay out of reports.

Interpret `DatasetAccess`: `affected` means missing/mismatched dataset data; `error`
means an HTTP/auth/transport failure, with `Stage` and `HttpStatus` locating it.
`ok` means only that the current az caller can fetch the correct data. These rows
retain `Status=skipped` and `PortalPreview=unverified`: an organizer cannot impersonate
participants or establish a portal-health verdict. Requested missing/ambiguous labs
stop the script; unprovisioned environments without a bootcamp account are not discovered.

For the preview 500, capture its exact request URL, response code/body, timestamp and
correlation ID from an affected participant's browser, redacting credentials. Compare
with a working participant before changing provisioning or access. Local
`labs\03-evaluate\lab.ps1 -Action CheckDataset` can validate/inspect the supplied file
while preview is unavailable; this does not establish that evaluation submission works.

## A few labs: quick check

```powershell
.\.agents\skills\bootcamp-doctor\scripts\check-lab.ps1 -Lab 480, labuser-0407@netherlands.microhack.cloud, rg-labuser-0486 `
    -ValidationRoot <LF worktree>\labautomation\validation
```

Use this for "check lab N" requests during a session. It accepts lab numbers, `labuser-NNNN` logins or resource groups. The console's `hacker-NNN` name is **not** the lab number, so ask for the login. In parallel thread jobs, it runs `check-labs.ps1 -Only`, the seed, mcp-image, subscription-reader and project-storage detectors, and `validate-labs.ps1`. It is read-only. 2 labs took 57 s. Use `-SkipValidation` to run only the detectors.

## All labs: status table

```powershell
.\.agents\skills\bootcamp-doctor\scripts\status-table.ps1                                   # all labs, ~15 minutes for 376
.\.agents\skills\bootcamp-doctor\scripts\status-table.ps1 -Only rg-labuser-0283,rg-labuser-0500
.\.agents\skills\bootcamp-doctor\scripts\status-table.ps1 -OutDir <earlier run> -FromOutDir  # rebuild the table, no Azure calls
```

Use this for "is everything ready?" or "show me a table". It runs `check-labs.ps1`, the mcp-image, seed, subscription-reader and project-storage detectors, and `fix-lab6-ai-platform.ps1` once per event, all as parallel thread jobs and all read-only. It writes `status.md` and `status.csv`: one row per lab, one column per check (Core, Search, Lab1–Lab6, MCP image, Seed, Sub Reader, Storage RBAC, Ready). ✅ means ok, ❌ an issue, and ⚠️ unverified. It finds events by itself: an event is the management group directly above its lab subscriptions, and that event's `rg-ai-platform` is in a subscription under the same group. Fix every ❌ with the matching `fix-*`, then rerun on just those labs with `-Only`.

## All labs: check

```powershell
.\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1                       # all labs, about 14 minutes for 376
.\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1 -Only rg-labuser-0084  # some labs
```

GET calls only, one parallel worker per lab (`-Throttle`, default 80). Labs that got HTTP 401 are swept a second time with fresh tokens at the end, because az can hand out a cached token that expires mid-sweep (62 false "unverified" labs on 11 December 2026). For each lab it checks:
- **Control plane:**
  - Resources and their provisioning state.
  - Every resource-group deployment that didn't succeed.
  - Model deployments and projects.
  - Connections per project.
  - Model policies, RAI policy and cost control.
  - Storage containers.
  - Function app state and the MCP container app's `/healthz`.
- **Search:** indexes, knowledge base, baseline document count, and indexer status.
- **Foundry:** agents per project, evaluation datasets, toolboxes, and the lab5 continuous evaluation rule.

It prints:
1. Every explicit finding, with the number of labs affected.
2. "Missing vs majority": any item that at least 90% of labs have but some lack. This catches drift the explicit checks don't know about.

The JSON report path is printed.

How to read the results:
- **Ignore, not lab problems:**
  - `Failure-Anomalies-Alert-Rule-Deployment-*` failures (`MissingSubscriptionRegistration` for `microsoft.alertsmanagement`).
  - `PolicyDeployment_*` failures, which come from tenant governance.
- **Still provisioning:** labs whose `bootcamp-core` deployment ran within the last hour. Recheck them later.
- **Where the hook stopped:** `deploy-lab.ps1` provisions lab3 evaluations, then lab4, then lab5, and throws on any missing output, which leaves no credentials. The first missing step tells you where it stopped. For example, `missing agent lab4-dev/support-agent-dev` together with no lab5 assets means it stopped in lab4.

## Lab 6: AI Gateway

```powershell
# 1. Detect (read-only, ~20 s for 340 labs)
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1

# 2. Fix everything (after the user confirms)
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -ManagementGroup <id> -Fix

# Only some labs
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -ManagementGroup <id> -Fix -ResourceGroup rg-labuser-0075, rg-labuser-0149

# Several events visible: name this event's platform and lab subscriptions
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -ManagementGroup <id> -Fix -PlatformSubscriptionId <sub> -LabSubscriptionId <sub1>, <sub2>
```

It discovers everything itself: the event name and platform subscription from the `rg-ai-platform` tags, the labs and their lab6 project identities from Resource Graph, and the participants as the user Owner of each lab resource group. If no `rg-ai-platform` exists at all, pass `-PlatformSubscriptionId` (a subscription participants can't write to) and `-EventName` (the MicroHack event name).

Lab resource groups carry no event tag. When more than one event has an `rg-ai-platform`, `-Fix` refuses to run until you pass `-LabSubscriptionId` (this event's lab subscriptions) or `-ResourceGroup`, so it never grants another event's participants access to this platform.

The platform is reused only when deployment `ai-platform` succeeded **and** the `rg-ai-platform` tag `ai-platform-state` (read from Resource Manager) is `ready` or `deploying`. Otherwise `-Fix` redeploys it, which re-checks that participants can't write to the platform subscription.

### What `-Fix` does, and where it runs in parallel

1. **Platform**: runs only if deployment `ai-platform` hasn't succeeded, or if a central model deployment differs from `ai-platform-catalog.json`. A model differs if it is missing, has the wrong model or version, isn't `GlobalStandard`, is below `minimumCapacity`, or hasn't succeeded; detection prints each model's actual state.

   The doctor runs `labautomation/ai-platform/deploy-ai-platform.ps1` as a background job via `scripts/invoke-ai-platform-deploy.ps1`, which stands in for MicroHack's `Get-MhhGroupName`, `Get-MhhStableHash` and `Update-MhhToken`. It reuses an existing platform's name suffix and existing model capacity. This is the long pole: roughly 15-40 minutes.
2. **As soon as `ai-platform` succeeds**, the doctor stops waiting. The job keeps configuring telemetry and tagging the platform `ready` in parallel while the doctor fixes the labs.
3. **Labs and viewers**: every missing piece becomes one ARM deployment, and all are submitted in parallel (`-ThrottleLimit`, default 24) over plain REST, with each template compiled once.
   - `ai-platform-connections` in each lab resource group.
   - `ai-platform-access` in each lab resource group. It writes the project identity's gateway roles into `rg-ai-platform`.
   - `ai-platform-viewers-doctor-*` in `rg-ai-platform`, one per 100 participants.
   - Gateway telemetry roles (Monitoring Reader, Monitoring Data Reader, Log Analytics Reader) on the Application Insights managed resource group, as direct role assignments: a deny assignment there blocks template deployments. Only checked on a reused platform; a redeploy grants them itself.

   The doctor then polls the deployments in parallel until they finish.
4. **Verify**: re-detects, prints before/after counts, and writes a JSON report (path printed). Resource Graph can lag role assignments by a few minutes, so rerun detection if roles still show missing right after a successful run.
5. **Tag**: every lab resource group that was repaired and is now healthy, plus `rg-ai-platform` when the doctor deployed or extended it, gets the tag `DoctorFixed=lab6`. The tag is comma-appended to any earlier fixes, for example `lab5,lab6`. Find the tagged groups with Resource Graph: `resourcecontainers | where tags.DoctorFixed contains 'lab6'`.
6. Prints the platform values (gateway URL, models endpoint, ...). MicroHack would normally publish these as participant credentials; share them with participants if the console doesn't.

Rerunning is always safe and only fills gaps.

### Known causes

- **The global hook ran but `rg-ai-platform` is empty, tagged `deploying`, and has several `ai-platform-viewer-role-*` subscription deployments.** `ai-platform.bicep` used to create six role assignments per participant in one template. Above about 130 participants this exceeded ARM's 800-resource limit, so preflight failed every time. Fixed by `ai-platform-viewers.bicep` (batched modules). The event needs this fix merged, or the doctor run from a branch that has it.
- **`ai-platform` Failed with `Conflict` "Failed to register resource provider 'Microsoft.Monitor'"** on `appi-ai-platform-*`. Seen on 5 of 6 platforms on 10 December 2026. Register it (`az provider register -n Microsoft.Monitor --subscription <platform>`), then run `-Fix` for that platform.
- **Several events, so which labs belong to which platform?** Lab resource groups carry no event tag. Use the `viewers` parameter of the platform's `ai-platform` deployment (the participant object IDs) and match it to each lab's participant (the `Participants` field in the detect report). Then run `-Fix -PlatformSubscriptionId <platform> -ResourceGroup <its labs>` once per platform.
- **`rejected` tag:** participants can write to the platform subscription. Pick another subscription with `-PlatformSubscriptionId`.
- **Different names after a MicroHack rerun:** MicroHack's real `Get-MhhStableHash` is not public, so a platform the doctor creates may use a different suffix than one the console creates. After the doctor has deployed the platform, don't rerun the global hook for that event.

### Report fields

Per lab: `ResourceGroup`, `SubscriptionId`, `Account`, `Participants`, `ProjectPrincipalId`, `MissingConnections`, `ProjectRoles` (expected: aliases + tool servers in `ai-platform-catalog.json`, currently 3), and `ViewerRolesMissing` (participants with fewer than 4 viewer roles on the platform: Reader on `rg-ai-platform`, Foundry Viewer, AI Gateway Developer, Log Analytics Reader).

## Core redeploy

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-core-redeploy.ps1        # detect: bootcamp-core state per lab
.\.agents\skills\bootcamp-doctor\scripts\fix-core-redeploy.ps1 -ManagementGroup <id> -Fix   # resubmit failed ones (12 at a time), poll, tag DoctorFixed=core
```

**Why:** MicroHack runs `deploy-lab.ps1` once. If `bootcamp-core` fails on a transient ARM error, the lab is left without models, projects, policies or connections, and the hook stops before lab3, lab4 and lab5.

**How:** for each lab whose `bootcamp-core` is `Failed` or `Canceled`, the script reads the parameters from ARM (there are no secure parameters), exports the deployed template, and resubmits both under the same deployment name in Incremental mode. Labs that are still `Running` are skipped. Afterwards, rerun `check-labs.ps1` on those labs: the lab3/lab5 assets that the hook would have created next are still missing; repair them with `fix-lab-rerun.ps1`.

## AI Search failures

`fix-search-replace.ps1 -ManagementGroup <id>` is detect-only. A failed service may still contain participant data. Do not delete it or infer recovery from its disappearance.

**Run on 10 December 2026:** uksouth had recovered by then: a probe service succeeded in 20 seconds. `0383`: replace plus rerun took 20 minutes and ended at parity with `0509`.

## Partial labs: rerun deploy-lab.ps1

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-lab-rerun.ps1 -ManagementGroup <id> -ResourceGroup rg-labuser-0509, rg-labuser-0510        # detect: subscription, region, participant
.\.agents\skills\bootcamp-doctor\scripts\fix-lab-rerun.ps1 -ManagementGroup <id> -ResourceGroup rg-labuser-0509, rg-labuser-0510 -Fix   # rerun, 4 at a time, tag DoctorFixed=lab-rerun
```

**Symptom:** `check-labs.ps1` reports missing `bootcamp-evals-toolbox`, `lab5-support-calls`, `bootcamp-cost-telemetry`, knowledge base or cost control, while `bootcamp-core` succeeded. The hook stopped after core, so no credentials were published either.

**How:** reruns `labautomation/deploy-lab.ps1 -DeploymentType resourcegroup` for each lab, from this checkout. Check first that `labautomation/` matches the event's branch.

**Run it from an LF checkout.** `provision-evals.ps1` compares the lab3 agent instructions byte for byte. A Windows checkout with `core.autocrlf=true` has CRLF, so every lab where lab3 already ran fails with "no compatible provisioning baseline", and new agents get CRLF instructions. Create the checkout with `git -c core.autocrlf=false worktree add --detach $env:TEMP\foundry-bootcamp-lf HEAD`. Don't set `core.autocrlf` in the worktree: worktrees share the repository config. The script refuses to run from CRLF unless `DOCTOR_ALLOW_CRLF=1`, which is only for labs whose lab3 agent was itself created from CRLF (the reruns from a Windows checkout on 10–11 December 2026; check `instructions` for `\r`).

The script is idempotent: core is redeployed incrementally, then lab3, lab4 and lab5 fill their gaps. Each lab runs in its own pwsh process:
- **Process-scoped Az context,** so parallel labs on different subscriptions don't overwrite each other.
- **`Get-AzAccessToken` aliased to the az CLI.** The provisioning scripts need data-plane tokens that an access-token `Connect-AzAccount` can't mint, and Az reconnects every 30 minutes.
- **A private azd config** with the extensions pinned in `azd-bootstrap.ps1`.

The core template grants the provisioner (you) the lab's data-plane roles, so no `Foundry User` is needed. The credentials MicroHack would have shown are saved to `<OutDir>\<rg>-credentials.json`; give them to the participant if the console shows none.

**Run on 10 December 2026:** `0509` took 14 minutes; a batch of 4 takes about 15–20 minutes.

## Subscription Reader

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-subscription-reader.ps1        # detect
.\.agents\skills\bootcamp-doctor\scripts\fix-subscription-reader.ps1 -ManagementGroup <id> -Fix   # remove, tag, re-detect
```

**Why:** the only direct grant participants should hold is Owner on their own lab resource group (`labautomation/README.md`, Participant RBAC). `deploy-lab.ps1` removes the participant's subscription `Reader` when the hook starts. MicroHack sometimes grants it again after the hook has run, so some labs end up with it and others don't.

**Scope:**
- Only Foundry participants: the user Owner of a `rg-labuser-*` resource group that holds a `foundry-bootcamp-*` account.
- Only `Reader` assigned at exactly `/subscriptions/{lab subscription}`. Assignments are listed from ARM rather than Resource Graph, because Resource Graph's `authorizationresources` lags behind.
- Each fixed resource group is tagged `DoctorFixed=subscription-reader`.
- Rerun it if MicroHack grants the role again.

## Project storage (File Search uploads)

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-project-storage.ps1        # detect
.\.agents\skills\bootcamp-doctor\scripts\fix-project-storage.ps1 -ManagementGroup <id> -Fix   # grant, tag DoctorFixed=project-storage
```

**Symptom:** uploading in the portal (Toolbox → File search → Upload files, lab 1 step 2b) fails with `ResourceMsiTokenDoesntHavePermissionsOnStorage`: "Foundry project MSI …/lab1 doesn't have appropriate permissions on the storage account st…".

**Why:** the portal stages uploads in the lab storage account using the project's own managed identity. Uploading through the API does not go through that account, so a test via the API succeeds and hides the problem. `foundry-core.bicep` used to grant Storage Blob Data Contributor only to the lab3 and lab5 project identities; it now grants it to every project.

**How:** the script grants the role to each project identity that lacks it, in parallel. It names each assignment the way bicep's `guid(storage.id, project.id, roleDefinitionId)` would, so a later template run finds the existing assignment instead of failing with `RoleAssignmentExists`.

**Run on 4 December 2026:** 1,795 grants across 359 labs in about 7 minutes.

## Participant telemetry (trace annotations, #81)

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-participant-telemetry.ps1        # detect
.\.agents\skills\bootcamp-doctor\scripts\fix-participant-telemetry.ps1 -ManagementGroup <id> -Fix   # grant role + enable local auth, tag DoctorFixed=annotations-81
```

**Symptom:** Tracing → trace → **Annotate** → save fails with 401 or 403.

**Why:** a portal annotation is a telemetry write (`gen_ai.evaluation.result`) into the project's Application Insights. It needs **both**, and the script checks and repairs both:
1. the participant's Entra token carries `Microsoft.Insights/Telemetry/Write` (Monitoring Metrics Publisher);
2. local auth is enabled on the component (`DisableLocalAuth: false`).

Since #82, `foundry-core.bicep` does both, so only events deployed from an older commit need this fix. Enabling local auth changes a security setting on every lab's Application Insights: get the user's explicit OK for it, as for the role rollout.
- Without a token: 401 "Authentication required".
- With a token but without the role: 403.

Participants' resource-group Owner role has no data actions. PR #82 adds the grant to `foundry-core.bicep`.

**How:** the participant is the User with Owner directly on `rg-labuser-*`. The script grants that user the role on `appi-<suffix>` and names the assignment like bicep's `guid(insights.id, participantId, roleDefinitionId)`, so PR #82's template finds it on a later run. Where `DisableLocalAuth` is `true`, it PUTs the component back with only its writable properties and `DisableLocalAuth: false`, keeping retention, ingestion and network settings.

**Status, 4 December 2026:**
- Only `rg-labuser-0115` is fixed (a hotfix); 359 labs are still missing the grant.
- **Don't run `-Fix` on all labs until @MathieuRietman approves #81/#82.**

