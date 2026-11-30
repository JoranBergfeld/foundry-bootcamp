---
article_id: KB-LOG-001
version: 1
title: "Can't sign in: password reset and account lockout"
product_area: login_auth
issue_type: account_access
platforms: [web, desktop_app, ios, android]
applies_to_versions: "3.0 and later"
status: current
last_updated: 2025-05-20
related_articles: [KB-LOG-002, KB-SEC-013, KB-MOB-011, KB-NOT-012, KB-GEN-016, KB-SUP-014]
---

# Can't sign in: password reset and account lockout

> **Applies to:** All current versions of the web app, desktop app and mobile app (iOS and Android).
> This article covers sign-in with an email address and password. If your organization uses single sign-on (SSO) or you can't complete multi-factor authentication (MFA), see KB-LOG-002.

## Symptoms

You may see one or more of the following:

- The sign-in page says **"Incorrect email or password"**.
- You get a message that your account is **locked**.
- You are asked to choose a new password because your current one has **expired**.
- The password reset link in your email says it is **no longer valid**.
- You don't receive the password reset email at all.

## Similar symptoms, different cause

Before you continue, check which situation matches yours:

| What you see | Go to |
|---|---|
| You are sent to your company's sign-in page, or the MFA code is rejected | KB-LOG-002 |
| You got a new-device sign-in alert you don't recognize, or your password was changed without your knowledge | KB-SEC-013 |
| Only the mobile app asks you to sign in again (MOB-305) | KB-MOB-011 |

If you think someone else has used your account, do not just reset your password. Follow KB-SEC-013 first.

## Why this happens

Most sign-in problems have one of these causes:

1. **The password is wrong.** It may contain a typo, or Caps Lock may be on. Saved passwords in the browser or a password manager can also be out of date.
2. **The account is locked.** After **5 failed attempts**, the account locks to protect it. It unlocks automatically after **30 minutes**.
3. **The password has expired.** Passwords expire every **180 days**, but only if your administrator has turned on this policy.
4. **The reset link has expired.** Password reset links are valid for **60 minutes** and can be used only once.

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| LOG-101 | Wrong password | Check Caps Lock and try again, or reset your password (Step 2). |
| LOG-102 | Account locked after 5 failed attempts | Wait 30 minutes, or ask your administrator to unlock you (Step 3). |
| LOG-103 | Password expired | Choose a new password when prompted (Step 4). |
| LOG-110 | Reset link expired | Request a new reset link and use it within 60 minutes (Step 2). |

## How to fix it

### Step 1: Rule out simple causes

- Make sure you use the email address your account was created with. Some people have both a work and a personal address.
- Turn off Caps Lock and check your keyboard layout.
- Type the password by hand instead of using a saved one.
- If you see **LOG-101** more than twice, stop and reset your password. Further attempts will lock the account.

### Step 2: Reset your password

1. On the sign-in page, select **Forgot password?**.
2. Enter your email address and select **Send reset link**.
3. Open the email and select the link **within 60 minutes**. If you see **LOG-110**, the link has expired or was already used. Request a new one.
4. Choose a new password and sign in.

If the reset email doesn't arrive within 10 minutes, check your spam or junk folder. Your organization's mail filter may hold it. If it still doesn't arrive, see KB-NOT-012 or ask your administrator.

> **Note:** If your organization uses SSO, the **Forgot password?** link doesn't change your company password. Reset it through your company's IT process instead.

### Step 3: Unlock a locked account (LOG-102)

A locked account unlocks automatically **30 minutes** after the last failed attempt. Don't keep trying during this time, because it doesn't shorten the wait.

If you can't wait, ask an administrator in your organization to unlock you.

### Step 4: Update an expired password (LOG-103)

1. Sign in with your current password.
2. When prompted, enter a new password. You can't reuse your current password.
3. Update the password in your browser, password manager and on your other devices.

After you change your password, the desktop app and mobile app ask you to sign in again.

### Step 5: Change your password while signed in

If you can still sign in on one device, you can change your password there:

1. Go to **Settings > Security**.
2. Select **Change password**.
3. Enter your current and new password, then save.

In **Settings > Security** you can also review **Sign-in history** (last 90 days) and **Active sessions**.

## For administrators: unlock a user or reset access

1. Go to **Admin center > Users**.
2. Find the user and open their profile.
3. Select **Unlock account**. The user can sign in again right away.
4. If the user has also forgotten their password, select **Send password reset**. The user gets a reset link that is valid for 60 minutes.
5. If the user has lost their MFA device, select **Reset MFA**. See KB-LOG-002 for details.

Before you unlock an account that was locked repeatedly, check the user's sign-in history. Many failed attempts from unknown locations may mean someone is trying to guess the password. In that case, follow KB-SEC-013.

To turn the 180-day password expiry policy on or off, go to **Settings > Security** with an administrator account.

## Platform notes

- **Web:** Sessions expire after 12 hours of inactivity. If you are signed out unexpectedly, this is usually why. Sign in again.
- **Desktop app:** If the app keeps showing the old password prompt after a reset, sign out from the account menu and sign in again. Update via **Help > Check for updates** if the sign-in window does not load.
- **iOS and Android:** After a password change, the mobile app may show **MOB-305** (sign-in expired). Go to **Profile > Sign out** and sign in with the new password. See KB-MOB-011.

## When to contact support

Contact support if:

- You no longer have access to the email address on your account, and you have no administrator who can help.
- The reset email does not arrive after several attempts and it is not in spam.
- Your account stays locked after 30 minutes without new failed attempts.

Use **Help > Contact support**, or ask a colleague to open a ticket for you. Include your account email, the error code and the time of your last attempt. Never send your password to support. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-LOG-002: Single sign-on and multi-factor authentication: setup and troubleshooting
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-MOB-011: Mobile app crashes or won't sync
- KB-NOT-012: Not receiving email or push notifications
- KB-GEN-016: Basic troubleshooting checklist before contacting support
- KB-SUP-014: How support works: response times by support plan and priority
