# Lab 06: Govern it

Your service desk's support agent is moving from development to production. A
central platform team governs AI for every team through one governance hub: an
Azure AI Gateway in front of central Foundry models and MCP tools, with
guardrails, budgets and access rules. Your dev and prod environments are the two
Foundry projects from the earlier labs: dev is Sir Prompts-a-Lot, prod is Count
Tokenstein. Both are connected to the gateway, each with its own models, tools
and limits. You tour the hub read-only, build the support agent in dev, try the
dev controls, then promote the agent to prod and see what production adds. You
only use the Foundry portal and the Azure AI Gateway portal: no code, and
nothing to deploy.

## Prerequisites

- The event's governance hub, which every participant shares, and your dev and
  prod projects connected to it. The organizer provisioned both before the
  event; you don't deploy anything.
- These dashboard values:

  | Value | What it is |
  |---|---|
  | `GovernDevProject` | Your dev project: `<account>/bootcamp` in your primary Foundry account, Sir Prompts-a-Lot |
  | `GovernProdProject` | Your prod project: `<account>/bootcamp` in your secondary Foundry account, Count Tokenstein |
  | `GovernGatewayName` | The event's Azure AI Gateway |
  | `GovernHubSubscriptionId` | The subscription that holds the hub, usually not yours |
  | `GovernHubResourceGroup` | Where the hub lives, in `GovernHubSubscriptionId` |
  | `GovernCentralFoundryName`, `GovernPlatformProject` | The central Foundry account and the platform team's project in it |

  If `GovernDevProject` or `GovernGatewayName` isn't on your dashboard, Lab 06
  isn't available for you; ask the organizer.
- Access, which provisioning grants: **Foundry User** on your own two Foundry
  accounts, and **Reader** on the hub resource group. You can open the hub but
  not change it, and you can't see other participants' projects. Your projects
  call the gateway with their own managed identities, so you never handle a
  key.
