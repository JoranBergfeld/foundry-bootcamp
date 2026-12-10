# Bootcamp doctor log

Record of every bootcamp-doctor action on a live event, newest first. Format: see `SKILL.md`, Ground rules.

## 2026-12-10 23:00 +01:00: outcome of the full sweep; partial labs in 0500–0610 rerun

- **By:** @jochenvw (asked: focus on 0500–0610 now; Joran may be fixing the AI Search labs)
- **Resource groups:** lab6: the 274 labs of traininglab-52, -48 and -27; rerun: `0509`–`0512`, `0534`–`0536`, `0544`, `0551`
- **Run:**
  - Lab6 platforms: all three `deploy-ai-platform.ps1` jobs failed after `ai-platform` succeeded. The az token injected into Az PowerShell expired (`ExpiredAuthenticationToken`) while the job granted telemetry roles one by one, so `ai-platform-state` stayed `deploying`. Set `ai-platform-state=ready` and `ai-platform-telemetry=enabled` on each `rg-ai-platform` by hand, then reran `fix-lab6-ai-platform.ps1 -Fix -PlatformSubscriptionId <sub> -ResourceGroup <its labs>` to grant the missing telemetry roles over REST: traininglab-52 32, -27 222, -48 0.
  - Recheck of 0500–0610: `check-labs.ps1 -Only <111 groups> -Throttle 24`.
  - New `fix-lab-rerun.ps1 -Fix`: reruns `deploy-lab.ps1` per lab in its own pwsh process (Az context scoped to the process, `Get-AzAccessToken` backed by the az CLI, pinned azd extensions) and saves the credentials the console never got. Trial on `0509`, then the other 8 at `-ThrottleLimit 4`.
- **Outcome:**
  - Lab6: traininglab-52 74/74, -48 100/100, -27 100/100 healthy (connections, project gateway roles, viewer roles, telemetry roles).
  - 0500–0610 recheck: lab6, core and storage all good on 111/111. 9 labs partial, listed above (`0551` only lacked `bootcamp-cost-telemetry`).
  - `0509`: rerun Succeeded in 14 minutes, 56 credentials saved (`%TEMP%\doctor-rerun-0509`), tagged `DoctorFixed=lab-rerun`.
  - `fix-core-redeploy.ps1`: 1/34 fixed (`0649`). The 33 others are stuck on AI Search (`provisioningState: failed`, ARM retries return "An internal error has occurred"). All are outside 0500–0610 and left to Joran. Fix: cancel the deployment, delete the failed (empty) search service, then `fix-lab-rerun.ps1`; needs approval.
- **Follow-up:**
  - Results of the 8-lab rerun.
  - `0658`–`0660`: delete the failed Container Apps environment and rerun (approved).
  - Remove cross-event viewer roles on traininglab-48 and -27 (approved; caused by the old viewer-scope bug).
  - Lab6 for traininglab-53 and -51.

## 2026-12-10 21:26 +01:00: full sweep of all Foundry labs before the hackathon, prioritizing 0500–0610

