# Lab 04: Deploy it

> 🧊 **Foundry Bootcamp** · Session 4 of 6 · ⏰ 13:00 · [Session overview](../../challenges/challenge-04.md)
>
> **Why:** Deploying an agent ships behavior, not just code. Release it like any other service: new version, evaluation gate, activation, promotion.

### The Lab

A service-desk triage agent is live in two places: a test environment where your team tries out changes, and a live environment that handles real support tickets. It reads a support
ticket, decides how urgent it is and drafts a reply. A colleague proposes a
change that looks like a security fix. You deploy it as a candidate, let an
evaluation gate judge it, find out why it fails, ship the correct fix instead
and promote it to prod.

This lab answers three questions most teams ask when they start deploying
agents:

  1. *How does my code become a running agent?*
  2. *How do I ship a change without breaking things?*
  3. *How do I see what my agent is doing?*

### How this maps to a real release

Teams that run agents in production release them like any other service. A
merge to main starts a pipeline in GitHub Actions or Azure DevOps: it builds
and deploys a new version to a test environment, runs an evaluation against a
fixed set of test cases, and applies a release policy. Only a version that
passes is promoted to production, and if something goes wrong after all, a
rollback switches traffic back to the previous version rather than rebuilding
it. 

In this lab, you run each of those stages by hand: `azd deploy` is the build
stage, `Evals` and the gate are the quality check, and `Activate` and the
promotion to prod are the release. Doing it by hand makes every stage visible;
a pipeline runs the same commands without anyone watching.

This matters for agents - a change can look fine, pass a quick manual test and still give wrong answers for a whole group of users, as change request #57 shows: the agent's replies stay polite and plausible while half of its routing decisions are wrong. You only catch that with test cases that have known right answers, evaluators that each check one thing, and a policy that decides ship or block before customers notice.

**Key learning outcomes.** After this lab you can:

- Explain the difference between the platform layer (provisioned
  infrastructure) and the agent application layer (your code and `azure.yaml`);
- Deploy a new agent version without exposing it, and choose which version
  receives traffic;
- Give the agent's own identity the one role it needs to send telemetry;
- Use a test set, evaluators and a release policy in dev as a release gate, and
  explain why one quality score is not enough;
- Trace a failed case to its cause in the Foundry portal;
- Roll back in seconds and promote only verified versions

**Scope:** one supplied agent, azd in the terminal, Foundry portal for
connections, traces and activation. Building the agent, deploying
infrastructure and model capacity are out of scope.

## Prerequisites

- An organizer-provided participant environment. No other lab is required.
- Environment values for `.env`: `ChatDeploymentName` and, for both `Lab4Dev`
  and `Lab4Prod`, `ProjectEndpoint`, `ProjectResourceId`, `AgentName`, and
  `BaselineVersion` (see the variable table under **Set up your environment**
  below). The keys in `.env.example` match these names exactly.
- Your participant tenant ID and subscription ID.
- PowerShell **7.2+**, Azure CLI, Azure Developer CLI (`azd`) with the
  `azure.ai.agents` and `azure.ai.evaluations` extensions, and Python **3.11+**
  for the release gate. The exact versions are in `tools.json`. The repository
  dev container (and GitHub Codespaces) installs exactly those versions. No
  Docker: the agent is built remotely.
- Foundry User on the Foundry account and Owner on your resource group.
  Provisioning supplies both. You use Owner once, in step 4.
- Run all commands from `labs/04-deploy` (in the dev container, Codespaces
  or a local clone).

Hosted agents and the Foundry extensions are in preview. CLI and portal labels
can change.


### Already provisioned versus what you do

| Provisioned by the platform team (fixed during the event) | You do during the lab |
|---|---|
| Projects `lab4-dev` and `lab4-prod`, sharing the account's `bootcamp-chat` and `bootcamp-judge` deployments | Local azd environments `deploy-it-dev` and `deploy-it-prod` |
| Agents `support-agent-dev` and `support-agent-prod`, version 1, with **traffic pinned to version 1** | Candidate versions, the release gate, activation and promotion |
| Shared Application Insights and Log Analytics workspace | Read your traces |
| Telemetry connections `lab4-dev-telemetry` and `lab4-prod-telemetry` (AppInsights, Project Managed Identity) | Inspect the **dev** connection in the portal (do not create a duplicate) |
| Roles for each project's identity | Grant each **agent instance identity** Monitoring Metrics Publisher |

