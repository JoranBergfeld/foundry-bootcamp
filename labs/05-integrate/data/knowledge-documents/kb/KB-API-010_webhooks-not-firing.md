---
article_id: KB-API-010
version: 1
title: "Webhooks not firing: integration troubleshooting"
product_area: api_integration
issue_type: bug
platforms: [api_client]
applies_to_versions: "4.2 and later"
status: current
last_updated: 2025-03-27
related_articles: [KB-NOT-012, KB-API-009, KB-DEX-006, KB-SUP-014]
---

# Webhooks not firing: integration troubleshooting

> **Applies to:** Version 4.2 and later (webhooks sent to your own HTTPS endpoint).

> **Is this the right article?**
> This article is for **webhooks**: automated HTTP calls that the platform sends to a server or integration you set up. If a **person** is not getting email, push or in-app notifications (for example, export-ready emails or alerts on the phone), see **KB-NOT-012: Not receiving email or push notifications** instead.

## Symptoms

You may see one or more of the following:

- Your integration stopped receiving events, but nothing changed on your side.
- You are not notified when an export finishes, even though it shows *Completed* in **Data > Exports > History**.
- Events arrive late, sometimes hours after the action happened.
- Some events arrive more than once.
- The webhook shows the status **Disabled** with the code **WHK-410**.
- Your server rejects events because the signature doesn't match.

## How webhook delivery works

- Webhooks are sent only to **HTTPS** endpoints.
- Your endpoint must respond with a **2xx** status within **10 seconds**.
- If it doesn't, the platform **retries 5 times** with exponential backoff over about **24 hours**. This is why events can arrive late.
- After **24 hours of consecutive failures**, the endpoint is **disabled** (**WHK-410**). No more events are sent until you enable it again.
- Every request is signed with **HMAC-SHA256**. The signature is in the `X-Signature` header.

Available events:

| Event | Sent when |
|---|---|
| export.completed | An export finishes successfully |
| export.failed | An export fails |
| dashboard.shared | A dashboard is shared with a user or group |
| user.created | A new user is added |
| invoice.issued | A new invoice is issued |

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| WHK-410 | Endpoint disabled after 24 hours of repeated failures | Fix the endpoint, then enable it again (Step 5). |
| WHK-401 | Your server reported that signature verification failed | Check the signing secret and how you compute the signature (Step 4). |
| WHK-504 | Your endpoint did not respond within 10 seconds | Respond first, then process the event (Step 3). |

## How to fix it

### Step 1: Check the webhook and its delivery log

1. Go to **Settings > Integrations > Webhooks**.
2. Check the **Status** column. *Active* means events are being sent. *Disabled* means the endpoint hit **WHK-410**.
3. Select the webhook and open **Deliveries**. Each attempt shows the event, the time, the HTTP status your endpoint returned and the response time.
4. If there are **no deliveries at all**, go to Step 2. If deliveries show errors, go to Step 3 or 4.

### Step 2: Confirm the subscription

1. Open the webhook and select **Edit**.
2. Check that the URL starts with `https://` and is reachable from the internet. Internal addresses and plain HTTP are not accepted.
3. Check that the events you expect are selected. For example, a webhook subscribed only to `export.completed` won't fire for failed exports. Add `export.failed` if you need both.
4. Select **Send test event**. A test event should appear in **Deliveries** within a minute.

> **Note:** Creating and editing webhooks through the API needs the webhooks write scope. If you get **403** (API-4031) or **401**, see KB-API-009.

### Step 3: Make your endpoint respond quickly (WHK-504)

Your endpoint has 10 seconds to respond.

1. Return **200** or **202** as soon as you receive and verify the request.
2. Do slow work (database writes, file downloads, calls to other systems) afterwards, for example in a queue.
3. Check that a firewall, proxy or load balancer is not blocking or holding the request.
4. Make sure the TLS certificate on your endpoint is valid and not expired. Requests to endpoints with invalid certificates fail.

### Step 4: Fix signature verification (WHK-401)

1. Go to **Settings > Integrations > Webhooks**, select the webhook and copy the **signing secret**.
2. Compute an HMAC-SHA256 hash of the **raw request body** with the secret. Don't parse and re-serialize the JSON first. That changes the body and the hash.
3. Compare your result with the `X-Signature` header.
4. If you rotated the secret, update it on your server at the same time.

### Step 5: Enable a disabled endpoint (WHK-410)

1. Fix the cause using Steps 2 to 4.
2. Open the webhook and select **Enable**.
3. Select **Send test event** and confirm it returns 2xx.

Events that were not delivered while the endpoint was disabled are not resent. To catch up on exports, check **Data > Exports > History** or call `GET /v2/exports/{id}` (see KB-DEX-006).

### Step 6: Handle duplicates and order

Because of retries, the same event can arrive more than once, and events can arrive out of order.

- Use the event `id` to ignore duplicates.
- Use the event timestamp, not the arrival time, to decide the order.

## When to contact support

Contact support if:

- **Send test event** shows no delivery attempt after several minutes.
- Deliveries show 2xx responses from your endpoint, but your server has no record of them.
- Many webhooks stopped at the same time. Check **Help > System status** first.

Include the webhook ID, the event type, the delivery time (UTC) and the status shown in **Deliveries**. **Never send the signing secret.** Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-NOT-012: Not receiving email or push notifications
- KB-API-009: API authentication errors and rate limits (401, 403, 429)
- KB-DEX-006: Export fails or the exported file is incomplete
- KB-SUP-014: How support works: response times by support plan and priority