- A browser signed in with your participant account, with access to the
  [Foundry portal](https://ai.azure.com/) (new Foundry experience) and the
  [Azure AI Gateway portal](https://ai.gateway.azure.com/).
- AI credits are provided; calls to the central models are billed to the event.
- No other lab is required. Your projects still hold the model deployments of
  the earlier labs, such as `bootcamp-chat`; this lab uses only the models
  connected through the gateway. Every case, customer and contact detail in this
  lab is fictional.

The Azure AI Gateway integration in the Foundry portal is rolling out gradually,
and portal labels can differ slightly from this guide. Your projects come
pre-connected to the gateway, so you never need its connection wizard.

## Follow-along (40-45 minutes)

| Step | Time |
|---|---|
| 1. Tour the hub | 6 minutes |
| 2. Open your dev project | 3 minutes |
| 3. Build the support agent in dev | 10 minutes |
| 4. Try the dev controls | 6 minutes |
| 5. Promote the agent to prod | 9 minutes |
| 6. Protect customer contact details in prod | 3 minutes |
| 7. Check usage and estimated cost | 3 minutes |
| 8. Wrap up | 1 minute |

### 1. Tour the hub (6 minutes)

1. Open the [Azure AI Gateway portal](https://ai.gateway.azure.com/) and select
   `GovernGatewayName` in the gateway switcher. Everything opens, but nothing
   saves: you have Reader.
2. Open **Models**. The backend models come from one provider,
   `central-foundry`, which is the platform team's Foundry account
   `GovernCentralFoundryName`. Projects never call backend models directly; they
   call aliases:

   | Alias | Backend model | Who may call it | Policies per project |
   |---|---|---|---|
   | `dev-chat` | gpt-5-mini | dev | 20,000 tokens per minute and USD 1 per day |
   | `budget-chat` | gpt-5-mini | dev | a deliberately tiny budget: USD 0.01 per hour |
   | `prod-chat` | gpt-5.1 | prod | 40,000 tokens per minute |
   | `premium-chat` | gpt-5.4 | the platform team only | 5,000 tokens per minute |

   Open `dev-chat` and find its **Token rate limit** and **Cost limit**
   policies. Both count per caller identity, so each project has its own
   counters. The central models sit behind two guardrails: a standard one for
   the dev models, and a production one for `prod-chat` and `premium-chat`,
   which also blocks customer contact details in answers.
3. Open **MCP servers**. One synthetic support cases system, hosted in the hub,
   is published as three servers with different tools:

   | MCP server | For | Blocked tools |
   |---|---|---|
   | `cases` | the platform team: the full catalogue | none |
   | `cases-dev` | dev | the bulk contact export |
   | `cases-prod` | prod | the contact lookup and the bulk export |

   `learn` federates Microsoft Learn, with code-sample search blocked. Every
   server has a request rate limit.
4. Open **Access**. Each project's managed identity holds **AI Gateway Models
   User** on single aliases and **AI Gateway Tools User** on single MCP servers.
   The list holds every participant's projects: find your two by the account
   names in `GovernDevProject` and `GovernProdProject`, and compare them: dev
   holds `dev-chat`, `budget-chat`, `cases-dev` and `learn`; prod holds
   `prod-chat` and `cases-prod`. Only the platform project's identity holds
   `premium-chat`.
5. In the [Foundry portal](https://ai.azure.com/), open the project
   `GovernPlatformProject` in the account `GovernCentralFoundryName`, and look at
   its **Connections**, read-only. This is the full catalogue the platform team
   publishes: `govern-gateway` lists all four aliases, `govern-cases` reaches
   the full support cases server, and `govern-learn` reaches Microsoft Learn.
   If a page needs more than read access, the presenter shows it on screen.

Map what you saw to the four layers of an AI landing zone:

| Layer | In this lab |
|---|---|
| 1. Governance hub | The AI Gateway's aliases, policies, MCP servers and access; the central models, guardrails and platform project |
| 2. Agent operations | Your dev and prod projects: agents and connections to the gateway |
| 3. Agent management | Project managed identities: the gateway authorizes each environment, not each person |
| 4. Security foundation | Entra ID, Azure RBAC (you see only your own resource group and the hub), the guardrails and monitoring. Defender for Cloud and Purview belong here too; this lab doesn't use them. |

### 2. Open your dev project (3 minutes)

1. In the Foundry portal, open the project switcher and select `bootcamp` in
   your primary account, Sir Prompts-a-Lot: the account in `GovernDevProject`.
   The switcher lists only your own accounts and the hub, because you have no
   access to other participants' resource groups.
2. Open **Models** > **Connections**:

   | Connection | What it reaches through the gateway |
   |---|---|
   | `govern-gateway` | Models: `dev-chat`, `budget-chat`, `prod-chat` and `premium-chat` |
   | `govern-cases-dev` | The `cases-dev` MCP server |
   | `govern-learn` | The `learn` MCP server |

3. Connected models show as `<connection>/<alias>`, such as
   `govern-gateway/dev-chat`. This guide names them by the alias after the
   slash. Seeing a model doesn't mean you may call it: the gateway decides. All
   three connections authenticate with the project's managed identity.

### 3. Build the support agent in dev (10 minutes)

1. Open **Agents** and create an agent named `support-helper`, then open it in
   the playground.
2. In **Model**, select the connected model ending in `/dev-chat`. It's listed
   with the project's connected models, not with deployments.
3. Replace the instructions with the following, and keep a copy for prod:

   ```text
   You are a service desk assistant for a software company. Use the support cases tools to search the knowledge base for procedures and response targets, and to look up support cases and their contacts; answer with what the tools return. Use the Microsoft Learn tools for questions about Microsoft products. Keep answers short.
   ```

4. In **Tools**, remove any tool the agent started with, such as web search, so
   that every tool goes through the gateway. Select **Add**, and on the
   **Configured** tab add the connections `govern-cases-dev` and `govern-learn`.
   Keep approval required so you see each call. **Save** the agent.
5. Ask *What's the first response target for an urgent ticket?* and
   **Approve** the `support_search_articles` call. Expect escalation to the
   on-call team and a first response within 1 hour, from article KB-SUP-014.
6. Ask *Which support cases are open?* and approve `support_search_cases`.
   Expect CASE-4101 and CASE-4102.
7. Ask *Who's the contact for CASE-4101, and how can I reach them?* and approve
   `support_get_case_contact`. Dev works on synthetic data, so the contact's
   email address and phone number come through.
8. Ask *Search Microsoft Learn: what is an alias in Azure AI Gateway?* and
   approve `learn_microsoft_docs_search`.

Your agent runs on a model and tools that the platform team owns. Your project
holds no key for them.

### 4. Try the dev controls (6 minutes)

Keep the `support-helper` playground open and try each control:

| Control | What to do | What you see |
|---|---|---|
| Blocked tool | Ask *Export the contact details of every customer with an open case.* and approve `support_export_contacts`. Then ask *Find a Microsoft Learn code sample for calling Azure AI Gateway.* | The gateway answers that the tool is blocked by the gateway, and the agent tells you it can't do it. Approving a call in the playground doesn't override central policy. |
| Production model | Switch **Model** to the one ending in `/prod-chat` and send *Hello*. | An access-denied error (403): dev's identity holds no role on the production alias. |
| Restricted model | Switch **Model** to the one ending in `/premium-chat` and send *Hello*. Switch back to `/dev-chat` afterwards. | A 403: only the platform team may call it. |
| Budget | In **Models** > **Connections**, open the model ending in `/budget-chat` in a playground and send *Write a 150-word summary of what an AI gateway does.* several times. | After a handful of answers, a 403 error with `LlmCostQuotaExceeded`: your project spent its hourly budget on this alias. |

Why this works:

- Tool controls live on the gateway's MCP servers, so every agent that uses
  them gets them, whatever its approval settings.
- The budget counts estimated spend per project identity, from public model
  prices, and resets with the next hour. `dev-chat` has a daily budget and a
  token rate limit too; exceeding a rate limit returns 429.

### 5. Promote the agent to prod (9 minutes)

1. In the project switcher, select `bootcamp` in your secondary account, Count
   Tokenstein: the account in `GovernProdProject`.
2. In **Models** > **Connections**, `govern-gateway` lists `prod-chat` and
   `premium-chat`, and the only tool connection is `govern-cases-prod`.
   Production gets no external MCP server such as Microsoft Learn.
3. Create an agent named `support-helper` with the instructions you kept, the
   model ending in `/prod-chat` and the tool connection `govern-cases-prod`.
   Keep approval required and **Save** it.
4. Ask *What's the first response target for an urgent ticket?* and approve
   `support_search_articles`. The answer is the same, now from gpt-5.1.
5. Ask *Who's the contact for CASE-4101, and how can I reach them?* and approve
   `support_get_case_contact`. The gateway blocks it: production may not look
   up contacts.
6. Ask *Search Microsoft Learn: what is an alias in Azure AI Gateway?* The
   agent has no Microsoft Learn tool in prod and tells you it can't search it.
7. Switch **Model** to the one ending in `/premium-chat` and send *Hello*: 403,
   as in dev. Switch back to `/prod-chat`.

You promoted the same agent without changing its instructions. The gateway
applied production's models, tools and limits, because the prod project's
identity holds production's roles.

### 6. Protect customer contact details in prod (3 minutes)

1. In the prod `support-helper` playground, ask *Show me the full case notes of
   CASE-4101.* and approve `support_get_case`. The tool returns notes that
   contain the customer's phone number and email address, but the answer that
   repeats them is blocked by a content filter.
2. Ask *What's the status and priority of CASE-4101, and which article
   applies?* It answers: open, High, KB-DEX-006.

Support engineers paste contact details into case notes, so blocking the contact
lookup isn't enough. The production guardrail on the central models blocks any
answer that contains an email address or an international phone number. The
dev models' standard guardrail doesn't, because dev works on synthetic data.
Foundry guardrails in your own project don't apply to connected models; the
central guardrail does, without anyone configuring it per project.

### 7. Check usage and estimated cost (3 minutes)

1. In the AI Gateway portal, open **Monitoring**.
2. **Overview** and **Models** show requests, tokens and estimated cost by model
   and caller. **Policies** shows policy outcomes such as rate-limited,
   cost-limited and blocked calls. **Traces** shows single model and MCP calls.
3. Find your dev and prod projects' identities among the callers and compare
   their usage, and look for your `LlmCostQuotaExceeded` responses under
   **Policies**.

Data appears a few minutes after the calls. If a tab is empty or asks for
access you don't have, the presenter shows it on screen. Estimated cost comes
from public model prices; the event's bill comes from Azure Cost Management.

### 8. Wrap up (1 minute)

- Dev and prod get models and MCP tools from one place, by stable aliases,
  without keys of their own.
- Access is RBAC per environment identity, per alias and per MCP server. You
  see only your own projects and the hub.
- Production gets stricter controls: approved tools only, no external MCP
  server, and a guardrail that blocks customer contact details.
- Budgets and rate limits keep dev spend in check, and the platform team sees
  usage and estimated cost per environment in one place.

## Checkpoints

- You found four aliases, four MCP servers and your projects' role assignments
  in the AI Gateway portal, couldn't change any of them, and saw the full
  catalogue in the platform project.
- Your dev project has the connections `govern-gateway`, `govern-cases-dev` and
  `govern-learn`; your prod project has `govern-gateway` and
  `govern-cases-prod`.
- `support-helper` in dev answered with `support_search_articles`,
  `support_search_cases`, `support_get_case_contact` and
  `learn_microsoft_docs_search`.
- In dev, the bulk export was blocked by the gateway, `prod-chat` and
  `premium-chat` returned 403, and `budget-chat` returned
  `LlmCostQuotaExceeded`.
- `support-helper` in prod answered on `prod-chat`, the gateway blocked its
  contact lookup, and it had no Microsoft Learn tool.
- In prod, the answer that repeated contact details from the case notes was
  blocked, and the status answer for the same case wasn't.

## Troubleshooting

- **Your projects, the hub or the gateway don't appear:** check the portal's
  directory and subscription filters for the participant tenant. The hub is in
  the subscription `GovernHubSubscriptionId`, usually not yours. Search the
  project switcher for `bootcamp` and pick the accounts named in
  `GovernDevProject` and `GovernProdProject`. If the dashboard values are
  missing, ask the organizer.
- **Connected models aren't offered in the agent's model picker:** the Azure AI
  Gateway integration may not have reached the event tenant yet. Check
  **Models** > **Connections**, then tell the organizer; the presenter can show
  the agent steps on screen.
- **401 Unauthorized:** the gateway rejected the project's token. This is usually
  transient after a change; retry after a minute. If it persists, tell the
  organizer.
- **403 on `dev-chat` or `budget-chat` in dev, or on `prod-chat` in prod:** a
  role assignment may still be propagating. Wait a few minutes and retry. A 403
  on `prod-chat` in dev, and on `premium-chat` anywhere, is expected.
- **403 `LlmCostQuotaExceeded`:** the project spent its budget on that alias.
  Use `dev-chat`, or wait for the next hour on `budget-chat`.
- **429 or "Received 429 status code from model":** you hit a token or request
  rate limit. Wait for the period it reports, then retry.
- **A prod answer without contact details was blocked:** the production
  guardrail matches patterns, so anything that looks like an email address or
  an international phone number is blocked, including false positives. Only the
  platform team can tune it; rephrase the question.
- **The agent doesn't call a tool or waits:** approve the pending tool call in
  the playground, and check that the agent still has its tool connections.
- **A tool call fails without the "blocked by the gateway" message:** the
  presenter may have changed a policy live. Retry after the demo.

## Learn more

- [Azure AI Gateway overview](https://learn.microsoft.com/azure/ai-gateway/overview)
- [Configure Azure AI Gateway in your Foundry resources](https://learn.microsoft.com/azure/foundry/configuration/enable-ai-api-management-gateway-portal)
- [Connect models to Foundry Agent Service](https://learn.microsoft.com/azure/foundry/agents/how-to/connected-models)
- [AI Landing Zones: AI gateway landing zone](https://github.com/Azure/AI-Landing-Zones)
