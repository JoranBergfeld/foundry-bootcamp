---
article_id: KB-API-009
version: 1
title: API authentication errors and rate limits (401, 403, 429)
product_area: api_integration
issue_type: [bug, how_to]
platforms: [api_client]
applies_to_versions: "API v2 (platform 4.2 and later)"
status: current
last_updated: 2025-02-10
related_articles: [KB-DEX-006, KB-API-010, KB-SEC-013, KB-SUP-014]
---

# API authentication errors and rate limits (401, 403, 429)

> **Applies to:** API v2 (base path `/v2`), platform version 4.2 and later.
> API v1 was deprecated in November 2024. It is read-only until it is retired. Move your integrations to `/v2`.

## Symptoms

- Requests that used to work now return **401 Unauthorized**.
- Some endpoints work, but others return **403 Forbidden**.
- Requests fail in bursts with **429 Too Many Requests**, then work again a minute later.
- An integration stops working about an hour after it starts.
- Write requests to `/v1` endpoints fail, while read requests still work.

## How authentication works

The API accepts two methods:

| Method | How to send it | Lifetime |
|---|---|---|
| API key | Header `X-Api-Key: <your key>` | Until you revoke it, or until its optional expiry date |
| OAuth 2.0 client credentials | Header `Authorization: Bearer <access token>` | Access token valid 60 minutes |

Each key or OAuth client has **scopes**, such as read access to exports or write access to webhooks. A request fails if the key or token doesn't have the scope that the endpoint needs.

## Error codes

| HTTP status | Code | Meaning | What to do |
|---|---|---|---|
| 401 | API-4011 | The access token has expired | Request a new token (Step 2). |
| 401 | API-4012 | The API key is invalid, revoked or expired | Check or replace the key (Step 1). |
| 403 | API-4031 | The key or token is missing a required scope | Add the scope (Step 3). |
| 429 | API-4291 | Rate limit exceeded | Wait for the time in `Retry-After` (Step 4). |
| 400 / 404 | – | Bad request or wrong path | Check the request body and that the path starts with `/v2`. |
| 500 | – | Server error | Retry with backoff. If it continues, contact support. |

The code is in the `error.code` field of the JSON response body.

## How to fix it

### Step 1: Check or create an API key (API-4012)

1. Go to **Settings > Integrations > API keys**.
2. Find the key and check its **Status** and **Expires** columns. Revoked and expired keys return **API-4012**.
3. To create a new key, select **Create key**.
4. Enter a name, choose the scopes and, optionally, an expiry date.
5. Select **Create**. Copy the key right away. **It is shown only once.** If you lose it, create a new key.
6. Update your integration and send the key in the `X-Api-Key` header.

Common mistakes:

- Extra spaces or line breaks when the key was pasted into a configuration file.
- Sending the key as a query parameter instead of in the header.
- Using a key from a test workspace against a production workspace.

### Step 2: Renew OAuth tokens before they expire (API-4011)

Access tokens are valid for **60 minutes**. If your integration fails about an hour after it starts, it is probably not renewing tokens.

1. Request a new token with the client credentials flow before the old one expires. Renewing after 50 minutes is a safe choice.
2. If you get **API-4011**, request a new token and retry the request once.
3. Don't request a new token for every API call. This counts toward your rate limit.

### Step 3: Add the missing scope (API-4031)

1. Go to **Settings > Integrations > API keys**.
2. Select the key and then **Edit scopes**. For OAuth clients, edit the client's scopes in the same page.
3. Add the scope named in the error message and save.
4. For OAuth, request a new token. Existing tokens keep their old scopes.

A **403** can also mean that the user or service account behind the key has lost access to the data, for example after a role change. Ask your administrator to check **Admin center > Users**.

### Step 4: Handle rate limits (API-4291)

Rate limits are counted per minute and depend on your plan:

| Support plan | Requests per minute |
|---|---|
| standard | 60 |
| gold | 300 |
| platinum | 1,000 |

Every **429** response includes a `Retry-After` header with the number of seconds to wait.

1. Read `Retry-After` and pause for at least that long before retrying.
2. Use exponential backoff if you get several 429 responses in a row.
3. Spread scheduled jobs over time instead of starting them all at the same minute.
4. Use asynchronous endpoints for large jobs. For exports, call `POST /v2/exports` once and poll `GET /v2/exports/{id}` every 30 seconds or more until `status` is `completed`. Polling too often uses up your limit. See KB-DEX-006.
5. Use webhooks (for example, `export.completed`) instead of polling where possible. See KB-API-010.

### Step 5: Move from v1 to v2

- Change the base path from `/v1` to `/v2`.
- Replace `/v1/export` with `POST /v2/exports` and `GET /v2/exports/{id}`. The v1 endpoint is limited to 1,000,000 rows and has no background exports.
- `/v1` is read-only. Write requests to it fail.
- Your existing API keys work with both versions.

## When to contact support

Contact support if:

- A new key with the correct scopes still returns **401** or **403**.
- You get **429** while staying well below your plan's limit.
- You get repeated **500** errors.

Include the request time (UTC), the endpoint, the HTTP status, the `error.code` and the `X-Request-Id` response header. **Never include the API key or token itself.** If you think a key was leaked, revoke it in **Settings > Integrations > API keys** and see KB-SEC-013. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-DEX-006: Export fails or the exported file is incomplete
- KB-API-010: Webhooks not firing: integration troubleshooting
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-SUP-014: How support works: response times by support plan and priority
