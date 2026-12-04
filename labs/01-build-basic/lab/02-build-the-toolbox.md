# Step 2 – Build the toolbox for the agent's assignment (12 min)

## The assignment

> **IT-Support-Assistant** helps Contoso employees order hardware, understand IT policies, check live information and work out totals – and solves IT problems using past support tickets and Microsoft Learn.

All tools for this assignment go into **one Toolbox**, behind **one MCP endpoint** that any agent can reuse.

| Part of the assignment | Tool in the toolbox | Grounded on |
|---|---|---|
| Hardware, prices, stock, IT policies | **File search** | `assets/it-catalog.md`, `assets/it-policies.md` |
| IT problems | **Foundry IQ** (Azure AI Search) | Pre-indexed `bootcamp-baseline-v1` – 100,000 IT support tickets |
| Live / general info (outages, news) | **Web search** | The public web, with sources |
| Totals and comparisons | **Code interpreter** | – |
| Microsoft how-to questions | **MCP server – Microsoft Learn** (existing, no sign-in) | Official Microsoft Learn docs |

> ⚠️ Toolbox is in **preview** – if a button name is slightly different, pick the closest match.

## 2a. Create the toolbox

Create your own toolbox; if the name is taken, add a unique suffix and use it throughout. Do not modify a provisioned toolbox, existing vector store or shared Search index.

> ⚠️ A toolbox can't be saved empty: **Create** / **Save** with no tools fails with `400 – A toolbox version must include at least one tool or one skill`. Fill in the name and description, then go straight on to 2b and add the tools **before** you click **Create**.

| # | Click / do | Choose / type |
|---|---|---|
| 1 | **Build → Tools → Toolboxes** tab → **+ Create toolbox** | – |
| 2 | **Name** | `contoso-it-toolbox` |
| 3 | **Description** | `Tools for the Contoso IT support assistant` – don't click **Create** yet |

## 2b. Add the five tools

| # | Click / do | Choose / type |
|---|---|---|
| 1 | **+ Add tool → File search** → **Upload files** | `assets/it-catalog.md` and `assets/it-policies.md` – wait for **Ready** |
| 2 | Description | `Contoso IT hardware catalog and IT policies` |
| 3 | **+ Add tool → Foundry IQ** (Azure AI Search) | Connection: `lab1-search` · Index: `bootcamp-baseline-v1` · Query type: **Simple** (keyword) |
| 4 | Description | `Past IT support tickets – use for IT problems` |
| 5 | **+ Add tool → Web search** | Description: `Live or general information that is not in the files` |
| 6 | **+ Add tool → Code interpreter** | Description: `Maths, totals and price comparisons` |
| 7 | **+ Add tool → MCP** → pick **Microsoft Learn** from the catalog, or **Custom → MCP** | Name `microsoft-learn` · Endpoint `https://learn.microsoft.com/api/mcp` · Authentication **Unauthenticated** |
| 8 | **Create** / **Save** | – |

✅ The toolbox shows **version 1** with **5 tools**.

> 💡 No file upload inside the toolbox in your region? Add **File search** directly to the agent (**Agent → Tools → + Add → File search**) and keep the other four tools in the toolbox.
> ℹ️ The `bootcamp-baseline-v1` index is **keyword (full-text)** only – it has no vectors, so choose a simple / keyword query type.

Use a **new** File Search vector store for your uploads, not an existing store from another lab. If uploads, tools or authentication are unavailable, ask the organizer rather than changing shared setup or using keys.

Web search can send query data outside the Azure compliance boundary. Use only this lab's fictional scenario and synthetic data; never send credentials or real customer information.

## 2c. Attach the toolbox to your agent

| # | Click / do | Choose / type |
|---|---|---|
| 1 | **Build → Agents** → open **IT-Support-Assistant** | – |
| 2 | **Tools → + Add → Toolbox** | `contoso-it-toolbox` |
| 3 | **Save** | – |

✅ **Checkpoint:** the agent shows one toolbox with 5 tools.

📖 Docs: [What is Toolbox?](https://learn.microsoft.com/en-us/azure/foundry/agents/concepts/toolbox-overview) · [Connect to MCP servers](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/tools/model-context-protocol)

➡️ Next: [Step 3 – Test each tool and read the trace](03-test-tools-and-traces.md)
