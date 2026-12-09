---
name: onboard-microhack-subscriptions
description: Onboard new Azure subscriptions into the MicroHack lab tenant by renaming them to traininglab-NN and moving them into the microhack-hub-dirty management group. Use when new (e.g. ME-MngEnvMCAP...) subscriptions appear in the lab tenant, when the subscription count is lower than expected in the hub, or when asked to onboard, rename or organize lab subscriptions.
---

# Onboard MicroHack subscriptions

Runs MicroHack Hub's own onboarding script against **one** tenant, so newly delivered subscriptions become `traininglab-NN` lab capacity.

## Source

`scripts/upstream/renameAndOrganizeSubscriptions.ps1` is a **verbatim, unmodified** copy of:

| Field | Value |
|---|---|
| Repository | `microsoft/microhack-hub` (private, Microsoft internal) |
| URL | <https://github.com/microsoft/microhack-hub/blob/main/scripts/renameAndOrganizeSubscriptions.ps1> |
| Commit | `4855dd0f5cd27fbfea7dd5302f1571cfbb10c8cf` (2026-11-16) |
| Git blob SHA | `009cffbdb2473c9050a66d6544c03f8284c9df2a` |

The wrapper refuses to run if the file's blob SHA drifts. `.gitattributes` marks it `-text` so line-ending conversion cannot change it. To re-sync after an upstream change (needs repo access):

