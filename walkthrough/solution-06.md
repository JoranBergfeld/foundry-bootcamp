# Solution 06: Govern it

Follow the participant [lab guide](../labs/06-govern/README.md).

The rest of this page is for the presenter and coaches. Participants never
deploy the hub: the event's global hook (`labautomation/global-event-deploy.ps1`)
builds it before the event, together with an HR and an Engineering project for
every participant. You run the hub as the platform team with your organizer
account, which already has access to the event subscriptions. The hook grants no
presenter-specific roles.

## Session plan (14:30–15:30 CET)

| Time | Segment | Presenter |
|---|---|---|
| 14:30–14:40 CET | Presentation | Four layers, the hub and spoke on Azure AI Gateway, the controls. End with demo A, part 1. |
| 14:40–15:20 CET | Hands-on | Participants follow steps 1–7 of the guide; coaches circulate. |
| 15:20–15:30 CET | Wrap-up | Demo A, part 2, demo B, recap and questions. |

## Presentation outline (10 minutes)

1. **The problem (1 minute).** When every team wires up its own models, keys,
   content filters and budgets, safety is inconsistent, keys leak and spend is
   invisible until the bill arrives.
2. **Four layers of an AI landing zone (3 minutes).** The AI Citadel blueprint
   from [Azure AI Landing Zones](https://github.com/Azure/AI-Landing-Zones):

   | Layer | Holds | In this lab |
   |---|---|---|
   | 1. Governance hub | Central models, tools, policies, access and observability | AI Gateway aliases, MCP servers, policies and access; central Foundry models and guardrail |
   | 2. Agent operations | The spokes where teams build agents | One HR and one Engineering project per participant, with no deployments |
   | 3. Agent management | Agent and workload identity | Each project's managed identity is the caller the gateway authorizes |
   | 4. Security foundation | Entra ID, Defender for Cloud, Purview | Entra ID and Azure RBAC; Defender and Purview are out of scope today |

3. **Hub and spoke on Azure AI Gateway (3 minutes).**

   ```mermaid
   flowchart LR
     subgraph hub["Hub: rg-govern-hub (platform team)"]
       gw["Azure AI Gateway<br/>aliases, MCP servers,<br/>policies, access"]
       foundry["Central Foundry<br/>gpt-5-mini, gpt-5.1, gpt-5.4<br/>guardrail with PII blocklist"]
       hr["hr-tools<br/>(synthetic MCP server)"]
       learn["Microsoft Learn MCP"]
       appi["Application Insights"]
       gw -- managed identity --> foundry
       gw -- backend key --> hr
       gw --> learn
       gw -. telemetry .-> appi
     end
     subgraph spokes["Spokes: rg-govern-spokes (teams)"]
       hrp["HR project<br/>general, hr, budget, learn, hr-tools"]
       engp["Engineering project<br/>general, eng, budget, learn"]
     end
     hrp -- project identity --> gw
     engp -- project identity --> gw
   ```

   Aliases decouple teams from backend models. A project's managed identity
   holds AI Gateway Models User on single aliases and AI Gateway Tools User on
   single MCP servers. Policies on aliases and MCP servers apply to every caller.
   The guardrail sits on the central deployments because Foundry guardrails in
   a project don't apply to connected models.
4. **What participants will trigger (1 minute).** Personal data blocked
   centrally, a blocked tool, a restricted model (403), a budget
   (403 `LlmCostQuotaExceeded`), and team scoping (`hr-chat` returns 403 in
   Engineering).
5. **Out of scope (1 minute).** Private networking, hosted agents and code. The
   hub was deployed before the event because it takes too long for a session.
6. **Demo A, part 1 (1 minute).** Start onboarding a new team project, so its
   role has propagated by the wrap-up.

## Demo A: onboard a new team project

Part 1, at the end of the presentation:

1. In the [Foundry portal](https://ai.azure.com/), create a project
   `finance-demo` in any spoke account (`govern-spoke-NN-...` in
   `rg-govern-spokes`).
2. Connect it to the gateway. If the Azure AI Gateway integration is available,
   open **Manage** > **Gateways** > **Azure AI Gateway**, select the event
   gateway, add `finance-demo` as a consuming project with **Managed identity**
   authentication, and select the aliases `general-chat` and `premium-chat`.
   Otherwise open the project's **Connections** > **Add connection** >
   **Model** > **AI Gateway**, select the event gateway, choose **Managed
   identity** and select the same aliases. If asked for a connection name, use
   `finance-demo-gateway`: connection names must be unique across all projects
   in the Foundry account, so the team projects' names all start with the
   project name.
3. In the [Azure AI Gateway portal](https://ai.gateway.azure.com/), open
   **Access** > **Add role assignment**, select the managed identity of
   `finance-demo` and, under runtime access, allow it to invoke models. Scope
   the assignment to the `general-chat` alias only. If the dialog offers only
   gateway-wide access, cancel and use the Azure CLI instead, so that
   `premium-chat` stays restricted:

   ```bash
   az role assignment create --role "AI Gateway Models User" \
     --assignee-object-id <finance-demo project principal ID> --assignee-principal-type ServicePrincipal \
     --scope <gateway resource ID>/workspaces/default/aliases/general-chat
   ```

Part 2, at the wrap-up: in `finance-demo`, open `finance-demo-gateway/general-chat`
(or the name the wizard chose, followed by `/general-chat`) in a playground and
send a prompt; it answers.
Switch to `premium-chat`; it returns 403. Onboarding a team took a project, a
connection and one alias-scoped role, with no model deployment and no key.

## Demo B: change a policy live

Show the room that one change on the hub applies to every team at once. Changes
take 20–60 seconds to apply. Pick one:

- **Block a tool:** **MCP servers** > `hr-tools` > edit its tools, add
  `hr_lookup_employee` to the blocked tools and save. Participants asking
  *Look up Jordan Lee's contact details.* now see the tool blocked by the
  gateway. Remove it again afterwards.
- **Tighten a limit:** in **Policies**, lower the token rate limit on `hr-chat`
  to 200 tokens per minute and save. Participants' next agent message returns
  429. Restore 40,000 afterwards.
- **Block a server:** set the MCP server access of `hr-tools` to **Blocked**.
  Every HR agent's HR tools fail. Set it back to **Active**.

A redeployment that reruns the global hook restores every alias and MCP server
to the values in `labautomation/govern-catalog.json` and
`labautomation/govern-hub.bicep`, because each deployment replaces those
resources whole. Make lasting changes in those files.

## Expected outcomes

| Guide step | Expected result | Enforced by |
|---|---|---|
| 1. Tour | Five aliases, two MCP servers, alias- and server-scoped roles per project; nothing can be saved | Reader on `rg-govern-hub` |
| 2. HR project | Found by searching for `hr-<lab user>`, such as `hr-labuser-0015`; no deployments; `hr-labuser-0015-gateway` lists four aliases; `hr-labuser-0015-learn` and `hr-labuser-0015-hr-tools` | Spoke project template |
| 3. Agent | Leave answer (25 days, up to 5 carried over) from `hr_get_leave_policy`; Learn answer from `learn_microsoft_docs_search` | Models User on `hr-chat`, Tools User on `learn` and `hr-tools` |
| 4. Personal data | The tool returns contact data; the answer repeating it is blocked by the content filter | Central guardrail blocklist `govern-pii-patterns` on model output |
| 4. Blocked tool | `hr_update_salary` and `learn_microsoft_code_sample_search` return "blocked by the gateway" | MCP server block lists |
| 4. Restricted model | `premium-chat` returns 403 | No role on the alias |
| 4. Budget | `budget-chat` returns 403 `LlmCostQuotaExceeded` after a handful of answers | Hourly cost limit per project identity |
| 5. Engineering | `eng-chat` answers; `hr-chat` returns 403; no HR tools | Team-scoped roles |
| 6. Monitoring | Requests, tokens, estimated cost and policy outcomes per caller | Telemetry exporter to Application Insights |

The policy values: `general-chat` allows 20,000 tokens per minute and USD 1 of
estimated spend per day per project; `hr-chat` and `eng-chat` allow 40,000 tokens
per minute; `budget-chat` allows USD 0.01 of estimated spend per hour per
project; both MCP servers allow 30 requests per minute per project.

## Before the event

1. After merging, re-import the content pack, so that MicroHack reads
   `estimatedGlobalDeploymentDailyCostsUsd` from `lab-defaults.json` and runs
   the global hook.
2. List a region first in the event's preferred regions that has Azure AI
   Gateway and GlobalStandard quota for gpt-5-mini (2025-08-07), gpt-5.1
   (2025-11-13) and gpt-5.4 (2026-03-05), for example `swedencentral`. The hook
   takes the first supplied region that fits and logs a warning for each region
   it skips.
3. Check quota in the event's lowest-GUID subscription, which hosts the hub. The
   hook sizes gpt-5-mini at 4 capacity units (4,000 tokens per minute) per
   participant, between 30 and 1,000; gpt-5.1 at 2 per participant, between 20
   and 500; and gpt-5.4 at 10. It uses only the quota that is free, warns below
   that target and skips a region below the minimum. These are separate quota
   pools from the base labs' models.
4. Count role assignments: about 13 per participant land in the hub
   subscription, which also holds its own participants' base assignments, within
   Azure's limit of 4,000 per subscription. Keep an event to about 250
   participants.
5. Deploy at least a day ahead and check the hook's log for warnings. It waits
   up to 90 minutes per hub deployment and 240 minutes for the spokes. A first
   run deploys the hub twice, because the guardrail can reference its PII
   blocklist only once the blocklist exists. A `NestedDeploymentShortCircuited`
   warning per team project during the spokes preflight is expected and
   harmless. The hook names each participant's projects after their lab user,
   such as `hr-labuser-0015` and `eng-labuser-0015`, and stops before it
   deploys anything if a lab user can't be looked up or two would get the same
   projects.
6. Confirm that the event tenant has the Azure AI Gateway integration in the
   Foundry portal: connected models must appear in the agent model picker. If
   they don't, run steps 1, 2 and 6 hands-on and present the controls from the
   AI Gateway portal instead.
7. Walk through steps 2–5 with one test participant.

## Pilot checklist

Only a live run can confirm these:

- [ ] Gateway creation and provisioning time, end to end, for about 150
      participants, and that a rerun converges without errors.
- [ ] Connected models and gateway MCP tools work in the agent playground,
      including tool approval and the namespaced tool names `hr_*` and
      `learn_*`.
- [ ] Foundry User on the project plus Reader on the spoke account is enough to
      open the project, build the agent and use the playgrounds.
- [ ] Reader on `rg-govern-hub` is enough for the AI Gateway portal's Models, MCP
      servers, Policies, Access and Monitoring pages.
- [ ] The PII blocklist blocks answers that repeat the contact data, with
      streaming, the Responses API and the guardrail in synchronous mode, and
      what the playground shows when it does.
- [ ] `budget-chat` reaches `LlmCostQuotaExceeded` within a handful of answers,
      with cost estimated for gpt-5-mini.
- [ ] The telemetry exporter publishes metrics, logs and traces to Application
      Insights with local authentication disabled.
- [ ] The gateway reaches `hr-tools` with its backend key header, and the server
      rejects direct calls.
- [ ] The Microsoft Learn MCP server's tool names still match the allow and
      block lists.
- [ ] Quota and region selection behave as logged; no tenant security
      automation disables public network access on the hub or spokes.
- [ ] `New-MhhStablePassword` works in the global hook; otherwise the hook uses
      a random backend key per run, which also works.
- [ ] `Get-MhhLabUser` resolves every event participant in the global hook, and
      searching the Foundry project switcher for `hr-<lab user>` finds the
      participant's project.
- [ ] Foundry accepts the `RemoteTool` connections with
      `ProjectManagedIdentity` authentication.

## Costs

- **Azure AI Gateway:** 10,000 requests per gateway per month are free. From
  1 January 2027 a gateway costs about USD 500 per month, billed hourly (about
  USD 16 per day), plus USD 20 per million requests beyond 10 million.
- **Central models:** pay-as-you-go GlobalStandard tokens, capped per project by
  the budgets above on `general-chat` and `budget-chat`.
- **`hr-tools`:** one always-on Container Apps replica (0.5 vCPU, 1 GiB).
- **Monitoring:** Log Analytics and Application Insights ingestion.

`estimatedGlobalDeploymentDailyCostsUsd` in `lab-defaults.json` is 35: the
gateway's daily rate from 2027, the container app, telemetry and a lab day's
tokens.

## Cleanup

The hub lives in the event's lowest-GUID subscription, in `rg-govern-hub` and
`rg-govern-spokes`. If they remain after the event, delete the spokes first,
then the hub, and purge the soft-deleted Foundry accounts:

```bash
az group delete --name rg-govern-spokes --yes
az group delete --name rg-govern-hub --yes
az cognitiveservices account list-deleted --query "[?starts_with(name, 'govern-')].[name, location, id]" -o tsv
az cognitiveservices account purge --name <name> --resource-group <rg-govern-hub or rg-govern-spokes> --location <location>
```

If you leave soft-deleted accounts behind, the next run of the hook purges them
before it reuses their names.
