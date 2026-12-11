# Shared Foundry core (organizers)

`deploy-lab.ps1` is the MicroHack **per-template, per-participant** hook shared
by all six labs. It is not a participant setup/reset script. It retains the
platform's five parameters: `DeploymentType`, `SubscriptionId`,
`ResourceGroupName`, `PreferredLocation`, and `AllowedEntraUserIds`.
There is no per-lab provisioning entry point or shared subscription-level
Foundry account. Each participant environment receives **one** Foundry account
(`foundry-bootcamp-<suffix>`) with shared model deployments and **one project per
lab**: `lab1`, `lab2`, `lab3`, `lab4-dev`, `lab4-prod`, `lab5` and `lab6`. It also
gets AI Search, Storage and Application Insights tracing (#16), the pre-indexed
baseline dataset (#17) and prepared evaluation assets (#31). Each lab's state stays
in its own project, so a participant can work on, or reset, one lab without touching
another's agents, connections or datasets. Model capacity lives in
[`lab-config.json`](lab-config.json); see [Models and resources](#models-and-resources).

After provisioning, run the read-only [lab readiness validators](validation/README.md)
against a participant subscription/resource group. They check all six labs,
including implicit project/participant data-plane permissions, and distinguish
missing assets from access errors and readiness evidence that needs a live check.

Lab5 is included by default in the same `foundry-core.bicep` deployment and hook.
It prepares project `lab5`, `lab5-support-agent` and
`lab5-support-agent-copilot`, four version-pinned service-desk skills, and
`lab5-support-calls-<suffix>` on Python 3.13 Flex Consumption. It reuses the
existing Storage, Search and monitoring. All three support agents use the
existing `bootcamp-chat` deployment (`gpt-5.4-mini`); no extra account is created.
The upstream `bootcamp-chat-test` deployment is retained for compatibility but
is no longer used by these agents; its configured capacity is still reserved.
Register `Microsoft.Web`, provide authenticated Azure CLI, and check
regional Flex quota before allocation. The MicroHack runner image has no azd, so
`azd-bootstrap.ps1` installs pinned azd 1.40.0 (SHA-256 verified from its GitHub
release) and the `azure.ai.agents`, `azure.ai.projects`, `azure.ai.skills` and
`azure.ai.toolboxes` extensions into a per-run temp directory. Extension installs
also use a private `TMPDIR`/`TMP`/`TEMP`, restored afterwards: azd stages dependency
archives at fixed filenames outside `AZD_CONFIG_DIR`, so concurrent participant
jobs otherwise corrupt or remove each other's downloads (checksum errors,
missing archives or `unexpected EOF`). Installs use `--force` to retain the
compatible pinned versions when another extension has installed newer dependency
versions. That azd uses the
platform's lab-isolated Azure CLI login (`auth.useAzCliAuth`), so the runner
needs outbound HTTPS to GitHub releases and the azd extension registry. An azd
already on `PATH`, such as an organizer's, is used unchanged and must have its
own login and those extensions.
Copilot deployment copies `lab5/azure.yaml`, `agents` and `skills` into a unique
writable temp directory per invocation. azd creates its `.azure` state there,
never under the read-only content mount. The copy is removed on success or
failure; reruns discover existing agent versions in Foundry rather than relying
on local azd state.
The Function uses managed identity for shared Storage and a system-key-protected
MCP endpoint. The key stays in its Foundry connection, never in hook outputs.
The lab5 project identity needs Storage Blob Data Contributor on the shared
Storage account so Foundry can persist skill assets; every lab project identity
gets that role, which portal File Search and toolbox uploads also need.

`dataset/lab5-assets-v1.zip` contains the supplied KB/policies, license and
40 synthetic calls and `support-golden-v2.jsonl`, excluding `support-call-tests.jsonl`. The hook uploads
private blobs, prepares native knowledge sources and vector indexes, and seeds
the shared `SupportCalls` Table through the Function. Support-call history and
CRUD use only the `lab5-support-calls` MCP service and Table Storage, never a
Search index. Reruns preserve existing Table records and reuse matching
agent/skill versions and Function packages.
The `servicedesk-calls` skill distinguishes queue lists from counts, reads the
current call before KB-backed analysis, and requires exact-field proposals,
tool approval, the current etag and readback for changes. Both Copilot variants
use it. Existing hosted baselines are deliberately preserved on reruns; deploy
with `deploy-hosted-agent.ps1 -Force` to pick up changed packaged skills.
New skill content requires an explicitly reviewed new version, not replacing v1.
Read tools need no approval; create/update/delete always need approval.
Native ingestion, retrieval, skills and Function use incur Azure charges.

### Project cost controls (preview)

PowerShell deploys `bootcamp-project-monthly-15usd` through the
[Foundry ARM cost-control API](https://learn.microsoft.com/azure/foundry/how-to/create-cost-controls#create-cost-controls-programmatically),
without Python or extra infrastructure. Each Foundry account selected through
the supplied project resource IDs gets one control with **USD 15 per project
per month**, grouping by `project`, and **Block at 100%**. Every existing and
future project on that account gets its own $15 budget; project names do not
need to be listed.
Account-level controls avoid the preview limitation where project-owned controls
count chat completions without blocking them, and do not prevent project deletion.

Controls start on the creation day (UTC) and end **2027-12-03 00:00 UTC,
exclusive**. Reruns preserve the original start and reset period, do not move the
end date, and skip unchanged controls. Review/extend the end date before expiry;
an expired control stops blocking. Cost setup runs inside Lab5 provisioning for
its shared Foundry account, not in the main deployment hook. Skipping Lab5 skips this setup;
standalone hosted deployment configures its target account.
During either deployment, cost setup is **best effort**: no readback verification,
account-update polling or HTTP retries; each cost HTTP request has a 15-second
timeout. API failures warn and deployment continues, so budgets or telemetry may
remain unconfigured. Existing settings are read only to avoid unnecessary writes
and preserve budget dates. Budgets are submitted before telemetry account updates.
To apply only the controls to an existing environment, supply any existing project
ID on the target Foundry account (no agents are redeployed or invoked):

```powershell
.\labautomation\lab5\deploy-cost-controls.ps1 -ProjectResourceId @(
    "<existing-project-ARM-ID>")
```

An organizer can explicitly pass `-EndDate "<future-UTC-date>"` to extend the
controls. Deployment requires Owner/Contributor or equivalent Foundry account
permissions. The standalone cost-control script verifies the saved configuration
and fails on errors; use it separately when verification is wanted.
Controls are created sequentially because overlapping preview creates can
return HTTP 409.

Deployment also connects **cost usage telemetry** to the existing Application
Insights resource in the same resource group. Each selected account gets a
managed-identity `bootcamp-cost-telemetry` connection and the account setting
`properties.costControlConnections.appInsightsConnectionId`. Project tracing
connections alone do not configure this setting. The account managed identity
gets Monitoring Metrics Publisher on that Application Insights resource only.
This enables usage visibility without deploying another monitoring resource;
usage can take about 15 minutes to appear and readers need monitoring access.
The AppInsights connection API requires `ProjectManagedIdentity` even for this
**account-owned** connection; the generic `AAD` auth type is rejected. Account
ownership is determined by `/accounts/<name>/connections/...`, not the auth type.
The account setting is applied with a partial ARM PATCH using API
`2026-11-15-preview`, without replacing account networking or models. Only the
standalone cost-control script waits for the asynchronous update and verifies it.
If the group contains multiple Application Insights resources, explicitly pass
`-ApplicationInsightsResourceId "<Application-Insights-ARM-ID>"` to the standalone
cost-control script.
Deployment entry points reload their PowerShell helper module, so an older copy
cached in an organizer's existing terminal cannot hide newly added commands.

**This is not a $15 cap on the whole Azure bill.** The preview counts supported
GPT/o-series model tokens and their estimated cost, not hosted-agent compute,
tool charges (including Code Interpreter), Search, Storage, Functions or other
Azure services. PTU and other model providers are not covered; newly released
models need an available price. Changes take up to 15 minutes, an in-flight
request can cross the threshold, and requests can run if the budget check times
out. New covered requests then return `429` / `x-ms-budget-cause: budget_exceeded`
(or a streamed error) until the monthly reset. No Event Grid alert is configured;
blocking does not require Event Grid or Application Insights.

### Lab5 hosted Copilot SDK demo

The hook also deploys **`lab5-support-agent-hosted`**, a separate Python
GitHub Copilot SDK agent alongside the managed Copilot agent. Both use
`bootcamp-chat`.
`lab5/hosted-agent/main.py` runs the SDK harness; `toolbox.py` handles Foundry
MCP and single-use write approvals. Packaging copies the existing
`support-agent-copilot.json` and the four reviewed skill folders, so instructions,
model selection, tool allowlists and approval rules have one source of truth.

The additional deployed item is **`lab5-hosted-support-tools`**, a Foundry
toolbox containing the same support-call and knowledge MCP connections plus
Code Interpreter. Connection credentials stay in Foundry. Both the hosted agent
and toolbox use the existing `customer-support-guardrail`; model requests also
carry its `x-policy-id`. Code deployment uses Foundry's remote Python build:
**no Docker, ACR, separate Container App, or GitHub token/license is required**
for this Azure-model/BYOK demo. The SDK downloads its pinned Copilot runtime on
first use, requiring outbound HTTPS to GitHub releases. Hosted compute, model
calls, retrieval and Code Interpreter incur charges. Deployment grants the hosted
runtime identity Foundry User on **lab5 only**, plus Monitoring Metrics Publisher
on its existing Application Insights resource. The deployer therefore needs
permission to create those role assignments. No account-wide runtime role is added.

To add just this demo to an already provisioned environment, authenticate Azure
PowerShell and azd to that environment, select its subscription, then run:

```powershell
.\labautomation\lab5\deploy-hosted-agent.ps1 -ProjectResourceId "<lab5-project-ARM-ID>"
```

The script reconciles the target account's per-project cost control, then
discovers the existing Copilot agent's model and MCP endpoints.
It does not rebuild the rest of the lab or send test traffic. Reruns keep an
active hosted baseline when its model still matches; a model change creates a
new hosted version. Run the main Lab5 provisioning first to move the managed
Copilot agent to `bootcamp-chat`. Pass `-Force` for source-only hosted changes.
The main provisioning hook also performs no hosted-agent smoke invocations.

The hosted demo exposes **Responses 2.0.0**, using the official Responses
server for JSON, SSE, conversation history and native MCP approval items.
SSE clients receive SDK text deltas while the turn is running, rather than only
after completion. The local browser demo still waits for the full JSON response.
Logs include first-text/total/setup time, MCP/token-lookup time, model token
usage and SDK retry notifications (including a rate-limit indicator when
reported). These diagnostic lines do not contain prompts, tool arguments,
tool results or bearer tokens. Retry events do not expose every HTTP attempt.
Model and MCP requests share Azure Identity's asynchronous bearer-token policy,
which caches and refreshes tokens, and MCP requests reuse one HTTP client.
Shutdown drains the Responses host before closing the SDK, HTTP client and
credential. Streaming improves perceived latency; it does not remove model or
quota delays.
Use the standard Foundry chat playground or Responses client with
`{"input":"..."}`. Continue with `previous_response_id` or the same conversation.
The direct route is
`{project-endpoint}/agents/lab5-support-agent-hosted/endpoint/protocols/openai/responses?api-version=v1`.
Read tools return native `mcp_call` items. Proposed writes return a native
`mcp_approval_request` item and have **not** executed. Display its exact name
and arguments, then submit a separate Responses request:

```json
{
  "previous_response_id": "<response-id>",
  "input": [{
    "type": "mcp_approval_response",
    "approval_request_id": "<mcp-approval-request-id>",
    "approve": true
  }]
}
```

Use `false` to reject it. Natural-language approval is deliberately insufficient.
Approvals cannot change the proposed arguments, cannot cross conversations, and are
consumed before dispatch to avoid replaying an uncertain write. This is a demo:
conversation and pending-approval state are in memory and disappear on restart.
The Responses server supplies the approval items for compatible client UI cards.
There is no durable multi-replica Copilot session/approval store or conversation
forking: use linear conversations, and start a new one after a runtime restart.
Built-in shell, file-write and network tools are disabled; calculations run in
Foundry Code Interpreter, not on the hosted agent's machine.

For local development, set `AZURE_AI_PROJECT_ENDPOINT`,
`AZURE_AI_MODEL_DEPLOYMENT_NAME`, `TOOLBOX_ENDPOINT` and
`SUPPORT_GUARDRAIL_NAME=customer-support-guardrail`, authenticate to the target
tenant, then run `main.py` with the dependencies in `requirements.txt`.
If another Copilot CLI has injected `COPILOT_CLI_PATH`, remove that process
override so this SDK uses its compatible pinned runtime.

Set `BOOTCAMP_SKIP_LAB5=true` only for a deliberate core-only deployment.
This skips lab5 provisioning; it does not delete existing lab5 resources.
The public, nonsecret lab5 endpoints and generated index names are returned
alongside the original platform credentials. Copy them to
`labs/05-integrate/.env` using its example file; never add MCP keys.

Lab4 is also included by default. Provisioning prepares only the starting
state of the release loop; participants deploy, activate and roll back
themselves:

| Provisioned by the hook | Deployed or configured by participants during the lab |
|---|---|
| Projects `lab4-dev` and `lab4-prod` on the shared account, sharing `bootcamp-chat` and `bootcamp-judge` (no extra model deployment) | azd environments `deploy-it-dev` and `deploy-it-prod` in their workstation copy |
| Connections `lab4-dev-telemetry` and `lab4-prod-telemetry` (AppInsights, project managed identity) | Monitoring Metrics Publisher role grant for each agent instance identity (Step 4 for dev, Step 9 for prod) |
| Project identities: Azure AI User on the account, Monitoring Metrics Publisher and Monitoring Reader on Application Insights | Candidate hosted-agent versions (`server-clock` #57, `created-at-day` #58), 3-judge dev evaluation gate, activation, rollback and promotion |
| Hosted agents `support-agent-dev` and `support-agent-prod`, baseline version 1 active and best-effort pinned at 100% traffic | |

`lab4/agent` is the provisioning copy of the participant agent in
`labs/04-deploy` (MicroHack stages only `labautomation`); a test keeps them
byte-identical. `lab4/provision-lab4.ps1` lists each agent's versions. If one
exists, it reports the lowest as the baseline and changes nothing, so
participant versions and routing survive reruns. Otherwise it copies the
agent to a temp directory, writes the literal agent name into the copy's
`azure.yaml` (the `azure.ai.agents` extension validates the name before it
expands `${FOUNDRY_AGENT_NAME}`), runs `azd deploy support-agent` there, waits
until the new version is active, and performs a best-effort PATCH to pin 100%
of traffic to version 1 (if the endpoint API rejects the PATCH, provisioning
warns and participants pin version 1 in the portal). Each deploy runs a remote
container build. Set `BOOTCAMP_SKIP_LAB4=true` to skip this; existing lab4
resources are kept.

The core deployment assigns two built-in **Azure Policies at resource-group
scope**, using the following settings:

- **Foundry model deployments should meet eligibility requirements**:
  `Deny`, no preview models, and only models distributed directly from Azure.
- **Foundry model deployments should only use approved models**:
  `Audit`, publishers `OpenAI` and `Mistral AI`, with no asset-ID exceptions.
  Unapproved models are reported rather than blocked by this assignment.

Use the publisher identifier **`OpenAI`**, not the `Open AI` label used in the
reference assignment. The latter blocked the actual GPT deployments during
testing. Microsoft's [model deployment policy guide](https://learn.microsoft.com/azure/foundry/how-to/model-deployment-policy)
also uses `OpenAI`. The eligibility policy stays on `Deny`; the approved-model
policy audits the unchanged publisher allowlist without adding exceptions.

The stable assignment names are `foundry-model-eligibility` and
`foundry-approved-models`. They are created before either Foundry account, reused
on reruns, and apply even when lab5 is skipped. The deployment identity needs
permission to assign Azure Policy (for example, Owner or Resource Policy
Contributor); participant permissions are not expanded. These policies use
`Microsoft.CognitiveServices.Data` mode. Allow for service-side propagation:
assignment creation does not prove immediate enforcement, and existing deployed
models are not disabled or replaced. After changing assignment parameters, allow
at least **15 minutes** for propagation before retrying a policy-blocked
deployment. Do not weaken the eligibility policy to work around the delay.

Lab5 deployment also uploads the restored `data/support-golden-v2.jsonl` unchanged
to the private `lab5-evaluations` container and registers **`lab5-support-golden-v2`,
version `1`** in the Lab5 project's evaluation datasets, using the keyless
`lab5-evals-storage` connection. It is not ingested into either knowledge source.
Unchanged reruns reuse the dataset; different content requires a new version.
The hook returns `Lab5EvaluationDatasetName` and `Lab5EvaluationDatasetVersion`.
No batch evaluation or agent invocation is started by this upload.

The self-contained deployment archive includes the dataset (no sibling participant
lab is needed at deployment time). Rebuild it after changing the source assets:

```powershell
Compress-Archive -Path .\labs\05-integrate\data\knowledge-documents, .\labs\05-integrate\data\call-records, .\labs\05-integrate\data\support-golden-v2.jsonl -DestinationPath .\labautomation\dataset\lab5-assets-v1.zip -Force
```

After both agents are deployed, the hook enables **continuous evaluation** for
`lab5-support-agent`. Its rule `lab5-support-agent-continuous` runs on `responseCompleted`, with
**coherence** and **fluency** using the existing `bootcamp-judge` deployment.
It samples **100%** of matching responses, capped at **2 evaluation runs per
hour**. These judge calls incur model charges. The lab5 project
identity's existing account-scoped Foundry User role provides model access.

Evaluation setup always runs, independently of `BOOTCAMP_VERIFY_LAB5`.
Deployment checks judge availability, the evaluator catalogue, ownership,
criteria and enabled rule readback; a missing or mismatched rule fails the hook.
Unchanged reruns reuse the evaluation IDs. A changed judge or criteria creates
a new evaluation and preserves historical results; participant-owned rules are
never overwritten. The hook returns `Lab5SupportEvaluationId`,
`Lab5SupportEvaluationRuleId`, `Lab5CopilotEvaluationStatus` and
`Lab5EvaluationJudgeDeploymentName`.
Generate fresh traffic after deployment to populate scores; configuration
readback alone does not prove that a judge run completed successfully.

The managed Copilot harness does **not support evaluation rules** in the current
Foundry service. Deployment deliberately does not create one for
`lab5-support-agent-copilot`; it reports
`Lab5CopilotEvaluationStatus=NotSupportedManagedHarness`. Copilot traffic,
conversations, traces, monitoring and cost views remain available. Missing
Copilot quality scores are expected, not a judge failure or a missing deployment
step. Neither the notebook nor the traffic script tries to bypass this limit.

Standard lab5 deployment performs no live retrieval, MCP tool-schema, call-ID
or skill-download smoke tests and does not wait for knowledge ingestion.
Set `BOOTCAMP_VERIFY_LAB5=true` only when those slower checks are explicitly
wanted. Azure deployment errors, Function remote-build failures, resource
ownership and version-pin checks still stop provisioning. The Function packages
the call seed and imports missing Table rows on first MCP use; existing rows
are never replaced.

Both lab5 agents attach two MCP services directly, in order: `support-calls`
through `lab5-support-calls`, then `knowledge-base` through
`lab5-support-knowledge`. Neither attaches a support toolbox; the hosted SDK
demo uses its own separate toolbox, described above.
Code Interpreter remains a separate arithmetic tool. Read tools require no
approval; call creation, updates and deletion retain mandatory approval.
The clock connection remains available but is not attached to either agent.

The lab5 knowledge base uses `bootcamp-judge` (`gpt-5.4-nano`) for retrieval
planning, separating those requests from the `bootcamp-chat` deployment shared
by the standard, managed Copilot and hosted agents.
Vector ingestion still uses `bootcamp-embedding` (`text-embedding-3-small`).
Retrieval shares the judge deployment's quota with continuous evaluations;
this change does not eliminate rate limits or increase model quota.
New environments receive the direct tools. Reruns create matching new agent
versions without deleting old versions, toolboxes or participant records.
The hook also prepares the unused `support-toolbox`: knowledge, support-calls
and date-time with their authenticated project connections and write approvals.
It publishes/reuses the saved version and emits `Lab5ToolboxName`,
`Lab5ToolboxVersion` and `Lab5ToolboxMcpEndpoint`, but neither agent attaches
or invokes it.

Every lab project identity receives **Monitoring Reader** on the shared
Application Insights resource, in addition to its **Monitoring Metrics
Publisher** role. Publishing telemetry
does not grant trace-reading access. Newly granted permissions can take a few
minutes to propagate; no subscription-wide reader role or polling is added.

All standard lab5 traffic, evaluation and optimization exercises target
`lab5-support-agent`. Copilot consumes more tokens and is retained only for
optional manual comparison. All three agents share `bootcamp-chat` quota;
this does not guarantee that a Copilot turn fits that limit. The traffic script
requires `-IncludeCopilot` to run its optional two-turn comparison.

`customer-support-guardrail` blocks detected PII in lab5 agent output using the
native protection controls and synchronous filtering. It is attached only to
the two lab5 agents; shared model deployments and other agents keep their existing
policies. Detection is probabilistic, not a guarantee against every possible
PII disclosure. Verify enforcement with synthetic data before relying on it.
The Copilot service also declares the policy in `azure.yaml` under
`policies[].raiPolicyName`; the CLI does not preserve a JSON-only `rai_config`.
Provisioning checks the actual policy and both published agent definitions.

## Optional event-level AI platform

`global-event-deploy.ps1` is the MicroHack **global event** hook. It runs once per
event and deploys an optional AI platform: a central Foundry run by a company
platform team, published through an Azure AI Gateway (preview), with read-only
views for every participant. At the end of `deploy-lab.ps1`, only each
participant's `lab6` project is connected to the gateway's models and tools;
the other lab projects stay independent of the platform. The hook
never fails the event, and the labs never depend on it. Set
`BOOTCAMP_SKIP_AI_PLATFORM=true` to switch it off. See
[`ai-platform/README.md`](ai-platform/README.md).

## Operator prerequisites

- MicroHack must authenticate its provisioner, set the subscription context and
  supply its helper cmdlets before invoking the hook. The provisioner needs the
  platform's subscription Owner permissions, including resource and role
  assignment creation. The hook verifies the context and never signs in or
  switches subscriptions. Its ARM access token must contain the authenticated
  principal's Entra `oid` claim; the same principal must be able to obtain
  tokens for Storage, Search and `https://ai.azure.com/`. Provide `Remove-AzRoleAssignment`; for
  `resourcegroup` deployments the hook removes MicroHack's direct subscription
  Reader grant for each participant, while preserving their resource-group
  Owner grant. The template grants the provisioner the resource-scoped
  data-plane roles required below.
- Register `Microsoft.CognitiveServices`, `Microsoft.Search`,
  `Microsoft.Storage`, `Microsoft.OperationalInsights`, `Microsoft.Insights`
  and `Microsoft.App`
  for each event subscription before fan-out. Check the AI Search Serverless service
  limit per subscription/region for N participants (Basic for retained existing environments).
  Provide Az.Accounts (including `Invoke-AzRestMethod`), Az.Resources (including
  `New-AzResourceGroup` and `New-AzRoleAssignment`), an installed Bicep compiler and the
  PowerShell 7.4 or later (the MicroHack job runner ships 7.7.1), and the current MicroHack helpers `Get-MhhStableHash`,
  `Invoke-MhhDeploymentWithRegionFallback`, and `Remove-MhhResourceGroup`.
  Pin/test the platform runner's helper version before the event; helpers are
  platform-supplied, not downloaded by the hook.
- Supply at least one preferred Azure region in the platform's priority order
  and participant Entra **user object IDs**. An array or comma-separated region
  input is accepted; empty/whitespace input fails before any Azure operation.
  The repository deliberately supplies no default region, including in
  `lab-defaults.json`.
- New environments require a region supporting **Serverless, semantic ranker and
  agentic retrieval**, as well as the Foundry models below. Check the current
  [regional matrix](https://learn.microsoft.com/azure/search/search-region-support)
  before allocation; for example, Sweden Central supports all three Search features,
  while West Europe and North Europe do not currently offer Serverless. The hook
  does not silently substitute Basic when Serverless is unavailable.
- Validate access, model availability, deployment type and quota for **all four
  model deployments** (three when `BOOTCAMP_SKIP_LAB5=true`), in the actual event subscriptions and preferred regions before
  participant allocation. For each region, organizer read-only preflight can
  use `az cognitiveservices model list --location <region> --subscription <id>`
  and `az cognitiveservices usage list --location <region> --subscription <id>`.
  These checks are operator work, not permission to deploy.
- For N participants per subscription, reserve N times each declared capacity
  below (`labsPerSubscription` in `lab-config.json`), seven projects per account, and any other event demand. Choose density in
  MicroHack after checking quota; there is no quota reservation or model/SKU
  substitution in this hook. GlobalStandard processing is global, not a promise
  of region-confined processing.
- Ensure the MicroHack runner and Search indexer have a permitted network path
  to Storage. The template requests public network access and tags the Storage
  account `SecurityControl=Ignore` for managed-tenant controls that honor the
  tag. Confirm that this is authorized and effective in the event subscription;
  other policies can still block access.
- Do not run two provisioning jobs concurrently against the same participant
  scope. MicroHack owns allocation, control-plane access, environment lifetime
  and eventual teardown.
- Budget for copying and indexing approximately 35 MB of source data per
  participant, Search capacity, and RBAC propagation. Provisioning waits for a
  completed indexer and a successful query rather than publishing a partially
  prepared environment.

## Models and resources

The RG-scoped `foundry-core.bicep` declares these choices, using the stable
`2025-06-01` Cognitive Services management API:

| Resource | Choice |
|---|---|
| Foundry account | One per participant: `AIServices`, S0, `foundry-bootcamp-<RG-derived uniqueString>` |
| Projects | `lab1`, `lab2`, `lab3`, `lab4-dev`, `lab4-prod`, `lab5`, `lab6`; non-hub projects on that account. `lab4-*` and `lab5` follow `BOOTCAMP_SKIP_LAB4` / `BOOTCAMP_SKIP_LAB5` |
| Chat | Deployment `bootcamp-chat`; OpenAI `gpt-5.4-mini`, version `2026-03-17`; GlobalStandard; capacity **80** |
| Evaluation judge | Deployment `bootcamp-judge`; OpenAI `gpt-5.4-nano`, version `2026-03-17`; GlobalStandard; capacity **150** |
| Embedding | Deployment `bootcamp-embedding`; OpenAI `text-embedding-3-small`, version `1`; GlobalStandard; capacity **50**; default **1536** dimensions |
| Retained upstream test chat (unused by Lab5 agents) | Deployment `bootcamp-chat-test`; OpenAI `gpt-6.1-terra`, version `2026-10-26`; GlobalStandard; capacity **20** |

Deployments live on the account, so every lab project shares the same four
deployments and the same per-deployment TPM. Splitting labs into projects adds
no model quota and does not divide it.

### Capacity and 429s

Names, versions and capacities come from [`lab-config.json`](lab-config.json)
(`modelDeployments`), loaded by `foundry-core.bicep` at compile time. A
GlobalStandard capacity unit is 1,000 TPM (and, for these models, roughly 1 RPM
per 1,000 TPM). **Quota is pooled per subscription, per model and version,
across all regions**, so all participants in one subscription share it.

`labsPerSubscription` (10) is the planning density: about 500 unique participants
over 50 event subscriptions. The table below sizes each deployment to fit the
[Tier 1 GlobalStandard defaults](https://learn.microsoft.com/azure/foundry/openai/quotas-limits)
(`subscriptionQuotaTpm`) at that density. A Pester test enforces
`capacity × 1000 × labsPerSubscription ≤ subscriptionQuotaTpm`.

| Deployment | Model | Tier 1 quota per subscription | Capacity per participant | Pool used at 10 participants |
|---|---|---|---|---|
| `bootcamp-chat` | gpt-5.4-mini | 1M TPM | 80K TPM (was 10K) | 80% |
| `bootcamp-judge` | gpt-5.4-nano | 5M TPM | 150K TPM (was 10K) | 30% |
| `bootcamp-embedding` | text-embedding-3-small | 1M TPM | 50K TPM (was 10K) | 50% |
| `bootcamp-chat-test` | gpt-6.1-terra | 250K TPM | 20K TPM (was 10K) | 80% |

The previous 10K TPM (≈10 RPM) per deployment was the source of 429s: agent
turns with tool calls, evaluation runs and batch embedding easily exceed
10 requests per minute for one participant. A deployment's rate limit is
shared by all of that participant's lab projects.

Before an event, check the actual tier of each event subscription:
`az cognitiveservices usage list --location <region> --subscription <id>`
(the `limit` of `OpenAI.GlobalStandard.<model>` is in capacity units). If a
subscription has a higher tier, raise capacities in `lab-config.json`; if
it has less headroom, lower `labsPerSubscription` or the capacities. Keep
`labsPerSubscription` in `lab-defaults.json` equal to the one in
`lab-config.json`. Deployment fails when quota is exhausted; there is no
automatic downsizing.

As checked on 2026-11-25, the Microsoft retirement schedule lists the chat model
as GA through 2027-09-21 and the embedding model as GA through 2028-02-09.
`gpt-5.4-nano` is also GA with a listed retirement date of
2027-09-21 in the [current retirement schedule](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule).
All deployments use `NoAutoUpgrade` to avoid unexpected version changes;
organizers must review lifecycle dates and update/revalidate before later
events. Deployments are serialized to avoid concurrent account model updates.
Projects are deployed one at a time before the models to avoid concurrent
account operations. Changing declared model names, versions, deployment names or
capacity is an organizer-reviewed infrastructure change, not between-lab
recovery.

The account and every project have system-assigned managed identities. Account local
authentication is disabled; public endpoints remain enabled for participant
Entra authentication. Each supplied participant receives Azure AI User
(`53ca6127-db72-4b80-b1b0-d745d6d5456d`) scoped to the Foundry account, which covers all lab projects. Current
Microsoft documentation displays this unchanged built-in role as **Foundry
User**. MicroHack retains ownership of participant control-plane roles.
No service key, password, access token or connection string is included in
participant-facing deployment outputs.

## Date/time MCP tool (lab1 project)

The template also deploys one Azure Container Apps Consumption environment and
one app (`mcp-time-<uniqueString>`), using **0.25 vCPU / 0.5 GiB**, zero minimum
replicas and one maximum replica. HTTPS ingress exposes `/mcp` using the official
Python MCP SDK's stateless Streamable HTTP transport with JSON responses.
Its only tool, `get_current_datetime`, returns the current UTC date/time as an
ISO 8601 timestamp with a `+00:00` offset. `/healthz` is an HTTP probe endpoint,
not another MCP tool. Console/system logs route to the existing Log Analytics
workspace through Azure Monitor diagnostics without retrieving workspace keys.

`mcp-time/server.py` and the pinned `mcp==1.26.0` requirement are embedded into
the template at Bicep compilation. The app starts from `python:3.12.12-slim`,
installs the SDK, then executes the packaged server. No registry, custom image
build, service secret or separate deployment command is required. The environment
needs outbound access to Docker Hub to pull the image, and PyPI to install the
SDK and its dependencies on each cold start; installation failures terminate
startup and appear in app logs. Startup/readiness/liveness probes protect
traffic routing. Allow for cold-start latency; retry a timed-out first tool call.
For restricted-network or production use, build a reviewed image containing
the dependencies instead of installing them at startup.

The `lab1` project receives a `bootcamp-date-time` connection with category
`RemoteTool`, metadata type `generic_mcp`, and auth type `None`. Only this
connection uses the newer stable `2025-09-01` API, which includes `RemoteTool`.
It is available under **Build > Tools > Configured** in `lab1`. Other projects
receive only the connections their lab needs (see the connection table below).

The endpoint is intentionally public and unauthenticated: it exposes only the
clock, never participant data or Azure credentials. Do not add data access or
mutating tools without introducing appropriate authentication and authorization.
The date/time tool is not attached to the provisioned evaluation agent. To use it,
attach it to a participant-created agent in the `lab1` project, keeping tool-call
approval enabled. The [Foundry MCP guide](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/model-context-protocol)
describes the agent `tools` definition: `type: mcp`, `server_label: bootcamp-date-time`,
`server_url: <McpServerUrl>`, `allowed_tools: [get_current_datetime]`, and
`require_approval: always`. The endpoint/tool name are sufficient for this
no-auth service; no header or token is needed.

## Search, Storage and tracing

| Resource | Choice |
|---|---|
| AI Search | `srch-<uniqueString>`, Serverless for new environments (no replicas/partitions), existing Basic retained at 1 replica/partition; semantic ranker free tier, system-assigned identity, `disableLocalAuth` (Entra only) |
| Storage | `st<uniqueString>`, StorageV2 Standard_LRS, public network access, `SecurityControl=Ignore`, shared key and public blob access disabled, OAuth default, TLS 1.2 |
| Shared baseline container | `shared-baseline` (private); shared ticket dataset available to all six labs |
| Shared articles container | `shared-articles` (private); support articles, not owned exclusively by one lab |
| Lab 3 evaluation container | `lab3-evaluation` (private); Lab 03 golden evaluation dataset |
| Log Analytics | `log-<uniqueString>`, PerGB2018, 30-day retention, local auth disabled |
| Application Insights | `appi-<uniqueString>`, workspace-based, local auth enabled for portal trace annotations |
| Project connections | Tracing (AppInsights) on every project: `<lab>-tracing` on `lab1`, `lab2`, `lab3`, `lab6`; `lab4-<env>-telemetry`; `lab5-telemetry`. `lab1-search` and `lab2-search` (CognitiveSearch); `bootcamp-evals-storage` on `lab3`; `bootcamp-date-time` on `lab1`. Tracing and Search use `ProjectManagedIdentity`; none stores credentials. Connection names are unique per account, not per project, so each carries its lab name |

Search uses management API `2026-11-01` and baseline data-plane API `2026-10-01`,
which supports Serverless blob indexers. Serverless bills compute consumption and
indexed storage, including indexing and reruns; it is not a free tier. Each index
has a 10 GB limit. Indexers share a 48-hour cumulative runtime budget per service
per UTC day and have a two-hour per-run limit; our provisioning still requires
the complete 100,000-ticket baseline within one hour.

Serverless supports inbound private endpoints, but not private indexer execution
or outbound shared private links. The baseline indexer uses the Search managed
identity against Storage's public endpoint; private blob access does not require
a private network endpoint. If tenant policy makes Storage private-endpoint-only,
this ingestion path cannot work on Serverless.
See [pricing models](https://learn.microsoft.com/azure/search/search-sku-tier) and
[Serverless indexer execution](https://learn.microsoft.com/azure/search/search-indexer-high-density-serverless-overview).

Azure requires the Application Insights connection string as routing metadata
on each tracing connection. ARM retrieves it from the Application Insights resource;
it is stored in the project connection and can be read by identities with
access to that connection. It is not included in deployment outputs or
HackboxCredential. Its instrumentation key is a
[resource identifier, not a security key](https://learn.microsoft.com/en-us/azure/azure-monitor/app/connection-strings);
the connection is configured to use the project managed identity for trace
ingestion. Application Insights local authentication is enabled for portal trace
annotations, allowing ingestion using the instrumentation key as well.

Role assignments (stable `guid(scope, principal, role)` names, so reruns are
idempotent):

| Principal | Role | Scope | Why |
|---|---|---|---|
| Each participant | Search Service Contributor, Search Index Data Contributor | Search | Create and query lab indexes |
| Each participant | Storage Blob Data Contributor | Storage | Upload and read lab data |
| Each participant | Monitoring Metrics Publisher | Application Insights | Save portal trace annotations (telemetry writes) (#81) |
| Foundry account MI | Search Service Contributor, Search Index Data Contributor | Search | Documented keyless auth for the Foundry AI Search tool |
| Every lab project MI | Azure AI User | Foundry account | Hosted and prompt agents call the shared deployments |
| Every lab project MI | Monitoring Metrics Publisher, Monitoring Reader | Application Insights | Keyless trace ingestion and trace reading (`azd ai agent monitor`) |
| `lab1`, `lab2`, `lab5` project MIs | Search Service Contributor, Search Index Data Contributor | Search | `<lab>-search` and lab5 knowledge connections |
| Search MI | Storage Blob Data Reader | Storage | Indexer reads `shared-baseline` (#17) |
| Provisioner | Storage Blob Data Contributor | Storage | Upload and verify the baseline |
| Provisioner | Search Service Contributor, Search Index Data Reader | Search | Create the indexer and verify queries |
| Provisioner | Foundry User | Foundry account | Upload evaluation files and create dataset, toolbox and prompt-agent versions |
| Every lab project MI | Storage Blob Data Contributor | Storage | Read the private golden dataset, create File Search and toolbox backing blobs from portal uploads (every lab), and persist skill assets (lab5) |

If the provisioner is also a supplied participant, its participant roles
already cover these operations and duplicate role assignments are avoided.
All role assignments use stable resource/principal/role-derived names.

## Evaluation assets and File Search preflight

After baseline indexing succeeds, `provision-evals.ps1` prepares these assets in
the **`lab3`** project:

MicroHack stages `labautomation` as the runner's `lab` directory without the
sibling participant `labs` directory. Evaluation provisioning therefore reads
the self-contained `dataset/support-evals-v2.zip`, not participant file paths.
The archive contains the golden dataset, three knowledge files and their MIT
license, copied byte-for-byte from Lab 03. When those sources change, regenerate
the archive from the repository root and run the provisioning tests to check
source/archive parity:

```powershell
Compress-Archive -Path .\labs\03-evaluate\dataset, .\labs\03-evaluate\knowledge, .\labs\03-evaluate\SOURCE-LICENSE.txt -DestinationPath .\labautomation\dataset\support-evals-v2.zip -Force
Invoke-Pester .\tests\provisioning\Deploy-Lab.Tests.ps1
```

| Asset | Prepared content |
|---|---|
| Dataset `lab03-support-golden-jsonl-v2`, version `1` | Eight validated rows copied byte-for-byte from `labs/03-evaluate/dataset/lab03-support-golden-jsonl-v2.jsonl` to private `lab3-evaluation/evals/lab03-support-golden-jsonl-v2.jsonl`, registered as `uri_file`; legacy `support-golden-v2` CSV assets are left unchanged |
| Storage connection `bootcamp-evals-storage` | `AzureStorageAccount`, `AAD` (Microsoft Entra ID), no keys or SAS; the project identity can read the dataset. Foundry datasets reject `ProjectManagedIdentity` storage connections |
| Vector store `bootcamp-support-knowledge-v2` | Exactly the three files in `labs/03-evaluate/knowledge`; the answer-key dataset is never indexed |
| Toolbox `bootcamp-support-evals` | File Search pinned to that vector store |
| Connection `bootcamp-evals-toolbox` | RemoteTool to the version-specific toolbox MCP endpoint, `UserEntraToken`, audience `https://ai.azure.com` |
| Prompt agent `bootcamp-support-agent` | `bootcamp-chat`, pinned toolbox version, deliberately incorrect weekend routing override from Lab 03 |

File Search uploads create backing blobs using the Foundry project identity.
That identity needs Storage Blob Data Contributor on the participant environment's
storage account; Storage Blob Data Reader alone causes
`ResourceMsiTokenDoesntHavePermissionsOnStorage` during file creation.
An incremental redeployment adds the contributor assignment without deleting
existing data or changing the keyless `AAD` connection.

Dataset, agent and toolbox operations use the Foundry `v1` data-plane API.
The toolbox connection uses management API `2026-09-01`, whose provider supports
`UserEntraToken`. ARM can report either Boolean sharing value for this
project-scoped connection; provisioning checks its target, authentication and
metadata without assuming cross-project sharing. Toolbox file and vector-store
requests use the **project-scoped**
`{projectEndpoint}/openai/v1` endpoint, matching the
[Azure AI Projects SDK client](https://github.com/Azure/azure-sdk-for-python/blob/main/sdk/ai/azure-ai-projects/azure/ai/projects/_patch.py).
The project URL supplies the isolation boundary; do not fall back to the account
endpoint or substitute another project's store. No `x-aml-project-id` header or
ARM `properties.amlWorkspace.internalId` lookup is needed: that property is not
part of the [ARM project contract](https://learn.microsoft.com/rest/api/microsoftfoundry/accountmanagement/projects/get).
The File Search REST toolbox example still describes an account-level route
with that header, unlike its project-scoped upload examples and the current SDK.
Provisioning uses the SDK route and retains the actual toolbox File Search
preflight below; confirm that preflight in the event tenant before fan-out.
See [File Search](https://learn.microsoft.com/azure/foundry/agents/how-to/tools/file-search)
and [toolbox setup](https://learn.microsoft.com/azure/foundry/agents/how-to/tools/toolbox).
The toolbox tool uses the flat `vector_store_ids` shape in the current SDK contract.

Uploads are reconciled by content-addressed filenames and SHA-256 read-back,
whether Foundry returns file content as bytes or UTF-8 text.
The private dataset blob is create-only and checked by length, SHA-256 and MD5;
an incompatible existing dataset registration fails without an update. A rerun
reuses the vector store only when its knowledge manifest and exact file set
match. It waits for all three files to complete ingestion, rejects failed or
cancelled files and verifies a search retrieves the urgent support policy.
Ingestion polling is bounded to approximately 30 minutes, plus request retries.

Agent and toolbox versions are immutable. Reruns reuse the compatible
provisioning baseline, even when participants have created newer versions;
they never change participant versions or promote defaults. A conflicting
reserved asset or connection stops provisioning without deleting or replacing
it. A network error or server failure during a non-idempotent create stops the
run rather than blindly creating duplicates; rerun the hook to reconcile partial
uploads. Do not run concurrent hooks for one participant.

The prompt agent uses user-identity passthrough for its read-only toolbox;
all participants already have Foundry User on the shared account.
It sets `require_approval: never` only for this curated, read-only knowledge
toolbox so unattended agent evaluations can run. This is not approval to
disable confirmation for the separate date/time tool or other MCP tools.
Participants copy the baseline agent before the lab fix and keep the golden
dataset frozen.

The hook verifies asset definitions, file content, vector retrieval, MCP
initialization/discovery and an actual toolbox File Search call, not a complete
agent evaluation. Before fan-out, organizers must confirm that a participant
agent call can retrieve the support policy,
then run Lab 03 with nano selected as judge. In particular, verify the tenant's
user-token passthrough policy, File Search region/model support and judge
evaluator compatibility. No live evaluation acceptance is implied by local tests.

### Lab 01 File Search

The basic-agent lab uploads two fictional files to a File Search vector store.
The deployment does not configure a standard agent setup. The evaluation
hook now exercises basic File Search uploads and vector ingestion, but not
Lab 01's separate portal workflow. Before the event, organizers must confirm that the actual
participant project and region allow file upload, vector-store creation and
attachment to a prompt agent, and that participants have the required access.
Basic agent setup uses Microsoft-managed file and search resources; a
standard setup requires explicitly connected resources and appropriate
storage roles. The `<lab>-search` connections and baseline index do not
establish that File Search is ready. Allow for File Search storage and model
charges, and validate the path without changing shared resources or using keys.

## Storage network access

The Storage account is tagged `SecurityControl=Ignore` and requests
`publicNetworkAccess: Enabled` with the network default action set to `Allow`.
The tag is used by some managed MicroHack tenants to opt resources out of
security automation that disables public endpoints. It may affect other
security controls on that account; use it only in an authorized lab environment.
The tag is not an Azure Policy exemption and does not guarantee that all tenant
policies will permit access. Verify the effective network setting and the
runner's and Search indexer's access in the event subscription.

When honored, the public endpoint accepts traffic from all networks, but
anonymous blobs and shared keys remain disabled. All content containers are
private, and uploads and Search indexing use Entra identities. On reruns the
hook retains other Storage tags from its pre-deployment inventory and replaces
any existing `SecurityControl` value. Direct template deployments must supply
existing tags through `existingStorageAccountTags`, keyed by Storage account
name, to retain them.

The hook no longer reads `BOOTCAMP_STORAGE_POLICY_EXEMPTION` or creates policy
exemptions. Incremental deployments do not remove exemptions created by an
earlier version; an authorized organizer must review those separately.

## Shared baseline dataset

For fresh provisioning, content containers identify either shared material
(`shared-baseline`, `shared-articles`) or its owning lab (`lab3-evaluation` and
the existing `lab5-*` containers). Internal prefixes, source archives, Search
index names and registered dataset names/versions are unchanged.
Existing environments are not automatically migrated: this change does not
move or delete old `baseline` blobs or rewrite existing Search/dataset assets.
Use a freshly provisioned participant environment for this layout; incompatible
existing asset references still fail closed rather than falling back to `baseline`.

The repository includes the unchanged version-1 ZIP of
[Synthetic IT Support Tickets](https://www.kaggle.com/datasets/ahsanneural/synthetic-it-support-tickets)
by **Muhammad Ahsan**, licensed under
[Creative Commons Attribution 4.0 International (CC BY 4.0)](https://creativecommons.org/licenses/by/4.0/).
The original dataset archive is redistributed with attribution; it contains no
separate notice file. The pinned archive is 3,722,979 bytes with SHA-256
`036a619b419c4cc9dc5d5b8fe776fdf0e74be456bd053c7080c2aa34e315d909`.
Provisioning uses this packaged copy, not a Kaggle download or participant
credentials.

The source contains 100,000 unique ticket IDs and 20 columns. Provisioning
adapts the CSV into ten 10,000-row UTF-8 shards, repeating the header and
normalizing line endings to LF; the ticket values are otherwise unchanged.
The shards stay below the [Search Basic blob-indexer limit](https://learn.microsoft.com/en-us/azure/search/search-limits-quotas-capacity#indexer-limits).
They are uploaded under `shared-baseline/dataset-v1/`. Reserve that prefix for this
dataset: unexpected blobs there stop provisioning rather than being indexed or
deleted. Other container paths are untouched.

The hook also uploads all 17 Markdown articles from the supplied
`dataset/it-support-articles.zip` to the same Storage account under
`shared-articles/it-support-articles/`, preserving the filenames and original bytes.
This runs even with `BOOTCAMP_SKIP_LAB5=true`; no manual upload is needed.
The packaged archive is pinned to SHA-256
`f5dc308a5a8208c241f6e8c53129f0b21259d927180e59a175b3632ebb3f9707`.
Article blobs use `text/markdown; charset=utf-8` and the existing Entra-authenticated,
create-only upload helper: reruns reuse matching blobs and fail rather than
overwriting changed content. Upload failures stop the hook before credentials
are published. These workshop source documents are not added to the ticket
index or substituted for the separate Lab5 knowledge assets.

`bootcamp-baseline-v1` is a full-text index containing all 20 source columns
as strings, with `ticket_id` as the stable document key. The data source
contains only `ResourceId=<storage resource ID>;` in the Search API's
`credentials.connectionString` property; no secret is present. With no
user-assigned identity specified, the indexer reads the container as the Search
system-assigned identity. This baseline does **not** precompute embeddings and
has no skillset or vectorizer, so the Search identity has no Foundry role. The
`bootcamp-embedding` deployment remains available to participants. Any later
embedding skill or vectorizer must use managed identity, without an API key, and
needs its own organizer-reviewed role assignment.

Blob uploads and Search object creation are create-only. Existing shards are
checked against their expected size and hashes; existing Search definitions
must remain compatible. Participant-added index fields and unrelated resources
are preserved. An incompatible blob, data source, index, or indexer fails
explicitly and is never replaced. If the indexer is missing while the index
already contains documents, provisioning stops rather than recreating an
indexer that could overwrite participant edits. If a rerun finds the existing
index incomplete (fewer than 100,000 documents), it resets the baseline
indexer's change tracking and runs it once, because unchanged shards are
otherwise skipped. Documents are keyed by `ticket_id` and merged, so this
cannot duplicate tickets; it restores missing baseline tickets, re-applies the
source values of the 20 baseline columns, and leaves participant-added fields,
documents and indexes in place. If the repaired run completes and the index is
still incomplete, provisioning fails fast with the observed count. A complete
index is never reset. Credentials are published only after a successful run,
at least 100,000 indexed documents, and a known-ticket full-text query.
Indexer errors are reported to the operator.
RBAC-related HTTP failures are retried for up to approximately ten minutes per
request; indexer polling spans approximately one hour, plus request retries.
Do not delete or reset participant resources to recover a failure.

`ProjectManagedIdentity` is accepted by the Foundry resource provider and SDK
but is not yet in the published `2025-06-01` Bicep types, so the template
suppresses BCP036 for those two connections. Both connections were accepted in
the MicroHack validation deployment; trace ingestion remains unverified.

## Provisioning HTTP connections and retries

The shared `provisioning-http.ps1` helper requires **PowerShell 7.4+** for
persistent `WebRequestSession` connections. Pools are private to the participant
job and keyed by scheme, host, port, token audience and request timeout, not URL
path. The timeout is part of the key because a `WebRequestSession` rebuilds its
HttpClient, and opens a new connection, whenever `-TimeoutSec` changes; mixing
`-NoRetry` (15 seconds) and retried (60 seconds) calls on one session would
otherwise discard the pool on every switch. Child
provisioning scripts inherit the deployment's pool registry, which is disposed
when the snapshot job finishes, including on failure. Standalone scripts and
separate PowerShell module scopes keep their own pools; no connections or
credentials are shared between participant jobs. Each attempt obtains the
current Entra token and clears retained request headers, so conditional blob
headers and MCP session headers cannot leak into subsequent requests.

Retries use exponential backoff with equal jitter (1-2 seconds initially,
30-60 seconds at the client cap). `Retry-After` seconds/HTTP dates,
`retry-after-ms` and `x-ms-retry-after-ms` are minimum delays, even above that
cap. The default **600-second elapsed retry budget** includes requests and
sleeps, with 61 attempts as a secondary limit. `-RetryTimeoutSec` can override
the budget (1-3600 seconds); a server delay that cannot fit fails rather than
retrying prematurely. Request timeouts stay fixed (60 seconds, or 15 with
`-NoRetry`) so the pooled connection survives; the budget is checked between
attempts and can be overrun by at most one request timeout. This is a retry
deadline, not hard cancellation of an in-flight request: DNS, authentication
and repeated response reads can exceed it.
`-NoRetry` means one attempt, no sleeps and 15-second connection/read
timeouts, including Foundry routing-pending responses.

Only GET/HEAD/PUT transport failures and server errors are replayed. POST/PATCH
creates still fail on ambiguous transport/5xx errors and must be reconciled on
rerun; known Foundry routing-pending 404s and rejected 403/429 requests remain
retryable. Retry warnings report the first and every fifth failed attempt,
elapsed time, next delay and selected Azure request IDs. Warnings omit query
strings, bearer tokens and response bodies; terminal errors retain the response
body for diagnosis.

Run the focused safety tests and a real, local TCP keep-alive comparison:

```powershell
Invoke-Pester -Path .\tests\provisioning\Provisioning-Http.Tests.ps1,
    .\tests\provisioning\Provisioning-Http.Connection.Tests.ps1 -Output Detailed
```

The connection tests count actual client source ports seen by a loopback
HTTP/1.1 server, without Azure credentials or deployments. On PowerShell 7.7.1,
40 requests used **40 ports without a session versus 1 pooled port (97.5%
fewer)**. Twenty parallel workers making ten requests each used **200 versus
20 ports (90% fewer)**. Reuse across ten child script stages also uses one
connection. This measures connection churn, not peak concurrent sockets or AKS
SNAT allocation; real savings depend on endpoint count, server keep-alive,
idle timeouts, proxies and network failures. Reusing established HTTPS
connections also avoids repeated TCP/TLS setup; the loopback benchmark does
not measure TLS latency or prove that Foundry HTTP 500s are resolved.

## Initial provisioning versus retries

**Default: non-destructive incremental deployment only.** A standard first run
(no organizer opt-in) creates a missing participant RG in the **first** supplied
region only, ensures each supplied participant has unconditional RG Owner (as
the MicroHack helper does, never removing grants), and deploys incrementally.
This works in every deployment type, including `subscription` mode. There is no
cross-region retry on this path: if the first region lacks quota or capacity,
the run fails and the organizer adjusts the supplied regions.

An existing RG stays in its existing region, which must be one of the supplied
regions; otherwise the hook fails before deploying and does not move or delete
the RG. No default-path deletion exists. Stable account, project, deployment
and role assignment names, and incremental ARM mode, retain unrelated
resources, agents, connections and participant work. Failed deployments
propagate; there is no automatic reset. An existing populated scope uses this
path even if organizer opt-in remains set.

The hook reads existing Search SKUs from ARM and preserves the managed service's
Basic or Serverless SKU. ARM cannot migrate between Dedicated and Serverless in
place. To adopt Serverless in an existing Basic environment, an organizer must
plan a separate service/environment, rebuild the baseline and reconnect Foundry;
the hook never deletes or replaces Search to force this migration.

For organizer-run **initial provisioning only**, the organizer may set
`BOOTCAMP_ORGANIZER_INITIAL_PROVISIONING=true` in the **provisioner job process
environment** before the existing MicroHack hook runs. Remove it afterwards;
never expose it as a participant reset option. This is an operator intent gate,
not an authorization boundary or an additional hook parameter. The platform's
public contract does not document a UI for injecting process environment
variables: organizers must arrange this on their runner. Without it, the hook
remains safely incremental and offers no cross-region fallback.

The fallback helper is used only when this opt-in is present **and the target
RG is absent or demonstrably disposable**. Resource-empty alone is insufficient:
a pre-existing RG must be explicitly marked by the organizer with the sole tag
`bootcamp-disposable-initial-scope=true`, have `Succeeded` provisioning state,
no resource locks, no deployment history, and no direct RG role assignments
other than unconditional Owner for the supplied participant IDs. These checks
occur before either destructive helper, including when the RG is already in
preference #1.
Unmarked scopes, additional tags, locks, history or access grants cause an
explicit failure; do not strip platform metadata to force fallback. Instead,
unset the process opt-in and retain the scope using incremental provisioning.
Metadata listing errors also stop provisioning rather than authorizing deletion.

The helper receives platform regions in order, plus participant IDs so that
MicroHack restores the **only permitted direct grants**, participant RG Owner,
after recreation. The hook removes the direct subscription Reader grant in
`resourcegroup` mode before deployment; access inherited from groups or broader
management scopes is unaffected. Any other RG-scoped platform access prevents
fallback. Because the helper otherwise prioritizes an existing RG's location,
a disposable initial RG in a different region is removed with
`Remove-MhhResourceGroup` first, with cleanup results checked, so that the first
supplied preference really is tried first.

**The upstream helper can delete its RG**, including partially deployed
resources on a failed initial attempt and on same-region recycle. It is never
used on a scope already containing resources at hook entry. After a partial
failure leaves resources, a later invocation uses incremental deployment in
place, not cleanup/fallback. An unreadable resource inventory fails rather than
being treated as an empty scope. Destructive recovery of such an environment
is a separate organizer-controlled action, outside this hook.

In `subscription` mode the hook derives `lab-<stable hash>` from the sorted
participant IDs, as in the MicroHack template, and creates that RG on a
standard first run. In both RG modes it requires the platform's RG name. Changing participant allocation/IDs mid-event is not a
supported way to recover an environment.

## Participant values

Only after complete successful deployment, baseline verification and evaluation
asset verification, the hook emits twenty-two separate
`HackboxCredential` **hashtables** (thirty with lab4 enabled), each with
`name` and `value`:

| Name | Value |
|---|---|
| `ResourceGroupName` | Participant resource group |
| `Region` | Effective deployment region, not merely the first preference |
| `Lab1ProjectEndpoint`, `Lab2ProjectEndpoint`, `Lab3ProjectEndpoint`, `Lab6ProjectEndpoint` | Foundry API project URLs of `lab1`, `lab2`, `lab3` and `lab6`, built from the account's returned endpoint |
| `ChatDeploymentName` | `bootcamp-chat` |
| `JudgeDeploymentName` | `bootcamp-judge`, nano on the shared account |
| `EmbeddingDeploymentName` | `bootcamp-embedding` |
| `McpServerUrl` | Date/time Container App HTTPS `/mcp` endpoint |
| `McpConnectionName` | `bootcamp-date-time`, configured only in the `lab1` project |
| `SearchEndpoint` | `https://<search>.search.windows.net` |
| `StorageAccountName` | Participant storage account |
| `StorageBaselineContainerName` | `shared-baseline` |
| `BaselineIndexName` | `bootcamp-baseline-v1` |
| `EvalsDatasetName` | `lab03-support-golden-jsonl-v2` |
| `EvalsDatasetVersion` | `1` |
| `EvalsVectorStoreId` | Verified knowledge store ID |
| `EvalsToolboxName` | `bootcamp-support-evals` |
| `EvalsToolboxVersion` | Prepared immutable toolbox version |
| `EvalsAgentName` | `bootcamp-support-agent` |
| `EvalsAgentVersion` | Prepared baseline version, not necessarily the latest participant version |
| `Lab4DevProjectEndpoint`, `Lab4ProdProjectEndpoint` | `lab4-dev` and `lab4-prod` Foundry API project URLs |
| `Lab4DevProjectResourceId`, `Lab4ProdProjectResourceId` | ARM IDs of those projects, used to configure azd |
| `Lab4DevAgentName`, `Lab4ProdAgentName` | `support-agent-dev`, `support-agent-prod` |
| `Lab4DevBaselineVersion`, `Lab4ProdBaselineVersion` | Provisioned baseline version, the participants' rollback target |

When lab4 is enabled, the eight lab4 values are added (lab5 adds its own
values as described above).

`Lab3ProjectResourceId` and `Lab6ProjectResourceId` are internal ARM outputs:
the hook uses the first to configure the evaluation toolbox connection and the
second to connect `lab6` to the optional AI platform. Neither is published as a
dashboard credential.

`labautomation` is not participant download material. Guides consume these
dashboard values; they must not direct participants to run provisioning.

## Local validation and outstanding acceptance

From the repository root, with PowerShell 7, Pester 6 and Azure CLI/Bicep:

```powershell
$result = Invoke-Pester -Path tests\provisioning -Output Detailed -PassThru
if ($result.Result -ne 'Passed') { throw 'Provisioning tests failed' }
az bicep lint --file labautomation\foundry-core.bicep
uv run --python 3.12 --with-requirements labautomation\mcp-time\requirements.txt python -B -m unittest discover -s tests\provisioning -p test_mcp_time.py
```

Tests invoke the real hook, substituting only platform/Azure external commands,
including a simulated Storage/Search/Foundry data plane, and compile/inspect the ARM
deployment artifact without deploying it. They
exercise region input/order, standard first-run RG creation, existing-RG region
checks, organizer gating, in-place reruns, platform scope
and identity inputs, pre-existing RG metadata/access preservation, success-only
credential publication, the pinned source archive, safe dataset sharding,
indexer/query readiness, and declared keyless resources/models. Evaluation
cases cover dataset/knowledge separation, toolbox attachment, exact file
membership, failed/pending ingestion, query readiness, paginated reconciliation,
partial upload recovery, conflicting assets and preservation of participant
agent/toolbox versions. Network-policy
regressions reproduce blocked Storage access, inspect the requested tag and
network settings, and run both provisioning paths through all ten shards,
100,000 indexed tickets, the expected 20-field schema and the known-ticket query.
The Python test exercises MCP initialization, discovery of exactly one tool,
an actual tool call returning a current UTC timestamp, unknown-tool errors,
and the health endpoint over Streamable HTTP. The new resources still require
an organizer's Azure deployment check, Tools UI check, and an agent tool call.
Compilation checks schema/types, not subscription
policy, live availability, quota or runtime endpoint contents.

A MicroHack hook run successfully deployed the shared ARM resources in one
validation environment. **Not observed:** initial region exhaustion, actual
Entra inference/RBAC propagation, runtime project endpoint, live Search/Storage
upload, indexing and participant queries, trace ingestion through the
`ProjectManagedIdentity` connection, participant dashboard rendering and
retention of participant work across a live rerun. Whether the event's tenant
controls honor the Storage tag and permit access also remains unverified. These
require explicit authorization for an organizer-owned disposable environment.
Do not equate the local tests or a content-pack import with those acceptance checks.

## Test a lab deployment (organizers only)

ARM deployment success can precede Foundry data-plane routing readiness. The HTTP
helper retries only Foundry HTTP 404 responses with `ResourceNotFound` and
`Subdomain does not map to a resource.`, or with `NotFound` and `Project not found`
(a just-created project the endpoint does not know yet), for up to 60 ten-second waits. These
requests were rejected before reaching the project, including dataset PATCH
requests. Routing errors are never interpreted as an absent dataset, even when
the caller accepts ordinary 404 responses. If routing remains unavailable, the
hook fails with the original error; confirm the account and its ARM-reported
endpoint before rerunning. Other 404s and ambiguous write failures are not retried.

Run from the **repository root** in **PowerShell 7.4 or later (`pwsh`)**,
using an organizer-owned disposable environment. This is a real, paid Azure
deployment, not a dry run. Meet the [operator prerequisites](#operator-prerequisites)
first: Az.Accounts, Az.Resources, Azure CLI, Bicep, azd with the Foundry
extensions, registered resource providers, sufficient regional quota and the
platform-supplied MicroHack helper cmdlets loaded in the same PowerShell session.
The deployment account needs subscription Owner permissions. Participant IDs
are Entra **user object IDs in the target tenant**, not application/client IDs
or necessarily the organizer's sign-in ID.

Fill in these values; `foundry-lab007` and `swedencentral` are examples:

```powershell
$TenantId = '<tenant-id>'
$SubscriptionId = '<subscription-id>'
$ResourceGroupName = 'foundry-lab007'
$PreferredLocation = @('swedencentral')
$AllowedEntraUserIds = @('<participant-user-object-id>')
```

Sign in interactively with the organizer/admin account in each tool. Do not
put passwords, access tokens or client secrets in the command or this README:

```powershell
Connect-AzAccount -Tenant $TenantId -Subscription $SubscriptionId
Set-AzContext -Tenant $TenantId -Subscription $SubscriptionId
az login --tenant $TenantId
az account set --subscription $SubscriptionId
azd auth login --tenant-id $TenantId

Get-AzContext | Select-Object Account, Tenant, Subscription
az account show --query '{tenant:tenantId,subscription:id,user:user.name}' --output json
```

Confirm both contexts match the chosen tenant/subscription. The hook checks
**`Get-AzContext`**, so signing in with Azure CLI alone does not satisfy its
subscription-context check. Use the same organizer identity for Az, Azure CLI
and azd.

Deploy the complete environment (lab5 is included by default):

```powershell
.\labautomation\deploy-lab.ps1 `
    -DeploymentType 'resourcegroup' `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroupName `
    -PreferredLocation $PreferredLocation `
    -AllowedEntraUserIds $AllowedEntraUserIds
```

For a full lab5 smoke test, set `$env:BOOTCAMP_VERIFY_LAB5 = 'true'` **before**
running the command. Ensure `BOOTCAMP_SKIP_LAB5` is not `true`. The verification
adds live retrieval, MCP and skill checks, ingestion waits and Azure charges.
After this test, use `Remove-Item Env:\BOOTCAMP_VERIFY_LAB5` to restore the default.
Do not run concurrent deployments against the same resource group.

Only treat the test as successful when the hook finishes without an exception
and emits its participant values. Check the resource group's **Deployments**
in Azure Portal for failed ARM operations, then follow the lab guides to verify
the returned endpoints, tools and a real agent response. ARM success alone does
not prove that every post-deployment data-plane step succeeded.

If deployment reports `Failed to validate policies for model
gpt-5.4-mini/2026-03-17` with `InvalidResourceProperties`, inspect the failed
deployment operation's detailed error and effective model policies at resource
group, subscription and management-group scope. This message alone does not
identify which policy rejected the model. After an authorized policy assignment
change, allow at least **15 minutes** for propagation before retrying the same
deployment. Retain the error's correlation ID for troubleshooting; do not
disable the eligibility policy or assume a new resource-group name bypasses
inherited policies.

## Primary-source contract

- [Pinned contract research](https://github.com/JoranBergfeld/foundry-bootcamp/blob/4fe041e66afcafe248f69d8061680430827fa127/docs/research/microhack-contract.md).
- [MicroHack hook and helper documentation](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/README.md)
  and [template hook](https://github.com/microsoft/MicroHack/blob/main/99-MicroHack-Template/labautomation/deploy-lab.ps1),
  read 2026-11-25. The research's MicroHack revision is
  `2d3ab57256c930718b48df419ac051cfac24a317`; current public raw docs were also
  checked, but GitHub API SAML enforcement prevented resolving a current SHA.
- [Foundry account ARM schema](https://learn.microsoft.com/en-us/azure/templates/microsoft.cognitiveservices/2025-06-01/accounts),
  [project schema](https://learn.microsoft.com/en-us/azure/templates/microsoft.cognitiveservices/2025-06-01/accounts/projects),
  and [model deployment schema](https://learn.microsoft.com/en-us/azure/templates/microsoft.cognitiveservices/2025-06-01/accounts/deployments).
- [Current models](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure),
  [retirement schedule](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule),
  [quota and limits](https://learn.microsoft.com/en-us/azure/foundry/openai/quotas-limits)
  and [Foundry User role](https://learn.microsoft.com/en-us/azure/role-based-access-control/built-in-roles/ai-machine-learning#foundry-user).
- [Foundry AI Search tool keyless roles](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/ai-search),
  [AI Search RBAC](https://learn.microsoft.com/en-us/azure/search/search-security-rbac)
  and [Entra trace ingestion](https://learn.microsoft.com/en-us/azure/foundry/observability/how-to/trace-ingestion-entra-authentication),
  read 2026-11-25.
- [Blob indexer CSV parsing](https://learn.microsoft.com/en-us/azure/search/search-how-to-index-azure-blob-csv),
  [managed-identity Storage access](https://learn.microsoft.com/en-us/azure/search/search-howto-managed-identities-storage)
  and [indexer status](https://learn.microsoft.com/en-us/azure/search/search-monitor-indexers),
  read 2026-11-25.