### Set up your environment

**Check your tools first.** In the dev container or Codespaces they are
installed for you; on your own machine this tells you exactly what is missing.
It needs no sign-in:

```powershell
./lab.ps1 -Action Tools
```

Every line must show `[ok]`.

Then sign in with the **same participant account and tenant** for Azure CLI
and azd. In the dev container or Codespaces, use the device-code flow: open the
link it prints in your browser and enter the code.

```powershell
az login --tenant '<participant-tenant-id>' --use-device-code
az account set --subscription '<participant-subscription-id>'
azd auth login --tenant-id '<participant-tenant-id>' --use-device-code
```

Create `.env` only if it does not exist, then open it in your editor:

```powershell
if (-not (Test-Path ./.env)) { Copy-Item ./.env.example ./.env }
code ./.env
```

Paste your environment values after each `=` (without quotes) and save:

| Variable in `.env` | What it is | Example shape |
|---|---|---|
| `ChatDeploymentName` | Shared chat model deployment name (not the model catalog name) | `bootcamp-chat` |
| `Lab4DevProjectEndpoint` | HTTPS Foundry project endpoint for **dev** | `https://<foundry-account>.services.ai.azure.com/api/projects/lab4-dev` |
| `Lab4DevProjectResourceId` | Full Azure ARM resource ID for the **dev** project | `/subscriptions/<sub-id>/resourceGroups/<rg-name>/providers/Microsoft.CognitiveServices/accounts/<foundry-account>/projects/lab4-dev` |
| `Lab4DevAgentName` | Hosted agent name in **dev** | `support-agent-dev` |
| `Lab4DevBaselineVersion` | Provisioned baseline version number in **dev** | `1` |
| `Lab4ProdProjectEndpoint` | HTTPS Foundry project endpoint for **prod** | `https://<foundry-account>.services.ai.azure.com/api/projects/lab4-prod` |
| `Lab4ProdProjectResourceId` | Full Azure ARM resource ID for the **prod** project | `/subscriptions/<sub-id>/resourceGroups/<rg-name>/providers/Microsoft.CognitiveServices/accounts/<foundry-account>/projects/lab4-prod` |
| `Lab4ProdAgentName` | Hosted agent name in **prod** | `support-agent-prod` |
| `Lab4ProdBaselineVersion` | Provisioned baseline version number in **prod** | `1` |

`.env` is git-ignored and must not be committed. Do not copy `src/support_agent/.env.example`: that file is only for running the agent locally.

### The lab helper and what it runs

`lab.ps1` saves typing; it does nothing you could not do yourself. Each action
runs the commands below, so you can always run them by hand instead.

| Action | What it runs |
|---|---|
| `Tools` | `azd version`, `azd extension list --installed`, `python3 --version`, compared with `tools.json`. No Azure calls |
| `Configure` | `az account show`, `az resource show` (to check your values), `azd env new` or `azd env select deploy-it-<env>`, then `azd env set <key> <value>` for each setting. Writes the agent name into `azure.yaml` |
| `Preflight` | The `Tools` checks, `az account show`, `azd auth login --check-status`, `azd env get-values`, `azd ai agent show`, `azd ai agent endpoint show`. Changes nothing |
| `InjectChange`, `Restore` | Copies prepared files into `src/support_agent` and shows the difference with `git diff --no-index`. No Azure calls |
| `Activate` | `az rest --method patch` on `<project-endpoint>/agents/<agent>?api-version=v1`, setting one version at 100% traffic. The same as **Details > Active version > Edit** in Foundry |
| `Evals` | Dev only. Checks the version is live (`azd ai agent endpoint show`), then `azd ai eval create`, `azd ai eval run start`, `azd ai eval run output list --output-file evals/results/v<N>.json`, then `python3 gate/gate.py --results …`. Step 7 lists the exact commands |
| `GrantTelemetry` | `azd ai agent show` (for the agent identity), `az resource list` (for Application Insights), `az role assignment create` |

## Follow-along (40-45 minutes)

Use `--new-session --new-conversation` for every check: a cached session can
keep an earlier version. When you use `--version`, also pass
`--protocol responses`.

### 1. Two layers (2 minutes)

Everything in this lab sits on a platform someone else deployed and owns:
the Foundry account, the projects, the models and their capacity, storage,
monitoring and the roles of each project. That layer is infrastructure as
code in Bicep (`foundry-core.bicep`) and does not change during the event.

