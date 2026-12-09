# Lab 02: Build it (advanced, with advanced RAG)

> 🧊 **Foundry Bootcamp** · Session 2 of 6 · ⏰ 10:00 · [Session overview](../../challenges/challenge-02.md)
>
> **Why:** Simple retrieval breaks on real questions. Learn the retrieval-augmented generation (RAG) patterns that keep answers grounded at scale.

Ground an IT support agent on 100,000 past IT support tickets. You compare plain
keyword search with agentic retrieval over a knowledge base, check the evidence
it returns, then connect it to an agent.

## Prerequisites

- Your organizer-provided participant environment, including the populated
  baseline Search index, Foundry project and chat deployment. No other lab is
  required.
- The dashboard values `SearchEndpoint`, `BaselineIndexName`,
  `Lab2ProjectEndpoint`, `ChatDeploymentName` and `ResourceGroupName`.
- PowerShell 7, Azure CLI, a browser and network access to Azure and Foundry.
  Sign in to the participant tenant with `az login`; use
  `az account set --subscription <participant-subscription-id>` if necessary.
  Run the commands below from the extracted Student ZIP's
  `labs/02-build-advanced` directory.
- Search Service Contributor and Search Index Data Contributor on Search, and
  Foundry User on the Foundry account. Shared provisioning is intended to
  supply these roles. The project identity also needs Search read access.
- **Agent connection permission:** creating an MCP project connection requires
  Foundry Project Manager on the parent Foundry resource. The shared baseline
  does not explicitly grant that role. Ask the organizer to verify it or
  create the connection; do not use an API key or grant yourself roles.
- Agentic retrieval must be available in the participant's Search region. The
  Search semantic ranker free tier has a monthly query allowance. If either is
  unavailable, ask the organizer; do not create a replacement service.

The Search and MCP APIs used here may change; the MCP connection is a preview
capability. This lab has not yet been verified end to end in the event
environment.

## Follow-along

### 1. Inspect the baseline

In the Azure portal, open your environment's resource group and review the
resources provided for this lab:

- **Storage account:** open the `shared-articles` folder and review the IT
  support documents it contains.
- **Azure AI Search service:** locate the Search service used by Foundry IQ.
- **Foundry project:** confirm that the project is named `lab2`.

Before continuing, verify that you can locate all three resources and view the
support documents in `shared-articles`.

### 2. Create a knowledge source

Use the Foundry portal to create a knowledge source for the IT support articles.

