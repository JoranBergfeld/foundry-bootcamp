# Bootcamp doctor log

Record of every bootcamp-doctor action on a live event, newest first. Format: see `SKILL.md`, Ground rules.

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
