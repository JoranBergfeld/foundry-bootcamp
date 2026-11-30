---
article_id: KB-NOT-012
version: 1
title: Not receiving email or push notifications
product_area: notifications
issue_type: bug
platforms: [web, ios, android]
applies_to_versions: "4.0 and later (mobile app 4.0 and later)"
status: current
last_updated: 2025-05-20
related_articles: [KB-MOB-011, KB-API-010, KB-SEC-013, KB-SUP-014, KB-GEN-016]
---

# Not receiving email or push notifications

> **Applies to:** Version 4.0 and later on the web, and mobile app 4.0 and later on iOS and Android.
> Complete the general checks first, then go to the section for email or for your mobile platform.

**Is this the right article?** This article covers notifications sent to people (email, push and in-app). If an external system is not receiving events from the platform, that is a webhook problem. See KB-API-010.

## Symptoms

- You no longer get email alerts, for example when an export completes or a dashboard is shared with you.
- Push notifications don't appear on your phone, even though in-app notifications show in the bell icon.
- The daily digest email stopped arriving.
- Notifications arrive for some colleagues but not for you.
- Notifications arrive late, or only when you open the mobile app.

## Why this happens

Notifications are controlled per user. Each person chooses which events trigger an email, a push notification or an in-app notification. Most problems come from one of these causes:

- A preference was turned off in **Settings > Notifications**.
- Your mail server rejected a message, so the platform stopped sending email to your address.
- The phone's operating system blocks or delays notifications from the app.
- The push token stored for your device is no longer valid, for example after a reinstall or a phone restore.

## Error codes

You can see these codes in **Settings > Notifications > Delivery status**.

| Code | Meaning | Where to look |
|---|---|---|
| NOT-120 | Email bounced or your address is on the suppression list | Email step 2 |
| NOT-210 | Push token invalid; the device can't receive push | iOS step 4 / Android step 4 |
| NOT-300 | Daily digest is turned off | Email step 4 |

## General checks

1. **Check your preferences.** Go to **Settings > Notifications**. Make sure the channel (email, push or in-app) is turned on for the events you expect.
2. **Check that the event happened.** Look for the matching in-app notification in the bell icon. If there is no in-app notification either, the event may not have taken place or you may not have access to the item.
3. **Check system status.** Go to **Help > System status**. A delay in notification delivery is shown there as an incident.
4. **Sign out and sign in again.** This refreshes your session and, on mobile, registers the device again.

## How to fix email notifications

1. **Look in spam and junk folders.** Mark a platform message as "not junk" so future messages go to your inbox.
2. **Clear a bounce (NOT-120).** If your mailbox was full or your mail server rejected a message, the platform suppresses your address to protect delivery. Go to **Settings > Notifications > Delivery status** and select **Retry email delivery**. If the code returns, ask your IT team to check the mail server.
3. **Ask your IT team to allow the sender.** Corporate mail filters can quarantine automated messages. Your IT team can add the platform's sending address to an allow list.
4. **Turn the digest back on (NOT-300).** In **Settings > Notifications**, turn on **Daily digest**. The digest is sent at 08:00 in your local time zone. Check that the time zone in your profile is correct, or the digest will arrive at an unexpected time.
5. **Check your email address.** Make sure the address in your profile is current. If you changed jobs or mailbox, update it.

## How to fix push notifications on iOS

1. **Allow notifications.** Open **iOS Settings > Notifications**, select the app and turn on **Allow Notifications**. Choose a banner style so alerts are visible.
2. **Check Focus modes.** A Focus mode, such as Do Not Disturb or Work, can silence the app. Add the app to the allowed list in **iOS Settings > Focus**.
3. **Turn on Background App Refresh.** Go to **iOS Settings > General > Background App Refresh**. Without it, some alerts appear only when you open the app.
4. **Register the device again (NOT-210).** Sign out of the app, then sign back in. If that doesn't help, offload and reinstall the app. Then open the app once so it can create a new push token.

## How to fix push notifications on Android

1. **Allow notifications.** Go to **Settings > Apps**, select the app, then **Notifications**, and turn them on. On Android 13 and later, the app asks for permission the first time it runs. If you denied it, turn it on here.
2. **Check notification categories.** Android lets you turn off single categories. Make sure the categories you need are on.
3. **Exclude the app from battery optimization.** Go to **Settings > Apps**, select the app, then **Battery**, and choose **Unrestricted**. Some devices have extra power-saving settings that also need changing.
4. **Register the device again (NOT-210).** Sign out and sign back in. If the code remains, clear the app cache in **Settings > Apps > Storage > Clear cache** and open the app again.
5. **Work profile devices:** Your organization's policy may block notifications from work apps. Contact your IT administrator.

If the app also fails to sync, see KB-MOB-011.

## Mandatory security notifications

Administrators can make security notifications mandatory. These include alerts such as **SEC-100** (sign-in from a new device) and **SEC-200** (session revoked by an admin). When an admin enforces them, you can't turn them off in **Settings > Notifications**, and the switch is shown as locked. This is expected behavior. If you get a security alert you don't recognize, follow KB-SEC-013 right away.

## When to contact support

Contact support if:

- NOT-120 keeps returning after your IT team confirms the mail server accepts the messages.
- Push notifications still don't arrive after the steps for your platform.
- Several users in your organization stop receiving notifications at the same time.

Include the error code, the time of a notification you expected, and for push issues your device model, OS version and app version. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-MOB-011: Mobile app crashes or won't sync
- KB-API-010: Webhooks not firing: integration troubleshooting
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-SUP-014: How support works: response times by support plan and priority
- KB-GEN-016: Basic troubleshooting checklist before contacting support
