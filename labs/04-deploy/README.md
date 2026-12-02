# Lab 04: Deploy it

> 🧊 **Foundry Bootcamp** · Session 4 of 6 · ⏰ 13:00 · [Session overview](../../challenges/challenge-04.md)
>
> **Why:** Deploying an agent ships behavior, not just code. Release, verify, roll back and promote it like any other service.

An IT support policy assistant runs as a Foundry hosted agent in two
environments, **dev** and **prod**. Version 1 (`baseline-release`) is already
serving traffic in both. You ship a candidate version, prove it works before
users see it, switch traffic to it, roll back without rebuilding, promote the
same release to prod and watch live logs.

## Prerequisites

- Your organizer-provided participant environment. No other lab is required.
- The dashboard values `Lab4DevProjectEndpoint`, `Lab4DevProjectResourceId`,
  `Lab4DevAgentName`, `Lab4DevBaselineVersion`, `Lab4ProdProjectEndpoint`,
  `Lab4ProdProjectResourceId`, `Lab4ProdAgentName`, `Lab4ProdBaselineVersion`
  and `ChatDeploymentName`.
- PowerShell 7, Azure CLI, Azure Developer CLI (`azd`) 1.38 or later with the
  Foundry agents extension (`azd extension install azure.ai.agents`), a browser
  and network access to Azure and Foundry. The repository dev container
  includes all of them. Python is not needed: the agent image is built
  remotely.
- Sign in to the participant tenant with `az login` and `azd auth login`; use
  `az account set --subscription <participant-subscription-id>` if necessary.
  Run the commands below from the extracted Student ZIP's `labs/04-deploy`
  directory, which contains `azure.yaml`.
- Foundry User on the Foundry account and Owner on your resource group.
  Provisioning supplies both; do not grant yourself other roles.
- **Costs:** each deploy runs a remote container build and every invocation
  uses chat tokens from the shared `ChatDeploymentName` deployment.

Hosted agents and the `azure.ai.agents` extension are in preview; commands and
portal labels may change. This lab has not yet been verified end to end in the
event environment.

### Already deployed versus what you deploy

| Already deployed by provisioning | You deploy and operate during the lab |
|---|---|
| Foundry projects `lab4-dev` and `lab4-prod`, sharing the account's chat deployment | The local azd environments `deploy-it-dev` and `deploy-it-prod` |
| Application Insights tracing connection and the projects' role assignments | A candidate version (`candidate-release`) in dev, then in prod |
| Hosted agents `Lab4DevAgentName` and `Lab4ProdAgentName` at their baseline version (`baseline-release`) | Simple evals against the candidate and the routed endpoint |
| | Activating the candidate, rolling back to the baseline and monitoring logs |

## Follow-along (40-45 minutes)

Always invoke with `--new-session --new-conversation`. Reusing a session or
conversation can return answers from an earlier version and hide what is
actually routed.

### 1. Configure and check dev (5 minutes)

Create the dev azd environment from your dashboard values, then check it:

```powershell
./lab.ps1 -Action Configure -Environment dev `
    -ProjectEndpoint '<Lab4DevProjectEndpoint>' -ProjectResourceId '<Lab4DevProjectResourceId>' `
    -ModelDeploymentName '<ChatDeploymentName>' -AgentName '<Lab4DevAgentName>'
./lab.ps1 -Action Preflight -Environment dev
```

Configure selects `deploy-it-dev` and sets the release marker to
`candidate-release`; the marker only changes what your next deploy reports.
It also writes the agent name into `azure.yaml`, because azd validates that
name before it expands environment variables. Selecting an environment with
`-Environment` rewrites it, so `azure.yaml` shows as modified locally.

### 2. Record the baseline (7 minutes)

Invoke the routed endpoint and note the answer:

```powershell
azd ai agent invoke --new-session --new-conversation "What is your role and release?"
azd ai agent invoke --new-session --new-conversation `
    "What is the escalation path for a locked account after two failed self-service resets?"
