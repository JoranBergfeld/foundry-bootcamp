---
article_id: KB-SEC-013
version: 1
title: "Suspicious login or suspected security issue: what to do"
product_area: all
issue_type: security_concern
platforms: [web, desktop_app, ios, android, api_client]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-02-11
related_articles: [KB-LOG-001, KB-LOG-002, KB-API-009, KB-NOT-012, KB-SUP-014]
---

# Suspicious login or suspected security issue: what to do

> **Applies to:** Version 4.0 and later on all platforms.
> If you think your account is at risk, act now. Complete the immediate steps first, then report the issue to support as **urgent**.

## Signs that something may be wrong

- You get a **SEC-100** alert for a sign-in from a device or location you don't recognize.
- You get a password reset or MFA email that you didn't request.
- Your sign-in history shows sign-ins at times when you weren't working.
- Dashboards, exports or API keys were created, shared or deleted, and nobody on your team did it.
- You were signed out unexpectedly and see **SEC-200** (session revoked by admin), but your admin didn't plan this.
- You accidentally shared your password or an API key, for example in a chat or a public code repository.

## Security codes

| Code | Meaning | What to do |
|---|---|---|
| SEC-100 | Sign-in from a new device | If it wasn't you, follow the immediate steps below |
| SEC-200 | An admin revoked your session | Sign in again. If the admin didn't do this, report it |

## Immediate steps for every user

Do these steps in order. They take about five minutes.

1. **Change your password.** Go to **Settings > Security** and select **Change password**. Use a new password that you don't use anywhere else. If you can't sign in, use the reset process in KB-LOG-001. Reset links are valid for 60 minutes.
2. **Sign out of all other sessions.** In **Settings > Security**, open **Active sessions** and select **Sign out all other sessions**. This ends sessions on every other browser, desktop app and mobile device.
3. **Reset multi-factor authentication.** In **Settings > Security**, remove your current MFA method and set it up again with your authenticator app. If you lost your MFA device, ask your admin to reset MFA for you (see KB-LOG-002).
4. **Check your sign-in history.** In **Settings > Security**, open **Sign-in history**. It shows the last 90 days of sign-ins with date, time, device and approximate location. Take a screenshot of any entries you don't recognize.
5. **Review recent activity.** Check for new shares, exports or API keys you didn't create. Don't delete anything yet; support may need it for the investigation.
6. **Rotate exposed API keys.** If a key may have leaked, go to **Settings > Integrations > API keys**, create a new key, update your integrations, and then delete the old key. See KB-API-009 for authentication errors after rotation.

If you sign in with single sign-on, change your password with your identity provider, such as Microsoft Entra ID or Okta. Tell your IT team as well.

## Steps for administrators

If a user in your organization reports a problem, or you see unusual activity:

1. **Revoke the user's sessions.** Go to **Admin center > Users**, select the user, and choose **Revoke sessions**. The user sees **SEC-200** and must sign in again.
2. **Reset the user's MFA.** In **Admin center > Users**, select **Reset MFA**. The user must set up MFA again at the next sign-in.
3. **Suspend the account if needed.** If you think the account is in active use by someone else, suspend it until the investigation is complete.
4. **Make security notifications mandatory.** In the admin notification settings, enforce security notifications so users can't turn them off. See KB-NOT-012.
5. **Check single sign-on and MFA policies.** Make sure MFA is required for all users. See KB-LOG-002.
6. **Review integrations.** Check API keys and webhooks for keys or endpoints that nobody recognizes.

## Report the issue to support

Report every suspected security issue, even if you've already fixed it. Support can check server-side logs that you can't see.

1. Go to **Help > Contact support**.
2. Choose the issue type **Security concern** and set the priority to **Urgent**.
3. Describe what you saw and when. Include times with your time zone.
4. Attach screenshots of the suspicious sign-in history entries and any alerts.
5. List the steps you have already taken.

Urgent tickets go to the on-call team immediately, 24/7, on all support plans. The first response target is within one hour. For details, see KB-SUP-014.

**Don't** send passwords, MFA codes or full API keys to support. Support will never ask for them.

## What support does

Support investigates the logs for your account, mitigates the issue, and helps you update your security settings. Support may ask you to keep the ticket open while the investigation runs. You'll get updates in the ticket until it is resolved.

## FAQ

**I got a SEC-100 alert, but it was me on a new laptop. Do I need to do anything?**
No. The alert is informational. You can ignore it.

**Can I turn off security alerts?**
Only if your admin hasn't made them mandatory. We recommend keeping them on.

**How far back can I see sign-ins?**
Sign-in history covers the last 90 days.

**Will signing out all sessions affect my scheduled exports?**
No. Scheduled exports and API keys keep working. Mobile and desktop apps ask you to sign in again.

## Related articles

- KB-LOG-001: Can't sign in: password reset and account lockout
- KB-LOG-002: Single sign-on and multi-factor authentication: setup and troubleshooting
- KB-API-009: API authentication errors and rate limits (401, 403, 429)
- KB-NOT-012: Not receiving email or push notifications
- KB-SUP-014: How support works: response times by support plan and priority
