---
article_id: KB-ANA-008
version: 1
title: Building, filtering and sharing dashboards
product_area: analytics_dashboard
issue_type: how_to
platforms: [web, desktop_app, ios, android]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-04-28
related_articles: [KB-ANA-007, KB-DEX-005, KB-API-010, KB-SUP-014]
---

# Building, filtering and sharing dashboards

> **Applies to:** Version 4.0 and later.
> You can build and edit dashboards in the web app and the desktop app. The mobile app is for viewing and filtering only.

## Before you start

- You need the **Editor** role on a dashboard to change it. Anyone with **Viewer** access can open it and apply filters, but can't save changes.
- A dashboard can hold up to **50 visuals**. Keep dashboards focused. Smaller dashboards load faster (see KB-ANA-007).
- Data on a dashboard is cached for **15 minutes**. New data appears after the next refresh.

## Create a dashboard

1. Go to **Dashboards > New dashboard**.
2. Enter a name and an optional description. Use a name others will recognize, for example "Support – weekly volume".
3. Choose a **blank layout** or a **template**. Templates add sample visuals that you can change or delete.
4. Select **Save**. The dashboard is private until you share it.

## Add and arrange visuals

1. Select **Add visual**.
2. Choose a data source, then a visual type: table, bar, line, pie, number card or map.
3. Drag fields into **Values**, **Group by** and **Series**.
4. Set the time grouping (day, week or month). For long date ranges, use week or month to keep the visual fast.
5. Select **Done**. Drag the visual to position it and drag its corner to resize it.
6. Select **Save** when you finish.

Tips:

- Use **number cards** for key figures at the top of the dashboard.
- Limit tables to the top 100 rows. If users need the full data, they can export it (see KB-DEX-005).
- Every visual runs its own query, which has a 60-second timeout. If a visual shows **DSH-408**, simplify it or narrow its filters.

## Add filters

Filters control which data the visuals show. There are two levels.

### Dashboard filters

Dashboard filters apply to every visual that uses the same data source.

1. Open the dashboard and select **Edit**.
2. Select **Add filter** in the filter bar.
3. Choose a field, for example *Region* or *Date*.
4. Set a default value, for example "last 90 days".
5. Choose whether viewers can change the filter. If you turn on **Locked**, viewers see the filter but can't change it.
6. Select **Save**.

### Visual filters

Visual filters apply to one visual only.

1. In edit mode, select the visual, then **Filters**.
2. Add the conditions you need, for example *Status = open*.
3. Select **Done**, then **Save**.

> **Note:** Relative date filters such as "last 60 minutes" change on every load. They stop the 15-minute cache from working and make the dashboard slower. Use them only when you need near-real-time data.

### Filter views for viewers

Viewers can change unlocked filters for their own session. Their changes are not saved for other users. To keep a filter set, a viewer can select **"..." > Duplicate** to make a personal copy, if their role allows it.

## Share a dashboard

1. Open the dashboard and select **"..." > Share**.
2. Enter the names of users or groups.
3. Choose a role for each:
   - **Viewer:** can open the dashboard and use unlocked filters.
   - **Editor:** can change visuals, filters and sharing.
4. Optionally add a message. The people you add get a notification.
5. Select **Share**.

To change or remove access later, open **"..." > Share** again and change the role or select **Remove**.

### Public links

A public link lets people open a read-only view without signing in.

1. In **"..." > Share**, select **Create public link**.
2. Copy the link and send it.
3. To stop access, select **Disable link**.

If you don't see **Create public link**, your administrator has disabled public links for your organization. Share with users or groups instead.

### Automating on share

Each time a dashboard is shared, the platform sends a **dashboard.shared** webhook event. Developers can use it to log or react to sharing. See KB-API-010 if these events don't arrive.

## Other dashboard actions

| Action | Where | Notes |
|---|---|---|
| Duplicate | **"..." > Duplicate** | Creates a copy you own. Sharing is not copied. |
| Refresh | **"..." > Refresh** | Loads new data now instead of waiting for the 15-minute cache. |
| Export data | Visual menu > **Export** | Uses the normal export limits (see KB-DEX-005). |

## Viewing on mobile

- Open the mobile app and select **Dashboards**. Dashboards shared with you appear under **Shared with me**.
- You can change unlocked filters and pull down to refresh.
- You can't add visuals or change sharing in the mobile app.

## When to contact support

Contact support if:

- **"..." > Share** is missing or greyed out even though you are an Editor.
- People you shared with don't see the dashboard after 15 minutes.
- You can't save a dashboard, and no error code explains why.

Include the dashboard name, the users or groups involved and any error code. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-ANA-007: Dashboards loading slowly or timing out
- KB-DEX-005: Exporting data: formats, size limits and scheduling
- KB-API-010: Webhooks not firing: integration troubleshooting
- KB-SUP-014: How support works: response times by support plan and priority