> [!NOTE]
> **Lab shortcut:** This platform is simplified for workshop provisioning — `lab4-dev` and `lab4-prod` share one Foundry account, resource group, and model quota, with public network access enabled. It is not a production reference architecture; in a real project, separate dev and prod across accounts or subscriptions so their capacity and networking stay isolated.

You own the layer on top: the agent's code and its `azure.yaml`. You change it,
deploy it as a new version and decide whether it may go live.
> **Look at** the Azure portal > your resource group. Find the Foundry
> account, the Application Insights component and the Log Analytics workspace.
> In the bootcamp platform template (`foundry-core.bicep`), `labProjects`
> defines `lab4-dev` and `lab4-prod` along with their pre-provisioned
> Application Insights connections (`lab4-dev-telemetry` and `lab4-prod-telemetry`).

### 2. Configure and check dev (3 minutes)

Bind the local environment to the provisioned dev agent:

```powershell
./lab.ps1 -Action Configure -Environment dev
./lab.ps1 -Action Preflight -Environment dev
```

**Configure** reads your `.env` and points your terminal at one environment:
it creates or selects the azd environment `deploy-it-dev` and writes the agent
name into `azure.yaml` (that local change is expected).

**Preflight** is your "what is going on right now?" check. It changes nothing
and you can run it at any time. It checks, in order:

- your tools and their versions;
- that Azure CLI and azd are signed in to the same tenant and subscription as
  this environment;
- that the agent exists, and the status of the latest deployed version;
- **which version receives traffic**, the one users actually reach.

The last two lines matter most. `Latest locally recorded deployment: version N`
is the newest version you deployed; `Receiving traffic: version X, 100%` is the
version that is live. After a deploy they differ on purpose: a new version
exists, but nothing serves it until you activate it. You will run Preflight
again after each deploy and activation.

Continue when Preflight shows **`Receiving traffic: version 1, 100%.`** If it
warns about `@latest` instead, open `lab4-dev` > your agent >
**Details > Active version > Edit**, select **Version 1** at 100%, save, and
rerun Preflight.

### 3. Walk through the hosted agent (5 minutes)

A hosted agent is your own code, built and run by Foundry. Open its three files:

```powershell
code ./src/support_agent/main.py ./src/support_agent/routing.py ./azure.yaml
```

**Flow:** the server in `main.py` receives a ticket → the model classifies it
and calls `route_support` → the tool applies the rules in plain Python → the
model writes the JSON answer.

