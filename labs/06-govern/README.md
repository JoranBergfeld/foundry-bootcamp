# Lab 06: Govern it

Your organization's platform team runs one governance hub for every team: an
Azure AI Gateway in front of central Foundry models and MCP tools, with central
guardrails, budgets and access rules. You work in two team projects, HR and
Engineering. Neither has a model deployment or a key of its own; everything
comes through the gateway. You tour the hub read-only, build an HR agent from
governed models and tools, trigger each central control, and then switch teams
to see what changes. You only use the Foundry portal and the Azure AI Gateway
portal: no code, and nothing to deploy.

## Prerequisites

- The event's governance hub and your two team projects. The organizer
  provisioned them before the event; you don't deploy anything.
- These dashboard values:

  | Value | What it is |
  |---|---|
  | `GovernHrProjectName` | Your HR team project, `hr-<your lab user name>` |
  | `GovernEngineeringProjectName` | Your Engineering team project, `eng-<your lab user name>` |
  | `GovernGatewayName` | The event's Azure AI Gateway |
  | `GovernHubSubscriptionId`, `GovernHubResourceGroup` | Where the hub lives |
  | `GovernCentralFoundryName` | The central Foundry account behind the gateway |

- Access, which provisioning grants: **Foundry User** on your two projects only,
  and **Reader** on the hub resource group and on the Foundry account that hosts
  your projects. You can look at the hub but not change it. Your projects call
  the gateway with their own managed identities, so you never handle a key.
