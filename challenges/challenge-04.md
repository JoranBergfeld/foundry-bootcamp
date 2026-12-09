# Challenge 04: Deploy It - Release and roll back a hosted agent

> 🧊 **Foundry Bootcamp** · Session 4 of 6 · ⏰ 13:00
>
> Progress: 🟩🟩🟩🟩⬜⬜ — *Post-lunch power-up: time to ship.* 🚀

> [!NOTE]
> Your Azure Portal credentials, which you need to access Microsoft Foundry, are under [**Credentials**](./credentials) at the top of the screen.
> Use **Entra ID Username** as your username and **Entra ID TAP** when prompted for the Temporary Access Pass.

A service-desk triage agent is already live in **dev** and **prod**. A colleague proposes a change (#57) that looks like a security fix. Your job: test it behind a 3-judge evaluation gate, diagnose why it fails, ship the real fix (#58), and promote safely to prod.

## 🤔 Why this session?

Deploying an app means shipping code. Deploying an agent also ships behavior: model, instructions, tools and identity. A change can look plausible in a quick manual test while quietly breaking half of your routing decisions. The mechanics will feel familiar: environments, release candidates, evaluations, promotion and rollback. Session 3's evaluations now become your release gate—using three separate judges (`tool-called`, `route-correct`, `answer-quality`) and a policy that blocks broken releases before customers notice.

Next up: it's live. Now, is it actually doing its job? 📈

## 🎯 What we'll do

Follow along with the presenter. This one uses the terminal (`azd` + Python release gate) plus the Foundry portal.

1. **Inspect the two layers** (platform Bicep vs. your agent code) and **configure & check dev** with `Preflight` (traffic pinned to version 1).
2. **Walk through and invoke** the hosted `support-agent` over the Responses protocol.
3. **Wire telemetry in dev**: inspect the pre-provisioned `lab4-dev-telemetry` Project Managed Identity connection in Foundry and grant the agent's instance identity **Monitoring Metrics Publisher**.
4. **Deploy change #57 (`server-clock`)**, activate it in dev, run the **3-judge evaluation gate**, and inspect why `route-correct` blocks it while `answer-quality` looks fine.
5. **Roll back dev** to version 1 in seconds (no rebuild), apply the real fix **#58 (`created-at-day`)**, deploy, and verify it **PASSes** the gate.
6. **Promote to prod**: configure prod, grant prod telemetry access, deploy, smoke-test before cutover, and activate.

## 🏁 You're done when

Change #57 was blocked by the 3-judge release gate, you rolled dev back without rebuilding, change #58 passed the gate in dev, and you promoted it to prod.

## 📖 Need the detail?

See the [lab guide](../labs/04-deploy/README.md).
