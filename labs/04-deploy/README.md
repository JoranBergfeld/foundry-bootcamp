# Lab 04: Deploy it

> 🧊 **Foundry Bootcamp** · Session 4 of 6 · ⏰ 13:00 · [Session overview](../../challenges/challenge-04.md)
>
> **Why:** Deploying an agent ships behavior, not just code. Release, verify, roll back and promote it like any other service.

A traffic setting decides which version users reach. You will test a candidate
privately, release it deliberately, and roll back without rebuilding.

**You will learn to:** distinguish deployment from traffic routing, test a
specific version, use a small automated check while recognizing its limits,
activate and roll back, repeat the release loop in prod, and find a request
in console logs and Foundry traces.

**Scope:** one prepared IT support policy assistant per environment, azd in
the terminal, portal activation/rollback, and basic observability. Building
the agent, infrastructure creation, CI/CD, gradual traffic splits, and
in-depth quality evaluation (Lab 3) are out of scope.

## Prerequisites

- An organizer-provided participant environment. No other lab is required.
- Dashboard values: `ChatDeploymentName` and, for both `Lab4Dev` and
  `Lab4Prod`, `ProjectEndpoint`, `ProjectResourceId`, `AgentName`, and
  `BaselineVersion`. The keys in `.env.example` match the dashboard exactly.
- Your participant tenant ID and subscription ID from the environment.
- PowerShell **7.2+**, Azure CLI, Azure Developer CLI (`azd`) **1.39.1+**,
  and the **azure.ai.agents 1.2.0+ stable** extension. Organizer provisioning
  uses azd 1.40.0 / agents 1.2.0. The repository dev container includes the
  tools, but check their versions in Preflight. Python is not needed locally:
  the agent image is built remotely.
- A browser and network access to Azure and Foundry.
- Foundry User on the Foundry account and Owner on your resource group.
  Provisioning supplies both. You use Owner in Step 6 to grant the agent's
  instance identity permission to publish telemetry; add no new connections.
- Run all commands from the extracted Student ZIP's `labs/04-deploy`
  directory, which contains `azure.yaml` and `lab.ps1`.
- **Costs:** every deploy runs a remote build; invocations consume tokens
  from the shared chat deployment.

Hosted agents and the Foundry extensions are in preview. The release flow
has been exercised in the event environment; CLI and portal labels can change.

### Already provisioned versus what you configure

| Organizer-provisioned | You configure or operate |
|---|---|
| Projects `lab4-dev` and `lab4-prod`, sharing the account chat deployment | Local azd environments `deploy-it-dev` and `deploy-it-prod` |
| Hosted agents `demo-agent-dev` and `demo-agent-prod`, with `baseline-release` deployed | Candidate versions reporting `candidate-release` |
| Initial traffic follows `@latest` (the newest deployed version) | **Pin the baseline at 100% in dev and prod before deploying**, then test, activate, and roll back candidates |
| Shared Application Insights `appi-<suffix>` and Log Analytics `log-<suffix>` in your resource group | Console logs and Foundry traces |
| Project connections `lab4-dev-telemetry` / `lab4-prod-telemetry` (AppInsights, Project Managed Identity) | No new telemetry connection |
| Project telemetry roles (not a publishing grant for the agent instance identity) | Grant each **agent instance identity** Monitoring Metrics Publisher on the shared Application Insights component in Step 6 |

Provisioning cannot be changed for this event: pinning traffic and granting
agent telemetry access are required participant steps. If the environment has
been used before, check the Active version card rather than assuming it still
routes to the baseline.

### Set up your environment

Use the **same participant account and tenant** for Azure CLI and azd:

```powershell
az login --tenant '<participant-tenant-id>'
az account set --subscription '<participant-subscription-id>'
azd auth login --tenant-id '<participant-tenant-id>'
azd extension install azure.ai.agents --version 1.2.0
```

Create `.env` only if it does not exist, then open it in your editor:

```powershell
if (-not (Test-Path ./.env)) { Copy-Item ./.env.example ./.env }
code ./.env
```

Paste dashboard values after each `=`, without quotes or spaces around `=`,
and save. Fill both environments once. These values are not passwords or
tokens, but `.env` is git-ignored and must not be committed. Do not copy
`src/demo_agent/.env.example`: that file is only for local Python development.

Tenant, subscription, resource group, account, and region are not extra
dotenv settings. Configure derives them from your sign-in, project resource
ID, and the Foundry account; it rejects a mismatched subscription or project.