```

The first answer names `baseline-release`. The agent has no access to
enterprise documents, so the second answer should say so instead of
inventing a policy. Write down `Lab4DevBaselineVersion`: it is your rollback
target.

### 3. Deploy and validate the candidate (12 minutes)

```powershell
azd deploy demo-agent --no-prompt
azd ai agent show '<Lab4DevAgentName>'
```

Note the new version number (`N`) that `show` reports. Deploying creates a
version; it does not route traffic to it. Prove both:

```powershell
azd ai agent invoke --version N --new-session --new-conversation "What is your role and release?"
azd ai agent invoke --new-session --new-conversation "What is your role and release?"
./lab.ps1 -Action Evals -Version N
```

The candidate names `candidate-release`, the routed endpoint still names
`baseline-release`, and all three evals pass. Do not activate a version
whose evals fail.

### 4. Activate, verify and roll back (11 minutes)

1. In the [Foundry portal](https://ai.azure.com), open the `lab4-dev` project,
   then the agent `Lab4DevAgentName`, and make version `N` the active
   version.
2. Verify the route with a fresh invocation and the routed evals:

   ```powershell
   azd ai agent invoke --new-session --new-conversation "What is your role and release?"
   ./lab.ps1 -Action Evals
   ```

   `azd ai agent show` reports the latest version, not necessarily the
   routed one; trust the fresh invocation.
3. Roll back: in the portal, make `Lab4DevBaselineVersion` active again and
   repeat the fresh invocation. It names `baseline-release` again. Rollback
   only changes routing; nothing is rebuilt or redeployed.

### 5. Promote to prod (10 minutes)

Repeat the same controls in prod:

```powershell
./lab.ps1 -Action Configure -Environment prod `
    -ProjectEndpoint '<Lab4ProdProjectEndpoint>' -ProjectResourceId '<Lab4ProdProjectResourceId>' `
    -ModelDeploymentName '<ChatDeploymentName>' -AgentName '<Lab4ProdAgentName>'
./lab.ps1 -Action Preflight -Environment prod
azd deploy demo-agent --no-prompt
azd ai agent show '<Lab4ProdAgentName>'
./lab.ps1 -Action Evals -Environment prod -Version N
```

Record `Lab4ProdBaselineVersion` as the prod rollback target, activate the
prod candidate in the `lab4-prod` project, then run
`./lab.ps1 -Action Evals -Environment prod` against the routed endpoint. If
a routed eval fails, roll back.

### 6. Monitor (5 minutes)

In a second terminal in the same directory, stream logs for the selected
environment:

```powershell
azd ai agent monitor --follow
```

From the first terminal, send one fresh invocation and find its request in
the log stream.

## Checkpoints

- Preflight passes for both `deploy-it-dev` and `deploy-it-prod`.
- You recorded each environment's baseline version before deploying.
- The candidate answers `candidate-release` through `--version N` while the
  routed endpoint still answers `baseline-release`.
- Candidate evals pass before activation, and routed evals pass after it.
- Rolling back in the portal restores `baseline-release` without a redeploy.
- At least one invocation appears in the live log stream.

## Troubleshooting

- **`no project exists; is there an azure.yaml?`**: run the commands from
  `labs/04-deploy`.
- **Preflight cannot resolve the agent**: rerun Configure with the agent name
  and project values for that environment, then rerun Preflight.
- **`azd: unknown command "ai"`**: install the extension with
  `azd extension install azure.ai.agents`, or upgrade azd.
- **The candidate looks like the old version**: use `--version N`,
  `--new-session` and `--new-conversation` together. Check that Configure
  ran before the deploy, so the release marker is `candidate-release`.
- **The portal shows one active version but `azd ai agent show` reports
  another**: `show` reports the latest version. Check routing with a fresh
  invocation.
- **The monitor shows nothing**: keep it running in one terminal and invoke
  from another, both in `labs/04-deploy` with the same azd environment
  selected.
- **The deploy fails with an authorization error**: confirm `azd auth login`
  used the participant tenant, then ask the organizer.

## Source and adaptation

Adapted from
[ybaccouche/foundry-deploy-it](https://github.com/ybaccouche/foundry-deploy-it)
at commit `9f1a2f231b1e580f21721307e54c9ee3f3d801d0`. The release loop, the
agent, its `azure.yaml`, the simple evals and the troubleshooting guidance
are retained. Changes:

- Provisioning creates the dev and prod projects and deploys the baseline
  version of each agent, so participants start from a routed, known-good
  release.
- The Azure AI Search grounding configuration is removed; the agent states
  that it has no access to enterprise documents.
- The Bash scripts are replaced by `lab.ps1`, and the agent uses the shared
  bootcamp chat deployment.
- The repository-level `make check` is omitted.
