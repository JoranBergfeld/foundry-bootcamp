---
name: bootcamp-doctor
description: Find and fix what the MicroHack platform failed to deploy for a running Foundry bootcamp event, across all participant labs at once. Use when labs are broken, partially provisioned, or missing resources, connections or RBAC; when asked to "fix", "repair", "heal" or "doctor" the bootcamp or a lab; or when Lab 6's AI Gateway / AI platform (rg-ai-platform, ai-platform-models connection) is missing. Proposes an in-place fix for the running event and files a GitHub issue for the structural fix.
---

# Bootcamp doctor

Repairs a **live event** after the MicroHack platform under-delivered. Principle: *whatever the platform didn't deploy, the doctor deploys*, using the repository's own templates (idempotent, incremental), never by hand-crafting resources.

Everything goes through one runner, `scripts/doctor.ps1`, over the fault catalog [`scripts/faults.json`](scripts/faults.json). Run it from the repository root:

| Verb | What it does | Changes Azure? |
|---|---|---|
| `doctor.ps1 preflight -ManagementGroup <id>` | Auth preflight for ARM, Graph, Foundry, Search and Storage; exit 1 = log in again | No |
| `grant-organizer-data-roles.ps1 -ManagementGroup <id> [-Fix]` | Check organizer data access | With `-Fix`: event-scoped roles |
| `doctor.ps1 faults` | The catalog: each fault's tier, runner, approval, `DoctorFixed` tag and structural issue | No |
| `doctor.ps1 detect -ManagementGroup <id> [-Fault x] [-Lab 383,...] [-MaxTier 1] [-Suspects]` | Tier 0 on all labs (seconds), higher tiers where asked; prints the impact matrix fault × event | No |
| `doctor.ps1 lab 383` | One lab across all faults (a participant reports a problem), then how many other labs share each fault | No |
| `doctor.ps1 fix -ManagementGroup <id> -Fault x -Ring 1\|known\|all [-Lab ...] [-Approve]` | Fixes in widening rings with progress every minute, then re-detects | **Yes** |

**The catalog is the capability table.** Each entry in `faults.json` names the symptom, the tier (0 = one Resource Graph query for all labs, 1 = parallel ARM, 2 = data plane), the detector and fixer scripts with their arguments, how to verify, `needsApproval`, the `DoctorFixed` tag and the structural issue. `runner: manual` entries (partial-lab rerun, capacity) are listed with the command to run by hand. Per-script detail (switches, timings, what `-Fix` does) is in [`references/scripts.md`](references/scripts.md); what the December 2026 event taught us is in [`references/learnings.md`](references/learnings.md).

Every detector and fixer run through `doctor.ps1` yields one result per lab: `{ ResourceGroup, SubscriptionId, Fault, Status, Detail }` with `Status` one of `ok`, `affected`, `fixed`, `skipped` (Detail says why) or `error`. `faults.json` → `contract` documents it.

## Ground rules