```powershell
$f = '.agents/skills/onboard-microhack-subscriptions/scripts/upstream/renameAndOrganizeSubscriptions.ps1'
gh api repos/microsoft/microhack-hub/commits?path=scripts/renameAndOrganizeSubscriptions.ps1`&per_page=1 --jq '.[0].sha'
curl.exe -sS -H "Authorization: token $(gh auth token)" -H "Accept: application/vnd.github.raw" -o $f "https://api.github.com/repos/microsoft/microhack-hub/contents/scripts/renameAndOrganizeSubscriptions.ps1?ref=<commit>"
git hash-object $f
```

Then update the table above and `$upstreamBlobSha` in `scripts/Invoke-SubscriptionOnboarding.ps1`, and re-check the hazards below against the new version.

## What the upstream script does

1. Ensures exactly one subscription is named `management` (renames the first unnamed one and registers its resource providers if none exists).
2. Renames every other subscription not yet named `traininglab-*` to `traininglab-NN`, continuing from the highest existing number.
3. Creates management group `microhack-hub-dirty` if missing and moves `traininglab-*` subscriptions not already in it there (see the wrapper's guard below). MicroHack Hub takes it from there (cleans `dirty`, then marks it `available`).

## Why the wrapper

`scripts/Invoke-SubscriptionOnboarding.ps1` runs the upstream script unmodified, but intercepts its Az calls:

- **Pins the tenant.** Upstream calls `Get-AzSubscription` without `-TenantId`, which returns subscriptions from **every** tenant the account can see. Operator accounts typically see corp and other tenants too, and upstream would rename those to `traininglab-NN`. The wrapper pins `Get-AzSubscription` to `-TenantId` and sets the Az context to the tenant.
- **Never moves onboarded subscriptions.** Upstream moves every `traininglab-*` subscription that is not in `microhack-hub-dirty` into it, including ones in `microhack-hub-available`/`active` that may hold running labs. The wrapper only moves subscriptions that are not yet anywhere under `microhack-hub` (`-HubRootGroupName`). It fails closed: if that group cannot be read or does not exist, it refuses to run.
- **Dry run.** `-DryRun` stubs every mutating call (`Invoke-AzRest` rename, `New-AzManagementGroup*`, `Register-Az*`, context switches) with a log line and feeds planned names back into `Get-AzSubscription`, so the plan includes the management group moves. A `microhack-hub-dirty` group "created" in the dry run is simulated for upstream's follow-up lookup.
- **Fails fast** instead of upstream's interactive `Connect-AzAccount` or `Install-Module Az`.

Interceptors are installed as **aliases**: PowerShell resolves aliases before functions and cmdlets, and some Az commands are themselves aliases (`Invoke-AzRest` → `Invoke-AzRestMethod`), so a plain function shadow is silently bypassed. The wrapper imports Az first (so upstream's `Import-Module Az` cannot re-register aliases) and refuses to run unless `Get-Command` resolves every intercepted name to its interceptor. Keep that check when changing the wrapper.

Leave `-ManagementGroupId` empty: upstream's filter only reads that group's *direct* subscription children, and the hub nests subscriptions under `microhack-hub/*`, which breaks the numbering.

## Steps

### 1. Confirm the tenant and the gap

The lab tenant for this bootcamp is `6cfcaa71-12a2-4915-a3df-6a1493f4892d` (MngEnvMCAP975340). Ask the user if they mean a different one. Compare the live count with what is organized:

```powershell
$t = '6cfcaa71-12a2-4915-a3df-6a1493f4892d'
az rest --method get --url "https://management.azure.com/subscriptions?api-version=2022-12-01" --query "value[?tenantId=='$t'].displayName" -o tsv | Sort-Object
az account management-group show --name microhack-hub --expand --recurse -o json
```

`az account list` is a cached copy from the last `az login`. Use the ARM call (or `az account list --refresh`) for the live list. New subscriptions typically arrive as `ME-MngEnvMCAP<nnn>-<alias>-NN` directly under the Tenant Root Group.

Done when you can name the subscriptions that are not yet `traininglab-*` / in a `microhack-hub*` group.

### 2. Sign in Az PowerShell

The script uses the Az PowerShell module (`Install-Module Az -Scope CurrentUser` if missing), not the Azure CLI. The user signs in; do not handle credentials:

```powershell
Connect-AzAccount -Tenant $t
```

If Az PowerShell has no valid token but the Azure CLI is signed in to the tenant, reuse the CLI token for a non-interactive session (run the wrapper in the same `pwsh` process):

```powershell
$env:MH_TOK = az account get-access-token --tenant $t --query accessToken -o tsv
pwsh -NoProfile -Command "Connect-AzAccount -AccessToken `$env:MH_TOK -AccountId <upn> -Tenant $t -Scope Process | Out-Null; & .agents/skills/onboard-microhack-subscriptions/scripts/Invoke-SubscriptionOnboarding.ps1 -TenantId $t -DryRun"
```

The account needs Owner (or `Microsoft.Subscription/rename` rights) on the new subscriptions, and rights to write management groups and move subscriptions (Management Group Contributor on the target group and the source parent).

### 3. Dry run

```powershell
pwsh -NoProfile -File .agents/skills/onboard-microhack-subscriptions/scripts/Invoke-SubscriptionOnboarding.ps1 -TenantId $t -DryRun
```

`Import-Module Az` makes each run take ~5 minutes. Show the user the planned renames and moves. Done when every planned rename is a subscription in the target tenant, the numbering continues from the current highest `traininglab-NN`, and the moves list only the new subscriptions (the others show as "skip move").

### 4. Run it

After the user confirms the plan, run the same command without `-DryRun`.

### 5. Verify

Re-run the step 1 checks. Done when every subscription in the tenant is `management` or `traininglab-NN` with unique numbers, and every new `traininglab-*` sits in `microhack-hub-dirty` (or has already moved on to `microhack-hub-available`). If renames succeeded but some moves are missing (rename propagation lag), re-run step 4: it is idempotent.

Report the renamed subscriptions (old name → new name, ID) and their management group.

## Learnings (first run, 2026-12-09: 20 subscriptions → `traininglab-51..70`)

- **Misleading upstream log.** Upstream prints `Registering Resource Providers for` and `Adding subscription '<name>' to ... dirty` for *every* `traininglab-*` subscription before calling the move. The wrapper's `[wrapper] skip move` lines and the final summary are the truth. `Registering Resource Providers` for `traininglab-*` is only a log line upstream; providers are registered for `management` only.
- **Renames are immediate; moves are separate.** A rename makes a subscription look onboarded while it still sits under the Tenant Root Group. Always check management group placement, not just names.
- **Slow steps.** `Import-Module Az` ~5 min; `Get-AzManagementGroup -Expand -Recurse` and `az account management-group show --expand --recurse` take minutes. A full run took ~12 min. Redirect output to a log file (`*> run.log`) and read it, since piping through `Select-Object -Last` hides progress until the end.
- **`az rest` with `$expand` from PowerShell** breaks (`az` is a `.cmd`, so `&` in the URL splits the command). Use `az account management-group show --expand` instead.
- **Verification:** expect `available` + `active` + `dirty` + `management` to equal the tenant's live subscription count, with zero subscriptions directly under the Tenant Root Group.
