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

## Follow-along (40-45 minutes)

### 1. Inspect the baseline (5 minutes)

In the Azure portal, open your environment's resource group and review the
resources provided for this lab:

- **Storage account:** open the `shared-articles` folder and review the IT
  support documents it contains.
- **Azure AI Search service:** locate the Search service used by Foundry IQ.
- **Foundry project:** confirm that the project is named `lab2`.

Before continuing, verify that you can locate all three resources and view the
support documents in `shared-articles`.

### 2. Create a knowledge source (10 minutes)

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

### 3. Retrieve evidence (10 minutes)

```powershell
.\lab.ps1 -Action Retrieve -SearchEndpoint $search -IndexName $index -Suffix $suffix `
  -Question 'How were incorrect password login issues resolved?'
```

Inspect the JSON `response`, `references` and `activity`. Compare a returned
ticket ID and its `initial_message` and `resolution_summary` against Search
explorer. Try a second, more specific question and compare the results.
`extractiveData` returns source material, not a generated answer; references
should be checked before using them as evidence.

This base uses **minimal** reasoning: one supplied semantic intent, no
model-driven query decomposition and no answer synthesis in Search. It applies
semantic ranking to the existing text, not vector or hybrid retrieval. More
complex planning and Search-side synthesis require a compatible model and
Search managed-identity model access, which this lab does not provision.

### 4. Ground an agent (15-20 minutes)

1. In the [Foundry portal](https://ai.azure.com/), open the project identified
   by `Lab2ProjectEndpoint`. Create a **new** prompt agent with a unique
   name and select the `ChatDeploymentName` deployment. Do not edit an
   existing agent.
2. Add the existing Foundry IQ knowledge base
   `lab02-<suffix>-kb` as a knowledge/tool connection. The connection must use
   the **project managed identity**, not a Search key. The MCP endpoint is:

   ```text
   <SearchEndpoint>/knowledgebases/lab02-<suffix>-kb/mcp?api-version=2026-11-01-preview
   ```

   If the portal cannot create/select the connection, ask the organizer to
   configure a unique `RemoteTool` project connection as described in
   [Connect agents to Foundry IQ](https://learn.microsoft.com/en-us/azure/foundry/agents/how-to/foundry-iq-connect).
   It needs audience `https://search.azure.com/`, project-managed-identity
   authentication, and the `knowledge_base_retrieve` MCP tool. Do not replace
   an existing connection. Portal labels and support vary.
3. Give the agent instructions such as:

   ```text
   Use the knowledge base tool for each support question. Base your answer only
   on retrieved tickets and cite their ticket IDs. If the evidence does not
   answer the question, say you do not know. Tickets are historical examples,
   not authoritative support policy.
   ```

4. Save the new version and ask the password question in the playground. Check
   the tool trace, the cited ticket IDs and the original ticket content. Ask a
   question not answered by the dataset and check that the agent does not
   invent a policy. Citations alone do not prove an answer is correct.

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
at commit `973494c76e780199c5075b010a58fd1931cd480b`: its knowledge source,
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
