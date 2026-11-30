---
article_id: KB-DEX-006
version: 2
title: Export fails or the exported file is incomplete
product_area: data_export
issue_type: bug
platforms: [web, desktop_app, api_client]
applies_to_versions: "4.2 and later"
status: current
supersedes: KB-DEX-006 v1 (versions 3.0–4.1)
last_updated: 2025-03-14
related_articles: [KB-DEX-005, KB-API-009, KB-SUP-014]
---

# Export fails or the exported file is incomplete

> **Applies to:** Version 4.2 and later (web, desktop app and API).
> If you are on version 4.1 or earlier, see the archived version of this article (KB-DEX-006 v1). The size limits and the export process changed in 4.2.

## Symptoms

You may see one or more of the following:

- The export stays at "Preparing…" and then shows **"Export failed"**.
- The downloaded CSV or Excel file opens, but it has fewer rows than the dashboard or table shows.
- The file is cut off partway through a row, or Excel reports that the file is damaged.
- A scheduled export did not arrive in the destination (email, SharePoint, Azure Blob Storage or Amazon S3).
- The export history shows one of the error codes listed below.

## Why this happens

Since version 4.2, exports with more than 250,000 rows run **in the background** instead of downloading directly in your browser. When the export is ready, you get a notification and a download link that is valid for 72 hours. Most "incomplete file" reports come from one of these causes:

1. **The export exceeded a size limit.** Each format has a maximum (see the table below). Data beyond the limit is not included.
2. **The download link was opened before the background job finished**, which gives a partial file.
3. **The data changed during the export.** For example, a column was renamed or removed while a scheduled export was running.
4. **The destination rejected the file** because the stored credentials expired or the account lacks write permission.
5. **The export took longer than the time limit** of 30 minutes for direct exports or 4 hours for background exports.

### Export limits (version 4.2 and later)

| Format | Maximum rows | Maximum file size |
|---|---|---|
| CSV | 5,000,000 | 2 GB |
| Excel (.xlsx) | 1,000,000 | 500 MB |
| JSON | 2,000,000 | 1 GB |
| Parquet | 20,000,000 | 5 GB |

In version 4.1 and earlier, every format was limited to 1,000,000 rows. Exports did not run in the background.

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| EXP-1001 | Export timed out | Reduce the date range or columns, or split the export (Step 3). |
| EXP-1004 | Row or file-size limit exceeded | Switch to CSV or Parquet, or apply filters (Step 2). |
| EXP-2002 | The data structure changed during the export | Re-run the export. For scheduled exports, update the column selection (Step 4). |
| EXP-3001 | The destination denied access | Reconnect the destination (Step 5). |
| EXP-3007 | The destination is full or has hit its quota | Free up space or choose another destination. |
| EXP-9000 | Unexpected server error | Retry once after 15 minutes. If it fails again, contact support. |

## How to fix it

### Step 1: Check the export history

1. Go to **Data > Exports > History**.
2. Find your export and look at the **Status** column. A status of *Running* means the background job is not finished yet. Wait for the notification before downloading.
3. If the status is *Failed*, select the export to see its error code, then use the table above.

### Step 2: Stay within the limits

- Choose **CSV** or **Parquet** for large datasets. Excel has the lowest row limit.
- Use **Filters** to narrow the date range or the number of records.
- Remove columns you do not need. Wide exports with many text columns reach the file-size limit before the row limit.

### Step 3: Split large exports

1. In the export dialog, select **Advanced > Split output**.
2. Choose **By month** or **By N rows** (we recommend 1,000,000 rows per file).
3. The export creates a .zip file containing one file per part.

### Step 4: Fix scheduled exports after data changes

If someone renamed or removed a column, scheduled exports that reference it fail with **EXP-2002**.

1. Go to **Data > Exports > Scheduled**.
2. Open the schedule and select **Edit columns**.
3. Remove columns marked *Missing*, save, and select **Run now** to test.

### Step 5: Reconnect the export destination

1. Go to **Settings > Connections**.
2. Find the destination with a warning icon and select **Reconnect**.
3. Sign in with an account that has write permission to the target folder or bucket.
4. Run the export again.

> **Note:** Microsoft 365 connections expire after 90 days without use. Amazon S3 access keys must be updated in **Settings > Connections** whenever they are rotated in AWS.

### Step 6: Exporting through the API

If you export through the API, use the asynchronous endpoint `POST /v2/exports` and poll `GET /v2/exports/{id}` until `status` is `completed`. Downloading the result file before the export completes returns a partial file. For authentication and rate-limit errors (401, 403, 429), see KB-API-009.

## Platform notes

- **Web:** Some browsers block the download if the notification link is opened in a new tab after your session expires. Sign in again and download from **Data > Exports > History**.
- **Desktop app:** Version 4.2.0 had a known issue where Excel exports over 500,000 rows were cut off. It is fixed in **4.2.3**. Update via **Help > Check for updates**.
- **API client:** The v1 export endpoint (`/v1/export`) is deprecated. It is still limited to 1,000,000 rows and does not support background exports.

## When to contact support

Contact support if:

- You get **EXP-9000** twice in a row.
- An export within the limits still produces a file with missing rows.
- A scheduled export has failed for more than 24 hours and your data is time-sensitive.

Include the **export ID** from the export history, the error code, the format and the approximate row count. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-DEX-005: Exporting data: formats, size limits and scheduling
- KB-API-009: API authentication errors and rate limits (401, 403, 429)
- KB-SUP-014: How support works: response times by support plan and priority
