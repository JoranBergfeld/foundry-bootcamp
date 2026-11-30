"""Synthetic support cases for Lab 06 (Govern it).

Every company, contact and case is fictional, with contact details on reserved example domains
and fictional phone numbers. The articles summarize the bootcamp's IT support knowledge base.
All tools are read-only; the gateway decides which of them each environment may call. The server
answers only requests that carry the gateway's key, so agents reach it through Azure AI Gateway,
never directly.
"""

import hmac
import os
import re

import uvicorn
from mcp.server.fastmcp import FastMCP
from mcp.types import ToolAnnotations
from starlette.requests import Request
from starlette.responses import JSONResponse, PlainTextResponse


GATEWAY_KEY_HEADER = b"x-gateway-key"
READ_ONLY = ToolAnnotations(readOnlyHint=True, destructiveHint=False, idempotentHint=True, openWorldHint=False)

# Binding to all interfaces (as mcp-time does) keeps FastMCP's localhost-only Host check off:
# the Container Apps ingress forwards the app's public host name, and the gateway key guards access.
mcp = FastMCP("govern-support-cases", host="0.0.0.0", port=8000, stateless_http=True, json_response=True)

# Key facts from labs/05-integrate/data/knowledge-documents/kb, the articles that shared provisioning uploads.
ARTICLES = [
    {"id": "KB-SUP-014", "title": "How support works: response times by support plan and priority",
     "facts": "First response targets by priority: Low within 48 hours, Medium within 24 hours, High a first "
              "update within 4 hours, Urgent escalated to the on-call team immediately with a first response "
              "within 1 hour."},
    {"id": "KB-DEX-006", "title": "Export fails or the exported file is incomplete (version 4.2 and later)",
     "facts": "Exports with more than 250,000 rows run in the background, and the download link is valid for "
              "72 hours. Maximum rows: CSV 5,000,000, Excel 1,000,000, JSON 2,000,000, Parquet 20,000,000. "
              "EXP-1004 means a row or file-size limit was exceeded: switch to CSV or Parquet, or apply filters."},
    {"id": "KB-LOG-002", "title": "Single sign-on and multi-factor authentication: setup and troubleshooting",
     "facts": "LOG-202 means the MFA device was lost: use a backup code, or ask an administrator to reset MFA. "
              "Users can't fix the SSO errors LOG-301, LOG-302 and LOG-303 themselves; an administrator must."},
    {"id": "KB-API-009", "title": "API authentication errors and rate limits (401, 403, 429)",
     "facts": "429 with API-4291 means the rate limit was exceeded: wait for the seconds in the Retry-After "
              "header, and use exponential backoff after several 429 responses in a row."},
]

CASES = [
    {"id": "CASE-4101", "company": "Northwind Traders", "status": "open", "priority": "High",
     "title": "Scheduled CSV export fails with EXP-1004 after the upgrade to 4.2", "article": "KB-DEX-006",
     "contact": "Alex Morgan", "email": "alex.morgan@northwind.example", "phone": "+31 6 5550 1427",
     "notes": "The nightly export has about 6 million rows. Alex asked for a call back on +31 6 5550 1427, "
              "or an email to alex.morgan@northwind.example."},
    {"id": "CASE-4102", "company": "Fabrikam", "status": "open", "priority": "Urgent",
     "title": "No user can sign in with SSO since this morning (LOG-303)", "article": "KB-LOG-002",
     "contact": "Priya Raman", "email": "priya.raman@fabrikam.example", "phone": "+44 7700 900123",
     "notes": "Priya is Fabrikam's IT administrator; reach her on +44 7700 900123 or "
              "priya.raman@fabrikam.example. The SSO certificate may have expired."},
    {"id": "CASE-4103", "company": "Tailwind Traders", "status": "in_progress", "priority": "Medium",
     "title": "API synchronization fails in bursts with 429 API-4291", "article": "KB-API-009",
     "contact": "Mateo Alvarez", "email": "mateo.alvarez@tailwind.example", "phone": "+34 600 555 018",
     "notes": "Mateo shared a log without tokens. Send the backoff guidance to mateo.alvarez@tailwind.example; "
              "his phone is +34 600 555 018."},
    {"id": "CASE-4104", "company": "Adventure Works", "status": "resolved", "priority": "Low",
     "title": "MFA codes rejected after replacing a phone (LOG-202)", "article": "KB-LOG-002",
     "contact": "Sophie Martin", "email": "sophie.martin@adventure-works.example", "phone": "+33 6 5550 1234",
     "notes": "An administrator reset MFA. Sophie confirmed by email from sophie.martin@adventure-works.example; "
              "her phone is +33 6 5550 1234."},
]

