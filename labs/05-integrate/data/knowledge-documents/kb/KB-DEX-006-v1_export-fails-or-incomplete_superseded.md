---
article_id: KB-DEX-006
version: 1
title: Export fails or the exported file is incomplete
product_area: data_export
issue_type: bug
platforms: [web, desktop_app, api_client]
applies_to_versions: "3.0–4.1"
status: superseded
superseded_by: KB-DEX-006 v2 (4.2 and later)
last_updated: 2023-08-21
related_articles: [KB-DEX-005, KB-API-009, KB-SUP-014]
---

> **⚠️ SUPERSEDED – archived article.** This is version 1 of KB-DEX-006. It applies only to platform versions **3.0 to 4.1**. If you use version 4.2 or later, see **KB-DEX-006 v2**. The size limits, the export process and the error codes changed in 4.2. Do not use the limits in this article for version 4.2 or later.

# Export fails or the exported file is incomplete

> **Applies to:** Versions 3.0 to 4.1 (web, desktop app and API).
> All exports in these versions download directly. There are no background exports.

## Symptoms

You may see one or more of the following:

- The export stays at "Preparing…" and then shows **"Export failed"**.
- The downloaded CSV or Excel file opens, but it has fewer rows than the dashboard or table shows.
- The file is cut off partway through a row, or Excel reports that the file is damaged.
- A scheduled export did not arrive in the destination (email or SharePoint).
- The export history shows one of the error codes listed below.

## Why this happens

In versions 3.0 to 4.1, every export downloads **directly in your browser or desktop app**. The export must finish in one run. Most "incomplete file" reports come from one of these causes:

1. **The export exceeded the row limit.** Every format is limited to 1,000,000 rows. Rows beyond the limit are not included.
2. **The browser or desktop app was closed or lost its connection** before the download finished, which gives a partial file.
3. **The destination rejected the file** because the stored credentials expired or the account lacks write permission.
4. **The export took longer than the time limit** of 30 minutes.

### Export limits (versions 3.0 to 4.1)

| Format | Maximum rows |
|---|---|
| CSV | 1,000,000 |
| Excel (.xlsx) | 1,000,000 |
| JSON | 1,000,000 |

Only CSV, Excel and JSON are available in these versions. The limit is the same for every format, so switching format does not help with large exports.

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| EXP-1001 | Export timed out | Reduce the date range or columns, or split the export manually (Step 3). |
| EXP-1004 | Row limit exceeded | Apply filters (Step 2) or split the export manually (Step 3). |
| EXP-3001 | The destination denied access | Reconnect the destination (Step 4). |
| EXP-9000 | Unexpected server error | Retry once after 15 minutes. If it fails again, contact support. |

## How to fix it

### Step 1: Check the export history

1. Go to **Data > Exports > History**.
2. Find your export and look at the **Status** column.
3. If the status is *Failed*, select the export to see its error code, then use the table above.
4. If the status is *Completed* but the file is short, check the row count shown in the history. If it is exactly 1,000,000, the export hit the row limit.

### Step 2: Stay within the limit

- Use **Filters** to narrow the date range or the number of records.
- Remove columns you do not need. Wide exports with many text columns take longer and are more likely to time out.
- Keep the browser tab or desktop app open until the download is complete. Do not let the computer go to sleep.

### Step 3: Split large exports manually

There is no automatic split option in these versions. To export more than 1,000,000 rows, run several smaller exports:

1. In the export dialog, open **Filters** and set a date range, for example one month.
2. Run the export and check that it has fewer than 1,000,000 rows.
3. Change the date range to the next period and export again.
4. Repeat until you have covered the full period. Combine the files afterwards if needed.

We recommend keeping each export well below 1,000,000 rows so that it also finishes within 30 minutes.

### Step 4: Reconnect the export destination

1. Go to **Settings > Connections**.
2. Find the destination with a warning icon and select **Reconnect**.
3. Sign in with an account that has write permission to the target SharePoint folder.
4. Run the export again.

> **Note:** Microsoft 365 connections expire after 90 days without use. Email delivery does not need a connection, but large files may be rejected by the recipient's mail server. Use SharePoint for large scheduled exports.

### Step 5: Fix scheduled exports

1. Go to **Data > Exports > Scheduled**.
2. Open the schedule and check the filters, columns and destination.
3. If a column was renamed or removed, update the column selection and save.
4. Select **Run now** to test.

### Step 6: Exporting through the API

If you export through the API, use the `/v1/export` endpoint. It returns the file in the same response, so the request stays open until the export finishes. The same 1,000,000-row limit and 30-minute timeout apply. If the connection drops before the response is complete, you get a partial file. Split large exports by date range as in Step 3. For authentication and rate-limit errors (401, 403, 429), see KB-API-009.

## Platform notes

- **Web:** Some browsers block or cancel large downloads if your session expires during the export. Sign in again and start the export from **Data > Exports > History**.
- **Desktop app:** Make sure you use the latest version for your release. Update via **Help > Check for updates**.
- **API client:** Set your HTTP client timeout to at least 30 minutes for large exports. A shorter client timeout cuts off the file even when the server export succeeds.

## When to contact support

Contact support if:

- You get **EXP-9000** twice in a row.
- An export under 1,000,000 rows still produces a file with missing rows.
- A scheduled export has failed for more than 24 hours and your data is time-sensitive.

Include the **export ID** from the export history, the error code, the format and the approximate row count. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-DEX-005: Exporting data: formats, size limits and scheduling
- KB-API-009: API authentication errors and rate limits (401, 403, 429)
- KB-SUP-014: How support works: response times by support plan and priority
