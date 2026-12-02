# Lab 06: Govern it

> 🧊 **Foundry Bootcamp** · Session 6 of 6 · ⏰ 15:00 · [Session overview](../../challenges/challenge-06.md)
>
> **Why:** Central control over models, tools and cost, if your organization wants it. Decentralized organizations may not need it.

Govern an agent the way an enterprise platform team does. Everything happens
in the browser: no code and nothing to install.

A central platform team publishes approved models and tools to every team
through one **Azure AI Gateway** in front of a central Foundry. Teams get no
keys and no direct access. They call stable aliases, and the gateway checks
each caller, applies limits and allow lists, and records usage. You tour the
gateway read-only, build an IT support agent in your own project on a governed
model and tool, try the controls, check the Azure Policy on your resources and
see the platform team's view of usage.

| | |
|---|---|
| **Time** | 40-45 minutes follow-along |
| **You need** | Your participant account and dashboard values |
| **You will build** | `it-support-helper`, an IT support prompt agent on a governed model and tool |
| **You will see** | Aliases, an allow list, limits per identity, Azure Policy and usage |

```text
it-support-helper (your agent, in your lab6 project)
  │  model ai-platform-models/platform-chat · tool ai-platform-learn
  │  signs in as your project's managed identity; no keys
  ▼
AI Gateway AiPlatformGatewayName (run by the platform team)
  │  checks the caller · applies limits and the allow list · records usage
  ├─► alias platform-chat ──────► gpt-5.4 in the central Foundry
  ├─► alias platform-chat-mini ─► gpt-5-mini in the central Foundry
  └─► tool server learn ────────► Microsoft Learn MCP server
```

## Prerequisites

- Your organizer-provided participant environment and the extracted Student
  ZIP. No other lab is required.
- From your participant dashboard: `ResourceGroupName`,
  `Lab6ProjectEndpoint` and `ChatDeploymentName`, and these shared event
  values:

  | Value | What it is |
  |---|---|
  | `AiPlatformStatus` | `Ready` when the event's AI platform is available |
  | `AiPlatformGatewayName` | The platform team's AI Gateway |
  | `AiPlatformSubscriptionId`, `AiPlatformResourceGroup` | Where the platform lives |
  | `AiPlatformFoundryName` | The platform team's central Foundry |
  | `AiPlatformLearnMcpEndpoint` | The governed Microsoft Learn tool on the gateway |

- If `AiPlatformStatus` isn't `Ready`, the platform is unavailable for the
  whole event: tell the organizer and see Troubleshooting. Step 6 works either
  way.