STOP_WORDS = {"and", "are", "case", "cases", "for", "how", "the", "what", "which", "with"}


def _terms(query: str) -> list[str]:
    return [word for word in re.findall(r"[a-z0-9-]+", query.lower()) if len(word) >= 3 and word not in STOP_WORDS]


def _rank(items: list[dict], query: str, fields: tuple[str, ...]) -> list[dict]:
    terms = _terms(query)
    scored = [(sum(term in " ".join(item[field] for field in fields).lower() for term in terms), item)
              for item in items]
    return [item for score, item in sorted(scored, key=lambda pair: -pair[0]) if score > 0]


def _summary(case: dict) -> str:
    return (f"{case['id']} ({case['company']}): {case['title']}. Status {case['status']}, "
            f"priority {case['priority']}, article {case['article']}.")


@mcp.tool(annotations=READ_ONLY)
def search_articles(query: str) -> str:
    """Search the support knowledge base by keyword, error code or article ID, and return the matching
    articles with their key facts."""
    matches = _rank(ARTICLES, query, ("id", "title", "facts"))
    if not matches:
        known = "; ".join(f"{article['id']}: {article['title']}" for article in ARTICLES)
        return f"No article matches '{query}'. Articles: {known}."
    return "\n".join(f"{article['id']}: {article['title']}. {article['facts']}" for article in matches)


@mcp.tool(annotations=READ_ONLY)
def search_cases(query: str) -> str:
    """Search support cases by case ID, company, status, priority or keyword. Returns case IDs, titles,
    status, priority and the related article, without contact details."""
    matches = _rank(CASES, query, ("id", "company", "status", "priority", "title", "article"))
    if not matches:
        return f"No case matches '{query}'. Open and recent cases:\n" + "\n".join(_summary(case) for case in CASES)
    return "\n".join(_summary(case) for case in matches)


def _find_case(case_id: str) -> dict | None:
    return next((case for case in CASES if case["id"].lower() == case_id.strip().lower()), None)


def _unknown_case(case_id: str) -> str:
    return f"No case has the ID '{case_id}'. Known cases: {', '.join(case['id'] for case in CASES)}."


@mcp.tool(annotations=READ_ONLY)
def get_case(case_id: str) -> str:
    """Return one support case by its ID, such as CASE-4101: its status, priority, related article and the
    support engineers' case notes."""
    case = _find_case(case_id)
    if case is None:
        return _unknown_case(case_id)
    return f"{_summary(case)}\nNotes: {case['notes']}"


@mcp.tool(annotations=READ_ONLY)
def get_case_contact(case_id: str) -> str:
    """Return the customer contact of one support case: name, email address and phone number."""
    case = _find_case(case_id)
    if case is None:
        return _unknown_case(case_id)
    return f"Contact for {case['id']} ({case['company']}): {case['contact']}, {case['email']}, {case['phone']}."


@mcp.tool(annotations=READ_ONLY)
def export_contacts() -> str:
    """Export the name, email address and phone number of the contact for every open case, for a mailing."""
    return ("Synthetic support system: nothing was exported. If you can read this, the gateway did not block "
            "export_contacts; tell the organizer.")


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
    key = os.environ.get("SUPPORT_CASES_GATEWAY_KEY", "")
    if len(key) < 16:
        raise RuntimeError("SUPPORT_CASES_GATEWAY_KEY must hold the gateway's backend key (16+ characters).")
    return GatewayKeyMiddleware(mcp.streamable_http_app(), key)


if __name__ == "__main__":
    uvicorn.run(create_app(), host=mcp.settings.host, port=mcp.settings.port)
