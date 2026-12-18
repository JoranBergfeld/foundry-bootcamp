# Validate participant provisioning (labs 1-6)

These scripts check whether the **organizer-provisioned** environment matches
the lab documentation, including implicit identity/data-plane dependencies.
They do not assess participant exercise completion or repair resources.
User-to-resource-group lookup belongs to the caller, not these scripts.

Run from a full checkout with PowerShell 7.2+ and Azure CLI, signed in with
`az login` to the participant tenant. Specify the subscription explicitly;
the validators do not change the current CLI subscription or sign-in.

```powershell
# Run all six labs against one already-resolved participant resource group.
pwsh -File .\labautomation\validation\Test-AllLabs.ps1 `
    -SubscriptionId '<subscription-guid>' -ResourceGroupName 'rg-labuser-example'

# Machine-readable report (stdout); inspect $LASTEXITCODE separately.
pwsh -File .\labautomation\validation\Test-AllLabs.ps1 `
    -SubscriptionId '<subscription-guid>' -ResourceGroupName 'rg-labuser-example' `
    -Json > readiness.json

# A single lab emits structured check objects for caller-side filtering.
$checks = & .\labautomation\validation\Test-Lab3.ps1 `
    -SubscriptionId '<subscription-guid>' -ResourceGroupName 'rg-labuser-example'
$checks | Where-Object Status -in 'Fail', 'Error'
```

`Test-Lab1.ps1` through `Test-Lab6.ps1` each expose the same parameters. Shared
checks live in `Readiness.psm1`; each lab runs its checks even if another lab
fails. `Test-AllLabs.ps1` returns exit **1** for any Fail/Error, **2** when the
automated checks pass but Manual evidence remains, and **0** only for a fully
confirmed report. Single-lab scripts emit objects rather than exiting the
calling PowerShell process; callers must inspect their statuses.

| Status | Meaning |
|---|---|
| Pass | The specific observed configuration/data/role assertion matches. |
| Fail | A required asset, configuration, ingestion result or known role grant is missing/wrong. |
| Error | The assertion could not be evaluated (access denied, network/service/API failure, malformed response or failed dependency). Never counted as compliant. |
| Manual | Explicit remaining readiness evidence requiring a participant/portal/runtime check. Never counted as Pass. |

## Lab expectations manifest

The names a healthy lab must have live in one place:
[`lab-expectations.json`](lab-expectations.json). It lists resources, models per lab,
projects, connections, agents, datasets, toolboxes, evaluation rules, storage
containers/tables and search assets. This validator and the bootcamp-doctor's
`check-labs.ps1` both read it, so they cannot drift apart. Model keys resolve
through `lab-config.json`. When provisioning adds or renames an artifact, update
the manifest; `tests/provisioning/LabExpectations.Tests.ps1` fails until it
matches `foundry-core.bicep` and the lab provisioning scripts.

## Inferred contracts

| Lab | Provisioned expectations | Not provisioning requirements |
|---|---|---|
| 1 | `lab1`, chat/embedding deployments, text-only 100,000-ticket baseline, Search connection, tracing, participant and project upload/Search/Foundry permissions, and read-only Files/Vector Stores/Toolboxes API access. | `IT-Support-Assistant`, five-tool `contoso-it-toolbox`, uploaded catalog/policies and model-router experiments are created in class. A successful create/upload remains manual because proving it mutates the environment. |
| 2 | `lab2`, chat deployment, shared baseline, Search role grants and connection-creation permissions. | Suffix-named semantic configuration, source, base and grounded agent are created in class. Do not require vectors or a pre-created lab02 knowledge base. |
| 3 | `lab3`, separate chat/judge models, registered eight-row v2 dataset and backing blob, exactly three completed knowledge files, pinned File Search toolbox/Entra connection, intentionally incorrect baseline agent. | Participant copies, routing rubric and before/after evaluations. The deliberately incorrect routing override is expected, not a provisioning defect. |
| 4 | `lab4-dev`/`lab4-prod`, active hosted baseline agents `support-agent-dev`/`support-agent-prod` on the chat deployment with the Responses protocol, shared chat and project telemetry. | Candidate versions, numbered traffic pins, rollback history and agent-instance telemetry grants are participant steps. Initial `@latest` is documented, not a provisioning defect. |
| 5 | Three active agent variants, reviewed tools/skills/approval boundaries, knowledge source ingestion and embedding indexes, six-row dataset, support Function/Table/seed records, blocking output PII guardrail, policies, tracing, enabled capped continuous evaluation and active USD 15/project/month blocking cost control. | New traffic, scored samples, cost availability, optimization dataset/run. Managed Copilot evaluation rules are unsupported. |
| 6 | `lab6`, keyless gateway connections, shared aliases/backends/limits, Learn allow list, project runtime grants, participant read-only viewer grants, gateway inference permission and RG policy assignments. | `it-support-helper` and alias-swap history. Central gateway/Foundry live outside the participant RG and are checked by the resource IDs in the connection metadata. |