- **By:** @jochenvw (asked: check all labs, prioritize 0500–0610, fix)
- **Resource groups:** all 378 Foundry labs (`rg-labuser-0283`…`0660`) in 40 subscriptions; priority range 0500–0610 = 111 labs in 13 subscriptions
- **Run (read-only, side by side):** `check-labs.ps1 -Throttle 24`, `fix-lab6-ai-platform.ps1`, `fix-project-storage.ps1`, `fix-subscription-reader.ps1`, `fix-participant-telemetry.ps1` (all labs, about 10 minutes); then the same with `-Only`/`-ResourceGroup` for 0500–0610 (about 4 minutes)
- **Findings (all 378 labs):**
  - Lab 6 connections missing in 277 labs. Cause: 4 of the 6 events' platforms (`rg-ai-platform` in traininglab-52, -48, -27, -53, -51) have `ai-platform` Failed: `Microsoft.Monitor` was not registered on the platform subscription. Platform→labs, from the deployment's `viewers` parameter: traininglab-52 = 74 labs (0569–0657), -48 = 100 labs (0286–0568), -27 = 100 labs (0283–0545), -53 = `0660`, -51 = `0658`, `0659`. traininglab-22 (99 labs) is `ready`, but 834 participant×role telemetry viewer roles are missing on its Application Insights managed resource group.
  - `bootcamp-core` Failed/Canceled in 38 labs, including `0533` and `0536` in the priority range; 8 still Running. Causes: AI Search ended `Failed`, "empty or invalid content" on a project, internal error, `FailedIdentityOperation` (`0649`), and Container Apps capacity (`0658`–`0660`).
  - lab3/lab5 assets missing in about 115 labs (`deploy-lab.ps1` stopped after core): `bootcamp-evals-toolbox`, `lab5-support-calls`, knowledge base, cost control.
  - Direct subscription Reader for 28 participants (`0630`–`0657`).
  - Storage Blob Data Contributor missing for 2 project identities (`0533`/lab6, `0536`/lab4-prod).
  - Participant telemetry (#81): 0 missing.
- **Changed:**
  - `0533`, `0536`: resubmitted `bootcamp-core` (exported template and original parameters) → Succeeded.
  - `0533`, `0536`: `fix-project-storage.ps1 -Fix` → 2 grants, tagged `DoctorFixed=project-storage`.
  - 28 labs `0630`–`0657`: `fix-subscription-reader.ps1 -Fix` → 28 removed, 0 left, tagged `DoctorFixed=subscription-reader`.
  - Registered `Microsoft.Monitor` and `Microsoft.AlertsManagement` on platform subscriptions traininglab-52, -48, -53, -27, -51.
  - New `fix-core-redeploy.ps1 -Fix -ThrottleLimit 12`: 34 labs resubmitted. `0658`, `0659`, `0660` were rejected at preflight because their Container Apps environment is stuck in `Failed`, which needs a delete (awaiting approval).
  - `fix-lab6-ai-platform.ps1 -Fix -PlatformSubscriptionId <sub> -ResourceGroup <its labs> -ThrottleLimit 12`, run concurrently for traininglab-52, -48 and -27 (all labs in 0500–0610 first).
- **Outcome:** see the entry above (23:00).

## 2026-12-10 21:22 +01:00: spot check of 10 random labs (read-only)

- **By:** @jochenvw
- **Resource groups:** `rg-labuser-0329`, `0402`, `0406`, `0431`, `0487`, `0502`, `0509`, `0561`, `0593`, `0635` (picked at random from 378 Foundry labs)
- **Run:** `scripts/check-labs.ps1 -Only <the 10 groups>`; checked the `rg-ai-platform` tags and the deployment history of `0431` and `0509`
- **Outcome:**
  - `bootcamp-core` succeeded in all 10.
  - All 10 are missing the lab6 connections `ai-platform-models` and `ai-platform-learn`. There are 6 `rg-ai-platform` groups: one `ready` (`DoctorFixed=lab6`) and five `deploying`.
  - `0431` and `0509` are missing their lab3 and lab5 assets: the `bootcamp-evals-toolbox` and `lab5-support-calls` connections, the knowledge base, and the `bootcamp-project-monthly-15usd` cost control. Their `bootcamp-core` ran 3–5 hours earlier, so they are not still provisioning. The hook stopped at or before lab3.
  - Ignored: `Failure-Anomalies-Alert-Rule-Deployment` failure (`MissingSubscriptionRegistration`) in `0635`; missing `PolicyDeployment_*` in `0329`.
  - Unverified: agents, datasets and toolboxes (Foundry data plane 403; no `Foundry User` role).
- **Changed:** nothing.
- **Follow-up:** run `fix-lab6-ai-platform.ps1` (detect) to find this event's platform; repair of partial labs (`0431`, `0509`) still has no `fix-*` script.
