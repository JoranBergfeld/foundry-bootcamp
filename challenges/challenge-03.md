# Challenge 03: Evaluate It - Test and improve agent quality

> 🧊 **Foundry Bootcamp** · Session 3 of 6 · ⏰ 11:00
>
> Progress: 🟩🟩🟩⬜⬜⬜ — *Halfway to lunch. Time to grade the agent.* 🕵️

> [!NOTE]
> Your Azure Portal credentials, which you need to access Microsoft Foundry, are under [**Credentials**](./credentials) at the top of the screen.
> Use **Entra ID Username** as your username and **Entra ID TAP** when prompted for the Temporary Access Pass.

A support agent has a bug: it tells customers with an urgent weekend problem to wait until Monday. Let's catch it with data, fix it, and prove the fix works.

## 🤔 Why this session?

Confession time: almost nobody evaluates their agents. Yet nobody ships untested code these days... *right?* 😅

Trying a few questions in the playground and saying "looks good" is eyeballing, not testing. It misses edge cases, and it can't tell whether today's fix broke yesterday's answer. Evaluations are unit tests for agent behavior: a fixed test set, explicit pass criteria and a repeatable before-and-after comparison. This session turns "I think it's better" into "I can show it's better."

Next up: a tested agent deserves to leave the playground. 🚀

## 🎯 What we'll do

Follow along with the presenter.

1. **Inspect the knowledge** and the eight-question test set.
2. **Copy the agent** and save a baseline version.
3. **Create a custom evaluator** that checks weekend routing.
4. **Run an evaluation** and find the failing case.
5. **Read the trace** to see why it failed.
6. **Fix one instruction**, run the evaluation again and check that nothing else regressed.

## 🏁 You're done when

You have a before-and-after comparison showing the fix works without breaking other answers.

## 📖 Need the detail?

See the [lab guide](../labs/03-evaluate/README.md).

> 🍽️ **Lunch after this session.** We're back at 13:00.