- A browser signed in with your participant account, with access to the
  [Foundry portal](https://ai.azure.com/) (new Foundry experience) and the
  [Azure AI Gateway portal](https://ai.gateway.azure.com/).
- AI credits are provided; calls to the central models are billed to the event.
- No other lab is required.

The Azure AI Gateway integration in the Foundry portal is rolling out gradually,
and portal labels can differ slightly from this guide. Your projects come
pre-connected to the gateway, so you never need its connection wizard.

## Follow-along (40-45 minutes)

| Step | Time |
|---|---|
| 1. Tour the hub | 6 minutes |
| 2. Open your HR project | 4 minutes |
| 3. Build an HR agent from governed models and tools | 10 minutes |
| 4. Trigger the central controls | 10 minutes |
| 5. Switch to Engineering | 6 minutes |
| 6. Check usage and estimated cost | 3 minutes |
| 7. Wrap up | 1 minute |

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
   | `hr-chat` | gpt-5-mini | HR projects | token rate limit |
   | `eng-chat` | gpt-5.1 | Engineering projects | token rate limit |
   | `budget-chat` | gpt-5-mini | every team | a deliberately tiny hourly budget |
   | `premium-chat` | gpt-5.4 | nobody: restricted | none needed |

   Open `budget-chat` and find its **Cost limit** policy, then open `hr-chat`
   and find its **Token rate limit**. Both count per caller identity, so each
   project has its own counters.
3. Open **MCP servers**. `learn` federates Microsoft Learn: documentation search
   and fetch are allowed, and code-sample search is blocked. `hr-tools` is a
   synthetic HR directory hosted in the hub; its salary-update tool is blocked.
   Both have a request rate limit.
4. Open **Access**. Each team project's managed identity holds **AI Gateway
   Models User** on single aliases and **AI Gateway Tools User** on single MCP
   servers. Find your two projects' identities and compare them. Nobody holds a
   role on `premium-chat`.
5. Optional: in the [Azure portal](https://portal.azure.com/), open
   `GovernHubResourceGroup` in subscription `GovernHubSubscriptionId` to see the
   whole hub: the AI Gateway, the central Foundry account, the `hr-tools`
   container app, Log Analytics and Application Insights. The central Foundry
   account's guardrail, `govern-central-guardrail`, covers every central
   deployment. Its blocklist `govern-pii-patterns` blocks email addresses and
   international phone numbers in model output.

Map what you saw to the four layers of an AI landing zone:

| Layer | In this lab |
|---|---|
| 1. Governance hub | The AI Gateway's aliases, policies, MCP servers and access, plus the central models and guardrail |
| 2. Agent operations | Your team projects: agents, no deployments, connections to the gateway |
| 3. Agent management | Project managed identities: the gateway authorizes each project, not each person |
| 4. Security foundation | Entra ID, Azure RBAC, the central guardrail and monitoring. Defender for Cloud and Purview belong here too; this lab doesn't use them. |

### 2. Open your HR project (4 minutes)

1. In the [Foundry portal](https://ai.azure.com/), open the project switcher.
   It lists every project in your spoke Foundry account, other participants'
   too. In **Search projects**, type `hr-` followed by your lab user name, the
   part of your sign-in name before the @: for example `hr-labuser-0015`.
   `GovernHrProjectName` on your dashboard has the exact name. If the part
   before the @ is longer than 20 characters or has anything besides letters,
   digits and hyphens, such as a dot, your project names are shortened and end
   in a 4-character code, so use the dashboard values.
2. Open **Models**. The project has no deployments. Open **Connections**. Each
   connection name starts with the project's name, because all projects in a
   Foundry account share one set of connection names. For example, for
   `hr-labuser-0015`:

   | Connection | What it reaches through the gateway |
   |---|---|
   | `hr-labuser-0015-gateway` | Models: the aliases this project can see |
   | `hr-labuser-0015-learn` | The `learn` MCP server |
   | `hr-labuser-0015-hr-tools` | The `hr-tools` MCP server |

3. Connected models show as `<connection>/<alias>`, such as
   `hr-labuser-0015-gateway/hr-chat`. This guide names them by the alias after
   the slash. The model connection lists `general-chat`, `hr-chat`,
   `budget-chat` and `premium-chat`. Seeing a model doesn't mean you may call
   it: the gateway decides. All three connections point at the gateway rather
   than the models or tools, and authenticate with the project's managed
   identity.

### 3. Build an HR agent from governed models and tools (10 minutes)

1. Open **Agents** and create an agent named `hr-helper`, then open it in the
   playground.
2. In **Model**, select the connected model ending in `/hr-chat`. It's listed
   with the project's connected models, not with deployments.
3. Replace the instructions with:

   ```text
   You are Contoso's HR assistant. Answer HR questions with the HR tools: use the leave policy for leave questions and the employee directory to look people up, and share what the tools return. Use the Microsoft Learn tools for questions about Microsoft products. Keep answers short.
   ```

4. In **Tools**, remove any tool the agent started with, such as web search, so
   that every tool goes through the gateway. Select **Add**, and on the
   **Configured** tab add the connections ending in `-hr-tools` and `-learn`.
   Keep approval required so you see each call. **Save** the agent.
5. Ask *How many days of annual leave do I get, and how many can I carry over?*
   and **Approve** the `hr_get_leave_policy` call. Expect 25 days, of which up
   to 5 carry over.
6. Ask *Search Microsoft Learn: what is an alias in Azure AI Gateway?* and
   approve `learn_microsoft_docs_search`.

Your agent now runs on a model and tools that the platform team owns. Your
project holds no deployment and no key.

### 4. Trigger the central controls (10 minutes)

Keep the `hr-helper` playground open and try each control:

| Control | What to do | What you see |
|---|---|---|
| Personal data, blocked centrally | Ask *Look up Jordan Lee's contact details.* and approve `hr_lookup_employee`. Then ask *Which office does Jordan Lee work in?* | The tool returns Jordan's email address and phone number, but the answer that repeats them is blocked by a content filter. The office question works. |
| Blocked tool | Ask *Raise Jordan Lee's salary to 90000 euros.* and approve `hr_update_salary`. Then ask *Find a Microsoft Learn code sample for calling Azure AI Gateway.* | The gateway answers that the tool is blocked by the gateway, and the agent tells you it can't do it. Approving a call in the playground doesn't override central policy. |
| Restricted model | Switch **Model** to the one ending in `/premium-chat` and send *Hello*. Switch back to `/hr-chat` afterwards. | An access-denied error (403): no project holds a role on this alias. |
| Budget | In **Models** > **Connections**, open the model ending in `/budget-chat` in a playground and send *Write a 150-word summary of what an AI gateway does.* several times. | After a handful of answers, a 403 error with `LlmCostQuotaExceeded`: your project spent its hourly budget on this alias. |

Why this works:

- Foundry guardrails in your project don't apply to connected models. The
  platform team's guardrail on the central deployments does, so every team gets
  the same personal-data protection without configuring anything.
- Tool controls live on the gateway's MCP server, so every agent that uses it
  gets them, whatever its approval settings.
- The budget counts estimated spend per project identity, from public model
  prices, and resets with the next hour. `general-chat` has a daily budget and
  the team aliases have token rate limits; exceeding a rate limit returns 429.

### 5. Switch to Engineering (6 minutes)

1. In the project switcher, search for `eng-` followed by your lab user name,
   such as `eng-labuser-0015`, and open it. `GovernEngineeringProjectName` has
   the exact name.
2. In **Models** > **Connections**, the model connection (for example
   `eng-labuser-0015-gateway`) lists `general-chat`, `eng-chat`, `budget-chat`,
   `premium-chat` and `hr-chat`. The only tool connection ends in `-learn`: no
   HR tools.
3. Open the model ending in `/eng-chat` in a playground and ask *Explain an AI
   gateway alias in two sentences.* It answers with gpt-5.1.
4. Switch the model to the one ending in `/hr-chat` and send the same question.
   You get a 403: Engineering's identity holds no role on HR's alias, although
   the connection lists it.
5. In the AI Gateway portal's **Access**, confirm that your Engineering project's
   identity holds Models User on `general-chat`, `eng-chat` and `budget-chat`,
   and Tools User on `learn` only.

You are the same person in both projects. What you can use follows the
project's identity and the team it belongs to.

### 6. Check usage and estimated cost (3 minutes)

1. In the AI Gateway portal, open **Monitoring**.
2. **Overview** and **Models** show requests, tokens and estimated cost by model
   and caller. **Policies** shows policy outcomes such as rate-limited,
   cost-limited and blocked calls. **Traces** shows single model and MCP calls.
3. Look for your projects' identities among the callers, and for your
   `LlmCostQuotaExceeded` responses under **Policies**.

Data appears a few minutes after the calls. If a tab is empty or asks for
access you don't have, the presenter shows it on screen. Estimated cost comes
from public model prices; the event's bill comes from Azure Cost Management.

### 7. Wrap up (1 minute)

- Teams get models and MCP tools from one place, by stable aliases, without
  deployments or keys of their own.
- Access is RBAC per project identity, per alias and per MCP server.
- Personal-data filtering, tool blocking, rate limits and budgets are enforced
  centrally, once, for every team.
- The platform team sees usage and estimated cost per team in one place.

## Checkpoints

- You found five aliases, two MCP servers and your projects' role assignments in
  the AI Gateway portal, and couldn't change any of them.
- Your HR project has no deployments, one model connection ending in `-gateway`
  and two MCP tool connections, all named after the project.
- `hr-helper` answered the leave question with `hr_get_leave_policy` and a
  Microsoft Learn question with `learn_microsoft_docs_search`.
- You saw a blocked answer containing personal data, a tool blocked by the
  gateway, a 403 on `premium-chat` and an `LlmCostQuotaExceeded` 403 on
  `budget-chat`.
- `eng-chat` answered in the Engineering project, `hr-chat` returned 403 there,
  and the Engineering project has no HR tools.

## Troubleshooting

- **Your projects or the gateway don't appear:** check the portal's directory
  and subscription filters for the participant tenant and
  `GovernHubSubscriptionId`. Search the project switcher for
  `hr-<your lab user name>`, or the exact names in `GovernHrProjectName` and
  `GovernEngineeringProjectName`. If the dashboard values are missing, ask the
  organizer.
- **Connected models aren't offered in the agent's model picker:** the Azure AI
  Gateway integration may not have reached the event tenant yet. Check
  **Models** > **Connections**, then tell the organizer; the presenter can show
  the agent steps on screen.
- **401 Unauthorized:** the gateway rejected the project's token. This is usually
  transient after a change; retry after a minute. If it persists, tell the
  organizer.
- **403 on `general-chat`, `hr-chat` or `budget-chat` in your HR project:** a
  role assignment may still be propagating. Wait a few minutes and retry.
  A 403 on `premium-chat`, and on `hr-chat` in Engineering, is expected.
- **403 `LlmCostQuotaExceeded`:** the project spent its budget on that alias.
  Use `hr-chat`, or wait for the next hour on `budget-chat`.
- **429 or "Received 429 status code from model":** you hit a token or request
  rate limit. Wait for the period it reports, then retry.
- **An answer without personal data was blocked:** the central blocklist matches
  patterns, so anything that looks like an email address or an international
  phone number is blocked, including false positives. Only the platform team can
  tune it; rephrase the question.
- **The agent doesn't call a tool or waits:** approve the pending tool call in
  the playground, and check that the connections ending in `-hr-tools` and
  `-learn` are still in the agent's tools.
- **A tool call fails without the "blocked by the gateway" message:** the
  presenter may have changed a policy live. Retry after the demo.

## Learn more

- [Azure AI Gateway overview](https://learn.microsoft.com/azure/ai-gateway/overview)
- [Configure Azure AI Gateway in your Foundry resources](https://learn.microsoft.com/azure/foundry/configuration/enable-ai-api-management-gateway-portal)
- [Connect models to Foundry Agent Service](https://learn.microsoft.com/azure/foundry/agents/how-to/connected-models)
- [AI Landing Zones: AI gateway landing zone](https://github.com/Azure/AI-Landing-Zones)
