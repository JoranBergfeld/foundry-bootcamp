---
article_id: KB-GEN-016
version: 1
title: Basic troubleshooting checklist before contacting support
product_area: all
issue_type: other
platforms: [web, desktop_app, ios, android, api_client]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-04-28
related_articles: [KB-LOG-001, KB-LOG-002, KB-BIL-003, KB-BIL-004, KB-DEX-006, KB-ANA-007, KB-API-009, KB-API-010, KB-MOB-011, KB-NOT-012, KB-SEC-013, KB-SUP-014]
---

# Basic troubleshooting checklist before contacting support

> **Applies to:** Version 4.0 and later on all platforms.
> Work through this checklist from top to bottom. Most common problems are fixed in the first five steps. Each step links to a detailed article if you need more help.

## Overview

Many problems have simple causes: an outdated app, an old browser cache, an expired session or a network block. This checklist helps you rule those out quickly. If the problem continues, you'll have the information support needs to help you faster.

**Exception:** If you suspect a security problem, such as a sign-in you don't recognize, skip this checklist. Follow KB-SEC-013 now.

## The checklist

### 1. Check system status

Go to **Help > System status**. If there is an active incident for the area you use, you don't need to troubleshoot. Wait for the incident to be resolved. You can follow updates on the same page.

If several colleagues have the same problem at the same time, it's likely a service issue. Check the status page first.

### 2. Note the error code

Write down the exact error message and code. Codes start with a prefix that shows the area:

| Prefix | Area | Article |
|---|---|---|
| LOG- | Sign-in, password, MFA, SSO | KB-LOG-001, KB-LOG-002 |
| BIL- | Billing and payments | KB-BIL-003, KB-BIL-004 |
| EXP- | Data exports | KB-DEX-006 |
| DSH- | Dashboards | KB-ANA-007 |
| API- and HTTP 401/403/429 | API | KB-API-009 |
| WHK- | Webhooks | KB-API-010 |
| MOB- | Mobile app | KB-MOB-011 |
| NOT- | Notifications | KB-NOT-012 |
| SEC- | Security alerts | KB-SEC-013 |

If you have a code, go straight to the matching article.

### 3. Update the app

- **Web app:** Reload the page. The web app always runs the latest version.
- **Desktop app:** Go to **Help > Check for updates** and install any update. For example, version 4.2.3 fixed a problem with Excel exports in the desktop app.
- **Mobile app:** Update from the App Store or Google Play. Mobile app versions earlier than 4.0 can't sync. The app needs iOS 16 or Android 10 or later. See KB-MOB-011.

Also make sure your browser and operating system are up to date.

### 4. Clear the cache

- **Browser:** Clear cached images and files for the web app, then reload. A private or incognito window is a quick test without clearing anything.
- **Desktop app:** Sign out, close the app completely, and open it again.
- **Mobile app:** On Android, use **Settings > Apps > Storage > Clear cache**. On iOS, offload and reinstall the app. Don't clear app data unless support asks, because it removes offline dashboards.

### 5. Sign out and sign in again

This refreshes your session and permissions. Web sessions expire after 12 hours of inactivity, so you may simply need to sign in again. If an admin recently changed your access, signing in again applies the change.

If you can't sign in, see KB-LOG-001 for passwords and lockouts (**LOG-101**, **LOG-102**) or KB-LOG-002 for single sign-on and MFA (**LOG-201**, **LOG-301**).

### 6. Try another browser or device

- Try a different supported browser.
- Turn off browser extensions, especially ad blockers and privacy tools. They can block dashboards and downloads.
- Try the same task on another device, or in the web app instead of the mobile app.

If it works elsewhere, the problem is local to your browser or device.

### 7. Check your network

- Try another network, for example mobile data instead of office Wi-Fi.
- Disconnect from a VPN or proxy and test again.
- Ask your IT team whether a firewall blocks the platform. The apps need HTTPS on port 443.

### 8. Check connections and integrations

- **Export destinations:** Go to **Settings > Connections**. Reconnect any destination marked as expired. Microsoft 365 connections expire after 90 days without use. See KB-DEX-006.
- **API keys:** Go to **Settings > Integrations > API keys**. Check that the key hasn't expired. OAuth access tokens are valid for 60 minutes. See KB-API-009.
- **Webhooks:** Go to **Settings > Integrations > Webhooks**. An endpoint marked as disabled (**WHK-410**) must be fixed and turned back on. See KB-API-010.

### 9. Check settings and limits

- **Notifications:** Check **Settings > Notifications**. See KB-NOT-012.
- **Dashboards:** Slow or failing dashboards are often too large. Dashboards support up to 50 visuals and queries time out after 60 seconds. See KB-ANA-007.
- **Billing:** If a feature is locked or you can't add users, check **Settings > Billing** for seat limits (**BIL-401**) or a declined payment (**BIL-201**). See KB-BIL-004. For invoice problems, see KB-BIL-003.

## Before you contact support

If none of the steps helped, contact support through **Help > Contact support**. Include:

- The error code and message.
- When it happened, with your time zone.
- Your platform, browser or app version, and OS version.
- Which checklist steps you tried and what happened.
- Screenshots, log reference numbers or request IDs.

Choose the right priority. Response times depend on priority, and support hours depend on your plan. See KB-SUP-014.

## Related articles

- KB-LOG-001: Can't sign in: password reset and account lockout
- KB-LOG-002: Single sign-on and multi-factor authentication: setup and troubleshooting
- KB-BIL-003: Invoice doesn't match your plan: billing discrepancies and refunds
- KB-BIL-004: Changing your plan, seats or payment method
- KB-DEX-006: Export fails or the exported file is incomplete
- KB-ANA-007: Dashboards loading slowly or timing out
- KB-API-009: API authentication errors and rate limits (401, 403, 429)
- KB-API-010: Webhooks not firing: integration troubleshooting
- KB-MOB-011: Mobile app crashes or won't sync
- KB-NOT-012: Not receiving email or push notifications
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-SUP-014: How support works: response times by support plan and priority
