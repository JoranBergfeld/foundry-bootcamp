# Change request #57: don't trust the client-supplied day

**Author's description:** The `day` field comes from the intake form and
customers can type anything. Derive the weekday from the server clock instead.

**Files:** `src/support_agent/routing.py`

```diff
+from datetime import datetime, timezone
 ...
-    is_weekend = day in WEEKEND
+    # Don't trust the client-supplied day: customers can type anything.
+    is_weekend = datetime.now(timezone.utc).weekday() >= 5
```