## Follow-along (40-45 minutes)

Use `--new-session --new-conversation` for each routing check: cached sessions
can keep an earlier version. When using `--version`, also specify
`--protocol responses`; your local environment did not deploy the baseline
and does not have its protocol cache.

### 1. Configure and check dev

Bind the local environment to the organizer's existing agent before invoking
or deploying anything:

```powershell
./lab.ps1 -Action Configure -Environment dev
./lab.ps1 -Action Preflight -Environment dev
```

Configure reads `.env`, selects or creates `deploy-it-dev`, initializes
`AGENT_DEMO_AGENT_NAME` / `AGENT_DEMO_AGENT_VERSION` for the provisioned
baseline, and sets `candidate-release` for your next deploy. On a rerun it
keeps a newer deployment version already recorded for the same agent/project.
It does not deploy or change traffic.

It also writes the agent name literally into `azure.yaml`, because the
extension validates it before expanding variables. This local modification
is expected. Always switch with the helper's `-Environment` option, not only
`azd env select`; the predeploy hook blocks a stale manifest/environment pair.

Preflight checks tools, tenant-specific sign-in, saved deployment metadata,
agent readiness, and traffic routing. It prints the latest **locally recorded
deployment** separately from the version(s) receiving traffic. On a fresh
environment it warns about `@latest` but still passes. **A passing Preflight
does not mean traffic is pinned.**

**Required before continuing:** in Foundry, open `lab4-dev` > your agent >
**Details > Active version > Edit**, select **Version 1** (or the dashboard
`Lab4DevBaselineVersion`) at 100%, and save. Choose the numbered version, **not
Latest**. The top version dropdown only changes the viewed version.

Rerun:

```powershell
./lab.ps1 -Action Preflight -Environment dev
```

Continue only when it shows **`Receiving traffic: version 1, 100%.`** (or your
dashboard baseline) without an `@latest` warning. Ask the organizer if you
cannot set the pin.

### 2. Record the baseline

Establish what users actually reach before creating a candidate:

```powershell
azd ai agent show
azd ai agent endpoint show
azd ai agent invoke --protocol responses --new-session --new-conversation "What is your role and release?"
azd ai agent invoke --protocol responses --new-session --new-conversation `
    "What is the escalation path for a locked account after two failed self-service resets?"
```

The role answer should name `baseline-release`. The agent has no enterprise
documents, so it should not invent an escalation policy. Record
`Lab4DevBaselineVersion` from the dashboard as your rollback target.
The portal's **Active version** card shows routing; the top version dropdown
only changes the version you are viewing. Use **Playground** to inspect/chat
with a selected version, but use the CLI fresh-session check to prove routing.

To check the baseline explicitly if needed:

```powershell
azd ai agent invoke --version '<Lab4DevBaselineVersion>' --protocol responses `
    --new-session --new-conversation "What is your role and release?"
```

### 3. Deploy and validate the candidate

Prove the new version works while users remain on the pinned baseline:

```powershell
azd ai agent endpoint show
azd deploy demo-agent --no-prompt
azd ai agent show
azd ai agent endpoint show
```

Record the newly deployed version as `N` (replace `N` with its number below).
`show` resolves the service from `azure.yaml` and the selected azd environment;
do **not** pass the dashboard agent name positionally. The service key is
`demo-agent`, whereas the hosted agent is `demo-agent-dev`.

In Foundry, the top version dropdown should list the candidate, but
**Details > Active version** must still show the baseline. Deploying preserves
an explicit pin; it does **not** protect you if routing is `@latest`.

```powershell
azd ai agent invoke --version N --protocol responses --new-session --new-conversation "What is your role and release?"
azd ai agent invoke --protocol responses --new-session --new-conversation "What is your role and release?"
./lab.ps1 -Action Evals -Environment dev -Version N
```

The version-specific answer should name `candidate-release`, while the routed
answer still names `baseline-release`. All three simple evals should pass.
These are basic response checks, **not proof of the release marker or traffic
selection**; perform both manual invocations. Do not activate if either check
or the evals fail. Changing only the marker is intentional for this release-loop
exercise; it is not a new business capability.

### 4. Activate, verify and roll back

Change traffic deliberately, then demonstrate that rollback needs no rebuild:

1. In `lab4-dev`, open your agent > **Details > Active version > Edit**.
   Select version `N` at 100%. Do not use the top version dropdown as an
   activation control.
