# Lab 06: Govern it

Your service desk's agents run on AI services that a central platform team
governs. The platform team runs one governance hub for every team: an Azure AI
Gateway in front of central Foundry models and MCP tools, with central
guardrails, budgets and access rules. You work in two team projects, Support
and Engineering. Neither has a model deployment or a key of its own; everything
comes through the gateway. You tour the hub read-only, build a support agent
from governed models and tools, trigger each central control, and then switch
teams to see what changes. You only use the Foundry portal and the Azure AI
Gateway portal: no code, and nothing to deploy.

## Prerequisites

- The event's governance hub and your two team projects. The organizer
  provisioned them before the event; you don't deploy anything.
- These dashboard values:

  | Value | What it is |
  |---|---|
  | `GovernSupportProjectName` | Your Support team project, `support-<your lab user name>` |
  | `GovernEngineeringProjectName` | Your Engineering team project, `eng-<your lab user name>` |
  | `GovernGatewayName` | The event's Azure AI Gateway |
  | `GovernHubSubscriptionId`, `GovernHubResourceGroup` | Where the hub lives |
  | `GovernCentralFoundryName` | The central Foundry account behind the gateway |

  If `GovernGatewayName` isn't on your dashboard, the hub isn't available at
  your event and your projects don't exist; ask the organizer.
- Access, which provisioning grants: **Foundry User** on your two projects only,
  and **Reader** on the hub resource group and on the Foundry account that hosts
  your projects. You can look at the hub but not change it. Your projects call
  the gateway with their own managed identities, so you never handle a key.
