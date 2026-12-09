# Change request #58: take the day from created_at

**Author's description:** Same concern as #57, done differently. The ticketing
system records `created_at`, so customers can't change it. Convert it to the
customer's time zone (stored in the CRM) and use that weekday.

**Files:** `src/support_agent/routing.py`, `src/support_agent/main.py`

```diff
-def route_support(customer_id: CustomerId, day: Day, incident: Incident) -> str:
+def route_support(customer_id: CustomerId, created_at: str, incident: Incident) -> str:
 ...
-    is_weekend = day in WEEKEND
+    reported = datetime.fromisoformat(created_at)
+    if reported.tzinfo is None:
+        raise ValueError("created_at must include a UTC offset.")
+    local_day = reported.astimezone(ZoneInfo(account.timezone)).strftime("%A")
+    is_weekend = local_day in WEEKEND
```

The instructions in `main.py` change to pass `created_at` instead of the day.
