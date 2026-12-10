# AI platform (optional, event level)

A central Foundry run by a company platform team, published through an Azure AI
Gateway. It shows participants how an enterprise governs shared models and tools,
alongside the models in their own Foundry.

It is an add-on: Lab 6 uses it, and the other labs neither use nor need it.
Without it, or when it fails, provisioning behaves exactly as before.

## What gets deployed

**Once per event**, by `../global-event-deploy.ps1`, in resource group
`rg-ai-platform` of the event's lowest-GUID subscription:

| Resource | Name | Purpose |
|---|---|---|
| Foundry account and project | `foundry-ai-platform-<id>`, project `platform` | Central models: `gpt-5.4`, `gpt-5-mini` (GlobalStandard, sized per participant) |
| Azure AI Gateway | `aigw-platform-<id>` | Governed access to the central models and MCP tools |
| Aliases | `platform-chat`, `platform-chat-mini` | What callers use. Token limit per caller identity; daily cost limit on the mini alias |
| Tool server | `learn` | Microsoft Learn MCP, with an allow list and a per-caller rate limit |
| Log Analytics and Application Insights | `log-ai-platform-<id>`, `appi-ai-platform-<id>` | Foundry diagnostics (all logs, all metrics), platform project tracing, gateway OpenTelemetry (metrics, logs, traces) |
| Custom role | `AI Platform Foundry Viewer (<subscription>)` | Read-only Foundry data plane; no inference, no writes, no secrets |

`ai-platform-catalog.json` declares the models, aliases, limits and tool servers.
Each central deployment gets `capacityPerParticipant` capacity units (1 unit =
1,000 TPM) per participant, at least `minimumCapacity`, and at most
`maximumCapacity` or the region's free GlobalStandard quota ([Tier 1](https://learn.microsoft.com/azure/foundry/openai/quotas-limits):
250K TPM for `gpt-5.4`, 1M for `gpt-5-mini`). An agent turn with Learn results
can use tens of thousands of tokens: at 10K TPM the first one returned 429, so
the floor is 100K TPM and each alias allows 50,000 tokens per minute per identity.

**Per participant**, at the end of `../deploy-lab.ps1`, in the participant's
`lab6` project only (the other lab projects are not connected to the platform):

| Connection | Foundry shows | Auth and audience | Use |
|---|---|---|---|
| `ai-platform-models` | Type **API Management** (category `ApiManagement`, `apimResourceKind` `AiGateway`) | Project managed identity, `https://azure-api.net/aigateway` | Gateway aliases as `ai-platform-models/platform-chat` and `ai-platform-models/platform-chat-mini` |
| `ai-platform-learn` | **Model Context Protocol (MCP)** tool (category `RemoteTool`) | Project managed identity, `https://azure-api.net/aigateway` | Governed Learn MCP tool |

`connect-ai-platform.ps1` also grants the project identity AI Gateway Models
User on each alias and Tools User on each tool server. Participants use both
connections as they are. The participant's local models and existing
connections are untouched.

## For participants: use the central Learn MCP server

The platform team registered Microsoft Learn's MCP server
(`https://learn.microsoft.com/api/mcp`) once, in the AI Gateway, as tool server
`learn`. Teams never call Learn directly: they call the gateway, which signs the
caller in, applies the allow list and a rate limit of 30 calls per minute per
identity, and records every call.

1. **See it.** In the AI Gateway portal (`https://ai.gateway.azure.com`), open
   gateway `AiPlatformGatewayName` > **Tools** > `learn`: the backend URL, allow
   list, policy and endpoint. The **Monitoring** pages show the calls.
2. **Use it.** In your `lab6` project, create the agent `it-support-helper` on
   model `ai-platform-models/platform-chat` and add the tool `ai-platform-learn`
   from the **Configured** tab, as in step 4 of the
   [lab guide](../../labs/06-govern/README.md). In code, the same tool is:

   ```json
   { "type": "mcp", "server_label": "learn", "server_url": "<AiPlatformLearnMcpEndpoint>",
     "project_connection_id": "ai-platform-learn", "require_approval": "never" }
   ```

3. **Notice the governance.** Learn offers three tools; the gateway exposes only
   `learn_microsoft_docs_search` and `learn_microsoft_docs_fetch`, prefixed with
   namespace `learn`. Calling `learn_microsoft_code_sample_search` returns
   "Unknown tool".

Verified on a live AI Gateway (2026-12-01): a prompt agent listed the tools through
the gateway, called `learn_microsoft_docs_search` with the project's managed
identity, and cited Learn.

## Who can do what

