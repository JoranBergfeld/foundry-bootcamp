# Challenge 04: Deploy It - Release and roll back a hosted agent

> 🧊 **Foundry Bootcamp** · Session 4 of 6 · ⏰ 13:00
>
> Progress: 🟩🟩🟩🟩⬜⬜ — *Post-lunch power-up: time to ship.* 🚀

> [!NOTE]
> Your Azure Portal credentials, which you need to access Microsoft Foundry, are under [**Credentials**](./credentials) at the top of the screen.
> Use **Entra ID Username** as your username and **Entra ID TAP** when prompted for the Temporary Access Pass.

An IT support assistant is already live in **dev** and **prod**. Your job: ship a new version safely, without users noticing a thing.

## 🤔 Why this session?

Deploying an app means shipping code. Deploying an agent also ships behavior: model, instructions, tools and identity. Its results aren't deterministic, so the same request can produce different answers. A small instruction change can alter what it does, so versions and safe rollouts matter. The mechanics will feel familiar: environments, release candidates, tests, promotion and rollback. The new part is that you are releasing behavior, not just code. Session 3's evaluations now become your release gate.

Next up: it's live. Now, is it actually doing its job? 📈

## 🎯 What we'll do

Follow along with the presenter. This one uses the terminal (`azd`) plus the Foundry portal.

1. **Configure and check** the dev environment.
2. **Record the baseline**: the version users get today and your rollback target.
3. **Deploy a candidate** and test it *before* it receives traffic.
4. **Activate it**, verify it, then **roll back** with no rebuild needed.
5. **Promote the same release to prod** with the same checks.
6. **Watch the live logs** as requests arrive.

## 🏁 You're done when

Your candidate passed its evaluations before going live, and you rolled back in seconds.

## 📖 Need the detail?

See the [lab guide](../labs/04-deploy/README.md).