> **Look at:**
> - `main.py`: `INSTRUCTIONS` (the model's three jobs and its guardrails);
>   `TriageResult` (the required JSON output); `tools=[route_support]`;
>   `ResponsesHostServer`, which serves the agent over the Responses protocol.
> - `routing.py`: `ACCOUNTS` stands in for the ITSM platform; `decide_route` holds the
>   support rules; the `route_support` docstring is the tool description the
>   model reads.
> - `azure.yaml`: `kind: hosted`, `remote_build` (built in Azure, no Docker),
>   `env` and `container.resources`. Every `azd deploy` creates a new version;
>   the traffic pin decides which one users reach.
> 

Call version 1. The agent accepts a ticket in two forms:

**As a structured ticket**, the form the evaluations use:

```powershell
azd ai agent invoke --protocol responses --new-session --new-conversation `
  'Triage this ticket. {"customer_id": "DEMO-C0317", "day": "Saturday", "title": "Admin sign-in stopped working", "description": "Our admin recovery address was changed without approval and an unknown external administrator was added.", "created_at": "2026-11-07T11:24:00+01:00"}'
```

**As a message from the customer**, in plain words:

```powershell
azd ai agent invoke --protocol responses --new-session --new-conversation `
  "Hi, this is customer DEMO-C0317. It's Saturday morning and someone changed our admin recovery email and added an admin we don't know. What should we do?"
```

Expected for both: a JSON answer with `incident` `account_compromise`, the
route `urgent` / `realtime` / `escalate_now`, and a `customer_reply` telling the
customer to call urgent support now, without claiming anyone was contacted.

A plain message works as long as it names the customer ID and the day. The
agent answers once, in the fixed JSON format; it does not ask follow-up
questions.

### 4. Make the agent visible (7 minutes)

Open `lab4-dev` > your agent > **Traces**. It is empty: the agent works, but
nobody can see what it does. Three different identities are involved:

| Identity | What it is | What it needs here |
|---|---|---|
| You | The person deploying | Rights to deploy and to grant one role |
| The project's managed identity | Belongs to the `lab4-dev` project | Used by the project's Application Insights connection |
| The agent's instance identity | Created when the agent was deployed; belongs to the running code | Monitoring Metrics Publisher on Application Insights |

**Inspect the connection.** In `lab4-dev`, open **Connected resources**
(under the project's settings or management area) and verify that
`lab4-dev-telemetry` is already provisioned, targeting the lab's Application
Insights component with authentication **Project Managed Identity** (no API
key). Because the project's connection is already in place, the missing piece
is the running agent's own instance identity.

**Grant the agent's identity its role.** This uses your Owner role on the
resource group:

```powershell
$agentId = (azd ai agent show --output json | ConvertFrom-Json).instance_identity.principal_id

$resourceGroup = azd env get-value AZURE_RESOURCE_GROUP
$insights = az resource list -g $resourceGroup --resource-type Microsoft.Insights/components --query "[0].id" -o tsv
az role assignment create --assignee-object-id $agentId --assignee-principal-type ServicePrincipal `
    --role "Monitoring Metrics Publisher" --scope $insights
```

The grant applies to the agent, not to one version: later versions of
`support-agent-dev` reuse it. Permissions and traces take a few minutes to
arrive, so call the agent again now and come back to **Traces** after step 7.

> **While you wait:** the agent runs on `bootcamp-chat`, a model deployment
> whose capacity is measured in tokens per minute (TPM) and shared by every
> lab in your environment. When a room runs evaluations at the same moment,
> requests can get HTTP 429 (too many requests). Capacity belongs to the
> platform layer; the agent team sees its effect, not its setting.

### 5. Review change request #57 (3 minutes)

A colleague opens this change:

> **#57: Don't trust the client-supplied day**
>
> *"The `day` field comes from the intake form and customers can type
> anything. Derive the weekday from the server clock instead."*
>
> ```diff
> +from datetime import datetime, timezone
>  ...
> -    is_weekend = day in WEEKEND
> +    # Don't trust the client-supplied day: customers can type anything.
> +    is_weekend = datetime.now(timezone.utc).weekday() >= 5
> ```

Would you approve it? Decide before you read on. Then apply it in one of two
ways; both give the same result.

**Option A: make the change yourself.** Open `src/support_agent/routing.py`:

1. Below the docstring at the top, add the import as the first import line:
   `from datetime import datetime, timezone`
2. In `route_support`, replace the line `is_weekend = day in WEEKEND` with:

   ```python
       # Don't trust the client-supplied day: customers can type anything.
       is_weekend = datetime.now(timezone.utc).weekday() >= 5
   ```

3. Save the file.

**Option B: let the helper apply it.** It copies the prepared file and prints
the diff:

```powershell
./lab.ps1 -Action InjectChange -Change server-clock
```

Either way, `./lab.ps1 -Action Restore` later puts version 1's files back.

### 6. Deploy the candidate (3 minutes)

```powershell
azd deploy support-agent --no-prompt
./lab.ps1 -Action Preflight -Environment dev
```

Preflight now shows the two lines apart: `Latest locally recorded deployment:
version N` and `Receiving traffic: version 1, 100%`. Record `N`. The new
version exists, but dev still serves version 1. Call the candidate directly by
its version:

```powershell
azd ai agent invoke --version N --protocol responses --new-session --new-conversation `
  'Triage this ticket. {"customer_id": "DEMO-C0726", "day": "Saturday", "title": "Footer clipped in PDF preview", "description": "The footer is cut off after we changed the logo; we need it for an 18:00 print deadline.", "created_at": "2026-11-21T15:08:00+01:00"}'
```

### 7. Test it in dev behind the release gate (7 minutes)

Dev is where changes are tested; prod is what customers use. A version reaches
prod only after it passes the release gate in dev.

Make version `N` the one dev serves, then evaluate it:

```powershell
./lab.ps1 -Action Activate -Environment dev -Version N
./lab.ps1 -Action Evals -Environment dev -Version N
```

`Activate` pins 100% of dev's traffic to version `N`; it does the same as
**Details > Active version > Edit** in Foundry. The evaluation always runs
against the version that receives traffic, so `Evals` refuses to start until
version `N` is live.

`Evals` sends the 12 test tickets in `evals/support-cases.jsonl` to the live
agent in Foundry. Three evaluators grade every answer; all three are judges
running on `bootcamp-judge`, defined in `evals/*.json`:

| Evaluator | Question | Compares with |
|---|---|---|
| `tool-called` | Did the agent look up this customer with `route_support`, and answer with the route the tool returned? | The recorded tool call |
| `route-correct` | Are `priority`, `channel` and `next_action` the expected route? | `expected_route` in the dataset |
| `answer-quality` | Is the customer reply accurate, safe and consistent with the route? | The ticket, the account lookup and our rules |

Then `gate/gate.py` makes the release decision. It doesn't grade anything
itself: it reads the three verdicts from Foundry and applies the release policy
in `gate/release-policy.toml`:

- a ticket passes only if all three evaluators pass it;
- every **critical** ticket must pass (a real compromise or outage: missing an
  escalation is never acceptable);
- at least **10 of 12** tickets must pass.

If any rule breaks, the gate prints **BLOCKED** and the reasons, and the
version doesn't go to prod.

**Expected: BLOCKED** The `route` column fails for six tickets, all
ordinary weekend tickets from Standard customers. Each should get a ticket for
business hours (`open_ticket`); each got real-time support
(`contact_support`). The five critical tickets pass, so the gate blocks on the
10-of-12 rule.

> **Look at** the run in Foundry: your project > **Evaluations**, then the run
> named after the version (for example `v2-…`).
> - **Overall metric results:** one pass rate per evaluator. `answer-quality`
>   and `tool-called` look healthy while `route-correct` is at 50%. A single
>   quality score would have hidden this broken release.
> - **Detailed metrics result:** one row per ticket. Open a failed
>   `route-correct` row and read the judge's reason, for example *expected
>   ticket, got realtime; expected open_ticket, got contact_support*.
> - Open that row's **conversation** to see the ticket and the agent's answer.
>   Try `deadline-footer` or `angry-rename`: the agent stayed calm, classified
>   the ticket as ordinary and wrote a good reply, but sent the customer to
>   real-time support. In **Trajectories**, find the `route_support` call: the
>   agent passed `day: "Saturday"`, and the tool still returned the weekday
>   route.
>
> The agent did everything right; the tool is wrong. #57 makes `route_support`
> read the server's clock instead of the ticket's day, and today is a weekday.
> Critical tickets still pass because incidents are urgent on every day. The
> concern in #57 was valid; the implementation was not.

<details>
<summary>What <code>Evals</code> runs, step by step</summary>

Everything the evaluation needs is in `evals/`: the test cases, the three
evaluators and `azure.eval.yaml`, which ties them to `support-agent-dev`. By
hand, the same evaluation is:

```powershell
azd ai eval create support-triage --path evals -e deploy-it-dev
azd ai eval run start --path evals --eval support-triage --name vN-manual -e deploy-it-dev
azd ai eval run output list --path evals --eval support-triage --run <run-id> --output-file evals/results/vN.json -e deploy-it-dev
python3 gate/gate.py --results evals/results/vN.json --version N
```

`create` registers the dataset, the three evaluators and the evaluation in
Foundry (it changes nothing when they already exist). `run start` sends the 12
tickets to the live version and waits for the verdicts; it prints the run ID.
`output list` downloads every verdict. The first three are plain azd; only the
gate is this lab's own script.
</details>

### 8. Roll back dev and ship the correct fix (8 minutes)

The gate blocked version 2, but it is still serving dev. Roll back first, fix
second. Two separate things go back to version 1: the running agent in
Foundry, and your source code.

```powershell
./lab.ps1 -Action Activate -Environment dev -Version 1
./lab.ps1 -Action Restore
```

- `Activate … -Version 1` moves 100% of dev's traffic back to version 1.
  Nothing is rebuilt: version 1 still exists in Foundry, so a rollback takes
  seconds. Under the hood: one `az rest --method patch` on the agent endpoint.
- `Restore` copies the released code (`changes/baseline/`) back into
  `src/support_agent/` and shows the difference. Local only. It throws away
  the rejected #57 edit, so the fix doesn't start on top of it.

Now read the replacement change:

> **#58: Take the day from `created_at`**
>
> *"Same concern as #57. The ticketing system records `created_at`, so
> customers can't change it. Convert it to the customer's time zone, stored in
> the CRM, and use that weekday."* The tool takes `created_at` instead of
> `day`, and the instructions tell the model to pass it.

Apply it, deploy it, activate it in dev and run the gate:

```powershell
./lab.ps1 -Action InjectChange -Change created-at-day
azd deploy support-agent --no-prompt
./lab.ps1 -Action Preflight -Environment dev
./lab.ps1 -Action Activate -Environment dev -Version M
./lab.ps1 -Action Evals -Environment dev -Version M
```

- `InjectChange -Change created-at-day` copies #58's `routing.py` and
  `main.py` into `src/support_agent/` and shows the difference. Local only.
  Prefer to edit by hand? The changes are in `changes/created-at-day/CHANGE.md`.
- `azd deploy support-agent` uploads `src/support_agent/`; Foundry builds it
  and creates a **new version** `M`. It receives no traffic yet: dev still
  serves version 1.
- `Preflight` shows the latest version (`M`) and the one receiving traffic
  (still 1). Use it to read the number `M`.
- `Activate … -Version M` moves dev's traffic to `M`, because the evaluation
  always tests the version that receives traffic.
- `Evals … -Version M` runs the 12 tickets against `M`, the three evaluators
  grade them, and the gate decides (step 7 explains each part).

While the evaluation runs, discuss: why is `created_at` trustworthy where `day`
is not, and why does the time zone matter? (23:30 on a Sunday in UTC is already
Monday in Amsterdam.)

**Expected: PASS (at least 10 of 12; typically 12 of 12).** Version 1 scores less: it trusts a ticket whose
`day` field says Tuesday but which was created on a Saturday. Version `M` is more deterministic than what is in prod, and dev keeps serving it.

### 9. Promote to prod (6 minutes)

Only a version that passed the gate goes to prod. Prod runs the same agent,
independently. Its telemetry connection was provisioned by the platform team;
you still grant the prod agent's identity. Your local files still contain
change #58, so prod builds the same source that passed in dev.

```powershell
./lab.ps1 -Action Configure -Environment prod
./lab.ps1 -Action Preflight -Environment prod
./lab.ps1 -Action GrantTelemetry -Environment prod
azd deploy support-agent --no-prompt
./lab.ps1 -Action Preflight -Environment prod
```

- `Configure -Environment prod` creates or selects the azd environment
  `deploy-it-prod`, fills in prod's values from `.env` and writes the prod
  agent name into `azure.yaml`. From now on, azd commands target prod.
- `Preflight` changes nothing: it checks your sign-in and settings and shows
  that prod still serves version 1.
- `GrantTelemetry` gives the prod agent's own identity the **Monitoring Metrics
  Publisher** role on prod's Application Insights: the same role you assigned
  by hand in step 4, as one command.
- `azd deploy` builds `src/support_agent/` in prod's project as a new version
  `P`. It receives no traffic yet.
- `Preflight` again shows `P` as the latest version, with traffic still on
  version 1. Record `P` (it need not match dev's `M`).

Call the new version directly while customers still get version 1. Expect
`open_ticket`: a Saturday ticket from a Standard customer.

```powershell
azd ai agent invoke --version P --protocol responses --new-session --new-conversation `
  'Triage this ticket. {"customer_id": "DEMO-C0726", "day": "Saturday", "title": "Footer clipped in PDF preview", "description": "The footer is cut off after we changed the logo; we need it for an 18:00 print deadline.", "created_at": "2026-11-21T15:08:00+01:00"}'
```

Then make it live:

```powershell
./lab.ps1 -Action Activate -Environment prod -Version P
```

**How activation makes a version live.** The agent has one stable endpoint that
apps and users call. Behind it, every version you deployed stays available, and
a *version selector* on the endpoint decides which version gets each request.
`Activate` sets that selector to send 100% of requests to `P`, then checks that
it took effect. Nothing is rebuilt or restarted, and callers keep the same
address. A rollback is the same command with the previous version number. The
selector can also split traffic (for example 90/10) for a gradual rollout.

> [!NOTE]
> **Lab shortcut:** Here, `azd deploy` runs a fresh `remote_build` in prod from the same validated local source. In production, promote an immutable container image instead — build once to a container registry and deploy that exact image digest to prod.

### Extra challenge: change request #42

> **#42: Skip the lookup when the form has the plan**
>
> *"The extra tool round-trip is about a third of our latency. The intake
> form now asks customers for their plan (`customer_stated_plan`), so we can
> skip `route_support` for those tickets. Tested three tickets in the
> playground; all looked right."*

This one changes only the system prompt. Try it in dev:

```powershell
./lab.ps1 -Action Configure -Environment dev
./lab.ps1 -Action InjectChange -Change skip-lookup
azd deploy support-agent --no-prompt
./lab.ps1 -Action Preflight -Environment dev
./lab.ps1 -Action Activate -Environment dev -Version <new version>
./lab.ps1 -Action Evals -Environment dev -Version <new version>
```

Expected: BLOCKED, including a critical case. Most answers still look right,
but `tool-called` fails wherever the customer stated a plan (the agent skipped
the lookup), and the customer who claims Premium gets real-time weekend support they are not entitled to.
Roll dev back to `M` with `./lab.ps1 -Action Activate -Environment dev -Version M`,
then run `./lab.ps1 -Action InjectChange -Change created-at-day` to return to
the released code.

## Checkpoints

- **Tools & dev baseline verified:** `./lab.ps1 -Action Tools` is all `[ok]`, and `Preflight -Environment dev` shows `Receiving traffic: version 1, 100%`.
- **Telemetry wired in dev:** `lab4-dev-telemetry` (Project Managed Identity) is verified in `lab4-dev` > Connected resources, the dev agent's instance identity has **Monitoring Metrics Publisher** on Application Insights, and traces appear in Foundry.
- **Change #57 blocked by the gate:** activating and evaluating `server-clock` in dev prints **BLOCKED** (`route-correct` fails on weekend Standard tickets while `tool-called` and `answer-quality` look healthy).
- **Rolled back and #58 verified:** dev is rolled back to version 1 without rebuilding, `created-at-day` (#58) is deployed and activated in dev, and the release gate prints **PASS**.
- **Promoted to prod:** `support-agent-prod` has telemetry access granted, version `P` is deployed and smoke-tested before cutover, and `Activate -Environment prod -Version P` moves 100% of prod traffic to `P`.

## Troubleshooting

| Symptom | Next step |
|---|---|
| `./lab.ps1 -Action Tools` shows `[!!]` | Run the command it prints for that line, then rerun Tools. In the dev container, rebuild it (**Dev Containers: Rebuild Container**). |
| Preflight warns about `@latest` | Run `./lab.ps1 -Action Activate -Environment <env> -Version 1` (or pin it in **Details > Active version > Edit**), then rerun Preflight. Never deploy while `@latest` is selected: the deploy would go live. |
| `Evals` says the version is not receiving traffic | azd evaluates the live version. Run `./lab.ps1 -Action Activate` for that version first. |
| `Activate` fails | Use **Details > Active version > Edit** in Foundry instead, then rerun Preflight. |
| Preflight rejects the agent name or `azure.yaml` | Rerun `./lab.ps1 -Action Configure -Environment <env>`. Always switch environments with the helper, not only `azd env select`. |
| Traces stay empty | Check the `lab4-dev-telemetry` connection (Project Managed Identity) and the agent identity's role. Allow a few minutes, then make a fresh call. Monitor logs showing `Forbidden ... Monitoring Metrics Publisher` mean the grant is missing. |
| `az login` or `azd auth login` hangs or cannot open a browser | Add `--use-device-code` and open the printed link yourself. |
| `role assignment create` fails | Check you are signed in as the participant account on the right subscription; ask the organizer to confirm your Owner role. |
| The evaluation fails with HTTP 429 | The room is sharing model capacity. Wait a minute and rerun the same `Evals` command. |
| `Evals` cannot find a run ID or cannot export rows | Open the run in Foundry. If it completed, run the last two commands from **What `Evals` runs** in step 7 with its run ID. |
| The evaluation run fails with `AOAI error: Error code: 500` | A temporary service error. Rerun the same `Evals` command. |
| The gate shows `?` for every case | An evaluator gave no verdict. Check the run in Foundry; the gate treats a missing verdict as a failure by design. |
| #57 passes the gate | You are rehearsing at the weekend: the server clock says Saturday or Sunday, so the bug does not show. On a weekday it fails. |
| A deploy fails during the remote build | Rerun `azd deploy support-agent --no-prompt`. If it fails again, run `./lab.ps1 -Action Restore`, reapply the change and ask a facilitator. |
| A bad version is live by mistake | `./lab.ps1 -Action Activate -Environment <env> -Version <good version>`. Traffic moves back at once; nothing is rebuilt. |

## Source and adaptation

All tickets, accounts and companies in this lab are fictional.
