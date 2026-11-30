---
article_id: KB-ANA-007
version: 1
title: Dashboards loading slowly or timing out
product_area: analytics_dashboard
issue_type: performance
platforms: [web, desktop_app, ios, android]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-05-20
related_articles: [KB-ANA-008, KB-DEX-005, KB-MOB-011, KB-GEN-016, KB-SUP-014]
---

# Dashboards loading slowly or timing out

> **Applies to:** Version 4.0 and later (web, desktop app and mobile app).
> The limits in this article are the same on all platforms. Mobile-specific notes are at the end.

## Symptoms

You may see one or more of the following:

- A dashboard takes more than a minute to open, or stays on the loading spinner.
- Some visuals load, but others show **"This visual couldn't load"**.
- A visual shows **"Query timed out"** with the code **DSH-408**.
- The dashboard opens, but the data looks older than expected.
- The dashboard opens quickly for some users and slowly for others.
- The browser tab or app becomes unresponsive when you change a filter.

## Why this happens

Each visual on a dashboard runs its own query. The dashboard is only as fast as its slowest visuals. Most slow dashboards have one of these causes:

1. **A query runs longer than 60 seconds.** Every visual query has a 60-second timeout. Queries over very large date ranges or with many groupings often hit it.
2. **Too many visuals or data points.** A dashboard can have up to 50 visuals. Dashboards close to this limit, or visuals with tens of thousands of points, load slowly and may fail with **DSH-413**.
3. **The cache is bypassed.** Query results are cached for 15 minutes. Selecting **Refresh** repeatedly, or using filters that change on every load (such as "last 60 minutes"), forces new queries each time.
4. **The device or browser is under load.** Many open tabs, an old browser or low memory make rendering slow, even when the queries are fast.
5. **A service incident.** If many dashboards are slow at the same time, check **Help > System status**.

### Dashboard limits

| Limit | Value |
|---|---|
| Visuals per dashboard | 50 |
| Query timeout per visual | 60 seconds |
| Data refresh cache | 15 minutes |

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| DSH-408 | The visual's query took longer than 60 seconds | Narrow filters or simplify the visual (Steps 2 and 3). |
| DSH-413 | Too many visuals or data points | Reduce visuals or split the dashboard (Step 4). |
| DSH-500 | The visual couldn't be drawn (render error) | Update your browser or app, then reload (Step 6). |

## How to fix it

### Step 1: Find the slow visuals

1. Open the dashboard and wait for it to finish loading.
2. Note which visuals show an error code or load last.
3. Hover over a visual's title and select **Details** to see its query time. Visuals over 20 seconds are good candidates to optimize.

### Step 2: Narrow the filters

- Shorten the dashboard date range. For example, use "last 90 days" instead of "all time".
- Add a dashboard-level filter so every visual queries less data.
- Avoid filters that change on every load, such as "last 60 minutes". They prevent the 15-minute cache from being used.

### Step 3: Simplify heavy visuals

- Reduce the number of groupings or series. A chart grouped by day across three years has more than 1,000 points per series.
- Group by week or month for long date ranges.
- For tables, show the top 100 rows instead of every row. Use an export for full data (see KB-DEX-005).
- Remove calculated fields that are not needed.

### Step 4: Reduce the number of visuals

If you get **DSH-413**, or the dashboard has more than 30 visuals:

1. Select the dashboard menu **"..." > Duplicate**.
2. In the copy, keep one group of visuals (for example, "Sales") and delete the rest.
3. In the original, delete the visuals you moved.
4. Link the dashboards with a text visual if users need to move between them.

### Step 5: Use the cache instead of forcing refreshes

Data refreshes automatically every 15 minutes. Use **"..." > Refresh** only when you need the latest data right now. If several people open the same dashboard, the cached results make it load faster for everyone.

### Step 6: Check your browser or app

- **Web:** Use a current version of your browser. Close unused tabs. Try a private window to rule out browser extensions.
- **Desktop app:** Update via **Help > Check for updates**.
- **Mobile app:** Update from the App Store or Google Play.

For a general checklist, see KB-GEN-016.

## Platform notes

- **Web:** If only some users are slow, compare their browsers and networks. A VPN can add several seconds to each query.
- **Desktop app:** The desktop app keeps a local copy of recent results. If it shows old data, select **"..." > Refresh** once.
- **iOS and Android:** Large dashboards use more memory on phones. Mobile app 4.3.1 fixed a crash when opening dashboards with more than 50 visuals. If the app closes or won't sync, see KB-MOB-011.

## When to contact support

Contact support if:

- A visual still returns **DSH-408** after you narrowed the filters and simplified it.
- **DSH-500** continues after you updated your browser or app.
- Dashboards that were fast are suddenly slow for many users, and **Help > System status** shows no incident.

Include the dashboard name, the visual name, the error code and the time it happened. Support can review the queries and, where needed, optimize them or increase resources. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-ANA-008: Building, filtering and sharing dashboards
- KB-DEX-005: Exporting data: formats, size limits and scheduling
- KB-MOB-011: Mobile app crashes or won't sync
- KB-GEN-016: Basic troubleshooting checklist before contacting support
- KB-SUP-014: How support works: response times by support plan and priority
