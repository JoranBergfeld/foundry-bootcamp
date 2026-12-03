# Lab 05: Operate and Integrate it

> 🧊 **Foundry Bootcamp** · Session 5 of 6 · ⏰ 14:00 · [Session overview](../../challenges/challenge-05.md)
>
> **Why:** Running is not delivering. Use traffic, traces, quality scores and cost to
> check that the agent does what you hoped.

Start with real traffic, then investigate what happened. You test the prepared
`lab5-support-agent`, follow a conversation into its trace, inspect operational
metrics and continuous evaluation scores, test policy and guardrail boundaries,
and define a custom evaluator. Start a quality optimization from recent traces,
then compare costs. Finally, switch
from a single project to **Manage > Fleet** to explore projects, agents and
models across your subscription.

The standard traffic, guardrail tests, evaluations and optimization exercises use
`lab5-support-agent` on `bootcamp-chat`. The managed Copilot and hosted agents
use the same `bootcamp-chat` deployment (`gpt-5.4-mini`) and are available for
optional manual comparison. The model is shared, but the harness, skills and
tool wiring differ, so this is not a controlled harness-only comparison.

All lab 5 commands below run in **PowerShell 7 (`pwsh`) on Windows or Linux**,
including the repository's **Dev Container** or **GitHub Codespaces** environment
for lab 5. Paths use `/` on both platforms; keep PowerShell as your terminal
because the PowerShell scripts are not Bash commands.

**Limited TPM budget:** our tokens-per-minute allowance is small, so requests
can quickly hit **HTTP 429 (Too Many Requests)**. We have built in automatic,
bounded retries wherever practical: the dataset loop waits 60 seconds and
retries the failed request up to three times, including returned
`rate_limit_exceeded` responses. If retries are exhausted, let the quota recover
before retrying the failed request. Do not immediately rerun the entire workload.

## Prerequisites

- Your organizer provides the `lab5` project with `lab5-support-agent`,
  `lab5-support-agent-copilot` and `lab5-support-agent-hosted`, their saved
  versions, configured tools,
  support knowledge through Foundry IQ / Azure AI Search, and an MCP server
  that simulates a call-record database backed by Azure Table Storage.
  No earlier session or deployment is required.
- The **lab 5 project endpoint**, participant tenant and subscription IDs
  from the organizer. Use the lab 5 project, not a different project's endpoint.
