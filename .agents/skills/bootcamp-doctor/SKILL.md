---
name: bootcamp-doctor
description: Find and fix what the MicroHack platform failed to deploy for a running Foundry bootcamp event, across all participant labs at once. Use when labs are broken, partially provisioned, or missing resources, connections or RBAC; when asked to "fix", "repair", "heal" or "doctor" the bootcamp or a lab; or when Lab 6's AI Gateway / AI platform (rg-ai-platform, ai-platform-models connection) is missing. Proposes an in-place fix for the running event and files a GitHub issue for the structural fix.
---

# Bootcamp doctor

Repairs a **live event** after the MicroHack platform under-delivered. Principle: *whatever the platform didn't deploy, the doctor deploys*, using the repository's own templates (idempotent, incremental), never by hand-crafting resources.

| Capability | Script | Fixes |
|---|---|---|
| All labs, check | `scripts/check-labs.ps1` | Nothing; read-only. Finds every gap between each lab and what `deploy-lab.ps1` provisions, on the control and data plane, so you know which `fix-*` to run or write |
| Lab 6, AI Gateway | `scripts/fix-lab6-ai-platform.ps1` | Missing platform (`rg-ai-platform`: central Foundry and its catalog models, AI Gateway, telemetry); missing lab6 connections `ai-platform-models` / `ai-platform-learn`; missing gateway roles of each lab6 project identity; missing read-only roles of participants on the platform |
| Subscription Reader | `scripts/fix-subscription-reader.ps1` | Removes the direct subscription `Reader` that MicroHack grants participants on their lab subscription after `deploy-lab.ps1` has already removed it |
| Project storage | `scripts/fix-project-storage.ps1` | Missing Storage Blob Data Contributor for project identities on the lab storage account; without it, portal File Search uploads fail |
| Participant telemetry (#81) | `scripts/fix-participant-telemetry.ps1` | Missing Monitoring Metrics Publisher for the participant on the lab's Application Insights; without it, saving portal trace annotations fails (401/403). **The rollout needs approval** |

Later capabilities (lab3 evals toolbox, lab5 knowledge base, ...) are added as further `scripts/fix-*.ps1` with the same shape: detect, then `-Fix`, then tag the repaired resource groups `DoctorFixed=<lab>`.

## Ground rules

- **Detect before fixing.** Run without `-Fix` first and show the user the summary. `-Fix` creates billable resources (the platform's models and gateway) and touches every lab; confirm before running it.
- **Never delete** participant or platform resources. The doctor only adds resources and roles. Two exceptions: it removes direct access grants that the design forbids (see Subscription Reader), and, with the user's OK, role assignments that a broader one already covers when a limit forces it (see Learnings).
- **Foundry bootcamp only.** The `traininglab-*` subscriptions also host the data bootcamp. Labs are identified as `rg-labuser-*` groups containing a `foundry-bootcamp-*` account.
- Code changes to this skill or the templates go through a PR with one reviewer (see `AGENTS.md`).
- **Every fault gets two tracks:** an in-place fix now, and a GitHub issue for the structural fix. See below.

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

## Prerequisites

- PowerShell 7+, `az login` to the event tenant as an identity with Owner on the platform subscription and the lab subscriptions (management-group Owner works). Az PowerShell modules (`Az.Accounts`, `Az.Resources`) are installed; the doctor signs them in with the az CLI token, so `Connect-AzAccount` is not needed.
- `bicep.exe` on PATH or in `%USERPROFILE%\.azure\bin` (`az bicep install`).
- For `check-labs.ps1`'s Foundry checks (agents, datasets, toolboxes, evaluation rule): a Foundry data-plane role. Management-group Owner is control plane only and gets HTTP 403. Grant yourself `Foundry User` (`53ca6127-db72-4b80-b1b0-d745d6d5456d`) once, at the management group that holds the Foundry lab subscriptions. Without it those checks are reported as unverified.

## All labs: check

```powershell
.\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1                       # all labs, about 4 minutes for 350
.\.agents\skills\bootcamp-doctor\scripts\check-labs.ps1 -Only rg-labuser-0084  # some labs
```

GET calls only, one parallel worker per lab (`-Throttle`, default 80). For each lab it checks:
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
- **Where the hook stopped:** `deploy-lab.ps1` provisions lab3 evaluations, then lab4, then lab5, and throws on any missing output, which leaves no credentials. The first missing step tells you where it stopped. For example, `missing agent lab4-dev/demo-agent-dev` together with no lab5 assets means it stopped in lab4.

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
- **`rejected` tag:** participants can write to the platform subscription. Pick another subscription with `-PlatformSubscriptionId`.
- **Different names after a MicroHack rerun:** MicroHack's real `Get-MhhStableHash` is not public, so a platform the doctor creates may use a different suffix than one the console creates. After the doctor has deployed the platform, don't rerun the global hook for that event.

### Report fields

Per lab: `ResourceGroup`, `SubscriptionId`, `Account`, `Participants`, `ProjectPrincipalId`, `MissingConnections`, `ProjectRoles` (expected: aliases + tool servers in `ai-platform-catalog.json`, currently 3), and `ViewerRolesMissing` (participants with fewer than 4 viewer roles on the platform: Reader on `rg-ai-platform`, Foundry Viewer, AI Gateway Developer, Log Analytics Reader).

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

## Hub egress: SNAT exhaustion and NAT gateway (#120)

```powershell
.\.agents\skills\bootcamp-doctor\scripts\hub-egress-report.ps1 -Hours 24   # read-only: SNAT failures, ports per node
.\.agents\skills\bootcamp-doctor\scripts\hub-nat-gateway-up.ps1 -WhatIf    # plan; drop -WhatIf to apply (asks to confirm)
.\.agents\skills\bootcamp-doctor\scripts\hub-nat-gateway-down.ps1 -WhatIf  # rollback plan; drop -WhatIf to apply
```

**Symptom:** labs fail intermittently while many provision in parallel. The errors are connection failures and timeouts from `az`, `azd` or PowerShell, not ARM errors.

**Why:** the MicroHack console runs provisioning jobs on the hub AKS cluster (`microhack-hub-neth-aks-cluster`, subscription `management`, tenant NL Microhack). Its outbound traffic goes through the AKS load balancer with one public IP, which gives each node a fixed 1,024 TCP SNAT ports. The job runner pins one user node. In Azure Monitor (LB `kubernetes` in the `MC_` group), every failure burst (3, 10 and 11 December, 43k failed connections) matches that node at 1,024/1,024 `UsedSnatPorts`.

**Fix:** a user-assigned NAT gateway on `system-subnet` and `user-subnet` (`outboundType=userAssignedNATGateway`). It has 64,512 ports per public IP, shared by all nodes, and needs no script changes. It costs about €60/month: the fixed charge plus about 500 GB/month of measured egress. Upstream fix requested in microsoft/microhack-hub#161; if that lands, these scripts are no longer needed.

**Up** (`hub-nat-gateway-up.ps1`), in this order:
1. It records the baseline in a JSON file in `%TEMP%\hub-nat-gateway\` and in the NAT gateway's `baseline-*` tags.
2. It creates the public IP and NAT gateway.
3. It adds `<nat-ip>/32` to the API server's authorized IP ranges, keeping the current ranges, then waits for the change to propagate (`-PropagationSeconds`, default 150; Microsoft documents up to 2 minutes). AKS allows only the load balancer's own IP automatically; a NAT gateway's IP has to be added, or the nodes lose the API server.
4. It attaches the subnets; outbound traffic moves here.
5. It switches the outbound type.
6. It verifies that every node is Ready, using `az aks command invoke` (`kubectl get nodes`).

Rerunning skips the finished steps. A rerun refuses to change the public IPs of a NAT gateway that already carries traffic. A rerun also repairs a half-reverted state: `outboundType` still `userAssignedNATGateway`, but the subnets detached or the NAT IP gone from the authorized ranges.

**Down** (`hub-nat-gateway-down.ps1`), in this order:
1. It switches back to `loadBalancer` with the recorded managed IP count. The NAT gateway stays attached, so outbound traffic keeps flowing.
2. It detaches the subnets.
3. It removes the NAT IP's `/32` from the authorized ranges and keeps everything else, including entries a hub redeploy added.
4. It deletes the NAT gateway and its public IP, unless you pass `-KeepNatGateway`.
5. It verifies, including that every node is Ready.

It only touches a NAT gateway tagged `managed-by=bootcamp-doctor` that serves no subnet outside the cluster.

The restored egress IP is new; nothing in the tenant allowlists the old one, `172.130.185.113`. Without the NAT gateway's tags, pass `-ManagedOutboundIpCount 1 -AuthorizedIpRanges 4.182.148.0/24`.

**Both directions** drop existing outbound connections once, so run them when no lab is provisioning. Both refuse to start while an AKS operation runs. If an `aks update` left the cluster `Failed`, check `az aks operation show-latest`, fix the cause, and rerun either script with `-RecoverFromFailed`.

**Hub redeploys:** upstream CD (`cd.yml` → `deploy.ps1` → `infra/aks/main.bicep`, Ring 2, approved by hand) reapplies the VNet and AKS Bicep, which doesn't know about the NAT gateway. It rewrites the inline subnets (detaching the NAT gateway), omits `outboundType`, and overwrites the authorized ranges. Expect a revert to `loadBalancer`, or a half-reverted cluster with no egress. After any `neth` deploy, run the report. Then either rerun up (it repairs the half-reverted state) or run down. The NAT gateway and its public IP survive the redeploy, which is incremental, and keep costing money until you run up or down. microsoft/microhack-hub#161 removes this.

## Learnings (December 2026 event, ~355 labs)

### Who is who
- **Foundry participant:** the user Owner of a `rg-labuser-NNNN` group that holds a `foundry-bootcamp-*` account. The group number is the user number (`labuser-NNNN@<tenant>`).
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
- **Plain ARM REST in `ForEach-Object -Parallel`, using the az CLI token, for everything bulk.** For example, 676 lab deployments, 767 role grants, and 1,044 deletions each took a few minutes.
- **Az cmdlets are slow at this scale.** `deploy-ai-platform.ps1` grants the telemetry roles one at a time with `New-AzRoleAssignment` (about 10 per minute), which blocks the `ready` tag for over an hour. When it hangs, grant the roles in parallel over REST, stop the job, and set the `rg-ai-platform` tags `ai-platform-state=ready` and `ai-platform-telemetry=enabled` yourself.
- **The platform deployment takes about 16 minutes** (swedencentral). Labs can be fixed as soon as deployment `ai-platform` succeeds.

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
- **Runspaces and `pwsh -File` children** don't inherit functions or tokens. Pass the REST helper as a string (`$using:invokeArmText`) and the token via `$using:`.
- **The KQL word `missing` is reserved.** Don't use it as a column name.
- **`az rest --url` with `&` in the query string breaks on Windows.** `az.cmd` splits the URL at `&` ("'metricnames' is not recognized"). Use `Invoke-RestMethod` with an `az account get-access-token` token instead (see `hub-egress-report.ps1`).
- **`ForEach-Object <MemberName>` obeys `-WhatIf`.** In a script with `SupportsShouldProcess`, `-WhatIf` makes it output nothing. Use `ForEach-Object { $_.x }` or `$list.x`.

### Known gaps (not automated yet)
- **Telemetry roles are not checked by the doctor.** Participants need Monitoring Reader, Monitoring Data Reader and Log Analytics Reader on `ai_appi-<platform appi>_*_managed`. Grant them by REST for new participants.
- **Partially provisioned labs are not repaired.** `rg-labuser-0075`, `0149` and `0210` are missing their lab3 and lab5 assets. `check-labs.ps1` finds them; no `fix-*` exists yet.
- **Don't rerun the MicroHack global hook after the doctor has deployed the platform.** Its name suffix may differ (see Known causes).