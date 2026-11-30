---
article_id: KB-LOG-002
version: 1
title: "Single sign-on and multi-factor authentication: setup and troubleshooting"
product_area: login_auth
issue_type: account_access
platforms: [web, desktop_app, ios, android]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-04-28
related_articles: [KB-LOG-001, KB-SEC-013, KB-MOB-011, KB-SUP-014]
---

# Single sign-on and multi-factor authentication: setup and troubleshooting

> **Applies to:** Version 4.0 and later of the web app and desktop app, and mobile app 4.0 and later on iOS and Android.
> If you sign in with an email address and password and simply forgot it or are locked out, see KB-LOG-001.

## Symptoms

- After you enter your email, you are sent to your company's sign-in page, and then you see an error.
- The six-digit MFA code from your authenticator app is rejected.
- You got a new phone and no longer have your MFA device.
- All users in your organization suddenly can't sign in with SSO.
- A new employee gets a message that they don't have access.

## Why this happens

**Multi-factor authentication (MFA)** adds a second step after your password. You confirm your sign-in with a code from an authenticator app. Codes change every 30 seconds, so the clock on your phone must be correct.

**Single sign-on (SSO)** lets you sign in with your company account. The platform supports **SAML 2.0** and **OpenID Connect**, for example with **Microsoft Entra ID** or **Okta**. When SSO is on, your company's identity provider checks your password and MFA, not the platform. Most SSO errors come from the identity provider configuration: a user not assigned to the app, an expired signing certificate, or mismatched settings.

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| LOG-201 | MFA code invalid | Check your phone's time settings and use a fresh code (Step 1). |
| LOG-202 | MFA device lost | Use a backup code, or ask an administrator to reset MFA (Step 2). |
| LOG-301 | SSO assertion invalid | Administrator: check the identity provider settings (see "Fix LOG-301" below). |
| LOG-302 | User not assigned in the identity provider | Administrator: assign the user to the app (see "Fix LOG-302" below). |
| LOG-303 | SSO certificate expired | Administrator: upload a new certificate (see "Fix LOG-303" below). |

## How to fix it (users)

### Step 1: MFA code is rejected (LOG-201)

1. Wait for a new code. Don't use a code that is about to expire.
2. Make sure your phone's date and time are set **automatically**. A clock that is off by more than a minute produces wrong codes.
3. Check that you use the entry for the right account in your authenticator app.

### Step 2: You lost your MFA device (LOG-202)

1. On the MFA screen, select **Use a backup code** and enter one of the backup codes you saved during setup. Each code works once.
2. After you sign in, go to **Settings > Security** and set up MFA on your new device.
3. If you have no backup codes, ask your administrator to reset MFA for you.

### Step 3: Set up MFA on a new device

1. Go to **Settings > Security** and select **Set up MFA**.
2. Scan the QR code with your authenticator app.
3. Enter the code shown in the app to confirm.
4. Save the backup codes in a safe place.

### Step 4: SSO error on your company's sign-in page

Note the error code and the time, then contact your IT administrator. Users can't fix **LOG-301**, **LOG-302** or **LOG-303** themselves.

## Platform notes

- **Web:** Pop-up and third-party cookie blockers can interrupt the SSO redirect. Allow pop-ups for the platform, or try a private window to rule out browser extensions.
- **Desktop app:** The desktop app opens SSO in your default browser and then returns to the app. If the app does not respond after you sign in, select **Sign in again** and approve the prompt to open the app. Older versions may not support SSO correctly; update via **Help > Check for updates**.
- **iOS:** SSO opens in an in-app browser window. If it loops back to the sign-in page, open **iOS Settings > Safari** and turn off **Block All Cookies**. Make sure the time is set automatically for MFA codes.
- **Android:** SSO uses your default browser. If sign-in does not return to the app, set a standard browser as default and try again. If your device has a work profile, install the authenticator app in the same profile. A device policy may also block the app (**MOB-777**); see KB-MOB-011.

## For administrators

### Set up SSO

1. Go to **Settings > Security** and select **Single sign-on > Configure**.
2. Choose **SAML 2.0** or **OpenID Connect**.
3. Copy the values shown (for SAML: the entity ID and reply URL; for OpenID Connect: the redirect URI) into a new app registration in Microsoft Entra ID or Okta.
4. Paste the identity provider details back into the platform: the metadata URL or signing certificate for SAML, or the client ID, client secret and issuer for OpenID Connect.
5. Select **Test connection** with a test user before turning SSO on for everyone.
6. Keep at least one administrator account that can sign in without SSO. This lets you fix the configuration if SSO fails.

### Reset a user's MFA

1. Go to **Admin center > Users** and open the user.
2. Select **Reset MFA**. The user sets up MFA again at the next sign-in.
3. Confirm the user's identity before you reset MFA. An unexpected reset request can be a sign of account takeover; see KB-SEC-013.

### Fix LOG-301 (assertion invalid)

Check that the entity ID, reply URL and the user's email claim match exactly. Also check that the server clocks are correct.

### Fix LOG-302 (user not assigned)

In Microsoft Entra ID or Okta, assign the user, or a group they belong to, to the app.

### Fix LOG-303 (certificate expired)

Create a new signing certificate in your identity provider. Then upload it in **Settings > Security > Single sign-on**. Set a reminder before the next expiry date, because an expired certificate blocks all SSO sign-ins.

## When to contact support

Contact support if:

- SSO fails for everyone and no administrator can sign in. Report this as **urgent**.
- Settings match on both sides and **LOG-301** continues.
- A user's MFA reset does not take effect.

Include the error code, the time of the attempt and your identity provider. Never send client secrets or certificate private keys. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-LOG-001: Can't sign in: password reset and account lockout
- KB-SEC-013: Suspicious login or suspected security issue: what to do
- KB-MOB-011: Mobile app crashes or won't sync
- KB-SUP-014: How support works: response times by support plan and priority