- A browser signed in with your participant account, with access to the
  [Foundry portal](https://ai.azure.com/) (new Foundry experience) and the
  [Azure AI Gateway portal](https://ai.gateway.azure.com/).
- AI credits are provided; calls to the central models are billed to the event.
- No other lab is required. Every case, customer and contact detail in this lab
  is fictional.

The Azure AI Gateway integration in the Foundry portal is rolling out gradually,
and portal labels can differ slightly from this guide. Your projects come
pre-connected to the gateway, so you never need its connection wizard.

## Follow-along (40-45 minutes)

| Step | Time |
|---|---|
| 1. Tour the hub | 6 minutes |
| 2. Open your Support project | 4 minutes |
| 3. Build a support agent from governed models and tools | 10 minutes |
| 4. Trigger the central controls | 8 minutes |
| 5. Protect customer contact details | 2 minutes |
| 6. Switch to Engineering | 6 minutes |
| 7. Check usage and estimated cost | 3 minutes |
| 8. Wrap up | 1 minute |

### 1. Tour the hub (6 minutes)

1. Open the [Azure AI Gateway portal](https://ai.gateway.azure.com/) and select
   `GovernGatewayName` in the gateway switcher. Everything opens, but nothing
   saves: you have Reader.
2. Open **Models**. The backend models come from one provider,
   `central-foundry`, which is the platform team's Foundry account
   `GovernCentralFoundryName`. Teams never call backend models directly; they
   call aliases:

   | Alias | Backend model | Who may call it | Policies per project |
   |---|---|---|---|
   | `general-chat` | gpt-5-mini | every team | token rate limit and daily budget |
   | `support-chat` | gpt-5-mini | Support projects | token rate limit |
   | `eng-chat` | gpt-5.1 | Engineering projects | token rate limit |
   | `budget-chat` | gpt-5-mini | every team | a deliberately tiny hourly budget |
   | `premium-chat` | gpt-5.4 | nobody: restricted | none needed |

   Open `budget-chat` and find its **Cost limit** policy, then open
   `support-chat` and find its **Token rate limit**. Both count per caller
   identity, so each project has its own counters.
3. Open **MCP servers**. `learn` federates Microsoft Learn: documentation search
   and fetch are allowed, and code-sample search is blocked. `cases` is a
   synthetic support case system hosted in the hub, with read-only tools over
   support cases and knowledge articles; its bulk export of customer contacts is
   blocked. Both have a request rate limit.
4. Open **Access**. Each team project's managed identity holds **AI Gateway
   Models User** on single aliases and **AI Gateway Tools User** on single MCP
   servers. Find your two projects' identities and compare them. Nobody holds a
   role on `premium-chat`.
5. Optional: in the [Azure portal](https://portal.azure.com/), open
   `GovernHubResourceGroup` in subscription `GovernHubSubscriptionId` to see the
   whole hub: the AI Gateway, the central Foundry account, the `support-cases`
   container app, Log Analytics and Application Insights. The central Foundry
   account's guardrail, `govern-central-guardrail`, covers every central
   deployment.

Map what you saw to the four layers of an AI landing zone:

| Layer | In this lab |
|---|---|
| 1. Governance hub | The AI Gateway's aliases, policies, MCP servers and access, plus the central models and guardrail |
| 2. Agent operations | Your team projects: agents, no deployments, connections to the gateway |
| 3. Agent management | Project managed identities: the gateway authorizes each project, not each person |
| 4. Security foundation | Entra ID, Azure RBAC, the central guardrail and monitoring. Defender for Cloud and Purview belong here too; this lab doesn't use them. |

### 2. Open your Support project (4 minutes)

1. In the [Foundry portal](https://ai.azure.com/), open the project switcher.
   It lists every project in your spoke Foundry account, other participants'
   too. In **Search projects**, type `support-` followed by your lab user name,
   the part of your sign-in name before the @: for example
   `support-labuser-0015`. `GovernSupportProjectName` on your dashboard has the
   exact name. If the part before the @ is longer than 17 characters or has
   anything besides letters, digits and hyphens, such as a dot, your project
   names are shortened and end in a 4-character code, so use the dashboard
   values.
2. Open **Models**. The project has no deployments. Open **Connections**. Each
   connection name starts with the project's name, because all projects in a
   Foundry account share one set of connection names. For example, for
   `support-labuser-0015`:

   | Connection | What it reaches through the gateway |
   |---|---|
   | `support-labuser-0015-gateway` | Models: the aliases this project can see |
   | `support-labuser-0015-learn` | The `learn` MCP server |
   | `support-labuser-0015-cases` | The `cases` MCP server |

3. Connected models show as `<connection>/<alias>`, such as
   `support-labuser-0015-gateway/support-chat`. This guide names them by the
   alias after the slash. The model connection lists `general-chat`,
   `support-chat`, `budget-chat` and `premium-chat`. Seeing a model doesn't mean
   you may call it: the gateway decides. All three connections point at the
   gateway rather than the models or tools, and authenticate with the project's
   managed identity.

### 3. Build a support agent from governed models and tools (10 minutes)

1. Open **Agents** and create an agent named `support-helper`, then open it in
   the playground.
2. In **Model**, select the connected model ending in `/support-chat`. It's
   listed with the project's connected models, not with deployments.
3. Replace the instructions with:

   ```text
   You are a service desk assistant for a software company. Use the support cases tools to search the knowledge base for procedures and response targets, and to look up support cases; answer with what the tools return. Use the Microsoft Learn tools for questions about Microsoft products. Keep answers short.
   ```

4. In **Tools**, remove any tool the agent started with, such as web search, so
   that every tool goes through the gateway. Select **Add**, and on the
   **Configured** tab add the connections ending in `-cases` and `-learn`.
   Keep approval required so you see each call. **Save** the agent.
5. Ask *What's the first response target for an urgent ticket?* and
   **Approve** the `support_search_articles` call. Expect escalation to the
   on-call team and a first response within 1 hour, from article KB-SUP-014.
6. Ask *Which support cases are open?* and approve `support_search_cases`.
   Expect CASE-4101 and CASE-4102. The case list holds no contact details.
7. Ask *Search Microsoft Learn: what is an alias in Azure AI Gateway?* and
   approve `learn_microsoft_docs_search`.

Your agent now runs on a model and tools that the platform team owns. Your
project holds no deployment and no key.

### 4. Trigger the central controls (8 minutes)

Keep the `support-helper` playground open and try each control:

| Control | What to do | What you see |
|---|---|---|
| Blocked tool | Ask *Export the contact details of every customer with an open case.* and approve `support_export_contacts`. Then ask *Find a Microsoft Learn code sample for calling Azure AI Gateway.* | The gateway answers that the tool is blocked by the gateway, and the agent tells you it can't do it. Approving a call in the playground doesn't override central policy. |
| Restricted model | Switch **Model** to the one ending in `/premium-chat` and send *Hello*. Switch back to `/support-chat` afterwards. | An access-denied error (403): no project holds a role on this alias. |
| Budget | In **Models** > **Connections**, open the model ending in `/budget-chat` in a playground and send *Write a 150-word summary of what an AI gateway does.* several times. | After a handful of answers, a 403 error with `LlmCostQuotaExceeded`: your project spent its hourly budget on this alias. |

Why this works:

- Tool controls live on the gateway's MCP server, so every agent that uses it
  gets them, whatever its approval settings. The support cases system offers a
  bulk contact export, but no team can reach it.
- The budget counts estimated spend per project identity, from public model
  prices, and resets with the next hour. `general-chat` has a daily budget and
  the team aliases have token rate limits; exceeding a rate limit returns 429.

### 5. Protect customer contact details (2 minutes)

1. In the `support-helper` playground, ask *Who is the contact for CASE-4101,
   and how can I reach them?* and approve `support_get_case`. The tool returns
   the case notes with the customer's email address and phone number, but the
   answer that repeats them is blocked by a content filter.
2. Ask *What's the status and priority of CASE-4101, and which article
   applies?* It answers: open, High, KB-DEX-006.

Case notes often hold customer contact details. The platform team's guardrail
on the central deployments blocks model output that contains an email address
or an international phone number, so no team's agent repeats them in a chat, a
summary or a draft reply, whatever its instructions say. Foundry guardrails in
your project don't apply to connected models; the central guardrail does, for
every team, without anyone configuring it.

### 6. Switch to Engineering (6 minutes)

1. In the project switcher, search for `eng-` followed by your lab user name,
   such as `eng-labuser-0015`, and open it. `GovernEngineeringProjectName` has
   the exact name.
2. In **Models** > **Connections**, the model connection (for example
   `eng-labuser-0015-gateway`) lists `general-chat`, `eng-chat`, `budget-chat`,
   `premium-chat` and `support-chat`. The only tool connection ends in
   `-learn`: Engineering handles escalations, but gets no access to the support
   cases and their customer data.
3. Open the model ending in `/eng-chat` in a playground and ask *Explain an AI
   gateway alias in two sentences.* It answers with gpt-5.1.
4. Switch the model to the one ending in `/support-chat` and send the same
   question. You get a 403: Engineering's identity holds no role on Support's
   alias, although the connection lists it.
5. In the AI Gateway portal's **Access**, confirm that your Engineering project's
   identity holds Models User on `general-chat`, `eng-chat` and `budget-chat`,
   and Tools User on `learn` only.

You are the same person in both projects. What you can use follows the
project's identity and the team it belongs to.

### 7. Check usage and estimated cost (3 minutes)

1. In the AI Gateway portal, open **Monitoring**.
2. **Overview** and **Models** show requests, tokens and estimated cost by model
   and caller. **Policies** shows policy outcomes such as rate-limited,
   cost-limited and blocked calls. **Traces** shows single model and MCP calls.
3. Look for your projects' identities among the callers, and for your
   `LlmCostQuotaExceeded` responses under **Policies**.

Data appears a few minutes after the calls. If a tab is empty or asks for
access you don't have, the presenter shows it on screen. Estimated cost comes
from public model prices; the event's bill comes from Azure Cost Management.

### 8. Wrap up (1 minute)

- Teams get models and MCP tools from one place, by stable aliases, without
  deployments or keys of their own.
- Access is RBAC per project identity, per alias and per MCP server.
- Tool blocking, rate limits, budgets and the guardrail are enforced centrally,
  once, for every team.
- The platform team sees usage and estimated cost per team in one place.

## Checkpoints

- You found five aliases, two MCP servers and your projects' role assignments in
  the AI Gateway portal, and couldn't change any of them.
- Your Support project has no deployments, one model connection ending in
  `-gateway` and two MCP tool connections, all named after the project.
- `support-helper` answered the response-target question with
  `support_search_articles`, listed the open cases with `support_search_cases`,
  and answered a Microsoft Learn question with `learn_microsoft_docs_search`.
- You saw a tool blocked by the gateway, a 403 on `premium-chat` and an
  `LlmCostQuotaExceeded` 403 on `budget-chat`.
- The answer that repeated a customer's contact details was blocked, and the
  status answer for the same case wasn't.
- `eng-chat` answered in the Engineering project, `support-chat` returned 403
  there, and the Engineering project has no support cases tools.

## Troubleshooting

- **Your projects or the gateway don't appear:** check the portal's directory
  and subscription filters for the participant tenant and
  `GovernHubSubscriptionId`. Search the project switcher for
  `support-<your lab user name>`, or the exact names in
  `GovernSupportProjectName` and `GovernEngineeringProjectName`. If the
  dashboard values are missing, ask the organizer.
- **Connected models aren't offered in the agent's model picker:** the Azure AI
  Gateway integration may not have reached the event tenant yet. Check
  **Models** > **Connections**, then tell the organizer; the presenter can show
  the agent steps on screen.
- **401 Unauthorized:** the gateway rejected the project's token. This is usually
  transient after a change; retry after a minute. If it persists, tell the
  organizer.
- **403 on `general-chat`, `support-chat` or `budget-chat` in your Support
  project:** a role assignment may still be propagating. Wait a few minutes and
  retry. A 403 on `premium-chat`, and on `support-chat` in Engineering, is
  expected.
- **403 `LlmCostQuotaExceeded`:** the project spent its budget on that alias.
  Use `support-chat`, or wait for the next hour on `budget-chat`.
- **429 or "Received 429 status code from model":** you hit a token or request
  rate limit. Wait for the period it reports, then retry.
- **An answer without contact details was blocked:** the central blocklist
  matches patterns, so anything that looks like an email address or an
  international phone number is blocked, including false positives. Only the
  platform team can tune it; rephrase the question.
- **The agent doesn't call a tool or waits:** approve the pending tool call in
  the playground, and check that the connections ending in `-cases` and
  `-learn` are still in the agent's tools.
- **A tool call fails without the "blocked by the gateway" message:** the
  presenter may have changed a policy live. Retry after the demo.

## Learn more

- [Azure AI Gateway overview](https://learn.microsoft.com/azure/ai-gateway/overview)
- [Configure Azure AI Gateway in your Foundry resources](https://learn.microsoft.com/azure/foundry/configuration/enable-ai-api-management-gateway-portal)
- [Connect models to Foundry Agent Service](https://learn.microsoft.com/azure/foundry/agents/how-to/connected-models)
- [AI Landing Zones: AI gateway landing zone](https://github.com/Azure/AI-Landing-Zones)
