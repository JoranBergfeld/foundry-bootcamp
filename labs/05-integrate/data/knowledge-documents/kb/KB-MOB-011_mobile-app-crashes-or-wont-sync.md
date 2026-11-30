---
article_id: KB-MOB-011
version: 1
title: Mobile app crashes or won't sync
product_area: mobile_app
issue_type: [bug, performance]
platforms: [ios, android]
applies_to_versions: "Mobile app 4.0 and later"
minimum_os: "iOS 16, Android 10"
status: current
last_updated: 2025-06-02
related_articles: [KB-LOG-001, KB-NOT-012, KB-SEC-013, KB-GEN-016]
---

# Mobile app crashes or won't sync

> **Applies to:** Mobile app 4.0 and later on iOS and Android.
> The fixes are different for iOS and Android. Go to the section for your device after completing the general checks.

## Symptoms

- The app closes immediately after opening, or while you open a dashboard.
- Dashboards show data that is several hours or days old.
- A banner says **"Sync paused"** or **"Couldn't refresh data"**.
- Changes made on the web (new dashboards, shared reports) do not appear on your phone.
- The app is very slow or the device gets hot while syncing.

## Supported devices

| Platform | Minimum OS version | Minimum app version |
|---|---|---|
| iOS / iPadOS | iOS 16 | 4.0 |
| Android | Android 10 (API level 29) | 4.0 |

App versions earlier than 4.0 can no longer sync, as of 1 March 2025. Devices below the minimum OS version can't install updates and need an OS upgrade first.

## Error codes

| Code | Meaning | Where to look |
|---|---|---|
| MOB-201 | Sync conflict: the same item was changed on two devices | General step 4 |
| MOB-305 | Your sign-in has expired | General step 2 |
| MOB-410 | Not enough storage on the device | iOS step 2 / Android step 2 |
| MOB-502 | The server is unreachable | General step 1 |
| MOB-777 | Your organization's device policy blocks the app | Contact your IT administrator |

To see the error code, go to **Profile > Settings > About > Sync status**.

## General checks (both platforms)

1. **Check your connection.** Open a website in your phone's browser. If you are on a corporate Wi-Fi or VPN, try mobile data. Some networks block the sync service (port 443), which causes **MOB-502**.
2. **Sign out and sign in again.** Go to **Profile > Sign out**. This fixes **MOB-305**. If you use single sign-on and can't sign back in, see KB-LOG-001.
3. **Update the app.** Many crash fixes are released only in the latest version. Version 4.3.1 fixed a crash when opening dashboards with more than 50 visuals.
4. **Resolve sync conflicts.** For **MOB-201**, go to **Profile > Settings > Sync status > Conflicts**. Choose **Keep this device** or **Keep web version** for each item.
5. **Force a full sync.** Go to **Profile > Settings > Sync status** and select **Resync all data**. This can take several minutes on large workspaces. Keep the app open.

If the problem continues, follow the steps for your platform.

## iOS (iPhone and iPad)

1. **Allow Background App Refresh.** Open **iOS Settings > General > Background App Refresh** and make sure it is turned on, including for the app. Without it, data syncs only while the app is open.
2. **Free up storage (MOB-410).** The app needs at least 1 GB of free space to sync. Check **iOS Settings > General > iPhone Storage**.
3. **Turn off Low Power Mode.** In Low Power Mode, iOS pauses background sync, which causes the "Sync paused" banner.
4. **Offload the app instead of deleting it.** Go to **iOS Settings > General > iPhone Storage**, select the app, then **Offload App**, then reinstall it. This keeps your settings but clears corrupted cached data.
5. **Known issue on iOS 17.0–17.1:** The app may crash when you rotate the screen on a dashboard. Update to iOS 17.2 or later.

## Android

1. **Exclude the app from battery optimization.** Go to **Settings > Apps**, select the app, then **Battery** and select **Unrestricted**. Some manufacturers (Samsung, Xiaomi, Huawei) also have their own power-saving settings. Add the app to the "never sleeping apps" list there.
2. **Free up storage (MOB-410).** The app needs at least 1 GB of free space. Check **Settings > Storage**.
3. **Clear the app cache, not the data.** Go to **Settings > Apps**, select the app, then **Storage > Clear cache**. Don't select **Clear storage** unless support asks you to, because it removes offline dashboards.
4. **Check Android System WebView.** Dashboards are drawn using Android System WebView. If it is outdated, the app may crash when opening dashboards. Update it in the Google Play Store.
5. **Work profile devices:** If the app is installed in a work profile managed by your organization, your administrator's policy may block background sync or the app itself (**MOB-777**). Contact your IT administrator.

## Collecting logs for support

If the app still crashes or won't sync:

1. Go to **Profile > Settings > About**.
2. Tap the version number five times to turn on **Diagnostic mode**.
3. Reproduce the problem, then select **Send diagnostic logs**.
4. Note the **log reference number** shown on screen.

Logs include device model, OS version, app version and error codes. They don't include your dashboard data.

## When to contact support

Contact support if:

- The app crashes after you've completed the general checks and the steps for your platform.
- Sync has been paused for more than 24 hours on a supported device.
- Several users in your organization see the same problem at the same time. This may be a service incident.

Include the log reference number, your device model, OS version and app version. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-LOG-001: Can't sign in: password reset and account lockout
- KB-NOT-012: Not receiving email or push notifications
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-GEN-016: Basic troubleshooting checklist before contacting support
