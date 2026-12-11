# Bootcamp doctor log

## 2026-12-11 (+01:00)

- **Who:** Copilot orchestrator, four read-only check agents (one per event).
  **Scope:** All four events, 375 labs (Event 1: 100, Event 2: 100, Event 3: 100, Event 4: 75).
  **Action:** Read-only per-lab check of every lab stage, plus `fix-lab6-ai-platform.ps1` in detect mode. No writes.
  **Outcome (~11:20 CET):** Labs 1–4 ready 375/375; Lab 6 ready 375/375; Lab 5 complete 369/375. The six Lab 5 gaps are all in Event 1:
  - 0553 and 0395: missing the Copilot and hosted agents, the hosted toolbox, and the evaluation rule.
  - 0580: missing all three Lab 5 agents, the hosted toolbox, and the evaluation rule.
  - 0574, 0387, 0393: missing only the evaluation rule.

  The Event 3 and Event 4 `rg-ai-platform` tags carry a MicroHack ID (`gmhh-…`) instead of the event name, so the Lab 6 doctor needs `-PlatformSubscriptionId` (Event 3: traininglab-27; Event 4: traininglab-52).
  **Evidence:** `files\check-event1\` to `files\check-event4\`.
  **Follow-up:** Event 1's Lab 5 gaps are owned by the colleague handling Event 1.

- **Who:** Copilot orchestrator with Event 4 repair agents.
  **Scope:** Event 4 `rg-labuser-0620`–`rg-labuser-0632`.
  **Action:** Reran only the Lab 3 stage from an LF copy of the frozen snapshot. Read-only check of participant Search RBAC.
  **Outcome:** Labs 1–4 ready on all 13; with the other 62, Event 4 is 75/75 ready for Labs 1–4 (~11:10 CET). The Lab 3 failures came from the worktree's CRLF `provision-evals.ps1` (`core.autocrlf=true`), not from the live agents. Existing agent v1 was reused; no agent versions, RBAC or Search were changed. Participants hold Search Service Contributor and Search Index Data Contributor on all 13; the earlier query 403 affected only the operator account.
  **Evidence:** `files\event4-0623\`, `files\event4-0630\`, `files\event4\run-20261211\logs\`, `files\event4-searchaccess\search-access.json`.
  **Follow-up:** Never run the hook from a CRLF checkout. Lab 5 is open on 0636 (azd credential) and unverified on 0620–0624 and 0630–0632. Event 3 Lab 5 gaps: 0347, 0351, 0358, 0456, 0458–0460.

- **Who:** Event 3 slice 5 repair agent and a cooperating operator.
  **Scope:** Eleven labs on traininglab-27 and traininglab-38.
  **Action:** Reran the incremental hook and verified readiness; added equivalent LF agent versions in eight labs where CRLF prevented reruns.
  **Outcome:** 11/11 verified. Serverless Search was unchanged, all baselines held 100,000 documents, and credentials were captured locally. No resources were deleted.
  **Evidence:** `files\event3-5\final-report.json` and per-lab `*-after-checks.json`.

- **Who:** Event 2 repair agents and a cooperating operator.
  **Scope:** Event 2 failed deployment cohort, 15 labs.
  **Outcome:** At 07:34 CET, all 15 had passed Azure readiness checks, including serverless Search, 100,000 baseline documents per lab, Labs 3–5, and both Lab 6 connections. With the 85 labs previously verified, Event 2 was 100/100 ready across 10 subscriptions. Credentials were captured locally for the 15 repaired labs; MicroHack publication was not independently verified.
  **Evidence:** `files\event2-A\final-recovery-report.json` and `files\event2-b\final-summary.json`.

- **Who:** Copilot orchestrator.
  **Scope:** Event 4 `rg-labuser-0636` (validation cohort); the other 61 labs in the cohort passed readiness, while the 13 Search-assigned labs were excluded.
  **Action:** Requested a scoped repair of the missing Lab 4/Lab 5 assets using the existing private event configuration and stage-resume pattern.
  **Outcome:** Lab 4 prod was restored and verified. Lab 5 passed the guardrail check and provisioned knowledge sources and the Functions connection. The hosted toolbox, Copilot and hosted agents, and continuous evaluation remain missing. Read-only toolbox listing failed with `AzureDeveloperCLICredential: exit status 1` despite successful tenant-validated token retrieval; the target subscription was absent from the isolated Azure CLI profile. No writes were made during the final auth check.
  **Evidence:** Agent reports for `event4-remainder`.
  **Follow-up:** Restore a working azd extension context for the target subscription, verify read-only toolbox access, then resume only Lab 5 and verify readiness.

- **Who:** Copilot orchestrator.
  **Scope:** Event 4 `rg-labuser-0625`–`rg-labuser-0629` in traininglab-56.
  **Action:** Requested an investigation and controlled resume after the external write quiet period; no Azure changes by the coordinator.
  **Outcome:** At 06:08 UTC there were no active deployments or recent writes; all five core deployments were Failed, Search GET returned 404, and name availability returned AlreadyExists. No Search resource was discoverable, so no deletion was made.
  **Evidence:** Agent report for `event4-search-b`; [Search name-availability API](https://learn.microsoft.com/en-us/rest/api/searchmanagement/services/check-name-availability?view=rest-searchmanagement-2026-11-01) defines `AlreadyExists` as the name already assigned to a different Search service.
  **Follow-up:** Refresh activity, inspect Search delete/name-reservation evidence, retry availability, and use the least invasive template-based workaround if the names remain unavailable; the availability response did not identify an owning scope.

- **Who:** Copilot orchestrator.
  **Scope:** Event 4 `rg-labuser-0620`–`rg-labuser-0624` and `rg-labuser-0630`–`rg-labuser-0632`.
  **Action:** Requested read-only confirmation of the correct tenant and scoped inventory after `check-labs` returned zero labs.
  **Outcome:** Confirmed the correct tenant using an isolated private config. All eight groups exist (0620–0622 in traininglab-58; 0623–0624 and 0630–0632 in traininglab-56); latest `bootcamp-core` deployments are Failed, Search is Succeeded/serverless, and the baseline index returns 404. A 2-hour audit found 56 writes by jowylick; latest per-lab writes were 05:40–05:44 UTC. No active ARM or MicroHack deployments.
  **Evidence:** Agent report for `event4-search-a`; audit in `files\event4\arm-audit-20261211T0607Z\`; console run is terminal Failed.
  **Follow-up:** Resume only these eight labs after a fresh activity check; keep the existing healthy Search service and provision the baseline and later stages. A 0621 hook attempt hit a PowerShell parse error before any Azure mutation; retry using the proven stage-resume wrapper.

- **Who:** Copilot orchestrator.
  **Scope:** Event 2 remainder, 85 labs across the event's 10 lab subscriptions; excluded failed-cohort labs `rg-labuser-0408`–`rg-labuser-0419`, `rg-labuser-0440`, `rg-labuser-0506`, and `rg-labuser-0533`.
  **Action:** Requested read-only `check-labs`, readiness, Lab 6, Subscription Reader, project-storage, and telemetry validation; no Azure changes.
  **Outcome:** 85/85 ready; Lab 6 healthy 85/85; no Search, Subscription Reader, project-storage, or telemetry gaps. Only the generic Lab 4 name check was stale (`demo-agent-*` vs. actual `support-agent-*`).
  **Per subscription:** traininglab-11 10/10; traininglab-10 10/10; traininglab-45 10/10; traininglab-43 4/4 (6 excluded); traininglab-48 (platform) 3/3 (7 excluded); traininglab-44 10/10; traininglab-42 10/10; traininglab-50 9/9 (1 excluded); traininglab-46 9/9 (1 excluded); traininglab-49 10/10. The 15 excluded labs are 0408–0419, 0440, 0506, and 0533.
  **Evidence:** Agent report for `event2-remainder`; per-subscription breakdown pending from existing readiness report.
  **Follow-up:** Include the per-subscription counts in the final report; verify the excluded 15 after their repair cohort finishes.

- **Who:** Copilot orchestrator.
  **Scope:** Event 3 remainder, 42 labs across traininglab-33, traininglab-21, traininglab-31, traininglab-19, traininglab-34, traininglab-16, traininglab-23, traininglab-18, and traininglab-27. The 58 failed labs assigned to five repair agents were excluded.
  **Action:** Requested read-only `check-labs` and readiness validation; no Azure changes.
  **Outcome:** 42/42 ready; 42 serverless Search services; Lab 6 healthy in 42/42. The generic Lab 4 name check is stale (`demo-agent-*` vs. actual `support-agent-*`); one `PolicyDeployment_*` variance is governance noise.
  **Evidence:** Session report `files\event3-c\readiness-summary-final.json` and detailed readiness reports.
  **Follow-up:** Preserve the per-subscription counts for the final event report.

- **Who:** Copilot orchestrator.
  **Scope:** Event 2 failed Search cohort: `rg-labuser-0408`–`rg-labuser-0419` and `rg-labuser-0440`.
  **Action:** Re-authorized the repair agents to replace only confirmed-failed AI Search services, preferring serverless, then rerun and verify the lab stages. No direct Azure change by the orchestrator.
  **Outcome:** A cohort 0408–0415 fully recovered and verified: 8/8 serverless Search, 100k baseline, Lab 3–5, and Lab 6; zero findings. B cohort has 5/7 fully verified; 0419 and 0440 have succeeded core deployments and 17/17 article blobs match expected SHA-256/byte counts. Before our Lab 5-only resume made any Azure mutation, a foreign operator wrote account/cost/connection/role resources at 06:16 UTC and project connections/tags at 06:18 UTC. Our workers exited; read-only monitoring continues.
  **Evidence:** A: `files\event2-A\final-recovery-report.json`, `verification-final.json`, `creds\rg-labuser-0408.json`–`rg-labuser-0415.json`. B: `files\event2-b\final-summary.json`, pending final readback.
  **Follow-up:** Do not take over 0419/0440 while the foreign operator is active. Recheck after 15 minutes without external writes; verify Lab 5/readiness and credentials before reporting.

- **Who:** Copilot orchestrator.
  **Scope:** Event 3 failed-lab cohorts: `rg-labuser-0309`–`rg-labuser-0544` within the five assigned slices (58 labs).
  **Action:** Sent proceed instructions to repair agents; authorized replacement of confirmed-failed Search services, serverless preferred, with coordination checks for other active writers. No direct Azure change by the orchestrator.
  **Outcome:** Repairs are in progress; reports and final verification are pending.
  **Evidence:** Slice reports under `files\event3-1` through `files\event3-5`.
  **Follow-up:** Verify Lab 3–5, baseline where required, Lab 6, and credentials after each repair.

- **Who:** Copilot orchestrator.
  **Scope:** Event 4 `rg-labuser-0625`–`rg-labuser-0629`.
  **Action:** Requested read-only tenant/config recovery after the repair agent could not confirm the Azure tenant. No Azure changes or Search deletion.
  **Outcome:** Blocked pending verification of the event tenant and subscriptions; console showed failed runs but no active deployment.
  **Evidence:** Agent report for `event4-search-b`.
  **Follow-up:** Use only the existing private event configuration; do not log in or change the shared Azure context. Proceed only after tenant and subscription are confirmed.
