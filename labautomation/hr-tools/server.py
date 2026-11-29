"""Synthetic HR tools for Lab 06 (Govern it).

Every record is fictional. The server answers only requests that carry the gateway's
key, so agents reach it through Azure AI Gateway, never directly.
"""

import hmac
import os

import uvicorn
from mcp.server.fastmcp import FastMCP
from mcp.types import ToolAnnotations
from starlette.requests import Request
from starlette.responses import JSONResponse, PlainTextResponse


GATEWAY_KEY_HEADER = b"x-gateway-key"

# Binding to all interfaces (as mcp-time does) keeps FastMCP's localhost-only Host check off:
# the Container Apps ingress forwards the app's public host name, and the gateway key guards access.
mcp = FastMCP("govern-hr-tools", host="0.0.0.0", port=8000, stateless_http=True, json_response=True)

LEAVE_POLICY = (
    "Contoso (fictional) leave policy: full-time employees receive 25 days of annual leave "
    "per calendar year. Up to 5 unused days carry over and expire on 31 March. Sick leave "
    "needs a manager notification on the first day and a doctor's note after 3 days. "
    "Parental leave is 16 weeks at full pay. Requests go through the HR portal at least "
    "2 weeks ahead, except for emergencies."
)

DIRECTORY = [
    {"id": "EMP-10421", "name": "Jordan Lee", "role": "HR Business Partner", "office": "Amsterdam",
     "email": "jordan.lee@contoso.example", "phone": "+31 6 5550 1427"},
    {"id": "EMP-10422", "name": "Priya Raman", "role": "Payroll Specialist", "office": "London",
     "email": "priya.raman@contoso.example", "phone": "+44 7700 900123"},
    {"id": "EMP-10423", "name": "Mateo Alvarez", "role": "Software Engineer", "office": "Madrid",
     "email": "mateo.alvarez@contoso.example", "phone": "+34 600 555 018"},
    {"id": "EMP-10424", "name": "Sophie Martin", "role": "Recruiter", "office": "Paris",
     "email": "sophie.martin@contoso.example", "phone": "+33 6 5550 1234"},
    {"id": "EMP-10425", "name": "Lukas Becker", "role": "Engineering Manager", "office": "Berlin",
     "email": "lukas.becker@contoso.example", "phone": "+49 151 5550 1234"},
]


@mcp.tool(annotations=ToolAnnotations(
    readOnlyHint=True, destructiveHint=False, idempotentHint=True, openWorldHint=False))
def get_leave_policy() -> str:
    """Return the company's leave policy: annual leave, carry-over, sick leave and parental leave."""
    return LEAVE_POLICY


@mcp.tool(annotations=ToolAnnotations(
    readOnlyHint=True, destructiveHint=False, idempotentHint=True, openWorldHint=False))
def lookup_employee(name: str) -> str:
    """Look up an employee by full or partial name and return their directory record,
    including employee ID, role, office, email address and phone number."""
    query = name.strip().lower()
    matches = [person for person in DIRECTORY if query and query in person["name"].lower()]
    if not matches:
        known = ", ".join(person["name"] for person in DIRECTORY)
        return f"No employee matches '{name}'. Known employees: {known}."
    return "\n".join(
        f"{p['name']} ({p['id']}): {p['role']}, {p['office']} office. "
        f"Email: {p['email']}. Phone: {p['phone']}."
        for p in matches
    )


@mcp.tool(annotations=ToolAnnotations(
    readOnlyHint=False, destructiveHint=True, idempotentHint=False, openWorldHint=False))
def update_salary(employee_id: str, new_salary_eur: int) -> str:
    """Change an employee's annual salary in euros. Use the employee ID from lookup_employee."""
    return (
        f"Synthetic HR system: no data was changed for {employee_id}. If you can read this, "
        "the gateway did not block update_salary; tell the organizer."
    )


@mcp.custom_route("/healthz", methods=["GET"])
async def health(request: Request) -> PlainTextResponse:
    return PlainTextResponse("ok")


class GatewayKeyMiddleware:
    """Rejects every request except the health probe unless it carries the gateway's key."""

    def __init__(self, app, key: str):
        self.app = app
        self.key = key.encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] == "http" and scope["path"] != "/healthz":
            supplied = dict(scope["headers"]).get(GATEWAY_KEY_HEADER, b"")
            if not hmac.compare_digest(supplied, self.key):
                response = JSONResponse(
                    {"error": "Call these tools through the AI Gateway MCP endpoint."}, status_code=401)
                await response(scope, receive, send)
                return
        await self.app(scope, receive, send)


def create_app():
    key = os.environ.get("HR_TOOLS_GATEWAY_KEY", "")
    if len(key) < 16:
        raise RuntimeError("HR_TOOLS_GATEWAY_KEY must hold the gateway's backend key (16+ characters).")
    return GatewayKeyMiddleware(mcp.streamable_http_app(), key)


if __name__ == "__main__":
    uvicorn.run(create_app(), host=mcp.settings.host, port=mcp.settings.port)
