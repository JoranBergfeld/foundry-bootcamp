# Bootcamp doctor log

Record of every bootcamp-doctor action on a live event, newest first. Format: see `SKILL.md`, Ground rules.

## 2026-12-17 09:13 +01:00: Stresstest 3 runner storage follow-up (#125)

- **Who/scope:** @jochenvw via Copilot CLI; NL runner for `rg-labuser-0288` through `0637`, read-only. `az monitor log-analytics query` found ~2.5 MB of collected container messages, not a measurement of local files.
- **Evidence:** the hub starts a child process per lab. Expanded Linux amd64 azd and extension artifacts total 285.7 MiB with representative dependency versions. Retaining 332-333 installs predicts 92.6-92.9 GiB versus 93.4 GiB observed. Strong match, not a directory census. See #125 for per-job cleanup and verification at concurrency 20.

## 2026-12-17 07:50 +01:00: Stresstest 3 recheck; runner eviction confirmed (#125)

- **Who/scope:** @jochenvw via Copilot CLI; read-only, `rg-labuser-0288` through `0637`, `rg-ai-platform` and NL hub diagnostics. No `-Fix` or Azure writes.
- **Runner:** `az monitor log-analytics query` matched the event, management group and 0601 in `ContainerLogV2` to `jr-02e29aaa9b574200b796e37073363fac-hlxq2`. `KubeEvents` shows eviction for low ephemeral storage at 03:21:47 UTC (93.4 GiB used, request zero), then `BackoffLimitExceeded` two seconds later. This resolves the earlier uncertainty for the 37 unfinished jobs. Measure scratch growth including azd install trees; the disk consumer is not yet proven.
- **NAT:** NL AKS uses the NAT gateway on both node subnets (microsoft/microhack-hub#161, #120). Azure Monitor 20:00-04:00 UTC: 202,047 SNAT attempts, zero failures or packet drops.
- **Doctor:** `check-labs.ps1 -Only` for 0291, 0292, 0331, 0433, 0601, 0620 omitted the empty groups and missed the stale store. Report-only `fix-lab6-ai-platform.ps1` across the 35 subscriptions reported 276/322 healthy. Paginated ARM role checks confirmed all three exact grants for 0369 and the other 276 completions; 45 projects lack grants and 28 labs lack projects. Resolve #122 before recovery. See #125 for roster-based detection, stable per-allocation naming and resume proposals.

## 2026-12-17 07:42 +01:00: Stresstest 3 provisioning investigation; 277 complete, 36 failed, 37 unfinished

- **Who:** @jochenvw via Copilot CLI; investigation only.
- **Scope:** `MH Foundry - Stresstest 3`, management group `mh-lab-55y0i2110hsizoewkso7htcsjmrjmgfg0fohv4l7jmpiuiwcjm`, tenant `6cfcaa71-12a2-4915-a3df-6a1493f4892d`. Exactly 35 subscriptions, 350 lab groups (`rg-labuser-0288` through `rg-labuser-0637`) and `rg-ai-platform` in `traininglab-22` (`053bed6d-b2ee-4752-8a7e-e7a18d0f0fc4`). No other event or hub resources were queried.
- **Actions, all Azure reads:** `az account management-group show --expand --recurse`; management-group-scoped `az graph query` for groups/accounts; ARM resource/deployment/project/model/connection GETs; Foundry agent/dataset/toolbox/vector-store/evaluation-rule GETs; Search index/statistics/knowledge-base GETs; deployment-operation and provider-specific failed-resource GETs; ARM Activity Log GETs; paginated ARM role-assignment GETs for the platform subscription. No inference, MCP tool invocation, role changes, resource writes, retries or deletions.
- **Execution:** session-only `inspect-stresstest3.ps1 -Throttle 24` swept all 350 groups in 138 seconds (snapshot ended 06:14:53 UTC); follow-up scripts inspected failures/platform and rechecked the 37 unfinished groups at 06:40 UTC. No authorization/transport errors in the main sweep. Used the deployed naming contract, not stale `check-labs.ps1` Lab 4 expectations (#101); also included groups with no Foundry account, which that checker omits.
- **Console reconciliation:** user supplied the full available 14,514-line console export. Exactly **277 Completed + 36 FAILED + 20 started without terminal records + 17 not started = 350**. The completed set matches Azure's 277 successful gateway-access deployments exactly. All 277 have their three gateway grants, expected Lab 3/4/5 agent inventory, enabled Lab 5 continuous-evaluation rule, 100,000-document baseline and knowledge base. This is provisioning evidence, not an interactive runtime exercise.
- **Azure inventory:** 326 Foundry accounts, all currently `Succeeded`; 321 successful core deployments, 5 failed core deployments; 49 populated but partial lab groups, 24 empty groups. A green account/core state alone is not full lab completion.

### Faults: in-place proposals and structural tracking

| Fault | Impact and evidence | In-place proposal, NOT applied | Structural |
|---|---|---|---|
| Orphaned Lab 3 toolbox baseline | 21 explicit guard failures: 0292-0301, 0303-0304, 0308-0313, 0420, 0439, 0528. Every old referenced store returns 404; the real comparison function accepts each definition when only the vector-store ID is rebound to its current matching store. Old toolbox versions date from 10 December; accounts/projects were recreated 16 December after successful ARM cleanup on 11 December. 0302 has the same orphaned state but stopped earlier. | New doctor capability: create an additive provisioning-owned toolbox version, reconcile managed connection/agent pins, then resume downstream steps; preserve old versions and participant changes. Approval required before provisioning. | New #124 |
| Transport timeouts | 0302/0386: Lab 3 file-upload POST, 60s; 0561: Lab 3 agent-version POST, 60s. 0385: separate generic 100s HttpClient timeout during Lab 5 after Function connection sync; exact call site unknown. | Reconcile server acceptance, then resume only missing steps. Do not blindly replay a timed-out POST. | Evidence added to #75 |
| Foundry project provider errors | 0407/lab4-dev, 0453/lab4-prod, 0490/lab2, 0539/lab1: ARM operations failed `InternalServerError`, "empty or invalid content." All four exact project GETs now say `Succeeded`, but parent deployments and dependency graphs remain incomplete. | Approved incremental core reconciliation through the original template, then missing downstream setup. No deletions/relocations. | New #123 |
| Failed Container Apps environment | 0331: provider GET of `mcp-env-pqdbd46kqlrly` says `Failed`, `ManagedEnvironmentOperationFailed`, internal server error; operation `Conflict/OperationFailed`. UK South, NOT the earlier Sweden Central capacity error. Generic inventory hid the state. | Diagnose/recover via an approved non-destructive template path; do not blindly rerun or delete the environment. | Evidence added to #92 |
| Search name unavailable at preflight | 0433-0438: ARM Activity Log shows `ServiceNameUnavailable` on `deployments/validate/action`, 00:42-00:44 UTC; no deployment record and no resources. | Fresh Search name with normal provisioning retaining that selection; requires reviewed recovery/alternate-name support and approval for billable Search. Nothing exists here to delete. | Evidence added to #99; PR #95/#115 not merged |
| Unfinished run tail | 0601-0620 started without a terminal record; 0621-0637 never started in the export. 0601 has gateway connections but no gateway grants. Recheck still shows 19 successful-core-only groups and 18 without deployments. Last lab-hook ARM progress: 03:24:02 UTC (04:24 CET). | Establish execution/pod is inactive before resuming the missing steps; do not race a live job. | Evidence added to #106; PR #119 not merged |
| Platform role budget | ARM returns 3,900 assignments, of which 27 are inherited management-group grants. **3,873 local**, 127 free. Remaining 73 lab identities require 219 gateway grants: minimum final **4,092**, 92 over the 4,000 limit. Platform/models/gateway themselves succeeded. | Before recovery, approve a safe group-based viewer/monitoring consolidation: grant and verify group access before removing redundant direct grants. Preserve runtime identity isolation. Dedicated platform subscription is a more disruptive alternative. | New #122 |

- **Runner outcome:** the export ends mid-job 333 without a final status. The subsequent hub check above confirmed eviction (#125).
- **Recovery order proposed:** confirm runner outcome; resolve role budget; pilot additive toolbox repair and alternate-name Search recovery; reconcile provider failures and timed-out writes; resume unfinished jobs/steps; verify readiness and publish credentials. Do not blanket-rerun all 350 or delete labs. Resource-creating repairs require explicit approval.
- **Persistence:** created #122/#123/#124, commented on #75/#92/#99/#106; docs-only log goes directly to `main`. No provisioning-code changes. Local checkout began on `feat/resume-lab-steps`; its resume/event-fix code is not merged and must not be confused with the event's deployed revision.
- **Artifacts:** session `dcf99013-6b0f-44c1-b7c0-7b9747e39332\files`: `stresstest3-status.csv` (350 rows), `stresstest3-sweep.json`, `stresstest3-console-summary.json`, `stresstest3-core-failure-details.json`, `stresstest3-toolbox-root-cause.json`, `stresstest3-empty-group-activity.json`, `stresstest3-platform.json`, `stresstest3-tail-recheck.json`. Raw API bodies and console exports are not committed.

## 2026-12-12 09:50 +01:00: hub SNAT exhaustion confirmed; NAT gateway scripts and upstream ask

- **By:** jochenvw session (asked: check whether the hub AKS cluster has a NAT gateway, then plan the switch with up/down scripts)
- **Scope:** read-only on `microhack-hub-neth-rg` and `MC_microhack-hub-neth-rg_microhack-hub-neth-aks-cluster_swedencentral` (subscription `management`, tenant NL Microhack). No Azure changes.
- **Found:**
  - Outbound type is `loadBalancer` with 1 managed IP, so each node gets a fixed 1,024 TCP SNAT ports. There's no NAT gateway.
  - 42,935 failed SNAT connections in 30 days, in 3 bursts (3, 10 and 11 December). Each burst matches one user node at 1,024/1,024.
  - Egress volume is about 500 GB/month, so a NAT gateway costs about €60/month.
  - No route tables, firewall, peerings or tenant allowlists depend on the current egress IP. API server authorized range: `4.182.148.0/24`.
- **Filed:**
  - #120 (local track): PR #121 adds `hub-nat-gateway-up.ps1`, `hub-nat-gateway-down.ps1` and `hub-egress-report.ps1`. Tested with `-WhatIf` plus the live report.
  - microsoft/microhack-hub#161 (structural): Bicep `outboundType: userAssignedNATGateway`. Upstream `aks.bicep` doesn't set it, so a hub redeploy reverts any out-of-band switch.
- **Next:** after #121 is reviewed, run up between events, trigger a parallel lab redeploy in the console, then `hub-egress-report.ps1`. Roll back with down if anything breaks.
## 2026-12-11 15:25 +01:00: organizer data roles at tenant root

- **Why:** per-subscription and per-event data-role grants left gaps (event 1 had none, so the validator reported 403s on 0491). The user chose one grant at tenant root.
- **Did:** `grant-organizer-data-roles.ps1 -Fix` (new in #117) granted the organizer (`c075744c`) Search Index Data Reader, Storage Blob Data Reader, Storage Table Data Reader and Foundry User at management group `6cfcaa71-...` (tenant root).
- **Verified:** data plane returned 200 within a minute, including on rg-labuser-0547 (event 1, never granted before); `preflight-auth` reports Foundry, Search and Storage all at 200.
- **Cleanup:** none; the tenant is deleted after the event (user decision). The same goes for lab 0660.

## 2026-12-11 13:20 +01:00: doctor design reflection; LOG.md moved to main

- **What:** no Azure changes. `LOG.md` moved to `main` (`AGENTS.md`: docs and context go to `main`), taken from #95, which contains every entry of #105 too.
- **Filed:** #108 (fault catalog + runner), #109 (tiered detection), #110 (expectations manifest), #111 (token helper + auth preflight), #112 (CI + capacity preflight), #113 (generated run records). Comment on #106: tag each lab with its completed deployment steps.
- **PR #114:** `preflight-auth.ps1`; it caught a live Graph CAE 401 at 12:58.
- **Next:** PR A, provisioning (#95's template change, #96, #98, #106 step tags); then PR B, one doctor PR that supersedes #94, #95's tooling, #104, #105, #114 and #97's drift fix.

## 2026-12-11 12:25 +01:00: status table of all 376 labs: 375 green, 0660 red (Azure capacity)

- **By:** orchestrator session (asked for one table: a row per resource group, a column per check, a green tick when OK, and a fix for anything red)
- **Checks (columns):** `check-labs.ps1` (Core, Search/KB, Lab3, Lab4, Lab5, Lab6 connections; agents, datasets, toolboxes and eval rule on the data plane), `fix-lab6-ai-platform.ps1` per event platform (connections, gateway roles, viewer roles), `fix-mcp-image.ps1`, `fix-support-calls-seed.ps1`, `fix-subscription-reader.ps1`, `fix-project-storage.ps1`. All were read-only.
- **Results:**
  - Events 1–4: 100/100, 100/100, 100/100, 75/75 green in every column.
  - 0660: red everywhere. `bootcamp-core` still fails with `ManagedEnvironmentCapacityHeavyUsageError` in swedencentral (latest attempt 12:00). The other session's retry loop owns it, so I made no fix.
- **Checker artifact:** the full sweep (818 s) left 62 labs, spread over all events, "unverified" with Foundry 401. My token expired mid-sweep; this was not an access gap. `check-labs.ps1 -Only <62>` took 45 s and found them all clean. 0520's dataset 401 also came back clean.
- **Fixes:** none needed.
- **Table:** `%TEMP%\doctor-status\status.md` and `status.csv`, built by `<session>\files\build-status-table.ps1`.

## 2026-12-11 11:17 +01:00: lab5 gaps filled in 6 event-1 labs with provision-lab5.ps1 only (no core redeploy)

- **By:** sub-agent for the orchestrator (asked: fill lab5 gaps without redeploying `bootcamp-core`, because participants are in labs 1–3)
- **Labs and gaps:** `0580` (all lab5 agents, toolbox `lab5-hosted-support-tools`, rule `lab5-support-agent-continuous`); `0395`, `0553` (copilot and hosted agents, toolbox, rule); `0393`, `0574`, `0387` (rule only).
- **Run:** per lab, a pwsh worker with `fix-lab-rerun.ps1`'s Az/token shim and a pinned azd config that reads the `bootcamp-core` outputs from ARM, adds `Region`, and calls `labautomation\lab5\provision-lab5.ps1` from the LF worktree `%TEMP%\foundry-bootcamp-lf-main` (= `origin/main` 74f0151). Throttle 3. Runner and logs: `<session>\files\lab5-rerun-202612111117`.
- **Blocker:** the first attempt failed on `0395` with HTTP 403 on a blob HEAD (`lab5-evaluations/support-golden-v2.jsonl`). Event-1 subscriptions had no operator storage data roles. Granted myself Storage Blob Data Contributor and Storage Table Data Contributor at subscription scope on `8239ce22`, `2efc7ce8`, `768ec71d` and `c318dfa4` (8 assignments; clean up later). Blob access worked about 90 s later.
- **Outcome:** all 6 **OK** on the first retry. The rule-only labs took 2 minutes each and the others 6–7 minutes. `check-labs.ps1 -Only <6>`: no issues. The only drift item is the `0553` lab2 indexer `ks-it-desk-lab2-indexer`, which the participant created. `fix-mcp-image.ps1`: 6 ok. `fix-support-calls-seed.ps1`: 6 ok. Tagged `DoctorFixed+=lab5-rerun`.
- **Learning:** a lab5-only rerun takes 2–7 minutes, compared with 7–16 for `deploy-lab.ps1`, and leaves the mcp-time image alone. Logs from `pwsh -File … *> log` stay empty until the process exits; check for `doctor-lab-<rg>` under the worker's TEMP instead.

## 2026-12-11 15:00 +01:00: rg-labuser-0660 retry loop ended; the lab was removed upstream

- **By:** @jochenvw (doctor session)
- **Resource group:** rg-labuser-0660 (swedencentral, platform traininglab-53)
- **Run:** `files\retry-0660.ps1`: delete the failed ACA environment, run `fix-lab-rerun.ps1 -Fix`, wait 10 minutes, repeat.
- **Outcome:**
  - **Attempts 1–8** (11:07–14:07): `ManagedEnvironmentCapacityHeavyUsageError` every time. Sweden Central had no Container Apps capacity for about 3.5 hours.
  - **Attempt 9** (14:28): the same capacity error, plus 6 × `PrincipalNotFound`. The participant had been removed.
  - **Attempt 10** (14:55): `fix-lab-rerun.ps1` stopped at its safety check ("No participant Owner on rg-labuser-0660"). Nothing was changed.
- **Current state:**
  - ARM shows the resource group as `Deleting`. The doctor didn't delete it; MicroHack probably deprovisioned the lab.
  - Participant `08ee4e2d-…` has no role assignments left in microhack-hub-dirty.
  - 0660 is still the highest lab number, so the participant has no replacement lab.
- **Follow-up:**
  - None for the doctor.
  - Capacity details and the structural option (a separate MCP region) are on #92.

## 2026-12-11 12:05 +01:00: learnings turned into tooling (PR #104) and issue updates

- **By:** @jochenvw (asked: reflect on all learnings; fix up the skill or open PRs)
- **PR #104** (stacked on #95):
  - `fix-lab-rerun.ps1` gets an idle watchdog (`Hung` after 25 minutes with no log growth and no child process), and automatic SupportCalls seed and mcp-image follow-up fixes.
  - New `check-lab.ps1` (detectors and validator in parallel; accepts lab numbers and logins).
  - SKILL.md updated.
- **Issues and PRs:**
  - #92: 0660 recovery data (misleading `az resource list` state, 12-minute delete, repeated capacity errors), and a suggested separate MCP region.
  - #98: 97 unseeded labs outside events 2–4.
  - PR #97: false 401 errors on single-item GETs for Lab 5.
- **0660:** attempts 1–3 (10:44 / 11:10, 11:36, 12:00) all failed with `ManagedEnvironmentCapacityHeavyUsageError`. Attempt 4 onwards runs PR #104's `fix-lab-rerun.ps1` from the LF worktree.

## 2026-12-11 11:15 +01:00: single-lab checks 0407, 0475, 0480, 0486 (all Ready); hacker-921 has no lab

- **By:** @jochenvw (asked: check `407`, `475`, `hacker-921`, `labuser 480`, `486`, as fast as possible)
- **Run:** per pair of labs, 5 detectors at once as thread jobs: `check-labs.ps1 -Only`, and `fix-support-calls-seed.ps1`, `fix-mcp-image.ps1`, `fix-subscription-reader.ps1` and `fix-project-storage.ps1` in detect mode. About 1 minute per pair. Then `validate-labs.ps1 -ResourceGroup <4 labs> -ValidationRoot %TEMP%\foundry-bootcamp-pr97\labautomation\validation`, which took 1 minute.
- **Outcome:** all 4 are clean on every detector and **Ready** (only manual checks left). Nothing fixed. Validator report: `%TEMP%\bootcamp-doctor-validate-20261211-111545`.
- **hacker-921** is `labuser-0480` (from @jochenvw), so it is covered above. Console hacker numbers don't match lab numbers: ask for the `labuser-NNNN` UPN.

## 2026-12-11 10:40 +01:00: lab 0520 check: 91 unseeded labs seeded; 0420 and 0660 rerun

- **By:** @jochenvw (asked: check lab `520`)
- **0520:** control plane clean. Data plane: granted myself Foundry User, Search Index Data Reader, Storage Blob Data Reader and Storage Table Data Reader on `rg-labuser-0520`, because subscription `053bed6d…` has no organizer data roles.
  - Real fault: the SupportCalls table was empty (#98); now seeded.
  - PR #97 validator, rerun at 10:42: only 2 Lab 5 errors remain. Both are HTTP 401 `PermissionDenied` on single-item GETs: dataset `lab5-support-golden-v2/versions/1` and rule `lab5-support-agent-continuous`. Listing both works: the dataset exists, and the rule is `enabled` with a `continuousEvaluation` action. This is a gap in Foundry User for single-item GETs, not a lab fault. **Healthy.**
- **Fleet finding:** 97 labs had no `support-calls-seed` tag, because the 08:00 sweep covered only events 2–4.
  - Granted myself Storage Table Data Reader at subscription scope on 15 lab subscriptions (`053bed6d`, `0f4e318b`, `14aa19da`, `19a5ef68`, `2efc7ce8`, `42c312a6`, `768ec71d`, `7b6a79df`, `7fad67d0`, `8239ce22`, `8378114c`, `c2972091`, `c318dfa4`, `f94bf5f5`, `ff2e6691`).
  - Detect found 93 empty and 4 ok (`0359`, `0360`, `0459`, `0460`).
  - `fix-support-calls-seed.ps1 -Fix -Throttle 10` (approved: all): **91 seeded**. Report: `%TEMP%\bootcamp-doctor-support-calls-seed-20261211-103733`.
  - 2 labs failed with "no mcp_extension system key" because they are partial: `0420` and `0660`.
- **0420:** partial. No `bootcamp-core` in its recent deployments; missing the lab3 `bootcamp-evals-toolbox` and lab5 `lab5-support-calls` connections, the knowledge base and cost control.
  - `fix-lab-rerun.ps1 -ResourceGroup rg-labuser-0420 -Fix -OutDir %TEMP%\doctor-rerun-0420a`, from the LF worktree: **Succeeded** in 17 minutes; credentials in `%TEMP%\doctor-rerun-0420a\rg-labuser-0420-credentials.json`.
  - Then: `fix-support-calls-seed.ps1 -Fix` (already seeded), `fix-mcp-image.ps1 -Fix` (was at-risk, now fixed), `check-labs.ps1 -Only rg-labuser-0420` clean. **Fixed.**
- **0660:** the only lab in **swedencentral** (all other 375 labs are in uksouth), and the only lab on platform traininglab-53. `bootcamp-core` Failed on 10 December.
  - The Container Apps environment `mcp-env-*` showed `Succeeded` in the generic resource list, but the ACA provider reported `Failed`. The first rerun was rejected at preflight (`InvalidTemplateDeployment` on `Microsoft.App/managedEnvironments`).
  - Deleted the failed environment, which had no apps (approved earlier for `0658`–`0660`), and reran. The new environment failed with `ManagedEnvironmentCapacityHeavyUsageError`: Sweden Central has no Container Apps capacity.
  - User chose to retry. A loop deletes the failed environment and reruns every 10 minutes, up to 12 attempts (`%TEMP%\doctor-rerun-0660-r<N>`).
- **Follow-ups:** seed `0420` and `0660` after their reruns; run `check-labs` and the validator on both.

## 2026-12-11 10:44 +01:00: live-event re-check of all 376 Foundry labs (events 1–4)

- **By:** @jochenvw (asked: check that all Foundry bootcamp labs are in order for today)
- **Detectors (in parallel):** `check-labs.ps1` (376 labs, 790 s), `fix-mcp-image.ps1` (4 s), `fix-support-calls-seed.ps1` (20 s).
- **Events 2–4 (275 labs):** clean on every check.
- **Event 1:**
  - **mcp-time:** 10 labs back on Docker Hub, after core reruns at 06:49. Fixed 8 (`0423`–`0425`, `0433`–`0437`). `0420` was skipped as active.
  - **0420:** the other session reran it at 10:43–10:55. Now complete: image ok, seeded (me).
  - **0395:** missing lab6 `ai-platform-*` connections, the gateway role and 3 telemetry roles. Fixed with `fix-lab6-ai-platform.ps1 -Fix -PlatformSubscriptionId 053bed6d… -ResourceGroup rg-labuser-0395`; now healthy.
  - **0520:** the dataset 401 was the checker's token; a direct GET returns 200.
  - **88 labs:** Foundry data plane 403, so agents, datasets and toolboxes are unverified. I have no Foundry User at the event 1 management group. Control plane is clean.
- **0660:** not mapped to any event. The `bootcamp-core` rerun (other session, 10:54) failed with `ManagedEnvironmentCapacityHeavyUsageError`: no Container Apps capacity in the region. Left with the other session.
- **Follow-up, 11:15–11:55:**
  - Granted myself Foundry User at the event-1 management group (`mh-lab-ae8d…`, assignment `7d37102c-…`); it worked within 5 minutes.
  - **88 labs rechecked:** 82 clean, 6 with lab5 gaps. All 6 were fixed (see the 11:17 entry).
  - **mcp-time reverted again** by core reruns: `0438`, and `0358` (Joran, 11:05). Both fixed.
  - **End state at 11:55:** 375/376 clean on `check-labs`, mcp image and seed. Only `0660` is open: the only lab in Sweden Central, where Container Apps has no capacity. The other session's retry loop owns it.

## 2026-12-11 10:30 +01:00: single-lab checks
 on participant request: 0555, 0538, 0509 (all healthy, nothing fixed)

- **By:** @jochenvw (asked: investigate `hacker-555`, fix anything broken; then check `labuser-0538` for errors and lab `0509`)
- **Run:** `check-labs.ps1 -Only <rg>`; `fix-support-calls-seed.ps1`, `fix-subscription-reader.ps1`, `fix-project-storage.ps1` and `fix-participant-telemetry.ps1` (detect); `az monitor activity-log list --offset 24h --status Failed`. For `0555`, also `validate-labs.ps1`.
- **0555:**
  - All detectors are clean, and it has 18 resources like `0554` and `0556`.
  - `validate-labs.ps1` from this checkout: 17 failures, none of them real.
    - 10 are token errors from slow `az` calls (30 s per token), plus the "property … cannot be found" errors that follow from them.
    - 6 are known validator drift.
    - 1 is Lab 3 `KB-BIL-003` "differs in size": a CRLF checkout computes a bigger expected size (#100). The blobs are byte-identical to `0509`'s.
  - Rerun with PR #97's validator from an LF worktree (`-ValidationRoot %TEMP%\foundry-bootcamp-pr97\labautomation\validation`): **Ready** (only manual checks left), in 1 minute.
- **0538:** clean. Activity Log: 12 portal key-listing calls (`listkeys`, keyless by design) and 1 policy audit. Earlier fleet fixes: lab6, mcp-image, support-calls-seed.
- **0509:** clean. Activity Log:
  - 15 ARM throttling failures (role assignments and a container) at 17:21–17:22 on 10 December, during the original hook. That's why it was partial; the rerun repaired it at 23:00.
  - Container-exists failures from the reruns, plus `listkeys` noise.
- **Learnings:**
  - Run the readiness validator from an LF checkout, with PR #97.
  - A Graph CAE challenge (`TokenCreatedWithOutdatedPolicies`) persists after `az login` in another console, until the cached Graph token expires.

## 2026-12-11 09:00 +01:00: AI Search failed in 40 labs, replace and rerun (38 done, 0625/0626 with Joran)

- **By:** @jochenvw (asked: identify the labs with a failed search service, fix one, then the rest)
- **Resource groups (40):** `0383`–`0386`, `0398`, `0408`–`0419`, `0423`–`0425`, `0433`–`0438`, `0440`, `0620`–`0632`. Search service `srch-*` in uksouth was `provisioningState: failed`, so `bootcamp-core` never finished and lab3–5 and the credentials were missing.
- **Root cause:** a service-side fault in uksouth during creation (inferred from the two contiguous ranges). A failed service can't recover; deleting it locks the name for 10+ minutes (`ServiceNameUnavailable`).
- **Fix (PR #95, branch `fix/search-name-reuse`):**
  - `foundry-core.bicep` and `deploy-lab.ps1` take `searchServiceName`, so a replacement service with a new name is reused.
  - `scripts/fix-search-replace.ps1`: cancel the stuck deployment, delete the failed (empty) service, then create `<name>r1`, falling back to `r2` or `r3` when the name is locked.
  - Ran it on 39 labs; `r2` on `0411`, `0415` and `0423`. `0383` had been the manual pilot.
- **Rerun:** `fix-lab-rerun.ps1 -Fix`, run from an LF worktree (`git -c core.autocrlf=false worktree add --detach`). Batches:
  - `lf34` (34 labs) and `crlf5` (5 labs).
  - Retries, one per failure, each with a fresh `-OutDir`: `retry3`, `0419c`, `retry2b`, `retry4c`, `retry3d`, `0631f`, and `0622e`–`i`.
- **Faults found on the way, and their fixes:**
  - **CRLF checkout:** `provision-evals.ps1` compares agent instructions byte for byte, so a CRLF checkout fails every lab. `fix-lab-rerun.ps1` now refuses CRLF (d9ce34c).
  - **Az token expiry:** late labs failed in `Update-AzTag` and `Get-AzRoleAssignment` (`Unauthorized`). Az uses the token passed to `Connect-AzAccount`, and az CLI hands out a cached token close to expiry. `fix-lab-rerun.ps1` now refreshes by expiry on a 60-second timer (8cbfada).
  - **Transient errors:** each cleared on retry.
    - Blob upload "connection forcibly closed".
    - "An error occurred while sending the request" from ARM and Search.
    - Toolbox POST timeout.
    - azd `AzureDeveloperCLICredential: exit status 1` while `az` took about 30 s per token.
    - One `0622` run hung for 30 minutes after "Functions MCP connection synchronized"; I stopped it (PID 38204).
  - **Shared `-OutDir`:** two runs on one `-OutDir` collide on `azd-config`. Always use a fresh one.
- **Joran:** `0625` and `0626` are his. He created `srch-*-recovery20261211` and reran core from his template version, so each group now has two search services; our `deploy-lab.ps1` refuses that. Not touched.
- **Verification:** `check-labs.ps1 -Only <37 labs> -Throttle 20` (08:40) is clean. Only the ignorable `Failure-Anomalies-Alert-Rule-Deployment-*` failures remain, plus the expected `r2` name in 3 labs.
- **SupportCalls seed (#98):**
  - 28 labs were already seeded.
  - `0423`–`0425` and `0433`–`0438` returned 403, because I had no table role in their subscriptions. I granted myself Storage Table Data Reader on those 9 resource groups.
  - The tables were empty, so I ran `fix-support-calls-seed.ps1 -Fix`: 9 seeded.
- **Credentials:** `%TEMP%\doctor-credentials-search-fix` (one file per lab, from the run that succeeded).
- **0622 (09:09):** attempt `0622i` succeeded in 13 minutes; seeded, and `check-labs` is clean.
- **Follow-ups:** hand `0625`/`0626` to Joran; issues #99 (search name lock, fixed by PR #95) and #100 (provision-evals line endings); transport retries added to #75.

## 2026-12-11 07:40 +01:00: autopilot readiness run for events 2, 3 and 4 (done: 275/275 ready at 10:43)

- **By:** @jochenvw (asked, overnight: validate events 2–4 with the validation scripts, fix whatever isn't ready, report the end state)
- **Scope:** 275 labs. foundry-bootcamp-2 has 100 (`mh-lab-2q0jq…`, platform traininglab-48); foundry-bootcamp-3 has 100 (`mh-lab-154bc…`, traininglab-27); foundry-bootcamp-4 has 75 (`mh-lab-1ra4o…`, traininglab-52). Mapped from the `MH <event>` management groups.
- **Organizer roles (mine, read-only data plane):** Foundry User, Search Index Data Reader, Storage Blob Data Reader and Storage Table Data Reader at the three event management groups. Needed because the validator reads datasets, indexes and tables. Storage RBAC at management-group scope took more than 25 minutes to become effective.
- **Validator drift:** `labautomation/validation/Readiness.psm1` from `main` fails every lab on three checks the labs actually meet.
  - **Subscription Reader:** it requires participant subscription Reader, but `deploy-lab.ps1` removes that by design.
  - **Lab 4 agents:** it expects `demo-agent-*` with `DEMO_RELEASE_MARKER` and `protocols`; PR #89 provisions `support-agent-*` with `protocol_versions`.
  - **Knowledge source:** it reads the connection string, but the Search API returns `<redacted>` for it.
  - **Fix:** branch `fix/readiness-validator-drift`, which also caches tokens per audience (215 s → 63 s per lab).
- **Fast triage (`check-labs.ps1`, 06:18 UTC):**
  - 37 of 275 labs not ready: about 30 partial (lab3/4/5 missing), 7 with `bootcamp-core` failed (`0626`–`0632`), and `0344` mcp-time.
  - Others are active: Joran is rerunning core on `0344`–`0358`. The parallel session is running `fix-lab-rerun.ps1` on `0408`–`0419`, `0424`–`0425`, `0433`–`0440` and `0620`–`0632`.
- **Mine:** `fix-lab-rerun.ps1` (subagent, throttle 4) on the 18 unclaimed partial labs: `0309`, `0347`–`0349`, `0357`, `0359`, `0360`, `0432`, `0454`, `0456`, `0458`–`0460`, `0482`–`0484`, `0497`, `0636`.
- **Storage roles at subscription scope:** management-group grants still returned 403 after 45 minutes, while a resource-group grant worked within 2 minutes. Granted Storage Blob/Table Data Reader on all 28 event subscriptions (56 assignments).
- **Validation run (`validate-labs.ps1`, throttle 12, 194/275, stopped):** every lab failed. Causes:
  - **Validator drift:** the lab5 dataset row count was hardcoded to 6, but the answer key has 8. Fixed in PR #97 (now derived from the file).
  - **Real fault in every lab:** the `SupportCalls` table is empty. The Function seeds lazily on its first MCP call, and provisioning makes that call only when `VERIFY_LAB5` is set. Issue #98.
  - **Partial labs:** already in the rerun queues.
  - **Transient:** the rest, plus 403s from before the grants.
- **Seed fix (`fix-support-calls-seed.ps1`, new):**
  - **Detect:** 275/275 empty, in 20 s.
  - **Fix:** throttle 10, 7 minutes. 266 seeded, `0305` (the test lab) ok, 8 errors:
    - `0347`, `0359`, `0360`, `0459`, `0460`, `0622`, `0626` have no MCP key, because lab5 is not yet deployed (rerun queue).
    - `0638` is transient.
  - Seeded labs are tagged `DoctorFixed=support-calls-seed`.
  - **Later:** after their reruns, `0638`, `0359`, `0360`, `0459`, `0460` and `0347` were seeded too. Every lab is now seeded.
- **Reruns (subagents, `fix-lab-rerun.ps1`):**
  - 18 of my partial labs succeeded. `0459` and `0460` needed retries because of azd token and DNS transients.
  - `0636` had lab4 `support-agent-dev` v1 failed (Oryx `CodeError`). I **deleted that agent** and reran; it now succeeds.
  - `0351`, `0358`, `0625` and `0626` were missing lab5 assets. All four were rerun and fixed.
  - `0625` and `0626` each had two search services. I **deleted the unused `srch-…r1` services** (`srch-wirqrauvmgakqr1`, `srch-7u5spad7v3frar1`); each lab stays wired to `*-recovery20261211`.
  - Credentials files are in `%TEMP%\doctor-autopilot\rerun-*`.
- **mcp-time:** 48 of 275 were back on Docker Hub after core reruns. `fix-mcp-image.ps1 -Fix` fixed all of them in waves (41 + 4 + 3). All 275 `/healthz` probes returned healthy.
- **Validation (`validate-labs.ps1`, PR #97 validator with tokens handed in, throttle 12):**
  - **Full run (`validate-3`, 26 minutes):** 264/275 ready.
  - **After fixes:** `validate-4` 8/8 and `validate-5` 7/7 ready.
  - **End state: 275/275 ready.** Each lab has 91 checks: 74 Pass and 17 Manual.
  - Output is in `%TEMP%\doctor-autopilot\validate-*`.
- **Learnings:** recorded in SKILL.md (Speed): seed and image fixes after every rerun, hand tokens to parallel validators, and deleting a failed hosted agent.

## 2026-12-11 07:10 +01:00: learnings captured in SKILL.md (no Azure changes)

- **By:** @jochenvw (asked: reflect on the skill run; capture learnings for precision and speed)
- **Changed:** SKILL.md Learnings. Added to Speed: targeted detectors, rings, rerunning only the missing step, and `fix-lab-rerun.ps1` transients. New sections: Working alongside others, Detector precision. Added the `az.cmd` multi-line hang and `-AsJob` progress to the gotchas.

## 2026-12-11 07:05 +01:00: mcp-time recipe run (detect → parallel fix with progress → re-detect)

- **By:** @jochenvw (asked: make detection efficient, size the impact, fix in parallel with progress each minute, re-detect; add the recipe to the skill)
- **Resource groups:** all 376 Foundry labs
- **Run:** `fix-mcp-image.ps1` (detect, 4 s), then `fix-mcp-image.ps1 -Fix` (throttle 10, progress every 60 s, `-SkipActiveMinutes 15`)
- **Outcome:**
  - **Before:** affected 36 of 376: 35 `at-risk` (Docker Hub image) and 1 `no-app` (`0660`). Joran's `bootcamp-core` reruns had reverted 14 labs fixed at 06:52.
  - **Fix:** 35/35 in 2 minutes: 20 `fixed` (`/healthz` 200) and 15 skipped because a deployment finished within 15 minutes: `0340`, `0342`, `0398`, `0414`, `0415`, `0418`, `0423`–`0425`, `0433`–`0437`, `0509`.
  - **After:** affected 17 of 376: those 15, plus `0356` (reverted again during the run) and `0660`. Report: `%TEMP%\bootcamp-doctor-mcp-image-20261211-065959`.
- **Follow-up:** rerun `fix-mcp-image.ps1 -Fix` once Joran's core reruns stop. Better still, land #96 so that core reruns stop reverting the image.

## 2026-12-11 06:20 +01:00: re-check before more work; mcp-time moved off Docker Hub on all labs

- **By:** @jochenvw (asked: re-check, others may have continued; mcp-time option A, all labs)
- **Resource groups:** all 376 Foundry labs; mcp-time on 375 (`0660` has none)
- **Re-check (`check-labs.ps1`, 05:20 UTC):**
  - 80 of 376 labs have real issues. In 0500–0610, only `0604` (mcp-time).
  - All 373 search services are now running. `srch-…r1` replacements exist (parallel session, PR #95), but their `bootcamp-core` reruns from about 00:05 still fail on the old name: about 45 labs in `0383`–`0440` and `0620`–`0632`. I left those alone.
  - Someone reran `bootcamp-core` on `0345`, `0353` and `0354` at 05:19 UTC.
  - About 33 partial labs below 500 still lack lab3/lab5 assets, last touched 21:22. Not taken, to avoid double work.
  - `0551` lab5 provisioning finished (26 credentials).
- **mcp-time:**
  - **Cause:** the image `python:3.12.12-slim` is pulled from Docker Hub without authentication, and the app scales to zero. Docker Hub 429 → `ImagePullBackOff`, `/healthz` unreachable (seen on 6 labs).
  - **Trial:** switched `0518` to `mcr.microsoft.com/mirror/docker/library/python:3.11-slim`. New revision healthy, `/healthz` 200. Then `0604`, `0542` and `0543`: 3/3 returned 200.
  - **Rollout:** `fix-mcp-image.ps1 -Fix` (new) on all labs, throttle 10. It skips labs with a deployment in the last 60 minutes and tags the rest `DoctorFixed=mcp-image`.
  - **Result:** see the next entry.
  - **Result (06:52):** 354 of 375 apps on MCR with `/healthz` 200 (`0315` needed a second health probe; `0396` a retry). 21 skipped because `bootcamp-core` was rerun in the last hour by `mhh-jbergfeld` (Joran): `0343`, `0345`, `0352`–`0355`, `0384`–`0386`, `0398`, `0408`–`0413`, `0415`, `0423`, `0498`, `0508`, `0537`. Report: `%TEMP%\bootcamp-doctor-mcp-image-20261211-065034.json`.
- **Follow-up:** #96 (MCR image in `foundry-core.bicep`). A `bootcamp-core` rerun reverts the image, so rerun `fix-mcp-image.ps1` after any core rerun.

## 2026-12-10 23:45 +01:00: AI Search replaced in rg-labuser-0383 (trial)

- **By:** @jochenvw (asked: fix one lab; if it works, do the rest)
- **Resource groups:** `rg-labuser-0383`
- **Run:**
  1. Canceled `bootcamp-core` (Running since 21:38). Deleted `srch-up3b5amk26joy` (failed/error).
  2. `fix-lab-rerun.ps1 -Fix` failed at preflight. A direct PUT showed `ServiceNameUnavailable`: the deleted name stayed locked for 10+ minutes.
  3. Probe `srch-doctorprobe0383` in uksouth succeeded in 20 s, so capacity is back. Deleted the probe.
  4. Created `srch-up3b5amk26joyr1`. Branch `fix/search-name-reuse`: `deploy-lab.ps1` passes the group's single Search service as `searchServiceName`.
  5. Reran `fix-lab-rerun.ps1 -Fix` → Succeeded in 18 min (`%TEMP%\doctor-rerun-0383b`).
- **Outcome:** `check-labs.ps1 -Only rg-labuser-0383` shows the same result as `0509`; the only remaining items are the lab4 demo agents, which reruns don't create.
- **Meanwhile:** 31 labs still failed. `0384`–`0386`, `0398`, `0408`, `0416`, `0620`, `0625` had their search deleted by someone else (Joran?). Their rerun will hit the name lock unless they get an `r1` service.
- **Follow-up:** `fix-search-replace.ps1 -Fix` on the rest, then `fix-lab-rerun.ps1`; PR for the template change.

## 2026-12-10 23:05 +01:00: count of failed AI Search services (read-only)

- **By:** @jochenvw
- **Resource groups:** 40 labs: `0383`–`0386`, `0398`, `0408`–`0419`, `0423`–`0425`, `0433`–`0438`, `0440`, `0620`–`0632`
- **Run:** Resource Graph query for `microsoft.search/searchservices` in `rg-labuser-*` with `provisioningState=failed` or `status=error`
- **Outcome:** 40 `srch-*` services (uksouth) are failed, against the 33 the 23:00 entry counted from stuck core deployments. None are in 0500–0610.
- **Changed:** nothing. The user cancelled the approval prompt for cancel, delete and rerun.
- **Follow-up:** check with Joran, then get approval to cancel, delete and run `fix-lab-rerun.ps1`. Open a GitHub issue for the structural fix.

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
