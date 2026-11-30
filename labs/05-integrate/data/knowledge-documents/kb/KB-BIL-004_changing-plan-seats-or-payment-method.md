---
article_id: KB-BIL-004
version: 1
title: "Changing your plan, seats or payment method"
product_area: billing
issue_type: how_to
platforms: [web, desktop_app]
applies_to_versions: "4.0 and later"
status: current
last_updated: 2025-02-11
related_articles: [KB-BIL-003, KB-SUP-014, KB-LOG-001]
---

# Changing your plan, seats or payment method

> **Applies to:** All plans with monthly or annual billing, version 4.0 and later.
> You need billing access to make these changes. If you can't open **Settings > Billing**, ask your account administrator.

## Overview

You can manage your subscription yourself in **Settings > Billing**. This article explains how to:

- Upgrade or downgrade your plan
- Switch between monthly and annual billing
- Add or remove seats
- Update your payment method and billing contacts
- Apply for education or non-profit pricing

If an invoice looks wrong after a change, see KB-BIL-003.

## How changes are billed

| Change | When it takes effect | How it is billed |
|---|---|---|
| Upgrade | Immediately | Prorated for the rest of the billing period |
| Downgrade | At the next billing period | New price starts on the next invoice |
| Add seats | Immediately | Prorated for the rest of the billing period |
| Remove seats | Immediately | Prorated credit on the next invoice |
| Monthly to annual | At the next billing date | First annual invoice issued on that date |
| Payment method | Immediately | Used for the next invoice and any open balance |

Invoices are issued on your billing date. Taxes, such as VAT, are shown per region.

## Error codes

| Code | Meaning | What to do |
|---|---|---|
| BIL-201 | Payment declined | Contact your bank or add a different payment method (Step 4). |
| BIL-202 | Card expired | Add a new card (Step 4). |
| BIL-401 | Seat limit reached | Add seats (Step 3) or free up a seat. |

## Steps

### Step 1: Change your plan

1. Go to **Settings > Billing**.
2. In the **Plan** section, select **Change plan**.
3. Choose the new plan and review the summary. It shows when the change takes effect.
4. Select **Confirm**.

When you downgrade, you keep the features of the current plan until the period ends. Check that you don't use features that the smaller plan doesn't include, such as a higher API rate limit.

### Step 2: Switch between monthly and annual billing

1. Go to **Settings > Billing**.
2. In the **Plan** section, select **Billing frequency**.
3. Choose **Monthly** or **Annual** and confirm.

The switch takes effect at your next billing date.

### Step 3: Add or remove seats

1. Go to **Settings > Billing**.
2. In the **Seats** section, select **Manage seats**.
3. Enter the new number of seats and confirm.
4. Assign the new seats to users in **Admin center > Users**.

When all seats are in use, inviting a new user fails with **BIL-401**. To free up a seat without buying a new one, remove or deactivate a user who no longer needs access in **Admin center > Users**. Removed seats stay billed until you reduce the seat count in **Settings > Billing**.

### Step 4: Update the payment method

1. Go to **Settings > Billing**.
2. In **Payment method**, select **Update**.
3. Enter the new card or payment details and save.
4. If an invoice is unpaid, select **Pay now** to retry the payment with the new method.

Update your card before it expires to avoid **BIL-202**. If a payment is declined (**BIL-201**), check with your bank first. Banks sometimes block payments to a new merchant or from another country.

### Step 5: Update billing contacts

1. Go to **Settings > Billing**.
2. In **Billing contacts**, add or remove email addresses.

Billing contacts receive invoices and payment reminders. They don't need a seat. Keep at least two contacts so reminders are not missed when someone leaves.

### Step 6: Apply for education or non-profit pricing

Education and non-profit organizations can get discounted pricing. Verification is required.

1. Go to **Help > Contact support** and choose the category **Billing**.
2. Say whether you are an education or a non-profit organization.
3. Attach proof of status, for example an accreditation document or registration as a non-profit.
4. After verification, the discount applies from your next billing period.

The discount is reviewed again when you renew. Keep your organization details up to date in **Settings > Billing**.

## Support plans

Your subscription plan and your support plan (**standard**, **gold** or **platinum**) are not the same thing. Support plans differ in support hours and contact channels. To learn what each support plan includes, see KB-SUP-014. To change your support plan, contact support.

## FAQ

**Can I undo a downgrade?**
Yes. Before the next billing period starts, select **Change plan** again and choose your current plan. The scheduled downgrade is canceled.

**Do I get a refund when I remove seats?**
You get a prorated credit on your next invoice. Refunds for billing errors are covered in KB-BIL-003.

**Who can make these changes?**
Only users with billing access. Administrators can give billing access to other users in **Admin center > Users**.

**Can I change billing settings in the mobile app?**
No. Use the web app. In the desktop app, billing settings open in your browser.

## When to contact support

Contact support if:

- A plan or seat change does not appear after 15 minutes.
- Your payment keeps failing after your bank has approved it.
- You need help with education or non-profit verification.

Include your billing contact's email and any error code. Never send full card numbers. Response times depend on your support plan and the ticket priority; see KB-SUP-014.

## Related articles

- KB-BIL-003: Invoice doesn't match your plan: billing discrepancies and refunds
- KB-SUP-014: How support works: response times by support plan and priority
- KB-LOG-001: Can't sign in: password reset and account lockout