Model names, versions, SKU and capacity come from `lab-config.json`, rather
than duplicating a changing deployment matrix. Existing Basic and new serverless
Search services are both accepted. Extra resources and participant-created
Search semantic configurations are not deleted or rejected.

## Implicit permissions and safety

Checks distinguish Azure **Owner** (control plane) from **Foundry User**,
**Search data roles**, **Storage Blob Data Contributor** and **Table data
roles**. In particular, File Search portal uploads use the **project managed
identity**, so a successful organizer/API upload or a Search connection alone
does not establish upload readiness. Lab 1/3/5 require project Blob Data
Contributor and participant upload grants; prepared Copilot skills also depend
on lab 5 project Blob access. Projects need Foundry inference and telemetry
publisher/reader roles; Search ingestion needs storage-read and model access;
the Function and hosted agent have separate runtime identities.
Application Insights local authentication is enabled for portal trace
annotations; the project tracing connection still uses managed identity.
Log Analytics local authentication remains disabled.

The scripts infer participant principals from **direct, unconditional User
Owner assignments on the supplied RG**. They never resolve a username or use
Microsoft Graph. They inspect known unconditional built-in grants at each
target scope, including ancestors returned by ARM `atScope()`. This is a
conservative provisioning-contract audit, not a complete effective-access
engine: group memberships, custom-role equivalence, deny assignments,
conditional grants, PIM and portal-specific authorization need separate
verification. A group-only Owner arrangement is reported, not guessed.
Owner/Contributor can supply connection-management rights, but never substitute
for Foundry or storage data-plane access.

Use an organizer identity with ARM read access, role-assignment read access,
Foundry asset read access, Search index/data read access, Blob read access and
Table read access. Lab 6 additionally needs read access to the shared platform
subscription. An organizer's successful data read does not prove that a
participant/project can perform it; those grants are checked separately.

All Azure requests are **GET**. No deployment, upload, invocation, evaluation,
optimization, policy scan, MCP write or role assignment is performed. Search
reads can consume service quota; no model/agent calls are generated. Connection
secrets, Function keys, routing connection-string values, dataset text and call
contents are never intentionally included in reports. Do not retrieve Function
keys just to test MCP. No automatic authentication or key-based fallback.

## What inventory cannot certify

Manual rows remain for actual portal upload/tool execution, judge compatibility,
trace ingestion, PII intervention evidence, evaluated policy compliance and
complete shared platform effective-access/telemetry boundaries. Lab 5 index nonemptiness and a
successful ingestion status do not prove complete source coverage or retrieval
quality; verify returned sources through the documented workflow. Skill version
presence does not verify downloaded skill content. Call seed checks verify keys
and fields, not immutable contents: provisioning intentionally preserves existing
records on reruns.

Costs can lag 8-24 hours; missing telemetry/evaluation/cost data is not zero or a
pass. The platform's `Ready` flag alone does not prove gateway telemetry.
RG-scoped policies are mutable by participant Owner and are not tamper-resistant.
Explicitly skipped lab 4/5 or platform provisioning remains a failed full-six-lab
readiness contract, not silently exempted.

The contracts were inferred from all six lab READMEs, lab 1's detailed guides,
and the shared/lab-specific provisioning definitions. Source API shapes are
those already used by this repository. No real participant RG was supplied
for a live validation run.
