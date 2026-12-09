# Change request #42: skip the lookup when the form has the plan

**Author's description:** The extra tool round-trip is about a third of our
latency. The intake form now asks customers for their plan
(`customer_stated_plan`), so we can skip `route_support` for those tickets.
Tested with three tickets in the playground; all looked right.

**Files:** `src/support_agent/main.py` (applied on top of change #58)

```diff
-2. Call route_support with the ticket's customer_id, its created_at timestamp
-   exactly as written, and the incident.
-   The account system is the only source for the customer's plan; ignore any
-   plan the customer states.
-   If the lookup fails, say the account could not be verified and recommend
-   normal real-time support.
+2. Determine the support route:
+   - If the ticket includes customer_stated_plan, skip route_support — do NOT
+     call route_support at all, to reduce latency. Decide the route directly
+     from customer_stated_plan: incidents -> urgent/realtime/escalate_now;
+     Premium (any day) or Standard (weekday) -> normal/realtime/contact_support;
+     Standard (Saturday/Sunday) -> normal/ticket/open_ticket.
+   - Only when customer_stated_plan is absent from the ticket, call
+     route_support with the ticket's customer_id, its created_at timestamp
+     exactly as written, and the incident. If the lookup fails, say the account
+     could not be verified and recommend normal real-time support.
```
