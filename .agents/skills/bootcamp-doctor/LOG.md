# Bootcamp doctor action log

## 2026-12-11T10:41:15+01:00 - Both Lab 2 indexes populated

Operator: Copilot. Read-only Search REST GET of indexer status and index
statistics for `rg-labuser-0407` and `rg-labuser-0504`: each processed 17
documents with zero failures and now reports 66 indexed chunks. Participant portal
visibility and the original portal creation failure are still unverified.

## 2026-12-11T10:38:56+01:00 - 0504 ingestion follow-up

Operator: Copilot. Resource group: `rg-labuser-0504`, subscription
`f38030ba-4269-44ee-b545-b1e656ecee23`.

Search REST GET indexer status now reports success: 17 input documents, zero
failures, no errors. Index statistics still report zero chunks at this observation;
searchable output and participant portal use remain unverified. Confirmed #103
exists with `gh issue view`; publishing this update there. The action log is
committed and pushed on `joranbergfeld-knowledge-source-troubleshooting`.

## 2026-12-11T10:37:52+01:00 - Lab 2 knowledge-source incident

Operator: Copilot, at the organizer's request. Structural tracking:
[#103](https://github.com/JoranBergfeld/foundry-bootcamp/issues/103).

Resource groups:
- `rg-labuser-0407`, subscription `de583139-5602-4413-bfcf-5db4deaac1d1`.
- `rg-labuser-0504`, subscription `f38030ba-4269-44ee-b545-b1e656ecee23`.

Reported error: "Failed to create knowledge source. Failed to create or update
knowledge sources." The underlying portal response was unavailable; cause remains
unconfirmed.

Checks and commands:
- `az account show`, `az account list`, and scoped `az graph query`: located
  bootcamp accounts, Search and Storage for both participants.
- `az monitor activity-log list --resource-group rg-labuser-0407`: only documented
  Foundry key-listing polling failures among returned failed operations.
- ARM GET roleAssignments, Search service, lab2 project and shared-articles
  container: 0407 participant Search/Storage roles and Search identity storage/model
  roles present; container exists, Search running and public, local auth disabled.
- Search GET knowledgesources, knowledgebases, indexers, indexer status and
  servicestats: Lab 2 source absent on both services; 0407 existing Lab 5 ingestion
  successful and capacity available.
- `az monitor diagnostic-settings list`: no Search diagnostic settings on 0407.
- Read Lab 2 instructions and readiness checks; searched GitHub issues/PRs and
  `git log origin/main` before filing the focused checking issue.

Approved writes, separately confirmed for each participant:
- Guarded Search REST PUT
  `/knowledgesources/ks-it-desk-lab2?api-version=2026-11-01-preview` after GET 404.
  Used the bootcamp Search service, shared-articles container, managed-identity
  ResourceId connection string, Minimal extraction and bootcamp-embedding.
- Both returned HTTP 201 and generated a data source, skillset, indexer and index.
  No existing source overwritten; no roles, authentication settings, extra
  participant resources or tags changed. Small indexing/embedding costs disclosed.
- `gh issue create`: created #103 for readiness alignment, participant-context
  portal smoke-test evidence, diagnostics and the documented API workaround.

Verification at the entry timestamp:
- 0407: indexer success, 17 input documents, zero failures, index statistics show
  66 chunks.
- 0504: source created; no completed indexer result yet, index statistics zero.
- An organizer `/docs/$count` request returned 403; used permitted index statistics
  instead. Did not enable keys or infer participant query access from organizer
  access.

Follow-ups: finish 0504 ingestion verification, confirm participant portal
visibility/use for both, and capture the actual failing portal response. API
creation is an approved workaround, not a proven portal fix. No DoctorFixed tag
was applied because approval covered source creation only.
