---
name: bootcamp-doctor
description: Find and fix what the MicroHack platform failed to deploy for a running Foundry bootcamp event, across all participant labs at once. Use when labs are broken, partially provisioned, or missing resources, connections or RBAC; when asked to "fix", "repair", "heal" or "doctor" the bootcamp or a lab; or when Lab 6's AI Gateway / AI platform (rg-ai-platform, ai-platform-models connection) is missing. Proposes an in-place fix for the running event and files a GitHub issue for the structural fix.
---

# Bootcamp doctor

Repairs a **live event** after the MicroHack platform under-delivered. Principle: *whatever the platform didn't deploy, the doctor deploys*, using the repository's own templates (idempotent, incremental), never by hand-crafting resources.

| Capability | Script | Fixes |
|---|---|---|
| Auth preflight (run first) | `scripts/preflight-auth.ps1` | Nothing; read-only. Proves ARM, Graph, Foundry, Search and Storage tokens work and prints the `az login --scope` command for any that don't |
| Capacity preflight (before an event) | `scripts/preflight-capacity.ps1` | Nothing; read-only. Per subscription and region (`-SubscriptionId` or `-ManagementGroup`, `-Region`): model quota vs `labsPerSubscription` × capacity from `lab-config.json`, AI Search and Container Apps environment quota, role assignments vs 4,000. Prints OK/AT-RISK, exits 1 on risk. ACA regional capacity (#92) is not queryable |
| A few labs, quick check | `scripts/check-lab.ps1` | Nothing; read-only. All detectors and the readiness validator for a few named labs (number, `labuser-NNNN` login or resource group), in parallel, in about a minute |
| All labs, check | `scripts/check-labs.ps1` | Nothing; read-only. Finds every gap between each lab and what `deploy-lab.ps1` provisions, on the control and data plane, so you know which `fix-*` to run or write |
| Lab 6, AI Gateway | `scripts/fix-lab6-ai-platform.ps1` | Missing platform (`rg-ai-platform`: central Foundry and its catalog models, AI Gateway, telemetry); missing lab6 connections `ai-platform-models` / `ai-platform-learn`; missing gateway roles of each lab6 project identity; missing read-only roles of participants on the platform |
| Core redeploy | `scripts/fix-core-redeploy.ps1` | Labs whose `bootcamp-core` deployment `Failed` or was `Canceled` (transient ARM errors: "empty or invalid content" on a project, AI Search ending `Failed`, internal errors, Container Apps capacity). Resubmits the template and parameters ARM recorded for that lab, incrementally. Does not rerun lab3/lab4/lab5 provisioning |
| AI Search replace | `scripts/fix-search-replace.ps1` | Labs whose `srch-*` ended in `provisioningState: failed` (a core resubmit hangs on it). Cancels core, deletes the service, creates `<name>r1`; then run `fix-lab-rerun.ps1`. **Deletes; needs approval** |
| Partial labs | `scripts/fix-lab-rerun.ps1` | Labs where core succeeded but the hook stopped before lab3, lab4 or lab5 (no evals toolbox, knowledge base, cost control or cost telemetry, and no credentials). Reruns `deploy-lab.ps1` per lab, a few at a time, and saves the credentials |
| MCP time image (#96) | `scripts/fix-mcp-image.ps1` | mcp-time `/healthz` unreachable, revision `ImagePullBackOff`: Docker Hub's anonymous pull limit (429) on `python:3.12.12-slim`, pulled again on every scale-from-zero. Detects in seconds (`at-risk` = Docker Hub image; `-ProbeHealth` for actually down). `-Fix` switches only the image to the MCR mirror `python:3.11-slim`, 10 at a time with progress, then re-detects. A core rerun reverts it, so rerun this afterwards |
| Subscription Reader | `scripts/fix-subscription-reader.ps1` | Removes the direct subscription `Reader` that MicroHack grants participants on their lab subscription after `deploy-lab.ps1` has already removed it |
| Status table | `scripts/status-table.ps1` | Nothing; read-only. Runs every detector across all labs in parallel and writes one ✅/❌ row per lab (`status.md`, `status.csv`), with ready counts per event. About 15 minutes for 376 labs |
| Readiness validation | `scripts/validate-labs.ps1` | Nothing; read-only. Runs the repo's `labautomation/validation/Test-AllLabs.ps1` (the strict readiness contract) for many labs in parallel, with progress each minute, per-lab JSON and `summary.json`. About 60 s per lab; 275 labs at throttle 12 take about 25 minutes. Use it for the final verdict, and `check-labs.ps1` for fast triage |
| Lab 5 call seed (#98) | `scripts/fix-support-calls-seed.ps1` | Empty `SupportCalls` table: the Function seeds lazily on its first MCP call, which provisioning skips. Detects in about 20 s for 275 labs (Table REST). `-Fix` makes one MCP `list_calls` call per lab (throttle 10, about 7 minutes for 275), re-reads the table and tags `DoctorFixed=support-calls-seed`. Only inserts. Run it after every `fix-lab-rerun.ps1`, because a rerun doesn't seed either |
| Project storage | `scripts/fix-project-storage.ps1` | Missing Storage Blob Data Contributor for project identities on the lab storage account; without it, portal File Search uploads fail |
| Participant telemetry (#81) | `scripts/fix-participant-telemetry.ps1` | Missing Monitoring Metrics Publisher for the participant on the lab's Application Insights; without it, saving portal trace annotations fails (401/403). **The rollout needs approval** |

Later capabilities (lab3 evals toolbox, lab5 knowledge base, ...) are added as further `scripts/fix-*.ps1` with the same shape: detect, then `-Fix`, then tag the repaired resource groups `DoctorFixed=<lab>`.

## Ground rules

- **Auth preflight first, every session.** Before any sweep, fix or subagent, run `scripts/preflight-auth.ps1`. It gets a token for each audience (ARM, Microsoft Graph, Foundry, Search, Storage) and makes one real call with it. If it exits 1, **stop and ask the user to run the `az login --scope …` command it prints**, then rerun the preflight. A Graph CAE (Continuous Access Evaluation) challenge or an expired token otherwise surfaces mid-run as false 401s or a stuck rerun, and costs far more time than one login. Subagents share this machine's az cache, so one preflight in the orchestrating session covers them. Long sweeps: rerun it if a token has under 20 minutes left (`-MinValidMinutes`).
- **Pick the fastest form of parallelism.**
  - Fleet-wide REST work (detect or grant across hundreds of labs): parallel workers inside one script (`ForEach-Object -Parallel`, moderate throttle).
  - Independent multi-step workstreams (one event's reruns, an investigation, filing issues): background subagents, with this session orchestrating.
  - Don't do both on the same labs.
- **Detect before fixing.** Run without `-Fix` first and show the user the summary. `-Fix` creates billable resources (the platform's models and gateway) and touches every lab; confirm before running it.
- **Never delete** participant or platform resources. The doctor only adds resources and roles. Two exceptions: it removes direct access grants that the design forbids (see Subscription Reader), and, with the user's OK, role assignments that a broader one already covers when a limit forces it (see Learnings).
- **Foundry bootcamp only.** The `traininglab-*` subscriptions also host the data bootcamp. Labs are identified as `rg-labuser-*` groups containing a `foundry-bootcamp-*` account.
- Code changes to this skill or the templates go through a PR with one reviewer (see `AGENTS.md`).
- **Every fault gets two tracks:** an in-place fix now, and a GitHub issue for the structural fix. See below.
- **Log every action in [`LOG.md`](LOG.md).** For each check, fix, or manual intervention, add an entry (newest first) as you go, not afterwards. Each entry has:
  - the date and time (local, with the offset), and who ran it
  - the resource groups involved (or `all labs`, with the count)
  - what was run, with the exact command and switches
  - the outcome: findings per resource group, what changed, the report path, and follow-ups such as a rerun or an issue
  
  Record read-only checks too. The log is a record, not code: commit and push it directly to `main` after each session.

## Two tracks per fault: save the event, then fix the cause

A doctor run rescues the session in progress; it doesn't stop the next event from breaking the same way. For every fault found, do both:

1. **In place (now, saves the workshop).** Propose the concrete repair for the running event: the `fix-*.ps1` command, its scope (labs, participants), what it changes, and whether it's billable. If no `fix-*` script covers the fault yet, propose a new one with the same shape (detect, then `-Fix`, then tag `DoctorFixed`). Run `-Fix` only after the user confirms.
2. **Structural (next event).** Make sure a GitHub issue exists for fixing the cause in the provisioning code (`labautomation/`: `foundry-core.bicep`, `deploy-lab.ps1`, the hooks, the AI platform), so a fresh deployment never needs the doctor for it.
   - **Search first:** `gh issue list --state all --search "<symptom keywords>"`, then `gh pr list --state all --search "<symptom keywords>"`, and `git log origin/main` for the area.
   - **Already fixed on `main`** (the event was deployed from an older commit): don't file anything. Tell the user which PR or commit fixed it.
   - **Open issue exists:** add a comment with this event's evidence instead of a duplicate.
   - **Otherwise:** create one (see `docs/agents/issue-tracker.md`) with label `needs-triage` and this body:

     ```markdown
     ## Symptom
     What participants saw (error text, portal step, lab).
     ## Impact
     Event, date, labs affected (n of N), found by `<script>`.
     ## Root cause
     Which provisioning step doesn't create or grant what, with file and line.
     ## In-place fix (applied / proposed)
     `<fix-*.ps1 command>`; tag `DoctorFixed=<value>`.
     ## Structural fix
     The change to `labautomation/` so deployments are correct from the start.
     ## Done when
     A fresh `deploy-lab.ps1` deployment has it, `check-labs.ps1` reports no finding, and a Pester test covers it.
     ```

   - **Cross-link:** name the issue in the `fix-*.ps1` header and in the capability table above. Where a tag value is specific to the fault, include the issue number, for example `annotations-81`.
   - **Closing:** the issue closes when the structural PR merges, not when the doctor has run.

End every doctor run with both tracks per fault, for example "fixed in place: 312 labs, `DoctorFixed=lab6`; structural: #NN (new) / #81 (existing) / already on `main` via #82".

## Recipe: from one broken lab to all labs fixed

Use this for every new fault. `scripts/fix-mcp-image.ps1` is the reference implementation.

1. **Identify on one lab.** Find the cause on a lab that shows the symptom (revision state, deployment operations, error code), not only the symptom. Prove the in-place fix on that lab before you script it.
2. **Make detection cheap.** Detect the cause from one Resource Graph query over all Foundry labs, which takes seconds. Classify each lab, for example `ok`, `at-risk`, `no-app`. Fall back to parallel ARM or data-plane calls only for what Resource Graph can't see, and make expensive probes (cold starts, data plane) a switch such as `-ProbeHealth`.
3. **Size the impact.** Run the detector on all labs and report **"affected N of total"**, with the first resource groups per class. Log it, and ask for approval before `-Fix` if it touches participant resources.
4. **Fix in parallel, with progress.**
   - Run the per-lab fix in `ForEach-Object -Parallel -AsJob`, 10 at a time by default. That's moderate: ARM and the event tenant stay responsive, and others are working too.
   - Follow it with `Watch-DoctorJob` from `scripts/doctor-progress.ps1`. Every 60 s it prints `[HH:mm] <fix>: done/total (pct), min; <outcome> <count>, ...` and writes the same as JSON to `<OutDir>\progress.json`.
   - Relay that line to the user each minute or so.
   - Each lab emits one result whose `Result` starts with its outcome (`fixed`, `skipped: …`, `error: …`).
   - **Don't race others:** skip labs with a deployment running, or one finished within the last few minutes. Check who is working with the Activity Log `caller`.
   - Verify each lab inside its worker (state and health). Tag it `DoctorFixed=<fault>`.
5. **Re-detect.** The script reruns the detector at the end; Resource Graph lags by a minute or two. The "after" count must show the fault fixed, except for skipped labs and their stated reasons. Rerun later for the skipped ones.
6. **Record.** Add a `LOG.md` entry with before and after counts and the report folder. Open a GitHub issue for the structural fix (two tracks per fault), and add a row to the capability table.

**az CLI from scripts:** pass KQL on one line. A multi-line argument makes `az.cmd` hang silently.

## Prerequisites

- PowerShell 7+, `az login` to the event tenant as an identity with Owner on the platform subscription and the lab subscriptions (management-group Owner works). Az PowerShell modules (`Az.Accounts`, `Az.Resources`) are installed; the doctor signs them in with the az CLI token, so `Connect-AzAccount` is not needed.
- `bicep.exe` on PATH or in `%USERPROFILE%\.azure\bin` (`az bicep install`).
- For `check-labs.ps1`'s Foundry checks (agents, datasets, toolboxes, evaluation rule): a Foundry data-plane role. Management-group Owner is control plane only and gets HTTP 403. Grant yourself `Foundry User` (`53ca6127-db72-4b80-b1b0-d745d6d5456d`) once at **every** event's management group; one grant doesn't cover the other events. If `az role assignment create` hits the Graph CAE challenge, PUT the assignment over ARM REST with the `oid` from your ARM token. It took effect within 5 minutes. Without it those checks are reported as unverified.
- For `validate-labs.ps1` and `fix-support-calls-seed.ps1`, you also need Search Index Data Reader, plus Storage Blob Data Reader and Storage Table Data Reader. **Grant the storage roles at subscription scope.** At management-group scope they still returned 403 after 45 minutes; at subscription or resource-group scope they work within about 2 minutes. A lab5-only rerun (`provision-lab5.ps1`) writes blobs and tables, so it needs the **Contributor** variants of both; with Reader it fails on a blob HEAD with 403.
- Record every grant you give yourself in `LOG.md`, so the organizers can remove them after the event.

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
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -Fix

# Only some labs
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -Fix -ResourceGroup rg-labuser-0075, rg-labuser-0149

# Several events visible: name this event's platform and lab subscriptions
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -Fix -PlatformSubscriptionId <sub> -LabSubscriptionId <sub1>, <sub2>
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
.\.agents\skills\bootcamp-doctor\scripts\fix-core-redeploy.ps1 -Fix   # resubmit failed ones (12 at a time), poll, tag DoctorFixed=core
```

**Why:** MicroHack runs `deploy-lab.ps1` once. If `bootcamp-core` fails on a transient ARM error, the lab is left without models, projects, policies or connections, and the hook stops before lab3, lab4 and lab5.

**How:** for each lab whose `bootcamp-core` is `Failed` or `Canceled`, the script reads the parameters from ARM (there are no secure parameters), exports the deployed template, and resubmits both under the same deployment name in Incremental mode. Labs that are still `Running` are skipped. Afterwards, rerun `check-labs.ps1` on those labs: the lab3/lab5 assets that the hook would have created next are still missing; repair them with `fix-lab-rerun.ps1`.

**AI Search stuck in `failed`:** a resubmit hangs on `Microsoft.Search/searchServices` for over an hour, with ARM retrying "An internal error has occurred". The service can't recover in place, and deleting it does not free its name: a new PUT returns `ServiceNameUnavailable` for at least 10 minutes. With the user's OK, run `fix-search-replace.ps1`, then `fix-lab-rerun.ps1` on the same labs (see below).

## AI Search replace

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-search-replace.ps1        # detect: failed srch-* in rg-labuser-*
.\.agents\skills\bootcamp-doctor\scripts\fix-search-replace.ps1 -Fix   # cancel core, delete, create <name>r1 (12 at a time)
.\.agents\skills\bootcamp-doctor\scripts\fix-lab-rerun.ps1 -Fix -ResourceGroup <the replaced labs>
```

For each lab, `-Fix` cancels a `Running` `bootcamp-core`, deletes the failed (empty) service, and creates a serverless replacement named `<old name>r1`. `deploy-lab.ps1` passes the single Search service in the group to the template as `searchServiceName`, so the rerun adopts the replacement.

**Run on 10 December 2026:** uksouth had recovered by then: a probe service succeeded in 20 seconds. `0383`: replace plus rerun took 20 minutes and ended at parity with `0509`.

## Partial labs: rerun deploy-lab.ps1

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-lab-rerun.ps1 -ResourceGroup rg-labuser-0509, rg-labuser-0510        # detect: subscription, region, participant
.\.agents\skills\bootcamp-doctor\scripts\fix-lab-rerun.ps1 -ResourceGroup rg-labuser-0509, rg-labuser-0510 -Fix   # rerun, 4 at a time, tag DoctorFixed=lab-rerun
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
.\.agents\skills\bootcamp-doctor\scripts\fix-subscription-reader.ps1 -Fix   # remove, tag, re-detect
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
.\.agents\skills\bootcamp-doctor\scripts\fix-project-storage.ps1 -Fix   # grant, tag DoctorFixed=project-storage
```

**Symptom:** uploading in the portal (Toolbox → File search → Upload files, lab 1 step 2b) fails with `ResourceMsiTokenDoesntHavePermissionsOnStorage`: "Foundry project MSI …/lab1 doesn't have appropriate permissions on the storage account st…".

**Why:** the portal stages uploads in the lab storage account using the project's own managed identity. Uploading through the API does not go through that account, so a test via the API succeeds and hides the problem. `foundry-core.bicep` used to grant Storage Blob Data Contributor only to the lab3 and lab5 project identities; it now grants it to every project.

**How:** the script grants the role to each project identity that lacks it, in parallel. It names each assignment the way bicep's `guid(storage.id, project.id, roleDefinitionId)` would, so a later template run finds the existing assignment instead of failing with `RoleAssignmentExists`.

**Run on 4 December 2026:** 1,795 grants across 359 labs in about 7 minutes.

## Participant telemetry (trace annotations, #81)

```powershell
.\.agents\skills\bootcamp-doctor\scripts\fix-participant-telemetry.ps1        # detect
.\.agents\skills\bootcamp-doctor\scripts\fix-participant-telemetry.ps1 -Fix   # grant role + enable local auth, tag DoctorFixed=annotations-81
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
- **Expected names come from one manifest.** `check-labs.ps1` and `Readiness.psm1` both read `labautomation/validation/lab-expectations.json` (#110). To add or rename an expected artifact, edit the manifest, not either script. `tests/provisioning/LabExpectations.Tests.ps1` checks it against `foundry-core.bicep` and the provisioning scripts.
- **Run the validator from the LF worktree** (`-ValidationRoot <lf worktree>\labautomation\validation`). From a CRLF checkout, lab3 `KB-BIL-003` reports "differs in size" (#100).
- **HTTP 401 `PermissionDenied` on a single-item GET is not a lab fault when the list call works.** With Foundry User, `GET …/datasets/<name>/versions/1` and `GET …/evaluationrules/<id>` returned 401, while `…/datasets` and `…/evaluationrules` listed both items (0520). Confirm with the list call before you call a dataset or rule missing.
- **Group validator failures by check plus the start of the detail, and print the lab list next to each.** Faults that hit every lab, partial labs (dozens of checks on the same ~15 labs), and transients (one lab each, "An error occurred while sending the request" or a cascading "property … cannot be found") separate at a glance.
- **A 401 spread across every event is your token, not the labs.** A 403 means a missing role; a 401 on labs that passed earlier means the token expired mid-run. `check-labs.ps1` now rechecks 401 labs with fresh tokens; for other scripts, rerun only the affected labs before reporting them.
- **"Ready" means every check, on every lab, in every event.** Report counts out of the full total (for example 375/376) from `status-table.ps1`, never from a sample or one event.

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
