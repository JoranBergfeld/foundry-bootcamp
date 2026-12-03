# Challenge 02: Build It (Advanced) - Improve agent knowledge with advanced retrieval

> 🧊 **Foundry Bootcamp** · Session 2 of 6 · ⏰ 10:00
>
> Progress: 🟩🟩⬜⬜⬜⬜ — *Level up: your agent is about to read the archives.* 📚

> [!NOTE]
> Your Azure Portal credentials, which you need to access Microsoft Foundry, are under [**Credentials**](./credentials) at the top of the screen.
> Use **Entra ID Username** as your username and **Entra ID TAP** when prompted for the Temporary Access Pass.

An agent is only as good as what it can find. This session builds a better retrieval path over our IT support tickets.

## 🤔 Why this session?

In session 1, we plugged in search and it *just worked*. Real knowledge is messier: thousands of documents, outdated versions and vague questions. Retrieval-augmented generation (RAG), where the agent looks up evidence before answering, gets complicated quickly. Retrieval quality depends on how you index, rank and connect your data. This session goes beyond the defaults so you can see those choices and tell good evidence from merely plausible evidence.

Next up: if retrieval is this tricky, how do you *know* your agent is right? 👀

## 🎯 What we'll do

Follow along with the presenter.

1. **Explore the ticket index** in Azure AI Search.
2. **Create a knowledge source and knowledge base** with a short script.
3. **Retrieve evidence** and compare it with the original tickets.
4. **Connect a new agent** to the knowledge base and check its cited answers.
5. **Ask something it can't know** and make sure it says so instead of inventing an answer.

## 🏁 You're done when

Your agent cites real ticket IDs, and you can trace each claim back to its source.

## 📖 Need the detail?

See the [lab guide](../labs/02-build-advanced/README.md).