- An InPrivate or incognito window, signed in with your MicroHack account only,
  with three tabs:
  - the [Foundry portal](https://ai.azure.com), with the **New Foundry** toggle
    on;
  - the [AI Gateway portal](https://ai.gateway.azure.com);
  - the [Azure portal](https://portal.azure.com).
- Provisioning gives you read-only access to the platform and keyless
  connections in your `lab6` project, the only one of your lab projects that is
  connected to the platform. Do not grant yourself other roles, create keys or
  delete anything you didn't create.
- **Costs:** AI credits are provided. Calls through the gateway use the event's
  central models and count toward the limits you'll see.

Azure AI Gateway and its Foundry integration are in preview; portal labels may
differ from this guide. Your project comes pre-connected, so you don't need the
gateway's connection wizard. This lab has not yet been verified end to end in
the event environment.

### Already set up versus what you do

| Already set up by provisioning | You do during the lab |
|---|---|
| The platform team's AI Gateway with aliases `platform-chat` and `platform-chat-mini` and tool server `learn` | Tour the gateway read-only |
| The central Foundry `AiPlatformFoundryName` and its project `platform` | Look at the platform team's catalogue |
| Connections `ai-platform-models` and `ai-platform-learn` in your `lab6` project, plus the experimental `ai-platform-learn-user` | Build the agent `it-support-helper` on the first two |
| Gateway access for your project's managed identity | Try the allow list, an alias swap and the limits |
| Two Azure Policy assignments on your resource group | Check them and their compliance |
| Gateway telemetry | Check usage and estimated cost |

## Follow-along (40-45 minutes)

You play a product team that uses the platform. Look around the platform
freely: your roles there are read-only, so you can't break anything.

### 1. Tour the gateway (8 minutes)

In the AI Gateway portal, select the gateway `AiPlatformGatewayName` and the
workspace `default`. Your access here is read-only.

1. Open **Models**. The model provider **AI platform Foundry**
   (`central-foundry`) points at the central Foundry. Teams don't call the
   provider; they call its aliases:

   | Alias | Routes to | Limits per calling identity |
   |---|---|---|
   | `platform-chat` | `gpt-5.4`, the flagship model | 10,000 tokens per minute |
   | `platform-chat-mini` | `gpt-5-mini`, the low-cost model | 20,000 tokens per minute; an estimated USD 2 per day |

2. Open **Tools** (or **MCP servers**), then `learn` (**Microsoft Learn**). The
   gateway publishes Microsoft Learn's MCP server
   (`https://learn.microsoft.com/api/mcp`) with an allow list of two tools,
   `learn_microsoft_docs_search` and `learn_microsoft_docs_fetch`, and a limit
   of 30 calls per minute per identity. Its endpoint is your
   `AiPlatformLearnMcpEndpoint`.
3. Note who may do what:

   | Who | On the gateway | On the central Foundry |
   |---|---|---|
   | You | Reader and AI Gateway Developer: see the configuration, change nothing. Tools User on `learn` | Reader and AI Platform Foundry Viewer: see models and connections, call nothing |
   | Your project's managed identity | AI Gateway Models User on each alias, Tools User on `learn` | None |
   | The gateway's managed identity | – | Foundry User: the only caller of the central models |

Seeing an alias doesn't mean you can call it. Your project's identity can call
the aliases; you can't, and only the gateway calls the central models.

### 2. See the platform team's catalogue (4 minutes)

In the Foundry portal, open the project selector and choose the project
`platform` (**AI platform**) of the Foundry resource `AiPlatformFoundryName`.

- **Build → Models** lists the deployments `gpt-5.4` and `gpt-5-mini`: the
  approved models behind the aliases.
- **Connections**, in the project details, lists `ai-platform-models`,
  `ai-platform-learn` and `ai-platform-tracing`. The platform team uses its own
  gateway too, and traces to Application Insights.

You can look but not call: your role has no inference rights, so the playground
won't answer here. If the project doesn't open for you, the presenter shows it.

### 3. Open your project's connections (3 minutes)

Switch to your own project **lab6** (**Lab 6 - Govern it**), in the account
matching your `Lab6ProjectEndpoint`. Open **Connections** in the project
details, or **Models → Connections**:

| Connection | Signs in as | Gives you |
|---|---|---|
| `ai-platform-models` | Your project's managed identity | The gateway aliases, as `ai-platform-models/<alias>` |
| `ai-platform-learn` | Your project's managed identity | The governed Microsoft Learn tool |
| `ai-platform-learn-user` | You, with your own Microsoft Entra token | Experimental: the same tool, called as you. Not used in this lab |

None of them holds a key. Every call carries a Microsoft Entra token, and the
gateway checks who is calling before it forwards anything.

`ai-platform-learn-user` is experimental. Foundry
[supports this user sign-in](https://learn.microsoft.com/azure/foundry/agents/how-to/configure-user-delegation)
only for the tools it lists, not for custom MCP servers such as the gateway's,
so this lab doesn't use it.

### 4. Build an agent on the governed model and tool (10 minutes)

1. In `lab6`, select **Build → Agents → + New agent** (or **Create an
   agent**) and name it `it-support-helper`. If that name is taken, add your
   own suffix.
2. **Model**: select `platform-chat` from the connection `ai-platform-models`
   (shown as `ai-platform-models/platform-chat`), not your own
   `ChatDeploymentName`.
3. **Instructions**: paste

   ```text
   You are an IT support agent for our organization. For questions about
   Microsoft products and Azure, use the Microsoft Learn tools to search and
   read Microsoft Learn, and cite the pages you used. For other IT questions,
   or if the tools don't cover a question, say you can't answer it and suggest
   raising a support ticket. Don't guess. Keep answers short.
   ```

   The agent's only knowledge source is Microsoft Learn, so it declines other
   IT questions rather than answering them without evidence.

4. **Tools**: remove any tool the agent starts with, such as web search. Select
   **+ Add**, then in **Select a tool** pick `ai-platform-learn` on the
   **Configured** tab. If it isn't listed there but **Connections** shows it,
   choose **Custom → Model Context Protocol (MCP) → Create**, fill in the table
   below and select **Connect**. If **Connections** doesn't show it either, see
   Troubleshooting.

   | Field | Value |
   |---|---|
   | **Name** | `learn` |
   | **Remote MCP Server endpoint** | Your `AiPlatformLearnMcpEndpoint` |
   | **Authentication** | **Microsoft Entra**, type **Project Managed Identity** |
   | **Audience** | `https://azure-api.net/aigateway` |

5. Select **Save**.
6. In the chat, ask *A colleague asks: what is an alias in Azure AI Gateway?
   Search Microsoft Learn.* If the agent asks to call the tool, select
   **Approve**. The answer cites learn.microsoft.com pages. Then ask *The
   office printer keeps jamming. How do I fix it?* The agent says it can't
   answer and suggests raising a ticket.
7. Open the trace (the link under the reply, or the agent's **Traces** tab) and
   find the call to `learn_microsoft_docs_search`.

Learn results add thousands of tokens to each turn, so a few quick questions
can reach the alias's token limit and return 429. Wait a minute and retry. For
401 or 403, see Troubleshooting.

### 5. Try the controls (8 minutes)

| Control | What to do | What you see |
|---|---|---|
| Allow list | Ask *A developer needs a Microsoft Learn code sample that calls the Responses API from Python.* Compare the trace with the presenter's live `tools/list` output. If live output isn't available, use this recorded example from the [development gateway test](https://github.com/JoranBergfeld/foundry-bootcamp/pull/53): only `learn_microsoft_docs_search` and `learn_microsoft_docs_fetch` were returned. | The trace shows what the agent called, if anything. Live output shows what your gateway offered; the recorded example doesn't verify your gateway. |
| Alias swap | Set **Model** to `ai-platform-models/platform-chat-mini`, select **Save** and ask the step 4 question again. | A similar answer from the low-cost model. Only the alias changed: no new key, connection or tool. |
| Limits per identity | Read only; don't try to trigger them. | Above an alias's tokens per minute, the gateway returns 429. Above the estimated USD 2 per day on `platform-chat-mini`, it returns 403 `LlmCostQuotaExceeded`. Above 30 Learn calls per minute, it returns 429. |

Why this works:

- The gateway decides, not the agent. Approving a tool call in the playground
  doesn't get past the allow list or a limit.
- Agents name an alias, not a model, so the platform team can move
  `platform-chat` to a newer model without any team changing its agents.
- Limits count per calling identity: your project has its own budget, and other
  teams can't use it up.
- The cost limit uses the gateway's estimate of model spend, not the actual
  bill.

### 6. Check Azure Policy on your resources (5 minutes)

In the Azure portal, open **Policy → Assignments** and set the scope to your
resource group `ResourceGroupName`. Two assignments govern what can be deployed
there:

| Assignment | Effect | What it does |
|---|---|---|
| Foundry model deployments should meet eligibility requirements | Deny | Blocks preview models and models not distributed directly from Azure |
| Foundry model deployments should only use approved models | Audit | Reports models from publishers other than `OpenAI` and `Mistral AI` |

Open **Policy → Compliance** to see their state and when they were last
evaluated; results can lag behind changes. Don't test the Deny, change an
assignment or create an exemption.

The gateway governs calls at run time; Azure Policy governs what teams can
deploy in the first place.

### 7. Check usage and estimated cost (4 minutes)

In the AI Gateway portal, open **Monitoring** and browse its pages, such as
**Overview**, **Models**, **Policies** and **Traces**. Every participant's
project calls the same aliases, so you see the whole room's usage: requests,
tokens, limit hits and estimated cost.

The gateway records who called what and how much it used. Payload capture is
off, so prompts and tool payloads stay out of its telemetry.

Data takes a few minutes to appear. If a page stays empty after you widen the
time range, or you lack access, ask the presenter to show it. The platform
reports `Ready` even when its telemetry failed, so if the presenter sees no
data either, tell the organizer, who can check the tag `ai-platform-telemetry`
on `AiPlatformResourceGroup`, and skip this step. Estimated cost is the
gateway's estimate; Azure Cost Management shows the actual charges.

### 8. Wrap up (1 minute)

- Teams use approved models and tools through one gateway, without keys.
- Aliases let the platform team change models without breaking agents.
- The gateway enforces allow lists and limits per calling identity, whatever
  the agent or user approves.
- Azure Policy limits what teams deploy; the gateway governs what they call.
- The platform team sees usage and estimated cost in one place, without
  capturing prompts.

The split matches the two parts of the
[AI Landing Zones](https://github.com/Azure/AI-Landing-Zones):

| Landing zone | In this lab |
|---|---|
| AI Gateway landing zone | The platform team's gateway and central Foundry |
| Agent landing zone | Your resource group, project, connections, agents and policies |

## Checkpoints

- You found both aliases with their limits, and the `learn` allow list, in the
  gateway.
- You saw `gpt-5.4` and `gpt-5-mini` in the `platform` project, or the
  presenter showed them.
- Your `lab6` project has the three `ai-platform-*` connections, none with
  a key.
- `it-support-helper` answered on `ai-platform-models/platform-chat` with
  learn.microsoft.com citations, and its trace shows
  `learn_microsoft_docs_search`. It declined the printer question.
- The code-sample question used only docs search and fetch, and the agent
  answered on `platform-chat-mini` after the alias swap.
- You found both policy assignments on `ResourceGroupName` and their
  compliance state.
- You saw usage in the gateway's **Monitoring** pages, or the presenter showed
  it. Skip this one if the gateway has no monitoring data.

## Troubleshooting

- **`AiPlatformStatus` isn't `Ready`, or the `AiPlatform*` values are
  missing**: the AI platform is unavailable for the whole event, so the
  presenter may have no working gateway either. Tell the organizer and do
  step 6 yourself. For steps 1-5 and 7, follow a demo from a working platform
  or a recorded dry run if one is available; otherwise skip them.
- **The gateway or the `platform` project isn't listed**: sign in with your
  MicroHack account only, and check the directory and subscription filters.
  The platform lives in subscription `AiPlatformSubscriptionId`.
- **The `ai-platform-*` connections are missing**: check that you're in
  `lab6` (step 3); your other lab projects aren't connected to the gateway.
  If they're missing from `lab6` too, provisioning couldn't connect your
  project, so its identity has no gateway access yet. Don't recreate them by
  hand: they would fail with 401 or 403. Tell the organizer, who reruns your
  lab deployment to connect it, and follow the presenter meanwhile.
- **`platform-chat` isn't in the model picker**: check that
  `ai-platform-models` is listed under **Connections**, then reload the agent.
  If it still isn't listed, follow the presenter.
- **401 or 403 from the model or the tool**: a 403 that mentions
  `LlmCostQuotaExceeded` is the cost limit, not an access problem; see below.
  Otherwise, check that the agent is in `lab6`: only that project's identity
  gets gateway access, so the same connection fails in any other project. New
  role assignments can take a few minutes; wait and retry. If it persists,
  your project's identity lacks gateway access: keep whatever works, tell the
  organizer which connection fails, and follow the presenter for the parts of
  steps 4 and 5 you can't do. Don't switch to the experimental
  `ai-platform-learn-user`.
- **429 Too Many Requests**: your identity reached an alias's tokens per
  minute or the tool's calls per minute, or the shared central model is busy
  serving the whole room. Wait for the retry time in the message, or a minute,
  then retry; a new chat with a shorter question uses fewer tokens. If several
  participants get 429s at once, the shared model is the limit: stagger
  retries and tell the organizer.
- **403 `LlmCostQuotaExceeded`**: your identity used today's estimated budget
  on `platform-chat-mini`. Switch back to `platform-chat`.
- **The agent answers without calling the tool**: start the question with
  *Search Microsoft Learn:*, check that the tool is listed under **Tools**, and
  select **Save** again.
- **"Unknown tool"**: expected for any tool outside the allow list, such as
  Learn's code-sample search.
- **Monitoring is empty**: data can take several minutes. Widen the time range,
  or ask the presenter to show it. If the presenter sees no data either, see
  step 7.
- **The `platform` project's playground doesn't answer**: expected; your access
  there is read-only, without inference rights.

## Learn more

- [What is AI Gateway?](https://learn.microsoft.com/azure/ai-gateway/overview)
- [AI Gateway concepts](https://learn.microsoft.com/azure/ai-gateway/concepts)
- [Configure Azure AI Gateway in your Foundry resources](https://learn.microsoft.com/azure/foundry/configuration/enable-ai-api-management-gateway-portal)
- [Connect models to Microsoft Foundry Agent Service](https://learn.microsoft.com/azure/foundry/agents/how-to/connected-models)
- [Built-in policies for model deployment](https://learn.microsoft.com/azure/foundry/how-to/model-deployment-policy)
- [AI Landing Zones](https://github.com/Azure/AI-Landing-Zones)

## Source and adaptation

Adapted from the Lab 06 guide in
[Natethebuilder/foundry-bootcamp](https://github.com/Natethebuilder/foundry-bootcamp)
at commit `707ada9a3557fd2a2c6d605cfd1d36a14d0e67e7`. The storyline, the
read-only gateway tour, the controls table, the monitoring step and the
troubleshooting approach are retained. Changes:

- The lab uses the event's AI platform (`labautomation/ai-platform`) instead of
  a separate governance hub, and the participant's `lab6` project instead
  of dev and prod projects.
- The governed tool is Microsoft Learn instead of the synthetic support cases
  MCP servers, so the promotion, contact-lookup and guardrail steps are
  removed.
- The gateway publishes two aliases instead of four.
- A step checks the Azure Policy assignments on the participant's resource
  group.