- **Auth preflight first, every session.** Before any sweep, fix or subagent, run `doctor.ps1 preflight -ManagementGroup <id>` (`scripts/preflight-auth.ps1`). It gets a token for each audience (ARM, Microsoft Graph, Foundry, Search, Storage) and makes one real call with it. If it exits 1, **stop and ask the user to run the `az login --scope …` command it prints**, then rerun the preflight. A Graph CAE (Continuous Access Evaluation) challenge or an expired token otherwise surfaces mid-run as false 401s or a stuck rerun, and costs far more time than one login. Subagents share this machine's az cache, so one preflight in the orchestrating session covers them. `detect`, `lab` and `fix` run the preflight for the audiences they need; long sweeps: rerun it if a token has under 20 minutes left (`-MinValidMinutes`).
- **Pick the fastest form of parallelism.**
  - Fleet-wide REST work (detect or grant across hundreds of labs): parallel workers inside one script (`ForEach-Object -Parallel`, moderate throttle). `doctor.ps1 fix -ManagementGroup <id>` keeps 10 labs in flight by default (`-Parallel`).
  - Independent multi-step workstreams (one event's reruns, an investigation, filing issues): background subagents, with this session orchestrating.
  - Don't do both on the same labs.
- **Detect before fixing.** `detect` and `lab` never change anything. `fix` refuses `needsApproval` faults (deletes, billable, security settings) without `-Approve`: get the user's OK first.
- **One event per repair.** Pass the actual `mh-lab-...` management group ID, not a display name or E1/E2. Run separately for each approved Foundry event. Only direct subscriptions in that active event and numeric `rg-labuser-*` groups with a `foundry-bootcamp-*` account qualify. For ambiguous names use full resource group IDs with a standalone fixer.
- **Fix in rings.** Ring `1` (one lab), then `known` (named labs or the first five affected), then `all` within that event. Widen only after a verified repair with no errors or remaining affected targets in the previous ring for the same event and fault. A targeted Lab 6 repair cannot create or redeploy the shared platform. Search replacement is detect-only.
- **Never delete** participant or platform resources. The doctor only adds resources and roles. Two exceptions: it removes direct access grants that the design forbids (see Subscription Reader in [`references/scripts.md`](references/scripts.md)), and, with the user's OK, role assignments that a broader one already covers when a limit forces it (see [`references/learnings.md`](references/learnings.md)).
- **Foundry bootcamp only.** The `traininglab-*` subscriptions also host the data bootcamp. Labs are identified as `rg-labuser-*` groups containing a `foundry-bootcamp-*` account.
- Code changes to this skill or the templates go through a PR with one reviewer (see `AGENTS.md`).
- **Every fault gets two tracks:** an in-place fix now, and a GitHub issue for the structural fix. See below.
- **Log every action in [`LOG.md`](LOG.md).** `doctor.ps1` writes a run record for every `detect`, `lab` and `fix` to [`runs/`](runs/) and regenerates the run table at the top of `LOG.md` and [`STATUS.md`](STATUS.md) (`scripts/render-log.ps1`). For anything else (a manual intervention, a `runner: manual` fault, a grant you gave yourself, a decision), add a hand-written entry (newest first) below the generated table as you go, not afterwards. Each entry has:
  - the date and time (local, with the offset), and who ran it
  - the resource groups involved (or `all labs`, with the count)
  - what was run, with the exact command and switches
  - the outcome: findings per resource group, what changed, the report path, and follow-ups such as a rerun or an issue
  
  Record read-only checks too. The log is a record, not code: commit and push `LOG.md`, `STATUS.md` and `runs/` directly to `main` after each session.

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

   - **Cross-link:** name the issue in the `fix-*.ps1` header and in its `faults.json` entry (`structuralIssue`). Where a tag value is specific to the fault, include the issue number, for example `annotations-81`.
   - **Closing:** the issue closes when the structural PR merges, not when the doctor has run.

End every doctor run with both tracks per fault, for example "fixed in place: 312 labs, `DoctorFixed=lab6`; structural: #NN (new) / #81 (existing) / already on `main` via #82".

## Procedure: preflight → detect → size → fix in rings → verify → record

**Keep the user informed in chat.** Announce the selected events at the start. Report each phase change and update at least once a minute during long runs, including waits for Azure. Combine concurrent runs into one short update with one line per event: phase, fault and ring, completed/total when available, blockers and next step. Flag failures or approval requests immediately. Count a repair as fixed only after verification. Finish with verified fixes, remaining issues, skips and errors per event.

**Mass failure** (many labs broken after a deployment):

1. `doctor.ps1 preflight -ManagementGroup <id>`. Exit 1: stop, have the user log in, rerun. Once per day, before the first sweep: `scripts/grant-organizer-data-roles.ps1 -ManagementGroup <id> -Fix` (see Prerequisites).
2. `doctor.ps1 detect -ManagementGroup <id>`. Tier 0 over all labs takes seconds. Add `-Suspects` to run the tier-1 and tier-2 detectors on the labs tier 0 flagged, `-MaxTier 1` to run tier 1 on all labs (a minute or two), or `-Fault x` for one fault everywhere.
3. **Size it.** Read the impact matrix (affected/total per event, first labs) to the user, with what each fix changes and whether it needs approval. Check `doctor.ps1 faults` for the order: a `core-redeploy` reverts in-place patches, so its follow-ups (mcp-image, lab-rerun, support-calls-seed) come after it.
4. **Fix in rings.** `doctor.ps1 fix -ManagementGroup <id> -Fault x -Ring 1`, then `-Ring known`, then `-Ring all` (add `-Approve` once the user agreed for `needsApproval` faults). Relay the progress line (`[HH:mm] <fault>: done/total (pct), min; ran N`) each minute.
5. **Verify.** `fix` waits the catalog's settle time (Resource Graph lag), re-detects the ring and prints fixed / still affected / skipped / error per lab. Rerun the ring later for skipped labs. For the final verdict per lab, `scripts/validate-labs.ps1` runs the strict readiness contract.
6. **Record.** The run records and generated tables are written for you. Add hand-written `LOG.md` entries for anything else, do the structural track (below), and commit and push `LOG.md`, `STATUS.md` and `runs/`.

**One participant reports a problem:** `doctor.ps1 lab 383` checks that lab for every fault (tier 0 fleet-wide for free) and, for each fault it finds, says how many other labs share it (`shared: 12/376 labs (E1 4/100, ...)`). Tier-1 faults are sized across all labs automatically; tier-2 faults print the `detect -Fault x` to size them. Then fix that lab first (`fix -Fault x -Ring 1 -Lab 383`) and widen the ring if others share it.

**Manual faults** (`runner: manual`) print their detect and fix commands instead; run them by hand and log them.

### Run records (`runs/`)

Every `detect`, `lab` and `fix` writes `runs/<yyyyMMdd-HHmmss>-<verb>-<subject>.json`: who (the az signed-in user), when, the arguments, the scope (labs, events), counts per fault and event (`fleet: true` when all labs were checked), before/after counts and every ring lab's result for a fix, the deployment ids created during a fix, and the local artifact folder with each script's output. Detect records keep only the non-`ok` results, so they stay a few KB.

**`runs/` is committed**, like `LOG.md`: it is the audit trail of what the doctor changed and why, and the ring gate reads it. The repository is public, so a record holds no secrets, but it does hold the operator's sign-in name and subscription ids, as `LOG.md` already does. `scripts/render-log.ps1` regenerates the run table in `LOG.md` (between the `doctor-runs` markers; the hand-written history is left untouched) and `STATUS.md` (one row per catalog fault, from its newest fleet-wide detection). It is deterministic: rerunning it without new records changes nothing.

## Adding a fault

Use this for every new fault. `scripts/fix-mcp-image.ps1` is the reference implementation.

1. **Identify on one lab.** Find the cause on a lab that shows the symptom (revision state, deployment operations, error code), not only the symptom. Prove the in-place fix on that lab before you script it.
2. **Make detection cheap.** Detect the cause from one Resource Graph query over all Foundry labs, which takes seconds (tier 0). Classify each lab, for example `ok`, `at-risk`, `no-app`. Fall back to parallel ARM (tier 1) or data-plane calls (tier 2) only for what Resource Graph can't see, and make expensive probes (cold starts, data plane) a switch such as `-ProbeHealth`.
3. **Shape the script** like the others: `scripts/fix-<fault>.ps1` detects by default, repairs with `-Fix`, takes `-ResourceGroup` and `-ThrottleLimit`, skips labs with an active deployment, verifies each lab inside its worker and tags it `DoctorFixed=<fault>`. Either name each affected lab (`rg-labuser-NNNN: <why>`) on its own host line, which the `named-labs` adapter reads, or write a JSON report and add an adapter to `ConvertFrom-DoctorDetector` in `scripts/DoctorRunner.psm1`.
4. **Add it to `faults.json`** with its tier, detector and fixer arguments, fixer unit (`lab`, `batch` or `event`), `needsApproval`, tag, structural issue and follow-ups. `tests/doctor/DoctorRunner.Tests.ps1` validates the catalog. If wrapping it isn't worth it, add it as `runner: manual` with the commands.
5. **Run it through the doctor:** `detect -Fault <fault>`, then `fix` in rings. Open the GitHub issue for the structural fix (two tracks per fault).

**az CLI from scripts:** pass KQL on one line. A multi-line argument makes `az.cmd` hang silently.

## Prerequisites

- PowerShell 7+, `az login` to the event tenant as an identity with Owner on the platform subscription and the lab subscriptions (management-group Owner works). Az PowerShell modules (`Az.Accounts`, `Az.Resources`) are installed; the doctor signs them in with the az CLI token, so `Connect-AzAccount` is not needed.
- `bicep.exe` on PATH or in `%USERPROFILE%\.azure\bin` (`az bicep install`).
- **Data-plane roles:** `scripts/grant-organizer-data-roles.ps1 -ManagementGroup <id>` checks the selected event. With approval, `-Fix` grants Search Index Data Reader, Storage Blob Data Reader, Storage Table Data Reader and Foundry User (includes write access) on that event only. Verify the event is dedicated to Foundry first.
- For `validate-labs.ps1` and `fix-support-calls-seed.ps1`, you also need Search Index Data Reader, plus Storage Blob Data Reader and Storage Table Data Reader. **Grant the storage roles at subscription scope.** At management-group scope they still returned 403 after 45 minutes; at subscription or resource-group scope they work within about 2 minutes. A lab5-only rerun (`provision-lab5.ps1`) writes blobs and tables, so it needs the **Contributor** variants of both; with Reader it fails on a blob HEAD with 403.
- Record every grant you give yourself in `LOG.md`, so the organizers can remove them after the event.


## Reference

- [`scripts/faults.json`](scripts/faults.json): the fault catalog and the result contract.
- [`references/scripts.md`](references/scripts.md): each script in depth (the former per-script capability table, Lab 6 platform, core redeploy, AI Search replace, partial-lab rerun, Subscription Reader, project storage, participant telemetry).
- [`references/learnings.md`](references/learnings.md): limits, speed, precision, ARM and PowerShell gotchas, known gaps.
- [`LOG.md`](LOG.md), [`STATUS.md`](STATUS.md), [`runs/`](runs/): what was done, the current fault status, the run records.
