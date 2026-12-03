"""Foundry owns tool credentials and the Code Interpreter sandbox."""

import asyncio
import json
import logging
import uuid
from time import perf_counter

logger = logging.getLogger(__name__)


class Toolbox:
    def __init__(self, endpoint, bearer_token, http):
        self.endpoint = endpoint
        self.bearer_token = bearer_token
        self.http = http
        self.protocol_version = None
        self.session_id = None
        self.initialize_lock = asyncio.Lock()

    async def initialize(self, platform_headers):
        async with self.initialize_lock:
            if self.protocol_version is not None:
                return
            try:
                result = await self.rpc(
                    "initialize",
                    {
                        "protocolVersion": "2025-03-26",
                        "capabilities": {},
                        "clientInfo": {"name": "bootcamp-hosted-support", "version": "1.0"},
                    },
                    platform_headers,
                )
                self.protocol_version = result["protocolVersion"]
                if self.protocol_version not in {"2025-03-26", "2025-06-18", "2025-11-25"}:
                    raise RuntimeError("Toolbox negotiated an unsupported MCP protocol version.")
                await self.rpc("notifications/initialized", None, platform_headers, notification=True)
            except BaseException:
                self.protocol_version, self.session_id = None, None
                raise

    async def rpc(self, method, params, platform_headers=None, *, notification=False):
        started = perf_counter()
        token_ms, response = None, None
        try:
            token = await self.bearer_token()
            token_ms = round((perf_counter() - started) * 1000)
            request_id = None if notification else str(uuid.uuid4())
            headers = {
                **(platform_headers or {}),
                "Authorization": f"Bearer {token}",
                "Accept": "application/json, text/event-stream",
            }
            if self.session_id is not None:
                headers["Mcp-Session-Id"] = self.session_id
            if self.protocol_version is not None:
                headers["MCP-Protocol-Version"] = self.protocol_version
            message = {"jsonrpc": "2.0", "method": method}
            if not notification:
                message["id"] = request_id
            if params is not None:
                message["params"] = params
            response = await self.http.post(
                self.endpoint,
                headers=headers,
                json=message,
            )
        finally:
            logger.info(
                "toolbox_rpc method=%s tool=%s token_ms=%s duration_ms=%d status=%s",
                method,
                (params or {}).get("name", "-"),
                token_ms,
                round((perf_counter() - started) * 1000),
                response.status_code if response is not None else None,
            )
        response.raise_for_status()
        if session_id := response.headers.get("Mcp-Session-Id"):
            self.session_id = session_id
        if notification:
            return None
        if response.headers.get("content-type", "").startswith("text/event-stream"):
            messages = [json.loads(line[5:].strip()) for line in response.text.splitlines() if line.startswith("data:")]
            payload = next(message for message in messages if message.get("id") == request_id)
        else:
            payload = response.json()
        if "error" in payload:
            raise RuntimeError(f"Toolbox RPC failed ({payload['error'].get('code')}).")
        return payload["result"]

    async def list_tools(self, platform_headers=None):
        await self.initialize(platform_headers)
        tools, params, cursors = [], {}, set()
        while True:
            page = await self.rpc("tools/list", params, platform_headers)
            tools.extend(page["tools"])
            cursor = page.get("nextCursor")
            if not cursor:
                return tools
            if cursor in cursors:
                raise RuntimeError("Toolbox pagination did not advance.")
            cursors.add(cursor)
            params = {"cursor": cursor}

    async def call(self, name, arguments, platform_headers=None):
        await self.initialize(platform_headers)
        return await self.rpc("tools/call", {"name": name, "arguments": arguments}, platform_headers)


class Approvals:
    """Only a separate client request can approve the exact proposed write."""

    def __init__(self):
        self.pending = None
        self.new_id = lambda: str(uuid.uuid4())

    def propose(self, name, arguments):
        if self.pending is None:
            self.pending = {"id": self.new_id(), "name": name, "arguments": json.loads(json.dumps(arguments))}
        return {"approval_required": self.pending, "executed": False}

    async def resolve(self, decision, toolbox, platform_headers=None):
        if (
            not isinstance(decision, dict)
            or set(decision) != {"id", "approve"}
            or type(decision["approve"]) is not bool
            or not self.pending
            or decision["id"] != self.pending["id"]
        ):
            raise ValueError("Approval must match a pending proposal in this session.")
        proposal, self.pending = self.pending, None
        if not decision["approve"]:
            return {"name": proposal["name"], "executed": False, "denied": True}
        # Consume before dispatch: an ambiguous network failure must never replay a write.
        result = await toolbox.call(proposal["name"], proposal["arguments"], platform_headers)
        return {"name": proposal["name"], "arguments": proposal["arguments"], "result": result}
