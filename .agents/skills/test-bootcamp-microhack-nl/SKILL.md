---
name: test-bootcamp-microhack-nl
description: Test a branch of this bootcamp end to end in the NL MicroHack console (netherlands.microhack.cloud). Use when asked to test, validate or provision the bootcamp, a branch or a PR in MicroHack NL.
---

# Test the bootcamp in MicroHack NL

The test case is one question: **does a branch of this repository provision successfully through the NL MicroHack console?** You scan the branch, import it as a content pack (overriding an earlier import when needed), create an event, and provision users and infrastructure. The test is **green** when the console's provision step succeeds, and **red** otherwise.

Console: <https://netherlands.microhack.cloud/>

Drive the console with the `browser-use` skill (Copilot Browser): it is a web console, so browser use is the right tool and computer use (desktop app UI) is not. Read button and field labels from the live page rather than assuming them; the console UI changes.

## Ground rules

- **The human signs in.** Authentication is Microsoft Entra, offered on the landing page when the session is unauthenticated. When you see a sign-in page, an MFA prompt or an account picker, stop and ask the user (`ask_user`) to complete it in the browser, then continue. Credentials and usernames stay with the user: keep them out of commands, files, commits and reports.
- **Region is the platform's call.** Leave region choices at the console's defaults; this repository deliberately ships no default region.
- **Pause when stuck.** If the console shows something these steps do not cover, ask the user rather than guessing. Creating an event and provisioning spend real Azure money, so confirm with the user before each of those two actions, quoting the console's cost estimate when it shows one.

## Steps

### 1. Pin the branch

Determine the branch under test (ask if not given). The console reads the public GitHub repository, so the branch must exist on `origin` with every commit you intend to test:

```powershell
git fetch origin
git --no-pager log -1 --format='%H %s' origin/<branch>
```

Create a detached worktree at that SHA for every later local check and file read (steps 3 and 7), so they inspect the tested revision rather than your current checkout:

```powershell
git worktree add --detach "$env:TEMP\bootcamp-test-<sha>" <sha>
```

Done when you have the branch name, the full commit SHA on `origin` and a worktree at that SHA, and the user has confirmed any unpushed work is either pushed or deliberately excluded.

### 2. Open the console

Check that Copilot Browser is available: the `browser-use` skill is listed and its browser tools (for example `list_browser`) respond. If it is not activated or does not respond, tell the user that Copilot Browser is required for this test, offer to run the `activate` skill (or `doctor` to diagnose a broken install), and wait for their answer. Do not continue with computer use or another workaround.

Open the console URL in an Agent Tab. Hand over for sign-in as described above.

Done when Copilot Browser is confirmed available and the authenticated console landing page is visible.

### 3. Scan the branch

Start a scan or import from repository URL `https://github.com/JoranBergfeld/foundry-bootcamp` with the branch from step 1. The content folder is the **repository root**.

Done when the scan reports **one valid hack** for the bootcamp. A scan reporting 0 valid hacks usually means `walkthrough/solution-01.md` to `solution-06.md` are missing or malformed: run `pwsh -NoProfile -File .\tests\content-pack\check-pack.ps1` locally, run it in the step 1 worktree, report the result and stop.

### 4. Import the content

Import the scanned hack. If the console reports that this hack is already imported, choose the override or re-import option so the event uses this branch, not a stale import. Note which one you used.

Done when the console reports a successful import with no `lab-defaults.json` or `contentPreparation` error. An invalid `labautomation/lab-defaults.json` fails the import while the previously published version stays online, so a "success" that still shows old content is red.

### 5. Create an event

Create a new event for the imported hack with the smallest viable size: **one participant**, the shortest duration the console allows. Name it so it is traceable to the run, for example `bootcamp-test-<short-branch>-<yyyyMMdd-HHmm>`. Confirm with the user before submitting.

Done when the event exists and you have its name and console URL.

### 6. Provision users and infrastructure

The console imports a mutable branch, so first re-run the step 1 commands and confirm `origin/<branch>` still points at the recorded SHA; if the console shows the imported commit, it must match too. On a mismatch, tell the user and re-import (step 4) rather than provisioning an untracked revision. Then start provisioning for the event. Confirm with the user before starting. Provisioning runs the global hook (`labautomation/global-event-deploy.ps1`, optional AI platform) and then `labautomation/deploy-lab.ps1` per participant; it commonly takes well over 30 minutes because it indexes 100,000 tickets, ingests evaluation files and deploys lab5. Poll the event status at a calm interval (every few minutes), reloading the page rather than clicking repeatedly.

Done when the provision step reaches a terminal state:

- **Green**: the provision step shows success. Where the console exposes them, check that the participant dashboard lists the `HackboxCredential` values (for example `FoundryProjectEndpoint`, `BaselineIndexName`); they are only published after a fully successful hook run.
- **Red**: the step failed or timed out. Open the deployment log and capture the first real error, not the final summary line.

### 7. Diagnose a red run

Match the captured error against the known failure modes in `labautomation/README.md` from the step 1 worktree (operator prerequisites, model policy `InvalidResourceProperties`, quota/region and Search Serverless availability, Foundry subdomain routing 404s, Storage network access). Record the likely cause and the evidence. Diagnose only; code fixes go through a pull request per `AGENTS.md`.

Done when the failure has a stated cause with a quoted log line, or is explicitly marked "cause unknown" with the log excerpt.

### 8. Report

Reply to the user with:

- Verdict: **green** or **red**.
- Branch and full commit SHA tested.
- Scan and import result, including whether you overrode an existing import.
- Event name and console URL.
- For red: the quoted error and the diagnosis from step 7.
- The event's current state, and a question whether to keep it for a participant walkthrough or delete it. Leave cleanup to the user's answer.

When the test was run for a pull request or issue, offer to post this report there. Remove the step 1 worktree with `git worktree remove "$env:TEMP\bootcamp-test-<sha>"`.