1. In the [Foundry portal](https://ai.azure.com/), select **Knowledge** in the
   left navigation, then **Knowledge source** > **Create a knowledge source**.
2. Leave **Foundry IQ resource** set to its default value.
3. Enter `ks-it-desk-lab2` as the knowledge source name.
4. Enter the following description:

   > This knowledge source contains support articles covering sign-in,
   > billing, data export, dashboards, API integration, the mobile app, notifications,
   > security and support policy, with step-by-step fixes, error codes and
   > platform-specific guidance.

5. For **Storage account**, select the storage account you found in Step 1.
   For **Container**, select `shared-articles`.
6. Set **Content extraction mode** to **Minimal**.
7. For **Embedding model**, select `bootcamp-embedding`.
8. Select **Create**.

Confirm that the knowledge source `ks-it-desk-lab2` has been created.

### 3. Inspect the underlying Search components

In the Azure portal, open the Azure AI Search service you identified in Step 1.
Review the components created by Foundry IQ for the `ks-it-desk-lab2` knowledge
source:

| Component | What it is | What to view in the portal |
| --- | --- | --- |
| **Indexers** | Read documents from storage and load them into the search index. | How the support documents are read and loaded. |
| **Skillsets** | Define the processing steps applied to documents. | The document processing steps. |
| **Indexes** | Store the searchable document data. | The index structure and fields. |

Before continuing, confirm that you can locate the indexer, skillset and index
associated with your knowledge source.

### 4. Create a knowledge base

Use the Foundry portal to create a knowledge base for IT service desk questions.

1. In the [Foundry portal](https://ai.azure.com/), select **Knowledge** >
   **Knowledge base** > **Create knowledge base**.
2. Leave **Foundry IQ** set to its default value.
3. Enter `kb-it-desk-lab2` as the knowledge base name.
4. Enter the following description:

   > This knowledge base handles questions directed at IT service desk knowledge sources.

5. Under **Improve retrieval**, configure the following:
   - **Chat completions model:** `bootcamp-chat`
   - **Retrieval reasoning effort:** **Minimal**
   - **Retrieval instructions:**

     > Use the ks-it-desk-lab2 knowledge source for queries related to the IT service desk.

6. Under **Knowledge source**, select **Add sources** > **Use existing sources**,
   then select `ks-it-desk-lab2`.
7. Select **Save knowledge base**.

### 5. Create a Foundry agent

Create an IT desk agent that uses your knowledge base to answer support questions.

1. In your Foundry project, select **Agent** > **New Agent** > **Build an agent**.
2. Enter the following details:
   - **Name:** `it-desk-agent-lab2`
   - **Interaction mode:** **Text**
3. Create the agent and open it in the playground.
4. In the playground, set **Model** to `bootcamp-chat`.
5. Enter the following **Instructions**:

   ```text
   You are a helpful IT desk assistant. You must use the knowledge base to answer
   every user question. Never answer from your own knowledge under any circumstances.

   Every answer must include annotations from the MCP knowledge base tool, rendered
   in this format: 【message_idx:search_idx†source_name】

   If you cannot find the answer in the provided knowledge base, respond with
   "I don't know".
   ```

6. Select **Knowledge** > **Add**, then select `kb-it-desk-lab2`.
7. Save the agent and ask it questions related to the IT help desk articles.
   For example:

   > API auth errors, help!

## Checkpoints

- The baseline ticket search returns data; the lab's semantic configuration
  is present without changing the index's default configuration.
- The source points to the baseline index; the base references that source.
  The retrieve output includes relevant ticket evidence and references.
- The new agent version calls the knowledge base and grounds its answer in
  inspectable tickets, or the connection/access blocker is reported to the
  organizer rather than bypassed with keys.

## Troubleshooting

- **401/403:** confirm the CLI tenant, subscription, participant roles and
  project identity's Search role. Role changes can take time to propagate.
- **404 baseline index:** check dashboard values; contact the organizer if the
  shared baseline has not been provisioned. Do not create a substitute index.
- **409/412 or conflicting name:** another write may have changed the index or
  the name is already in use. Rerun after inspecting it, or choose another
  suffix; no existing lab resources are deleted or overwritten.
- **No results:** inspect Search explorer first, then simplify the question.
  Check semantic-ranker quota and regional availability. A successful setup
  does not itself prove retrieval works.
- **Agent connection/tool fails:** verify project identity, Search access,
  Foundry Project Manager permission, MCP endpoint and selected agent version.
  Ask the organizer to investigate without relaxing authentication.

## Source and adaptation

Adapted from the [FoundryIQ RAG workshop](https://github.com/syash-git/foundryIQ-rag-workshop)
at commit `50faa30785b5ef8644775f1fb2d5b22563865272`: its knowledge source,
knowledge base, grounded agent and evidence-checking exercises are retained.
The blob-ingestion/vector pipeline and local web app are replaced by the shared
pre-indexed ticket dataset, text-only semantic retrieval and Foundry
playground. Permission to import, adapt and distribute this material was
confirmed for this bootcamp; it is not a public license or a broader reuse
grant. See [the sourcing decision](https://github.com/JoranBergfeld/foundry-bootcamp/issues/12).

The shared baseline uses [Synthetic IT Support Tickets](https://www.kaggle.com/datasets/ahsanneural/synthetic-it-support-tickets)
by Muhammad Ahsan, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
Provisioning splits the original CSV into shards and normalizes line endings;
ticket values are unchanged.
