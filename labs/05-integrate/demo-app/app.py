"""A small local web app; the optional M365 adapter uses the same Foundry client."""

import asyncio
import base64
import errno
import json
import logging
import os
import secrets
import socket
import time
from pathlib import Path

from aiohttp import web
from dotenv import load_dotenv
from foundry import CALLERS, LABELS, Foundry, validate_input
from openai import RateLimitError

ROOT = Path(__file__).parent
COOKIE = "support_demo"
logger = logging.getLogger(__name__)


def operator_id(request):
    if request.app["auth_mode"] == "local":
        if request.host.split(":")[0] not in ("127.0.0.1", "localhost"):
            raise web.HTTPForbidden(text="Local demo accepts loopback hosts only.")
        return "local-operator"
    try:
        principal = json.loads(base64.b64decode(request.headers["X-MS-CLIENT-PRINCIPAL"], validate=True))
        claims = {c["typ"]: c["val"] for c in principal["claims"]}
        tenant = claims.get("tid") or claims.get("http://schemas.microsoft.com/identity/claims/tenantid")
        if principal["auth_typ"] != "aad" or tenant != request.app["tenant"]:
            raise ValueError("Wrong tenant")
        return claims.get("oid") or claims["http://schemas.microsoft.com/identity/claims/objectidentifier"]
    except (KeyError, ValueError, TypeError):
        raise web.HTTPUnauthorized(text="Microsoft Entra sign-in required.")


@web.middleware
async def protection(request, handler):
    if request.path.startswith("/api/") and request.path != "/api/messages":
        operator_id(request)
        if request.method == "POST":
            origin = request.headers.get("Origin")
            if origin and origin.removeprefix("https://").removeprefix("http://") != request.host:
                raise web.HTTPForbidden(text="Cross-origin requests are not allowed.")
    response = await handler(request)
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; style-src 'self'; script-src 'self'; frame-ancestors 'none'"
    )
    return response


async def new_session(request):
    sessions = request.app["sessions"]
    now = time.monotonic()
    expired = [key for key, value in sessions.items() if now - value["touched"] > 3600 and not value["lock"].locked()]
    for key in expired:
        del sessions[key]
    old = request.cookies.get(COOKIE)
    if old in sessions and sessions[old]["owner"] == operator_id(request) and not sessions[old]["lock"].locked():
        del sessions[old]
    if len(sessions) >= 128:
        raise web.HTTPServiceUnavailable(text="Demo session limit reached; please try again later.")
    token = secrets.token_urlsafe(32)
    sessions[token] = {"owner": operator_id(request), "state": {}, "lock": asyncio.Lock(), "touched": now}
    response = web.json_response(
        {
            "callers": CALLERS,
            "agents": [
                {"id": key, "label": LABELS[key], **target} for key, target in request.app["foundry"].agents.items()
            ],
            "auth_mode": request.app["auth_mode"],
        }
    )
    response.set_cookie(
        COOKIE, token, httponly=True, samesite="Strict", secure=request.app["auth_mode"] == "entra", path="/"
    )
    return response


async def chat(request):
    session = request.app["sessions"].get(request.cookies.get(COOKIE))
    if not session or session["owner"] != operator_id(request):
        raise web.HTTPUnauthorized(text="Start a new conversation.")
    if time.monotonic() - session["touched"] > 3600:
        raise web.HTTPUnauthorized(text="Session expired; start a new conversation.")
    try:
        body = await request.json()
        message = validate_input(body.get("caller"), body.get("agent"), body.get("message"))
    except (ValueError, AttributeError):
        raise web.HTTPBadRequest(text="Select a demo caller and agent, and enter a question (max. 4000 characters).")
    if session["lock"].locked():
        raise web.HTTPConflict(text="Wait for the current answer.")
    async with session["lock"], request.app["capacity"]:
        session["touched"] = time.monotonic()
        try:
            result = await asyncio.to_thread(
                request.app["foundry"].ask,
                session["state"],
                body["caller"],
                body["agent"],
                message,
            )
            return web.json_response(result)
        except RateLimitError:
            logger.warning("Agent request remains rate-limited after bounded retries.")
            raise web.HTTPTooManyRequests(
                text=(
                    "Foundry is rate-limited. Automatic retries did not complete the request. Wait before trying again."
                ),
            )
        except Exception as error:
            logger.warning("Agent request failed: %s", type(error).__name__)
            raise web.HTTPBadGateway(
                text=(
                    "Foundry request failed. Check Azure sign-in, project permissions and agent configuration. "
                    "Only rate-limit errors are retried automatically."
                )
            )


async def page(request):
    return web.FileResponse(ROOT / "static" / "index.html")


async def health(request):
    return web.json_response({"status": "ok"})


async def policy(request):
    return web.Response(
        text=(
            "Support-call demo for synthetic callers only. Questions and tool data are "
            "sent to the configured Azure Foundry project. The app does not store "
            "conversation logs on disk; Foundry retains conversations according to "
            "the project settings. Do not use real personal data or secrets. "
            "Model use incurs costs. No write actions are approved."
        )
    )


def create_app(foundry=None, auth_mode=None):
    mode = auth_mode or os.environ.get("DEMO_AUTH_MODE", "local")
    if mode not in ("local", "entra"):
        raise ValueError("DEMO_AUTH_MODE must be local or entra.")
    if mode == "entra" and not os.environ.get("AZURE_TENANT_ID"):
        raise ValueError("Cloud mode requires AZURE_TENANT_ID and platform Easy Auth.")
    app = web.Application(middlewares=[protection], client_max_size=16 * 1024)
    app.update(
        foundry=foundry or Foundry(),
        sessions={},
        auth_mode=mode,
        tenant=os.environ.get("AZURE_TENANT_ID"),
        capacity=asyncio.Semaphore(4),
    )
    app.router.add_get("/", page)
    app.router.add_get("/health", health)
    app.router.add_get("/privacy", policy)
    app.router.add_get("/terms", policy)
    app.router.add_post("/api/session", new_session)
    app.router.add_post("/api/chat", chat)
    app.router.add_static("/static", ROOT / "static")
    if os.environ.get("M365_ENABLED", "false").lower() == "true":
        from m365 import attach_m365

        attach_m365(app)

    async def cleanup(application):
        application["foundry"].close()

    app.on_cleanup.append(cleanup)
    return app


def bind_server_socket(host, port, *, allow_fallback):
    if not 1 <= port <= 65535:
        raise ValueError("PORT must be between 1 and 65535.")
    while True:
        try:
            return socket.create_server((host, port))
        except OSError as error:
            if not allow_fallback or error.errno != errno.EADDRINUSE or port == 65535:
                raise
            logger.warning("Port %s is in use; trying %s.", port, port + 1)
            port += 1


if __name__ == "__main__":
    load_dotenv(ROOT.parent / ".env")
    logging.basicConfig(level=logging.INFO)
    app = create_app()
    local = app["auth_mode"] == "local"
    with bind_server_socket(
        "127.0.0.1" if local else "0.0.0.0",
        int(os.environ.get("PORT", "8080")),
        allow_fallback=local,
    ) as server_socket:
        web.run_app(app, sock=server_socket, access_log=None)