| Principal | Central Foundry | AI Gateway | Telemetry |
|---|---|---|---|
| Participant (user) | Reader on `rg-ai-platform` (browse the group and every resource in it) + Foundry Viewer: see models, deployments, connections | AI Gateway Developer: see models, aliases, tool servers and policies | Log Analytics Reader, Monitoring readers on the gateway's OTLP data |
| Participant (user), runtime | None: can't call central models | None: can't call aliases or tool servers | – |
| Participant project identity | None | Models User on aliases, Tools User on tool servers | – |
| Gateway identity | Foundry User (the only inference caller) | – | Metrics Publisher on the OTLP rule |

Nobody but the platform's provisioner can change anything. This holds only when
participants can't write to the platform's subscription. The global hook therefore
reports `Unavailable` when a participant holds Owner, Contributor, User Access
Administrator or RBAC Administrator on that subscription, its management groups, or
`rg-ai-platform`. In practice that rules out DeploymentType
`resourcegroup-with-subscriptionowner`. The check sees direct assignments only: roles
granted through groups, or granted after the global hook ran, go unnoticed.

## How it is wired

1. `global-event-deploy.ps1` wraps `deploy-ai-platform.ps1` and **never throws**,
   because a failing global hook stops the whole event. It publishes
   `AiPlatformStatus` (`Ready`, `Unavailable` with the reason, or `Disabled`)
   and, when ready, the platform's names and URLs as credentials for everyone.
2. `deploy-ai-platform.ps1`: registers the `aiPlatform` providers of
   [`../resource-providers.json`](../resource-providers.json) (including
   `Microsoft.Monitor` and `Microsoft.AlertsManagement`, which Application
   Insights needs implicitly) before it tags or deploys anything; picks the first supplied region
   that hosts AI Gateway, offers the models and has quota; deploys the viewer role,
   then `ai-platform.bicep` as deployment `ai-platform` (participants' read-only
   roles go through `ai-platform-viewers.bicep` in batches of 100, because four
   assignments per participant exceed ARM's 800-resources-per-template limit at
   about 130 participants); configures the gateway
   telemetry exporter; tags the resource group `ai-platform-state=ready`.
3. `connect-ai-platform.ps1`, from `deploy-lab.ps1`: finds the event's platform
   with Resource Graph (tag `ai-platform-event`), reads the `ai-platform`
   deployment outputs, adds the connections to the participant's project, and
   grants the project identity gateway access in the platform's resource group.
   It needs a succeeded deployment, not the `ready` tag: a rerun tags the
   platform `deploying` before it replaces the deployment, so a rerun that stops
   early leaves the last deployment in use. A rerun that finds participants able
   to write to the platform's subscription tags it `rejected` instead, and the
   hook doesn't connect to it until a later run passes that check. While the
   deployment runs, the hook waits up to 30 minutes (`-WaitMinutes`). It retries
   throttling, server errors and expired credentials, refreshing the token with
   `Update-MhhToken`. Any failure is a warning; the lab is already complete.

## Open questions to settle on a live run

MicroHack documents Owner only on the participant's own subscription, but
`connect-ai-platform.ps1` writes the project identity's role assignments into the
platform subscription. That works only if the provisioner can write there. Look
for the warning starting `AI platform evidence:`.

Also verify:

- the tool connections accept audience `https://azure-api.net/aigateway`. The
  model connection shape (audience, `apimResource`, `ProjectManagedIdentity`, plus
  AI Gateway Models User on the alias) was verified with a live prompt agent;
  agents reference the model as `<connection-name>/<alias>`;
- participants see the central project's contents with the Foundry Viewer role;
- the AI Gateway portal's Monitoring pages show data for participants.

## Operate

- Switch off: `BOOTCAMP_SKIP_AI_PLATFORM=true`.
- Rerun: both hooks are idempotent; names are stable per subscription and event.
- Participant without the `ai-platform-*` connections, or with connections that
  return 401 or 403: that participant's lab deployment log says why, in a
  warning starting `[ai-platform] The AI platform was not connected` or
  `AI platform evidence:`. Fix the cause, then rerun the lab deployment. If the
  platform has no successful deployment, the global hook's last run failed: fix
  that first.
- Fix a whole event at once, outside MicroHack: the `bootcamp-doctor` skill
  (`.agents/skills/bootcamp-doctor`) deploys a missing platform and fills every
  missing connection and role assignment in parallel.
- Remove: delete `rg-ai-platform`, the custom role, and the soft-deleted Foundry
  account.
- Cost: `estimatedGlobalDeploymentDailyCostsUsd` in `../lab-defaults.json` must
  exceed 5 for MicroHack to run the global hook. Re-import the content pack after
  changing it.
- Preview limits: AI Gateway is in preview, with no SLA, in a few regions only
  (East US 2 and Sweden Central at the time of writing).
