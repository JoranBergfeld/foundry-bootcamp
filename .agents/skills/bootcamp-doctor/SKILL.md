---
name: bootcamp-doctor
description: Find and fix what the MicroHack platform failed to deploy for a running Foundry bootcamp event, across all participant labs at once. Use when labs are broken, partially provisioned, or missing resources, connections or RBAC; when asked to "fix", "repair", "heal" or "doctor" the bootcamp or a lab; or when Lab 6's AI Gateway / AI platform (rg-ai-platform, ai-platform-models connection) is missing.
---

# Bootcamp doctor

Repairs a **live event** after the MicroHack platform under-delivered. Principle: *whatever the platform didn't deploy, the doctor deploys*, using the repository's own templates (idempotent, incremental), never by hand-crafting resources.

| Capability | Script | Fixes |
|---|---|---|
| Lab 6, AI Gateway | `scripts/fix-lab6-ai-platform.ps1` | Missing platform (`rg-ai-platform`: central Foundry, AI Gateway, telemetry); missing lab6 connections `ai-platform-models` / `ai-platform-learn`; missing gateway roles of each lab6 project identity; missing read-only roles of participants on the platform |
| Subscription Reader | `scripts/fix-subscription-reader.ps1` | Removes the direct subscription `Reader` that MicroHack grants participants on their lab subscription after `deploy-lab.ps1` has already removed it |

Later capabilities (lab3 evals toolbox, lab5 knowledge base, ...) are added as further `scripts/fix-*.ps1` with the same shape: detect, then `-Fix`, then tag the repaired resource groups `DoctorFixed=<lab>`.

## Ground rules

- **Detect before fixing.** Run without `-Fix` first and show the user the summary. `-Fix` creates billable resources (the platform's models and gateway) and touches every lab; confirm before running it.
- **Never delete** participant or platform resources. The doctor only adds resources and roles. The one exception: it removes direct access grants that the design forbids (see Subscription Reader).
- **Foundry bootcamp only.** The `traininglab-*` subscriptions also host the data bootcamp. Labs are identified as `rg-labuser-*` groups containing a `foundry-bootcamp-*` account.
- Code changes to this skill or the templates go through a PR with one reviewer (see `AGENTS.md`).

## Prerequisites

- PowerShell 7+, `az login` to the event tenant as an identity with Owner on the platform subscription and the lab subscriptions (management-group Owner works). Az PowerShell modules (`Az.Accounts`, `Az.Resources`) are installed; the doctor signs them in with the az CLI token, so `Connect-AzAccount` is not needed.
- `bicep.exe` on PATH or in `%USERPROFILE%\.azure\bin` (`az bicep install`).

## Lab 6: AI Gateway

```powershell
# 1. Detect (read-only, ~20 s for 340 labs)
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1

# 2. Fix everything (after the user confirms)
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -Fix

# Only some labs
.\.agents\skills\bootcamp-doctor\scripts\fix-lab6-ai-platform.ps1 -Fix -ResourceGroup rg-labuser-0075, rg-labuser-0149
```

It discovers everything itself: the event name and platform subscription from the `rg-ai-platform` tags, the labs and their lab6 project identities from Resource Graph, and the participants as the user Owner of each lab resource group. If no `rg-ai-platform` exists at all, pass `-PlatformSubscriptionId` (a subscription participants can't write to) and `-EventName` (the MicroHack event name).

### What `-Fix` does, and where it runs in parallel

1. **Platform** (only if deployment `ai-platform` hasn't succeeded): runs `labautomation/ai-platform/deploy-ai-platform.ps1` as a background job via `scripts/invoke-ai-platform-deploy.ps1`, which stands in for MicroHack's `Get-MhhGroupName`, `Get-MhhStableHash` and `Update-MhhToken`. It reuses an existing platform's name suffix. This is the long pole: roughly 15-40 minutes.
2. **As soon as `ai-platform` succeeds**, the doctor stops waiting. The job keeps configuring telemetry and tagging the platform `ready` in parallel while the doctor fixes the labs.
3. **Labs and viewers**: every missing piece becomes one ARM deployment, and all are submitted in parallel (`-ThrottleLimit`, default 24) over plain REST, with each template compiled once.
   - `ai-platform-connections` in each lab resource group.
   - `ai-platform-access` in each lab resource group. It writes the project identity's gateway roles into `rg-ai-platform`.
   - `ai-platform-viewers-doctor-*` in `rg-ai-platform`, one per 100 participants.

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

Per lab: `ResourceGroup`, `SubscriptionId`, `Account`, `Participants`, `ProjectPrincipalId`, `MissingConnections`, `ProjectRoles` (expected: aliases + tool servers in `ai-platform-catalog.json`, currently 3), and `ViewerRolesMissing` (participants with fewer than 6 viewer roles on the platform).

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