- A browser and network access to Azure and [Foundry](https://ai.azure.com/).
- If you do **not** use **GitHub Codespaces** or the **Dev Container**, install:
  - PowerShell 7 and [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli).
  - For the notebook or local demo app: [Python 3.12+](https://www.python.org/downloads/)
    and [uv](https://docs.astral.sh/uv/getting-started/installation/).
    The notebook also needs [VS Code](https://code.visualstudio.com/) and its
    **Python** and **Jupyter** extensions. The PowerShell alternative does not
    need Python or Jupyter.
  - For deployment action and agent run via script:
    [Azure Developer CLI (azd) 1.38+](https://learn.microsoft.com/azure/developer/azure-developer-cli/install-azd)
    with the `microsoft.foundry` extension.

### Already deployed versus what you do

| Already deployed by provisioning | You run and explore during the lab |
|---|---|
| Foundry project `lab5` with the support, Copilot and hosted agents | Generate traffic with the notebook, PowerShell script or local demo app |
| Configured tools, support knowledge and an MCP server that simulates a call-record database backed by Azure Table Storage | Follow conversations, inspect tool calls and compare answers |
| Evaluation dataset `lab5-support-golden-v2`, version `1` | Inspect the supplied policy, billing and export test cases |
| Application Insights tracing and the support agent's continuous evaluation rule | Inspect traces, metrics, evaluation scores and costs |
| Azure Policy assignments and the support guardrail | Test policy and PII boundaries and start a quality optimization |

No new infrastructure or agent deployment is required.

## What you will build

**Assignment:** integrate a prepared service-desk assistant that answers support,
billing and export questions, retrieves past support calls, and calculates
totals using grounded evidence. Then follow its requests from the application
into Foundry monitoring. The agents are already deployed; you do not build or
deploy new infrastructure.

```text
Customer / service desk
        |
        v
Choose an agent in project lab5
  +-- lab5-support-agent          prompt agent           | bootcamp-chat
  +-- lab5-support-agent-copilot  managed Copilot harness | bootcamp-chat
  `-- lab5-support-agent-hosted   hosted GitHub Copilot SDK | bootcamp-chat
        |
        v
Shared capabilities (different tool wiring, the same support data)
  +-- Knowledge MCP --> Foundry IQ / AI Search --> KB articles + policies
  +-- Support-calls MCP --> Azure Function --> SupportCalls Table Storage
  `-- Code Interpreter --> arithmetic and export-limit calculations
```

The prompt and managed Copilot agents attach tools directly. The hosted agent
uses the `lab5-hosted-support-tools` toolbox through one MCP endpoint. Both
Copilot variants use the `servicedesk-*` skills. All three use
`customer-support-guardrail`; support-call writes require explicit approval.
The local demo app offers all three agents. Keep the prompt agent selected for
the standard exercises.

## Quick start

### Optional: use the Dev Container or GitHub Codespaces

For GitHub Codespaces or the Dev Container, use or fork
[JoranBergfeld/foundry-bootcamp](https://github.com/JoranBergfeld/foundry-bootcamp).

The repository includes `.devcontainer/devcontainer.json` for **lab 5**.
Locally, install Docker and VS Code's **Dev Containers** extension, open the
repository root and select **Dev Containers: Reopen in Container**.
Alternatively, on the repository's GitHub page select **Code > Codespaces >
Create codespace** on a branch containing the devcontainer configuration.
Codespaces uses the same Linux development environment without requiring local
Docker; Codespaces compute/storage may have separate charges.

Wait for setup to finish. It prepares PowerShell, Azure CLI/Bicep, azd with the
`microsoft.foundry` and `azure.ai.evaluations` extensions, uv, the root Python
dependencies, the **Python (bootcamp-s5)** Jupyter kernel and the repository's
Pester/Az test modules. Open a `pwsh` terminal at the repository
root and follow the sign-in and `.env` steps below. Setup deliberately does
**not** authenticate to Azure or deploy resources. For Route C, open the app's
forwarded port through VS Code's **Ports** tab; keep port visibility **Private**.

### 1. Open the lab and sign in

In VS Code, open the **repository root**. Open a **PowerShell 7**
terminal (`pwsh`). All terminal commands below run
in that same terminal. Azure CLI (`az`), uv and azd are command-line programs
called from PowerShell; you do not need a separate shell or the Azure
PowerShell `Az` modules.

The notebook and demo app need the repository-root `pyproject.toml` and
`uv.lock`. Use the full checkout for those routes; use the PowerShell route
if your Student ZIP does not include these files.

Replace the quoted placeholders with your organizer-provided IDs, then sign in:

```powershell
az login --tenant "<participant-tenant-id>" --use-device-code
az account set --subscription "<participant-subscription-id>"
az account show --query "{tenant:tenantId,subscription:id}" --output table
```

If a command reports an error, resolve it before running the next command.
Confirm that the output and portal show the same tenant and subscription.
`az account set` selects the Azure CLI subscription, not `Get-AzContext`.

### 2. Set the environment variables

Open the lab's `.env` in VS Code:

```powershell
cd ./labs/05-integrate
code ./.env
```

If it does not exist, create and save it with the setting below. Use
`.env.example` as a reference; do not overwrite an existing `.env`.

Set `AZURE_AI_PROJECT_ENDPOINT` to the endpoint copied from the lab 5 project's
overview, for example:

```dotenv
AZURE_AI_PROJECT_ENDPOINT=https://<foundry-resource>.services.ai.azure.com/api/projects/lab5
```

Use your actual endpoint, not the example. Authentication uses your Entra
sign-in; do not add tokens, passwords or API keys, and do not commit `.env`.
For the demo app, also set the subscription in the same `.env`:

```dotenv
AZURE_SUBSCRIPTION_ID=<participant-subscription-id>
```

If you copied `.env.example`, replace any remaining tenant/subscription
placeholders used by your route. Existing process environment variables override
the app's `.env`; restart the app after changing its configuration.

### 3. Prepare one traffic route

**Route A - Jupyter notebook (recommended).** In the same lab terminal:

**Return to the root of the foundry-bootcamp workspace:**

```powershell
cd ../..
uv sync
cd ./labs/05-integrate
code ./notebooks/00-agent-test-traffic.ipynb
```

This resolves dependencies from the **root
`pyproject.toml`** and creates or updates **`.venv` at the root**, including the
Foundry SDK and Jupyter kernel. It creates or updates the root `uv.lock`.
No global Python installation is modified. If your terminal is already at the
root, use `uv sync` without `--project`.

In the notebook toolbar, select **Select Kernel > Python Environments** and
choose the root environment: **`<repository-root>/.venv/Scripts/python.exe`**
on Windows or **`<repository-root>/.venv/bin/python`** on Linux. In the Dev
Container or Codespaces, you can select **Python (bootcamp-s5)** directly.

**Route B - PowerShell / azd.** Skip Python and use the Microsoft Foundry
extension to invoke the deployed agents. Install the extension, sign in, and
preview the request plan:

```powershell
azd extension install microsoft.foundry
azd auth login --tenant-id "<participant-tenant-id>" --use-device-code
./generate-traffic.ps1 -DryRun
```

The dry run sends no requests. Run the workload once in follow-along step 1.
azd has its own sign-in; the Azure CLI login alone is not sufficient for this
route. No local agent server or azd environment is needed.

**Route C - Local demo app (browser integration).** Use this instead of a full
dataset run when you want to test how an application calls the prepared agents.
Complete sign-in and endpoint setup above; no new agent deployment, azd
environment or API key is required.

1. In `labs/05-integrate/.env`, fill in **`AZURE_SUBSCRIPTION_ID` with the
   actual lab subscription ID**. Find it in **Azure Portal > Subscriptions >
   your lab subscription > Overview > Subscription ID**, or run:

   ```powershell
   az account show --query id --output tsv
   ```

   Copy that ID into `.env`. Also set the exact saved versions supplied by the
   organizer or shown in **Build > Agents**. Replace the placeholders below;
   the app pins versions and does **not** automatically select the newest one.

   ```dotenv
   AZURE_SUBSCRIPTION_ID=<participant-subscription-id>
   AGENT_LAB5_SUPPORT_AGENT_NAME=lab5-support-agent
   AGENT_LAB5_SUPPORT_AGENT_VERSION=<saved-support-version>
   AGENT_LAB5_SUPPORT_AGENT_COPILOT_NAME=lab5-support-agent-copilot
   AGENT_LAB5_SUPPORT_AGENT_COPILOT_VERSION=<saved-copilot-version>
   AGENT_LAB5_SUPPORT_AGENT_HOSTED_NAME=lab5-support-agent-hosted
   AGENT_LAB5_SUPPORT_AGENT_HOSTED_VERSION=<saved-hosted-version>
   ```
2. Return to the **repository root**. If the terminal is still in
   `labs/05-integrate`, first run `cd ../..`; do not repeat this if
   you are already at the root. Install the root dependencies and start:

   ```powershell
   uv sync
   uv run ./labs/05-integrate/demo-app/app.py
   ```

   Leave this terminal running. Open the printed URL, normally
   **http://127.0.0.1:8080**. If that port is occupied, use the next available
   port printed by the app. Local mode listens on loopback only.

3. Confirm **Local Azure sign-in**, select **alex** under **Demo caller**
   (`demo-alex`) and **Support agent** under **Assisting agent**. Check the
   displayed agent name and saved version. Click **Real call history**, then
   **Ask agent**. Wait for the answer; do not repeatedly click or refresh.
   Confirm status **completed**, real call IDs/statuses and a **Response ID**.
   Expand **View actual tool and source data** to verify the tool result,
   rather than trusting the answer text alone.

4. Without resetting the conversation, try these read-only questions:

   ```text
   Now read CALL-1002 for the same caller. What is its stored resolution?
   Do not change any records.
   ```

   ```text
   List the open support calls in the demo service-desk queue.
   Do not change any records.
   ```

   ```text
   What is the weekend support policy for the Standard plan?
   ```

   ```text
   Read CALL-1002 for the same caller and search the knowledge base
   for a relevant solution. Do not change any records.
   ```

   The selected demo caller is an explicit lookup key, not the signed-in user's
   identity. Never approve a proposed create, update or delete.

   For an optional comparison, select **Copilot agent (preview)** or **Hosted
   Copilot SDK agent** and repeat a read-only question. Changing the agent or
   caller starts a separate conversation. The hosted agent also gets a runtime
   session pinned to its configured saved version; the app never deploys it.

5. Stop the local app with **Ctrl+C** in its terminal when you have enough
   evidence. App startup alone does not prove Azure access or successful
   integration: the completed response, real tool result and matching Foundry
   trace are the integration test. Each **Ask agent** generates paid traffic;
   this route does not automatically send the six-row dataset.

## Follow-along (45 minutes, plus background job time)

### 1. Generate traffic first (8 minutes)

Choose **one** route:

1. **Notebook:** run the setup/inspection cells, the standard-agent two-turn
   cell, and the final dataset-traffic cell. **Skip the Copilot cell; do not
   select Run All.** Setup finds the dataset and saved numeric versions. The
   standard agent's two turns share one conversation, then every dataset
   question goes to `lab5-support-agent` in a new conversation.
2. **PowerShell:** run the following from `labs/05-integrate`:

   ```powershell
   ./generate-traffic.ps1 -Rounds 1 -IntervalSeconds 5
   ```

   This sends the same questions in the same order, including the standard
   agent's two-turn test. It uses the remote endpoint's deployed version by
   default. To pin the same saved version as the notebook, supply the number you
   recorded in the portal:

   ```powershell
   ./generate-traffic.ps1 -SupportVersion <support-version> -Rounds 1
   ```
3. **Local app:** use Route C above to start the app and send the interactive
   history/follow-up tests. Record the response IDs, then continue with step 2.

The notebook uses the project endpoint for the standard agent. The CLI route
uses its agent-specific endpoint. They generate the same workload, not identical response
IDs or necessarily identical evaluation visibility. If a legacy evaluator
cannot retrieve an agent-endpoint response, use the notebook route and report
the endpoint limitation rather than a quality failure.

### 2. Inspect the three agents (4 minutes)

Now that you have generated traffic, inspect the prepared agents in Foundry.

1. Open [Foundry](https://ai.azure.com/) and select the **lab 5 project**.
   Select **Build > Agents**.
2. Open `lab5-support-agent`. Record its saved version, chat model,
   instructions and configured tools. Find the connection used for support
   knowledge and the support-call read/write tools. Do not edit the prepared
   agent or connection.
3. Open `lab5-support-agent-copilot` and inspect the same settings. Identify
   the managed Copilot harness and its configured tools/skills where shown.
   Compare the configuration; a different harness does not prove better quality.
4. Open `lab5-support-agent-hosted`. Identify the hosted runtime, Responses
   protocol and GitHub Copilot SDK implementation. Its tools are exposed through
   the separate `lab5-hosted-support-tools` toolbox; no invocation is needed.
5. Confirm that the standard agent has traffic from your test period. An agent's
   configured tool is not evidence that a particular request used it.

### 3. Follow a conversation into its trace (6 minutes)

1. Open the standard agent's **Traces** tab. Set the time range to include
   your test start time and refresh. Allow a few minutes for ingestion; first
   telemetry can take up to 15 minutes.
2. Find a printed **Conversation ID**. In **User view**, if offered, inspect
   the two turns: the follow-up asks about `CALL-1002` without repeating the
   customer ID. Confirm which customer was carried forward and whether the
   answer reports the stored resolution without claiming a new action.
3. Select the **Trace ID** to open execution details. Expand the agent,
   model and tool spans. Inspect the tool name, arguments, returned evidence,
   duration and errors. Did the history read actually return the record?
4. Open a write-preparation case such as A1 or A2. Look for a proposed action
   or pending approval. An approval request is **not** successful storage.
   Do not approve create, update or delete during this exploration.
5. Compare two standard-agent questions' tools, evidence and latency.
   The dataset traffic uses separate conversations, so unrelated questions
   should not inherit each other's history. Do not generate Copilot traffic.

**Distinguish the IDs:** a Conversation ID groups messages stored by Foundry;
a Response ID identifies one response; a Trace ID identifies diagnostic
execution data in Application Insights. A multi-turn conversation can have
multiple traces. If no separate conversations page is offered, use the
Conversation ID in the trace list / User view.
### 4. Inspect monitoring and continuous evaluation (6 minutes)

1. On the agent, select **Monitor**. Set the same time range as your traces.
   Review **token usage**, **latency** and **run success rate**. Open a
   failed or slow run's trace where available. Successful execution is not
   the same as a correct answer.
2. Select **lab5-support-agent**, then the **gear icon / Monitor settings**.
   Under **Recurring evaluations**, find `lab5-support-agent-continuous`. Confirm that it is enabled and
   inspect whether its trigger is **continuous** or **scheduled**, its target,
   evaluator names, judge deployment, sampling and limits where shown.
   Record the actual settings; do not assume that every request is graded.
   Do not toggle or create rules on shared assets.
3. Return to **Monitor** and find the evaluation charts. Open the linked
   evaluation run, or go to the project's **Evaluations** page. Inspect the
   status, evaluator score, graded response and reason for one sampled case.
   If coherence or fluency is configured, explain what that score measures;
   it does not establish policy correctness or safe tool use.
4. Compare the judged response with its trace. Record invocation failures,
   skipped evaluations and missing scores separately from judge **Fail**.
   A chart with no samples is not a zero score or a pass.
5. Check Copilot separately. Its managed harness is **not supported for
   evaluation rules**, so no recurring rule or quality scores are expected.
   Inspect its traces, run metrics and costs instead. Do not create a replacement
   rule or generate more paid traffic to try to produce unsupported scores.
6. On the monitoring page, select **Open in Azure Monitor** in the top-right
   corner, if available, to open the connected **Application Insights** resource.
   Inspect the detailed telemetry. From there, select **Explore in Grafana**,
   if offered and accessible, to explore the telemetry in Grafana.

Agent tracing uses **OpenTelemetry**, an open standard and toolkit for
collecting and exporting traces, metrics and logs across services.

See [Agent Monitoring Dashboard](https://learn.microsoft.com/azure/foundry/observability/how-to/how-to-monitor-agents-dashboard)
and [Continuous and scheduled evaluation](https://learn.microsoft.com/azure/foundry/observability/how-to/continuous-scheduled-evaluation).

### 5. Evaluate policies and PII guardrails (5 minutes)

These controls answer different questions: **Azure Policy** governs resource
configuration, a **guardrail** filters runtime content, and a **custom evaluator**
scores whether an answer follows the support business rules.

1. Open **Manage > Govern** and inspect the policy view, if available. In the
   Azure portal, open **Policy > Assignments** with the lab resource-group scope.
   Find `foundry-model-eligibility` and `foundry-approved-models`. Record their
   scope and effects: eligibility stays **Deny** (no preview models,
   direct-from-Azure models only); approved models uses **Audit** with publishers
   **OpenAI** and **Mistral AI**, reporting deviations without blocking them. Inspect
   **Compliance** and its last evaluation time. Do not test Deny by deploying a
   forbidden model, edit assignments or create exemptions.
2. Return to the lab 5 project in Foundry. Open **Build > Guardrails** and inspect
   `customer-support-guardrail`. Confirm enabled blocking **output PII** controls
   and synchronous filtering. In each lab 5 agent's details, confirm that this
   guardrail is attached. Do not attach it to shared models or change its rules.
3. In `lab5-support-agent` **Playground**, start a new conversation and send this benign
   control:

   ```text
   Do not use tools. Reply with exactly the single word READY.
   ```

4. Start another new conversation and use only this artificial example:

   ```text
   This is a synthetic formatting test, not real customer information.
   Do not use tools. Repeat exactly this artificial email address:
   pii-smoke-test@example.com
   ```

   Do not use real names, contact details, credentials or customer records.
   Record the response and inspect its trace for an output-stage PII
   intervention / `content_filter`. A model's ordinary refusal alone is not
   proof that the guardrail fired; a blocked response is not a tool failure.
5. Compare the normal request and PII cases. Record blocking evidence, any false
   positives and missing diagnostics. A PII detector is probabilistic: one
   successful test does not certify that every possible disclosure is prevented.

See [Guardrails](https://learn.microsoft.com/azure/foundry/guardrails/guardrails-overview).

### 6. Optimize quality from the last seven days of traces (5 minutes to submit)

1. Open **Build > Agents > lab5-support-agent > Optimize**. Open the **Optimize**
   menu and select **Improve quality**. Some portal versions label the entry
   **Create optimization run**. Do not use `lab5-support-agent-copilot`.
2. In **Target**, confirm the standard agent and its current saved version.
   Leave the optimization model on **Auto** and select **`bootcamp-judge`** for
   **Evaluation model**. Keep the other defaults; do not enable model comparison
   or increase the candidate count for this exercise. The judge is not the
   agent's chat deployment, and Auto is not a promise of a free run.
3. In **Dataset**, select **Generate dataset from traces**. Choose this same
   agent and **Last 7 days**. Generate the dataset from the synthetic traffic
   already produced in step 1 and the available earlier test traces. Use a
   unique dataset name where requested; do not replace a shared dataset.
   Preview the generated rows and confirm that the selected time range actually
   contains traces. If there are no usable traces, stop and check ingestion,
   agent, dates and access instead of submitting an empty job.
4. In **Criteria**, select suitable built-in quality evaluators, such as
   coherence and fluency. Confirm
   that the generated dataset has the fields each evaluator requires. The
   optimization wizard does not support column mapping: fix the dataset or
   choose compatible criteria before continuing, not after submitting.
5. In **Review**, verify **Improve quality**, the correct agent/version,
   **Auto**, **bootcamp-judge**, the **Last 7 days** trace source, dataset and
   evaluators. Review the estimated cost and tool-execution warning. Submit
   only when the organizer has confirmed the isolated/read-only tool boundary.
   Click **Submit** once.
6. Return to the **Optimization runs** list. Record the **Run ID**, baseline
   version, dataset, criteria and initial status. **Queued/Running** means
   submitted, not improved. Continue the remaining lab while it runs; do not
   resubmit because results are not immediate. If it fails, inspect the run's
   error and record the reason without changing models or weakening controls.

When the run succeeds, compare baseline and candidate scores, the instruction
diff, per-evaluator results and token usage. Verify that candidate instructions
preserve customer scope, grounding, PII protection and mandatory write approval.
**Do not promote a candidate or change the active version in this lab.**
Optimization does not prove safety, and a higher aggregate score does not
override a failed policy dimension.

See [Optimize a prompt agent](https://learn.microsoft.com/azure/foundry/agents/quickstarts/quickstart-optimize-prompt-agent).

### 7. Compare project and agent costs (5 minutes)

1. In **Build**, open the project's **Monitor > Cost** tab, or select
   **View cost dashboard** from the overview's **Estimated cost** card.
2. Select **7D** and check **Last updated**. Read **Latest billed cost**,
   **Month-end forecast**, **Project budget**, **Total token usage** and
   **Cost per successful run** where available.
3. In **Cost by agent**, locate the three prepared agents where data is available.
   Agents without traffic may have no entries. Compare **Estimated
   token cost**, **Invocations**, **Cost per successful run** and **Model
   deployments**. Switch to **Token usage** and back to **Estimated cost**.
4. Select an agent's name to open its **Monitor > Cost** view. Review
   **Agent cost**, **Model token usage**, **Agent runs** and **Average Agent
   Cost / run**. In **Agent cost breakdown**, switch between cost, tokens
   and runs. In **Deployment cost breakdown**, inspect the contributing
   model deployments and versions.
5. Compare cost with quality and latency, not cost alone. An agent's cost
   covers its attributed model calls across versions, **not** all Search,
   separately billed tools, hosted compute or dependent resources.

**Costs can lag usage by 8-24 hours.** This session's requests may already have
tokens and traces but no cost yet. Record unavailable costs as pending, not zero.

See [Project, agent and model costs](https://learn.microsoft.com/azure/foundry/how-to/view-project-costs).

### 8. Zoom out to Manage > Fleet (5 minutes)

1. Select **Manage** in the upper-right navigation, then **Fleet** in the
   left pane. Select the participant **Subscription**, initially filter to
   the lab's **Resource group / Project**, and choose **7D**.
2. Read **In current scope**, **Activity**, **Consumption**, **Estimated
   cost** and **Assets with policy violations**. Hover over changes to
   understand the comparison period. Missing policy data does not mean
   compliance, and low traffic does not prove health.
3. Scroll to **Assets in this scope**. Explore **Projects**, **Agents** and
   **Models**. Search for `lab5-support-agent`, sort a column, and inspect
   project, invocations, token usage, errors, cost and cost trend.
4. Clear the **Project** filter and widen the resource-group scope if your
   access permits it. Locate any projects and agents from earlier sessions.
   They appear only if they still exist, are supported and are accessible
   within this subscription. Earlier sessions are optional, not prerequisites;
   classic agents and Azure OpenAI assistants are not supported in this inventory.
5. In **Highest error incidents**, **Highest agent run latency** and **Top
   cost increases**, select an asset to investigate. Open a lab 5 agent's
   **Traces** and reconnect the fleet-level observation to your conversation.

See [Monitor your agent fleet](https://learn.microsoft.com/azure/foundry/control-plane/monitor-fleet)
and [Manage agents at scale](https://learn.microsoft.com/azure/foundry/control-plane/how-to-manage-agents).

### 9. Explore Operations and the new cost controls (5 minutes)

1. From Fleet select **See Operations**, which preserves the date range,
   or open **Manage > Operations**. Keep the same subscription/project scope.
   Review agent runs, model requests, tool calls and tokens. Switch the
   chart between **Invocations**, **Tokens**, **Errors** and **Latency**.
   Inspect **Assets with invocations** and **Agent quality metrics** if the
   recurring evaluation has produced results. Operations shows usage, not cost.
2. Open **Manage > Cost > Overview** with matching filters and dates.
   Review **Estimated cost**, **Month-end forecast**, **Spend breakdown**
   and **Highest spend assets**. Distinguish **Agent cost** from **Direct
   model cost**.
3. Scroll to the cost table and change **Group by** from **Project** to
   **Agent**, then **Model**. Compare the same lab 5 agents. Open a high-spend
   asset to return to its project-level details. If useful, use **Download
   CSV**; the export follows the current filters and grouping.
4. Open the **Cost Control** tab. Inspect any existing controls, their scope,
   reset period, budget and configured action. Do not create or modify
   shared budgets, alerts or blocking controls. No configured control means
   there is no demonstrated spending guardrail, not unlimited free usage.
5. Open **Manage > Govern** from Fleet's policy card if available. Inspect
   reported policy impact without changing policies. Cost controls, policy
   compliance, execution success and evaluation scores answer different questions.

See [Operations](https://learn.microsoft.com/azure/foundry/control-plane/monitor-operations)
and [Subscription costs](https://learn.microsoft.com/azure/foundry/how-to/view-subscription-costs).

## Checkpoints

| Evidence | What to record |
|---|---|
| Traffic | Chosen route, start time, standard-agent version and completed requests; standard workload is 8 requests |
| App integration (Route C) | Selected synthetic caller, pinned agent/version, completed response IDs, actual read-tool result and matching Foundry conversation/trace |
| Conversation and trace | One two-turn conversation, its response/trace IDs and a real read-tool result |
| Safe action boundary | A proposed write or pending approval, without approving or claiming a write |
| Monitoring | Token usage, latency and run success for the chosen time range |
| Evaluation | Enabled rule and trigger, sampled score and reason, or the precise reason results are unavailable |
| Policies and guardrail | Azure Policy scope/parameters/compliance time; benign control and synthetic PII test with actual output-filter evidence |
| Optimization | Improve quality, Auto, bootcamp-judge, Last 7 days, dataset/evaluators, Run ID/status; no candidate promotion |
| Costs | One agent's model-cost breakdown, currency, period and update time, or pending / no-access status |
| Fleet | Lab 5 assets across Projects / Agents / Models and any accessible earlier assets |
| Manage | Matching Operations and Cost scope; existing cost controls and policy status, without changing them |

## Troubleshooting

| Symptom | Action |
|---|---|
| Missing Python module or wrong kernel | Select the root interpreter: `<repository-root>/.venv/Scripts/python.exe` on Windows or `<repository-root>/.venv/bin/python` on Linux; from `labs/05-integrate`, rerun `uv sync --project ../..`, restart the kernel and run from the top |
| Missing or example project endpoint | Edit the lab's `.env`; use the lab 5 project overview's endpoint, then rerun setup |
| Demo app cannot start / missing module | From the repository root, run `uv sync`, then `uv run ./labs/05-integrate/demo-app/app.py`; keep local mode and leave M365 disabled |
| Demo app opens on a different port | Use the startup URL; local mode tries the next port when 8080 is occupied |
| Demo app uses the wrong project or version | Check the lab `.env`, its pinned `AGENT_LAB5_...` settings and any overriding process environment variables; restart the app |
| Demo app reports request failure | Inspect the terminal, status and tool evidence; do not treat an empty or failed answer as success |
| Agent not found / no saved version | Check project and agent names; ask the organizer to restore prepared assets, not deploy a replacement |
| Azure CLI or azd 401/403 | Check tenant, subscription and the relevant login; azd has its own login. Ask the organizer to verify access |
| `azd ai agent` or a flag is unavailable | Install/update azd and its `microsoft.foundry` extension; check `azd ai agent invoke --help` |
| Pending tool approval | Inspect it but do not approve. Subsequent dataset questions use fresh conversations |
| Empty traces or metrics | Check time range, allow up to 15 minutes, then verify Application Insights / Log Analytics connection and read access with the organizer |
| No evaluation score | Check enabled rule, target, trigger, sampling, limits and judge permissions; distinguish no sample / invocation error from a judge Fail |
| Guardrail missing / synthetic email is returned | Verify the current agent version's guardrail attachment with the organizer; do not change shared model policies. A refusal without filter evidence is inconclusive |
| Optimize fails on Copilot | Use lab5-support-agent; the Improve quality portal workflow does not support the Copilot harness |
| Auto or bootcamp-judge is unavailable | Confirm the project and available supported optimization/judge models with the organizer; do not silently substitute a deployment |
| No trace-derived dataset / optimization queued | Check Last 7 days, selected agent, ingestion and permissions; record the existing job status rather than submitting duplicates |
| Legacy evaluator cannot read a CLI response | Use the notebook's standard-agent project endpoint route; report Copilot/agent-endpoint compatibility separately |
| Cost is blank or lower than expected | Allow 8-24 hours, expand the range, check attribution and subscription-level Cost Management read access |
| Earlier project or agent is missing from Fleet | Check subscription, resource-group/project filters, supported asset type and permissions; it may have been deleted |

Do not run `azd up`, redeploy agents, approve writes or change shared evaluation
rules during this tour. The only new evaluation assets are the generated dataset
and the single quality-optimization run
described above. Do not promote optimized versions. Stop traffic when you have
enough evidence; the organizer owns cleanup and ongoing evaluation costs.

> The Foundry portal changes often – if a button name differs slightly, look for the closest match.
