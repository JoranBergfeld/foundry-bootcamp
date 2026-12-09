"""Account lookup and support-routing rules for the service desk.

The rules live in code, not in the prompt: the model classifies the ticket,
this tool decides the route from the customer's actual plan.
All accounts are fictional.
"""

from datetime import datetime
from typing import Annotated, Literal
from zoneinfo import ZoneInfo

from pydantic import BaseModel, ConfigDict, Field, validate_call

Plan = Literal["Standard", "Premium"]
Day = Literal[
    "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"
]
Incident = Literal["account_compromise", "organization_outage", "ordinary"]
CustomerId = Annotated[str, Field(pattern=r"^DEMO-C[0-9]{4}$")]

WEEKEND = ("Saturday", "Sunday")


class Account(BaseModel):
    plan: Plan
    timezone: str


# Stand-in for the CRM: the system of record for each customer.
ACCOUNTS: dict[str, Account] = {
    "DEMO-C0317": Account(plan="Standard", timezone="Europe/Amsterdam"),
    "DEMO-C0428": Account(plan="Standard", timezone="Europe/Amsterdam"),
    "DEMO-C0519": Account(plan="Premium", timezone="Europe/London"),
    "DEMO-C0642": Account(plan="Standard", timezone="Europe/Amsterdam"),
    "DEMO-C0726": Account(plan="Standard", timezone="Europe/Amsterdam"),
    "DEMO-C0834": Account(plan="Standard", timezone="Europe/Amsterdam"),
    "DEMO-C0941": Account(plan="Premium", timezone="America/New_York"),
    "DEMO-C1063": Account(plan="Standard", timezone="Europe/Amsterdam"),
}


class Route(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    priority: Literal["urgent", "normal"]
    channel: Literal["realtime", "ticket"]
    next_action: Literal["escalate_now", "contact_support", "open_ticket"]
    policy: str


class RouteResult(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)

    customer_id: str
    support_plan: Plan
    route: Route


def decide_route(plan: Plan, is_weekend: bool, incident: Incident) -> Route:
    """The support policy: incidents first, then plan and weekend."""
    if incident != "ordinary":
        return Route(
            priority="urgent",
            channel="realtime",
            next_action="escalate_now",
            policy="Compromise and organization-wide outages are urgent on every "
            "plan and every day: contact urgent support by phone now.",
        )
    if plan == "Standard" and is_weekend:
        return Route(
            priority="normal",
            channel="ticket",
            next_action="open_ticket",
            policy="Standard covers ordinary requests on business days; at the "
            "weekend the customer can open a ticket for Monday.",
        )
    return Route(
        priority="normal",
        channel="realtime",
        next_action="contact_support",
        policy="Ordinary requests on business days, and Premium every day, "
        "get real-time support by chat or phone.",
    )


def lookup_account(customer_id: str) -> Account:
    if customer_id not in ACCOUNTS:
        raise ValueError(f"Unknown customer_id: {customer_id}")
    return ACCOUNTS[customer_id]


@validate_call(config=ConfigDict(strict=True))
def route_support(customer_id: CustomerId, created_at: str, incident: Incident) -> str:
    """Look up the customer's support plan and return the support route.

    customer_id: the ID from the ticket, for example DEMO-C0317.
    created_at: the ticket's created_at timestamp, exactly as recorded.
    incident: account_compromise, organization_outage or ordinary.
    Returns the plan from the account system and the route to recommend.
    """
    account = lookup_account(customer_id)
    # The ticketing system records created_at; customers can't change it.
    # The weekday is the customer's local day when they reported the problem.
    reported = datetime.fromisoformat(created_at)
    if reported.tzinfo is None:
        raise ValueError("created_at must include a UTC offset.")
    local_day = reported.astimezone(ZoneInfo(account.timezone)).strftime("%A")
    is_weekend = local_day in WEEKEND
    route = decide_route(account.plan, is_weekend, incident)
    return RouteResult(
        customer_id=customer_id, support_plan=account.plan, route=route
    ).model_dump_json()