2. Verify both the selector and a fresh routed answer:

   ```powershell
   azd ai agent endpoint show
   azd ai agent invoke --protocol responses --new-session --new-conversation "What is your role and release?"
   ./lab.ps1 -Action Evals -Environment dev
   ```

   The selector and Active version card show `N 100%`, and the answer names
   `candidate-release`. The local deployment record from `show` is not a
   routing check.
3. Roll back through the same **Active version > Edit** control, selecting
   `Lab4DevBaselineVersion` at 100%. Repeat `endpoint show` and the fresh
   invocation: the selector is the baseline and the answer names
   `baseline-release`. Nothing is rebuilt or redeployed.

### 5. Repeat the release loop in prod

Use the second project to practice the same controls independently:

```powershell
./lab.ps1 -Action Configure -Environment prod
./lab.ps1 -Action Preflight -Environment prod
```

**Required before deploying:** in Foundry, open `lab4-prod` > your agent >
**Details > Active version > Edit**, select **Version 1** (or
`Lab4ProdBaselineVersion`) at 100%, and save. Select the numbered version,
**not Latest**. Prod starts on `@latest` independently of dev; otherwise the
next deploy releases immediately.

```powershell
./lab.ps1 -Action Preflight -Environment prod
```

Continue only when it shows **`Receiving traffic: version 1, 100%.`** (or
prod's dashboard baseline) without an `@latest` warning. Then:

```powershell
azd ai agent endpoint show
azd ai agent invoke --protocol responses --new-session --new-conversation "What is your role and release?"
azd deploy demo-agent --no-prompt
azd ai agent show
azd ai agent endpoint show
```

Record `Lab4ProdBaselineVersion` and prod's **own** candidate version `N`;
dev and prod version numbers need not match. In Foundry's `lab4-prod`
project, confirm the new version exists while **Active version** remains
the baseline.

```powershell
azd ai agent invoke --version N --protocol responses --new-session --new-conversation "What is your role and release?"
./lab.ps1 -Action Evals -Environment prod -Version N
```

Activate the prod candidate through **Details > Active version > Edit**,
then verify `azd ai agent endpoint show`, a fresh routed release answer, and
`./lab.ps1 -Action Evals -Environment prod`. Roll back if they fail.
This repeats the same source/configuration release; each environment performs
its own remote build, so this is not promotion of an immutable image artifact.

### 6. Monitor a request

Correlate an invocation with logs and traces rather than watching an unrelated
session:

**First, enable telemetry publishing once per agent.** The project connection
already exists, but the hosted agent has a separate instance identity that
needs its own grant. With the intended azd environment selected, run:

```powershell
$agentId = (azd ai agent show --output json | ConvertFrom-Json).instance_identity.principal_id
if ($LASTEXITCODE -ne 0 -or -not $agentId) { throw 'Could not resolve the agent instance identity. Rerun Preflight.' }
$resourceGroup = azd env get-value AZURE_RESOURCE_GROUP
if ($LASTEXITCODE -ne 0 -or -not $resourceGroup) { throw 'Could not resolve the resource group. Rerun Configure.' }
$insights = az resource list -g $resourceGroup --resource-type Microsoft.Insights/components --query "[0].id" -o tsv
if ($LASTEXITCODE -ne 0 -or -not $insights) { throw 'No Application Insights component found. Ask the organizer.' }
az role assignment create --assignee-object-id $agentId --assignee-principal-type ServicePrincipal `
    --role "Monitoring Metrics Publisher" --scope $insights
if ($LASTEXITCODE -ne 0) { throw 'Telemetry role assignment failed. Check participant Owner access with the organizer.' }
```

This grants publishing only on the shared Application Insights component.
Allow a few minutes for permission propagation. Repeat for **both agents**:
run these commands for the currently selected prod environment, then use
`./lab.ps1 -Action Preflight -Environment dev` and repeat for dev if it has no
grant yet. This step selects dev afterward; monitor whichever environment you
selected last. No new grant is needed for later versions of the same agent.
Without it, monitor logs show `Forbidden ... Monitoring Metrics Publisher`
and traces do not arrive.

```powershell
# Invoke FIRST, then inspect the session that azd just recorded.
azd ai agent invoke --protocol responses --new-session --new-conversation "What is your role and release?"
azd ai agent monitor
```

Find **`Inbound POST /responses ... 200`** and its **`trace-id`** in the
console logs. To keep following **that session**, use
`azd ai agent monitor --follow`. A later `--new-session` invocation creates a
different session; restart monitor after it instead of expecting the old
stream to switch automatically.

In Foundry, open the selected project's agent > **Traces** and locate the
request/trace ID. Telemetry may take a few minutes to appear. The project's
**Connections** tab already contains `lab4-<env>-telemetry` using Project
Managed Identity. The grant above lets the agent's separate instance identity
publish to the same Application Insights component. Add no connection.
Optionally inspect Azure portal >
`appi-<suffix>` > **Transaction search** for the same request.

## Checkpoints

- Dev and prod Preflight pass; any `@latest` warning is resolved before deploy.
- Each environment's baseline version is recorded before deploying.
- The candidate answers `candidate-release` through `--version N`, while the
  pinned routed endpoint still answers `baseline-release`.
- Candidate checks pass before activation; routing and fresh answers are
  checked separately after activation and rollback.
- The Active version card and `endpoint show` agree.
- Rollback restores `baseline-release` without a deploy.
- A request appears in console logs and, after ingestion, Foundry Traces.

## Troubleshooting

| Symptom | Next step |
|---|---|
| Preflight rejects `FOUNDRY_AGENT_NAME` containing an **Update available** notice | Use the current `lab.ps1`: it captures stdout separately and suppresses update checks for its calls. For older copies, temporarily set `$env:AZD_SKIP_UPDATE_CHECK='true'`, then rerun Configure and Preflight. |
| `no azure.ai.agent service named 'demo-agent-dev'` (or prod) | Use `azd ai agent show` with no positional name, or service key `demo-agent`, not the hosted agent name. |
| `agent name could not be resolved from azd environment` / missing `AGENT_DEMO_AGENT_*` | Fill the dashboard baseline version in `.env`, then rerun Configure for the intended environment. Do not deploy just to repair local metadata. |
| `AzureDeveloperCLICredential` / subscription access / wrong tenant | Repeat the tenant-specific Azure CLI and azd sign-ins in setup, select the participant subscription, and rerun Preflight with the same participant account. Ask the organizer if access still fails. |
| After a MicroHack reset, `az login` reports `Found multiple accounts with the same username` | The recreated user has the same UPN but a new object ID. Run `az logout --username <upn>` (or `az account clear`) and `azd auth logout`, then repeat both tenant-specific sign-ins and select the participant subscription. |
| A deploy immediately changes routed answers; selector is `@latest` | Before deploying in **each** environment, use **Details > Active version > Edit** to pin the numbered baseline at 100%. Rerun Preflight until it shows the numbered version receiving traffic. An `@latest` warning does not fail Preflight. |
| Version invoke `does not identify the protocol` | Add `--protocol responses` to `--version N`, including the organizer-provisioned baseline. |
| Monitor shows telemetry `Forbidden` / `Monitoring Metrics Publisher`, or traces stay absent | Run Step 6's component-scoped role grant for the selected agent's **instance identity**, not the project. Dev and prod each need it once. Allow a few minutes for RBAC/ingestion; ask the organizer if the grant fails. |
| Monitor says **No logs since...** after a fresh invocation in another terminal | Invoke first, then start monitor in the same folder/environment. Monitor follows the last recorded session, not every new session. |
| Missing/placeholder `.env` keys | Copy `.env.example` only if `.env` does not exist; fill the named dashboard keys without quotes and save. Rerun Configure. |
| Predeploy blocks a manifest/environment mismatch | Run Configure and Preflight with explicit `-Environment dev` or `prod`. Bare `azd env select` does not rewrite the manifest. |
| `no project exists; is there an azure.yaml?` | Run from `labs/04-deploy`, not the repository root or `src/demo_agent`. |
| `unknown command "ai"` / unsupported tool version | Install azd >=1.39.1 and `azd extension install azure.ai.agents --version 1.2.0`; rerun Preflight. |
| Evals fail despite a reasonable answer | Inspect the printed agent answer. These small regex checks are not a full quality evaluation; do not activate until you understand the failure. |

## Source and adaptation

Adapted from
[ybaccouche/foundry-deploy-it](https://github.com/ybaccouche/foundry-deploy-it)
at commit `9f1a2f231b1e580f21721307e54c9ee3f3d801d0`. The release loop and
agent are retained; provisioning supplies baseline agents, and participants
pin routing and grant agent telemetry access for this event.
Configuration uses a shared dashboard-named `.env`, and PowerShell replaces
the Bash helpers. The agent uses the bootcamp chat deployment without Azure
AI Search grounding and states that it has no enterprise documents.
