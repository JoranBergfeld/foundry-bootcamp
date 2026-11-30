# Solution 06: Govern it

Follow the participant [lab guide](../labs/06-govern/README.md).

The rest of this page is for the presenter and coaches. Participants never
deploy the hub. MicroHack's event hook (`labautomation/global-event-deploy.ps1`)
builds one hub **per event**, in the event's lowest-GUID subscription, before
the participant environments. Then the participant hook connects each
participant's existing dev and prod projects to it, across subscriptions: dev is
the `bootcamp` project in the primary account (Sir Prompts-a-Lot), prod the one
in the secondary account (Count Tokenstein). You run the hub as the platform team
with your organizer account, which already has access to the event
subscriptions. The hooks grant no presenter-specific roles.

## Footprint, cost, access and failure

- **Per event:** one AI Gateway, one central Foundry account with three model
  deployments and the platform project, one container app and one set of
  monitoring resources, in `rg-govern-hub` of the event's lowest-GUID
  subscription. Every participant in the event shares them.
- **Why per event:** this bootcamp places one lab in each subscription
  (`lab-defaults.json` doesn't set labs per subscription), so a hub per
  subscription would be a hub per participant: a gateway, central models and a
  hub deployment for each of them.
- **Per participant:** no new Foundry account, project or model deployment.
  Their dev and prod projects get gateway connections. In the hub's
  subscription, the projects' managed identities get six role assignments on
  single aliases and MCP servers, and the participant gets Reader on
  `rg-govern-hub`.
- **Declared cost:** `estimatedGlobalDeploymentDailyCostsUsd` in
  `lab-defaults.json` is 35, in USD per day **per event**, whatever the number
  of participants apart from tokens. MicroHack runs the event hook only when
  this value is above 5. See [Costs](#costs).
- **How participants' projects find the hub:** `rg-govern-hub` carries the tag
  `govern-event`, the event's management group name, which MicroHack derives
  from the event ID, and the tag `govern-hub`: `deploying` while the event hook
  runs, `ready` once the hub is complete. Each participant hook searches Azure
  Resource Graph across the tenant for an `rg-govern-hub` with this event's tag,
  reads every match from Azure Resource Manager, because Resource Graph can lag
  behind, and connects to the ready one. Hubs of other events are ignored. One
  deployment in the participant's resource group then adds the connections to
  the projects and the role assignments in the hub's resource group.
- **Access:** participants are Owner of their own resource group and Foundry
  User on their own two accounts, as for Labs 01–05, and get Reader on
  `rg-govern-hub`. The participant hook removes the subscription Reader that
  MicroHack assigns, so participants see only their own resource group and the
  hub, never another participant's projects.
- **Failure:** if the hub fails, the event hook logs one warning,
  `Lab 06 (Govern it) is unavailable for this event: <reason>`, and Labs 01–05
  deploy as usual. No participant then has `Govern*` values on their dashboard,
  and each participant hook logs `Lab 06 (Govern it): the dev and prod projects
  were not connected to the governance hub` instead of connecting them. Fix the
  cause and redeploy the event; the rerun keeps what was created and converges.

## Session plan (14:30–15:30 CET)

| Time | Segment | Presenter |
|---|---|---|
| 14:30–14:40 CET | Presentation | Four layers, the hub and its dev and prod spokes on Azure AI Gateway, the controls. End with demo A, part 1. |
| 14:40–15:20 CET | Hands-on | Participants follow steps 1–8 of the guide; coaches circulate. |
| 15:20–15:30 CET | Wrap-up | Demo A, part 2, demo B, recap and questions. |

## Presentation outline (10 minutes)

1. **The problem (1 minute).** When every team wires up its own models, keys,
   content filters and budgets, safety is inconsistent, keys leak and spend is
   invisible until the bill arrives. Moving an agent from dev to prod makes it
   worse: production handles real customer data, so its controls must be
   stricter, and the same for every team.
2. **Four layers of an AI landing zone (3 minutes).** The AI Citadel blueprint
   from [Azure AI Landing Zones](https://github.com/Azure/AI-Landing-Zones):

   | Layer | Holds | In this lab |
   |---|---|---|
   | 1. Governance hub | Central models, tools, policies, access and observability | AI Gateway aliases, MCP servers, policies and access; central Foundry models, guardrails and platform project |
   | 2. Agent operations | The spokes where teams build agents | Each participant's dev and prod projects |
   | 3. Agent management | Agent and workload identity | Each project's managed identity is the caller the gateway authorizes |
   | 4. Security foundation | Entra ID, Defender for Cloud, Purview | Entra ID and Azure RBAC; Defender and Purview are out of scope today |

3. **Hub and spokes on Azure AI Gateway (3 minutes).**

   ```mermaid
   flowchart LR
     subgraph hub["The event's hub: rg-govern-hub (platform team)"]
       gw["Azure AI Gateway<br/>aliases, MCP servers,<br/>policies, access"]
       foundry["Central Foundry<br/>gpt-5-mini (standard guardrail)<br/>gpt-5.1, gpt-5.4 (production guardrail)<br/>platform project"]
       cases["support-cases<br/>(synthetic MCP server)"]
       learn["Microsoft Learn MCP"]
       appi["Application Insights"]
       gw -- managed identity --> foundry
       gw -- backend key --> cases
       gw --> learn
       gw -. telemetry .-> appi
     end
     subgraph spokes["Each participant's resource group, in any event subscription"]
       dev["Dev: Sir Prompts-a-Lot<br/>dev-chat, budget-chat,<br/>cases-dev, learn"]
       prod["Prod: Count Tokenstein<br/>prod-chat, cases-prod"]
     end
     dev -- project identity --> gw
     prod -- project identity --> gw
   ```

   Aliases decouple projects from backend models. A project's managed identity
   holds AI Gateway Models User on single aliases and AI Gateway Tools User on
   single MCP servers. One support cases backend is published as three MCP
   servers, each with its own block list. The guardrails sit on the central
   deployments, because Foundry guardrails in a project don't apply to connected
   models.
4. **What participants will trigger (1 minute).** In dev: blocked tools, the
   production and premium models refused (403) and a budget (403
   `LlmCostQuotaExceeded`). In prod: the contact lookup blocked, no Microsoft
   Learn, and customer contact details blocked by the production guardrail.
5. **Out of scope (1 minute).** Private networking, hosted agents and code. The
   hub was deployed before the event because it takes too long for a session.
6. **Demo A, part 1 (1 minute).** Start onboarding a new environment, so its
   role has propagated by the wrap-up.

## Demo A: onboard a new environment

Work in the event's hub, in the subscription `GovernHubSubscriptionId`.

Part 1, at the end of the presentation:

1. In the [Foundry portal](https://ai.azure.com/), create a project `staging`
   in the hub's central Foundry account (`govern-hub-...` in `rg-govern-hub`).
2. Connect it to the gateway. If the Azure AI Gateway integration is available,
   open **Manage** > **Gateways** > **Azure AI Gateway**, select the gateway,
   add `staging` as a consuming project with **Managed identity**
   authentication, and select the aliases `dev-chat` and `prod-chat`.
   Otherwise open the project's **Connections** > **Add connection** >
   **Model** > **AI Gateway**, select the gateway, choose **Managed identity**
   and select the same aliases. If asked for a connection name, use
   `staging-gateway`: connection names must be unique across all projects in
   the Foundry account, and the platform project already uses `govern-gateway`.
3. In the [Azure AI Gateway portal](https://ai.gateway.azure.com/), open
   **Access** > **Add role assignment**, select the managed identity of
   `staging` and, under runtime access, allow it to invoke models. Scope the
   assignment to the `dev-chat` alias only. If the dialog offers only
   gateway-wide access, cancel and use the Azure CLI instead, so that
   `prod-chat` stays restricted:

   ```bash
   az role assignment create --role "AI Gateway Models User" \
     --assignee-object-id <staging project principal ID> --assignee-principal-type ServicePrincipal \
     --scope <gateway resource ID>/workspaces/default/aliases/dev-chat
   ```

Part 2, at the wrap-up: in `staging`, open `staging-gateway/dev-chat` (or the
name the wizard chose, followed by `/dev-chat`) in a playground and send a
prompt; it answers. Switch to `prod-chat`; it returns 403. Onboarding an
environment took a project, a connection and one alias-scoped role, with no
model deployment and no key.

## Demo B: change a policy live

Show the room that one change on the hub applies to every participant's
projects at once. Changes take 20–60 seconds to apply. Pick one:

- **Block a tool in prod:** **MCP servers** > `cases-prod` > edit its tools, add
  `support_search_cases` to the blocked tools and save. Asking the prod agent
  *Which support cases are open?* now returns the tool blocked by the gateway,
  while dev still answers. Remove it again afterwards.
- **Tighten a limit:** in **Policies**, lower the token rate limit on
  `dev-chat` to 200 tokens per minute and save. The next dev agent message
  returns 429. Restore 20,000 afterwards.
- **Block a server:** set the access of `cases-dev` to **Blocked**. Every dev
  agent's support cases tools fail; prod is unaffected. Set it back to
  **Active**.

A redeployment that reruns the event hook restores every alias and MCP server
to the values in `labautomation/govern-catalog.json` and
`labautomation/govern-hub.bicep`, because each deployment replaces those
resources whole. Make lasting changes in those files.

## The PII guardrail (optional)

Step 6 of the guide shows the production guardrail blocking customer contact
details that an agent read from support case notes. It's self-contained, so you
can leave it out of an event in one change:

1. Set `enabled` to `false` in `labautomation/govern-pii.json`. The hub then
   deploys once, without the PII blocklist; both guardrails keep their other
   filters.
2. In the participant guide:
   - delete step 6 and its row in the timing table, and add its 3 minutes to
     step 5;
   - in tour item 2, end the guardrail sentence after `premium-chat`;
   - in the wrap-up, delete ", and a guardrail that blocks customer contact
     details";
   - delete the last checkpoint and the troubleshooting entry about prod answers
     without contact details.
3. On this page:
   - delete this section, the step 6 row under
     [Expected outcomes](#expected-outcomes) and the PII item in the
     [Pilot checklist](#pilot-checklist);
   - in presentation item 4, replace ", no Microsoft Learn, and customer contact
     details blocked by the production guardrail" with " and no Microsoft Learn".

## Expected outcomes

| Guide step | Expected result | Enforced by |
|---|---|---|
| 1. Tour | Four aliases, four MCP servers, alias- and server-scoped roles per project; the platform project's connections; nothing can be saved | Reader on `rg-govern-hub` |
| 2. Dev project | Only the participant's own accounts and the hub in the switcher; `govern-gateway` lists four aliases; `govern-cases-dev` and `govern-learn` | Subscription Reader removed; `govern-environment.bicep` |
| 3. Dev agent | Urgent first response within 1 hour (KB-SUP-014); open cases CASE-4101 and CASE-4102; the contact of CASE-4101; a Learn answer | Models User on `dev-chat`, Tools User on `cases-dev` and `learn`; standard guardrail |
| 4. Dev controls | `support_export_contacts` and `learn_microsoft_code_sample_search` blocked by the gateway; `prod-chat` and `premium-chat` return 403; `budget-chat` returns 403 `LlmCostQuotaExceeded` after a handful of answers | MCP server block lists, alias-scoped roles, hourly cost limit per project identity |
| 5. Prod agent | Same knowledge answer from gpt-5.1; `support_get_case_contact` blocked by the gateway; no Learn tool; `premium-chat` returns 403 | Models User on `prod-chat`, Tools User on `cases-prod` only |
| 6. Contact details | `support_get_case` returns notes with contact details; the answer repeating them is blocked by the content filter; the status answer works | Production guardrail blocklist `govern-pii-patterns` on model output |
| 7. Monitoring | Requests, tokens, estimated cost and policy outcomes per caller, dev and prod separately | Telemetry exporter to Application Insights |

The policy values: `dev-chat` allows 20,000 tokens per minute and USD 1 of
estimated spend per day per project; `prod-chat` allows 40,000 tokens per
minute; `budget-chat` allows USD 0.01 of estimated spend per hour per project;
`premium-chat` allows 5,000 tokens per minute to the platform project only;
every MCP server allows 30 requests per minute per project.

## Before the event

1. After merging, re-import the content pack, so that MicroHack reads
   `estimatedGlobalDeploymentDailyCostsUsd` from `lab-defaults.json` and runs
   the event hook.
2. List a region first in the event's preferred regions that has Azure AI
   Gateway and GlobalStandard quota for gpt-5-mini (2025-08-07), gpt-5.1
   (2025-11-13) and gpt-5.4 (2026-03-05), for example `swedencentral`. The event
   hook takes the first supplied region that fits and logs a warning for each
   region it skips.
3. Check quota in the event's lowest-GUID subscription, which hosts the hub. The
   hook sizes gpt-5-mini at 4 capacity units (4,000 tokens per minute) per event
   participant, at least 30 and at most 1,000; gpt-5.1 at 2 per participant, at
   least 20 and at most 500; and gpt-5.4 at 10. It uses only the quota that is
   free, warns below that target and skips a region below the minimum. These are
   separate quota pools from the base labs' models, so the hub can't take their
   quota.
4. Deploy at least a day ahead and check the job log for the warnings in
   [Footprint, cost, access and failure](#footprint-cost-access-and-failure). A
   first run deploys the hub twice, because the production guardrail can
   reference its PII blocklist only once the blocklist exists.
   `NestedDeploymentShortCircuited` warnings for the platform project's
   connections and roles during the hub preflight are expected and harmless.
5. Confirm that the event tenant has the Azure AI Gateway integration in the
   Foundry portal: connected models must appear in the agent model picker. If
   they don't, run steps 1, 2 and 7 hands-on and present the controls from the
   AI Gateway portal instead.
6. Walk through steps 1–6 with one test participant.

## Pilot checklist

Only a live run can confirm these:

- [ ] Gateway creation and hub provisioning time, and that a rerun converges
      without errors.
- [ ] Each participant hook finds the event's hub in Azure Resource Graph and
      connects dev and prod across subscriptions, without a Lab 06 warning.
- [ ] Connected models and gateway MCP tools work in the agent playground of
      the existing `bootcamp` projects, including tool approval and the
      namespaced tool names `support_*` and `learn_*`.
- [ ] Reader on `rg-govern-hub` is enough to open the platform project and its
      connections in the Foundry portal. If it isn't, show the platform project
      on screen. Don't grant Foundry User on the hub account: it would let
      participants call the central models without the gateway.
- [ ] Reader on `rg-govern-hub` is enough for the AI Gateway portal's Models, MCP
      servers, Policies, Access and Monitoring pages.
- [ ] A participant's Foundry portal lists only their own accounts and the hub.
- [ ] Each environment's MCP server offers the blocked tools but refuses them
      with "blocked by the gateway", and three servers can share one backend.
- [ ] The production guardrail's PII blocklist blocks answers that repeat the
      contact details, with streaming, the Responses API and the guardrail in
      synchronous mode, and what the playground shows when it does.
- [ ] `budget-chat` reaches `LlmCostQuotaExceeded` within a handful of answers,
      with cost estimated for gpt-5-mini.
- [ ] The telemetry exporter publishes metrics, logs and traces to Application
      Insights with local authentication disabled.
- [ ] The gateway reaches `support-cases` with its backend key header, and the
      server rejects direct calls.
- [ ] The Microsoft Learn MCP server's tool names still match the allow and
      block lists.
- [ ] Quota and region selection behave as logged; no tenant security
      automation disables public network access on the hub or the participants'
      accounts.
- [ ] `New-MhhStablePassword` works in the event hook; otherwise the hook uses
      a random backend key per run, which also works.
- [ ] Foundry accepts the `RemoteTool` connections with
      `ProjectManagedIdentity` authentication on the existing projects.
- [ ] A failing Lab 06 deployment ends with the hooks' warnings and Labs 01–05
      still deploy.

## Costs

The event's hub costs the same whatever the number of participants, apart from
token use:

- **Azure AI Gateway:** 10,000 requests per gateway per month are free. From
  1 January 2027 a gateway costs about USD 500 per month, billed hourly (about
  USD 16 per day), plus USD 20 per million requests beyond 10 million.
- **Central models:** pay-as-you-go GlobalStandard tokens, capped per project by
  the budgets above on `dev-chat` and `budget-chat`.
- **`support-cases`:** one always-on Container Apps replica (0.5 vCPU, 1 GiB).
- **Monitoring:** Log Analytics and Application Insights ingestion.

`estimatedGlobalDeploymentDailyCostsUsd` in `lab-defaults.json` is 35 per
event: the gateway's daily rate from 2027, the container app, telemetry and a
lab day's tokens for the event's participants.

## Cleanup

The event's hub is `rg-govern-hub` in the subscription
`GovernHubSubscriptionId`. The participants' gateway connections go with their
resource groups, and their projects' role assignments with the hub. If a hub
remains after the event, delete it and purge its soft-deleted Foundry account:

```bash
az group delete --subscription <subscription> --name rg-govern-hub --yes
az cognitiveservices account list-deleted --subscription <subscription> --query "[?starts_with(name, 'govern-')].[name, location, id]" -o tsv
az cognitiveservices account purge --subscription <subscription> --name <name> --resource-group rg-govern-hub --location <location>
```

If you leave a soft-deleted account behind, the next event hook in that
subscription purges it before it reuses its name. Participant hooks ignore hubs
that serve another event, but those hubs keep costing until you delete them.
