import asyncio
import importlib.util
import json
import sys
import unittest
from pathlib import Path
from time import time
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

import httpx
from azure.ai.agentserver.responses import InMemoryResponseProvider, ResponsesAgentServerHost
from azure.core.credentials import AccessToken
from azure.identity.aio import get_bearer_token_provider
from copilot.session_events import (
    AssistantMessageData,
    AssistantMessageDeltaData,
    AssistantTurnRetryData,
    AssistantUsageData,
)

ROOT = Path(__file__).resolve().parents[2]
AGENT = ROOT / "labautomation" / "lab5" / "hosted-agent"
sys.path.insert(0, str(AGENT))
from toolbox import Approvals, Toolbox  # noqa: E402

spec = importlib.util.spec_from_file_location("hosted_support_agent", AGENT / "main.py")
main = importlib.util.module_from_spec(spec)
spec.loader.exec_module(main)


class ApprovalTests(unittest.IsolatedAsyncioTestCase):
    async def test_proposal_never_executes_and_approval_uses_original_arguments_once(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock(return_value={"isError": False}))
        arguments = {"customer_id": "DEMO", "title": "Original"}
        proposal = approvals.propose("support-calls___create_call", arguments)["approval_required"]
        arguments["title"] = "Changed"
        toolbox.call.assert_not_called()
        await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        toolbox.call.assert_awaited_once_with(
            "support-calls___create_call", {"customer_id": "DEMO", "title": "Original"}, None
        )
        with self.assertRaises(ValueError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)

    async def test_denial_foreign_id_and_non_boolean_cannot_execute(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock())
        proposal = approvals.propose("support-calls___delete_call", {"call_id": "DEMO"})["approval_required"]
        for decision in (
            {"id": "other-session", "approve": True},
            {"id": proposal["id"], "approve": "true"},
            {"id": proposal["id"], "approve": True, "arguments": {}},
        ):
            with self.assertRaises(ValueError):
                await approvals.resolve(decision, toolbox)
        await approvals.resolve({"id": proposal["id"], "approve": False}, toolbox)
        toolbox.call.assert_not_called()

    async def test_ambiguous_write_failure_is_not_replayed(self):
        approvals, toolbox = Approvals(), SimpleNamespace(call=AsyncMock(side_effect=TimeoutError))
        proposal = approvals.propose("support-calls___update_call", {})["approval_required"]
        with self.assertRaises(TimeoutError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        self.assertIsNone(approvals.pending)
        with self.assertRaises(ValueError):
            await approvals.resolve({"id": proposal["id"], "approve": True}, toolbox)
        toolbox.call.assert_awaited_once()


class HostedAgentTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.env = patch.dict("os.environ", {"TOOLBOX_ENDPOINT": "https://example.test/mcp"})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.desk = main.ServiceDesk()

    async def test_sdk_write_tool_only_proposes_while_read_preserves_tool_errors(self):
        self.desk.toolbox.call = AsyncMock(return_value={"isError": True, "content": []})
        write = self.desk.wrap_tool({"name": "support-calls___create_call", "inputSchema": {"type": "object"}})
        result = await write.handler(SimpleNamespace(arguments={"title": "Demo"}))
        self.assertFalse(json.loads(result.text_result_for_llm)["executed"])
        self.desk.toolbox.call.assert_not_called()
        read = self.desk.wrap_tool({"name": "support-calls___get_call", "inputSchema": {"type": "object"}})
        self.assertEqual((await read.handler(SimpleNamespace(arguments={}))).result_type, "failure")

    async def test_missing_tool_fails_before_sdk_or_model_call(self):
        self.desk.toolbox.list_tools = AsyncMock(return_value=[])
        with patch.object(main.client, "create_session", new_callable=AsyncMock) as create:
            with self.assertRaisesRegex(RuntimeError, "missing required"):
                await self.desk.connect()
            create.assert_not_called()

    def test_only_packaged_skill_reads_are_permitted(self):
        for path, managed, expected in (
            (main.SKILLS / "servicedesk-triage" / "SKILL.md", False, "approve-once"),
            (main.SKILLS / ".." / "agents" / "support-agent.json", False, "reject"),
            (main.SKILLS / "servicedesk-triage" / "SKILL.md", True, "reject"),
        ):
            request = SimpleNamespace(kind="read", managed_approval_required=managed, path=str(path))
            self.assertEqual(main.allow_skill_read(request, {}).to_dict()["kind"], expected)

    async def test_tool_discovery_follows_all_pages(self):
        toolbox = Toolbox("https://example.test/mcp", None, None)
        toolbox.initialize = AsyncMock()
        toolbox.rpc = AsyncMock(
            side_effect=[
                {"tools": [{"name": "first"}], "nextCursor": "next"},
                {"tools": [{"name": "second"}]},
            ]
        )
        self.assertEqual(await toolbox.list_tools(), [{"name": "first"}, {"name": "second"}])
        toolbox.rpc.assert_awaited_with("tools/list", {"cursor": "next"}, None)

    async def test_sdk_streaming_forwards_messages_and_logs_usage_without_content(self):
        handlers, forwarded = [], []
        unsubscribe = Mock()
        self.desk.connect = AsyncMock()

        async def send(prompt, timeout, request_headers):
            for data in (
                AssistantMessageDeltaData(message_id="answer", delta_content="Private answer"),
                AssistantUsageData(model="chat", input_tokens=100, output_tokens=2, cache_read_tokens=50),
                AssistantTurnRetryData(turn_id="turn", model="chat", reason="429 private error body"),
                AssistantMessageData(message_id="answer", content="Private answer"),
            ):
                handlers[0](SimpleNamespace(data=data))
            return SimpleNamespace(data=AssistantMessageData(message_id="answer", content="Private answer"))

        self.desk.session = SimpleNamespace(
            on=Mock(side_effect=lambda handler: handlers.append(handler) or unsubscribe),
            send_and_wait=AsyncMock(side_effect=send),
        )
        with self.assertLogs(main.logger, level="INFO") as logs:
            result = await self.desk.reply({"input": "Private question"}, forwarded.append)
        self.assertEqual(len(forwarded), 2)
        self.assertEqual(result["message"].content, "Private answer")
        self.assertIn("input_tokens=100 output_tokens=2 cached_tokens=50", "\n".join(logs.output))
        self.assertIn("model_retry model=chat rate_limited=True", "\n".join(logs.output))
        self.assertIn("first_text duration_ms=", "\n".join(logs.output))
        self.assertNotIn("Private", "\n".join(logs.output))
        self.assertNotIn("private error", "\n".join(logs.output))
        unsubscribe.assert_called_once()

    async def test_turn_headers_reach_model_and_read_tools_without_reusing_previous_caller(self):
        self.desk.connect = AsyncMock()
        self.desk.toolbox.call = AsyncMock(return_value={"content": []})
        read = self.desk.wrap_tool({"name": "support-calls___get_call", "inputSchema": {"type": "object"}})

        async def send(prompt, timeout, request_headers):
            await read.handler(SimpleNamespace(arguments={"call_id": "DEMO"}))

        self.desk.session = SimpleNamespace(on=Mock(return_value=Mock()), send_and_wait=AsyncMock(side_effect=send))
        turns = [{"x-agent-foundry-call-id": "first"}, {"x-agent-foundry-call-id": "second"}, {}]
        for headers in turns:
            await self.desk.reply({"input": "Read"}, Mock(), platform_headers=headers)
            self.assertEqual(self.desk.turn_headers, {})
        self.assertEqual(
            [call.kwargs["request_headers"] for call in self.desk.session.send_and_wait.await_args_list], turns
        )
        self.assertEqual([call.args[2] for call in self.desk.toolbox.call.await_args_list], turns)

    async def test_model_timeout_and_cancellation_abort_sdk_and_remove_listener(self):
        self.desk.connect = AsyncMock()
        for error in (TimeoutError, asyncio.CancelledError):
            with self.subTest(error=error):
                unsubscribe = Mock()
                self.desk.session = SimpleNamespace(
                    on=Mock(return_value=unsubscribe), send_and_wait=AsyncMock(side_effect=error), abort=AsyncMock()
                )
                with self.assertRaises(error):
                    await self.desk.reply({"input": "Wait"}, Mock())
                self.desk.session.abort.assert_awaited_once()
                unsubscribe.assert_called_once()

    async def test_connect_enables_sdk_streaming_and_shares_model_and_tool_token_provider(self):
        self.desk.turn_headers = {"x-agent-foundry-call-id": "discovery"}
        self.desk.toolbox.list_tools = AsyncMock(
            return_value=[
                {"name": name, "inputSchema": {"type": "object"}} for name in self.desk.reads | self.desk.writes
            ]
        )
        with (
            patch.dict(
                "os.environ",
                {
                    "AZURE_AI_PROJECT_ENDPOINT": "https://example.test/project",
                    "AZURE_AI_MODEL_DEPLOYMENT_NAME": "chat",
                    "SUPPORT_GUARDRAIL_NAME": "guardrail",
                },
            ),
            patch.object(main.client, "start", new_callable=AsyncMock),
            patch.object(main.client, "create_session", new_callable=AsyncMock) as create,
        ):
            await self.desk.connect()
        self.assertTrue(create.call_args.kwargs["streaming"])
        self.desk.toolbox.list_tools.assert_awaited_once_with(self.desk.turn_headers)
        self.assertEqual(create.call_args.kwargs["provider"]["headers"], {"x-policy-id": "guardrail"})
        self.assertIs(create.call_args.kwargs["provider"]["bearer_token_provider"], self.desk.toolbox.bearer_token)
        self.assertIs(self.desk.toolbox.http, main.http)


class ToolboxTransportTests(unittest.IsolatedAsyncioTestCase):
    async def test_stateful_handshake_pagination_and_sse_call_keep_negotiated_headers(self):
        methods = []

        def rpc(request):
            body = json.loads(request.content)
            method = body["method"]
            methods.append(method)
            self.assertEqual(request.headers["Authorization"], "Bearer demo-token")
            self.assertEqual(
                request.headers["x-agent-foundry-call-id"], "follow-up" if method == "tools/call" else "discovery"
            )
            if method == "initialize":
                self.assertEqual(body["params"]["protocolVersion"], "2025-03-26")
                self.assertNotIn("Mcp-Session-Id", request.headers)
                return httpx.Response(
                    200,
                    headers={"Mcp-Session-Id": "session-one"},
                    json={"jsonrpc": "2.0", "id": body["id"], "result": {"protocolVersion": "2025-06-18"}},
                )
            self.assertEqual(request.headers["Mcp-Session-Id"], "session-one")
            self.assertEqual(request.headers["MCP-Protocol-Version"], "2025-06-18")
            if method == "notifications/initialized":
                self.assertNotIn("id", body)
                return httpx.Response(202)
            if method == "tools/list":
                result = (
                    {"tools": [{"name": "second"}]}
                    if body["params"].get("cursor") == "page-two"
                    else {"tools": [{"name": "first"}], "nextCursor": "page-two"}
                )
                return httpx.Response(200, json={"jsonrpc": "2.0", "id": body["id"], "result": result})
            result = {"jsonrpc": "2.0", "id": body["id"], "result": {"content": [], "isError": False}}
            return httpx.Response(
                200,
                headers={"Content-Type": "text/event-stream"},
                text='data: {"jsonrpc":"2.0","method":"notifications/message"}\n\n'
                + "data: "
                + json.dumps(result)
                + "\n\n",
            )

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            toolbox = Toolbox("https://example.test/mcp", AsyncMock(return_value="demo-token"), http)
            tools = await toolbox.list_tools({"x-agent-foundry-call-id": "discovery"})
            self.assertEqual(tools, [{"name": "first"}, {"name": "second"}])
            self.assertFalse(
                (await toolbox.call("support-calls___get_call", {}, {"x-agent-foundry-call-id": "follow-up"}))[
                    "isError"
                ]
            )
            self.assertNotIn("Mcp-Session-Id", http.headers)
            self.assertNotIn("x-agent-foundry-call-id", http.headers)
        self.assertEqual(methods, ["initialize", "notifications/initialized", "tools/list", "tools/list", "tools/call"])

    async def test_concurrent_toolboxes_isolate_sessions_and_callers_on_a_shared_http_client(self):
        async def rpc(request):
            await asyncio.sleep(0)
            body = json.loads(request.content)
            owner = request.url.path.strip("/")
            method = body["method"]
            if method == "initialize":
                self.assertNotIn("Mcp-Session-Id", request.headers)
                return httpx.Response(
                    200,
                    headers={"Mcp-Session-Id": owner},
                    json={"jsonrpc": "2.0", "id": body["id"], "result": {"protocolVersion": "2025-03-26"}},
                )
            self.assertEqual(request.headers["Mcp-Session-Id"], owner)
            self.assertEqual(request.headers["MCP-Protocol-Version"], "2025-03-26")
            if method == "tools/call":
                self.assertNotIn("x-agent-foundry-call-id", request.headers)
            else:
                self.assertEqual(request.headers["x-agent-foundry-call-id"], owner)
            if method == "notifications/initialized":
                return httpx.Response(204)
            return httpx.Response(200, json={"jsonrpc": "2.0", "id": body["id"], "result": {"tools": []}})

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            token = AsyncMock(return_value="demo-token")
            alice, bob = (
                Toolbox("https://example.test/alice", token, http),
                Toolbox("https://example.test/bob", token, http),
            )
            await asyncio.gather(
                alice.list_tools({"x-agent-foundry-call-id": "alice"}),
                bob.list_tools({"x-agent-foundry-call-id": "bob"}),
            )
            await alice.call("read", {})
            self.assertNotIn("Mcp-Session-Id", http.headers)
            self.assertNotIn("MCP-Protocol-Version", http.headers)
            self.assertNotIn("x-agent-foundry-call-id", http.headers)

    async def test_failed_initialization_clears_session_and_never_discovers_tools(self):
        methods = []

        def rpc(request):
            body = json.loads(request.content)
            methods.append(body["method"])
            if body["method"] == "initialize":
                return httpx.Response(
                    200,
                    headers={"Mcp-Session-Id": "failed-session"},
                    json={"jsonrpc": "2.0", "id": body["id"], "result": {"protocolVersion": "2025-03-26"}},
                )
            return httpx.Response(503)

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            toolbox = Toolbox("https://example.test/mcp", AsyncMock(return_value="demo-token"), http)
            with self.assertRaises(httpx.HTTPStatusError):
                await toolbox.list_tools()
            self.assertIsNone(toolbox.protocol_version)
            self.assertIsNone(toolbox.session_id)
        self.assertEqual(methods, ["initialize", "notifications/initialized"])

    async def test_stateless_handshake_and_failed_write_are_not_retried(self):
        methods = []

        def rpc(request):
            body = json.loads(request.content)
            methods.append(body["method"])
            self.assertNotIn("Mcp-Session-Id", request.headers)
            if body["method"] == "initialize":
                return httpx.Response(
                    200,
                    json={"jsonrpc": "2.0", "id": body["id"], "result": {"protocolVersion": "2025-03-26"}},
                )
            self.assertEqual(request.headers["MCP-Protocol-Version"], "2025-03-26")
            return httpx.Response(204 if body["method"] == "notifications/initialized" else 503)

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            toolbox = Toolbox("https://example.test/mcp", AsyncMock(return_value="demo-token"), http)
            with self.assertRaises(httpx.HTTPStatusError):
                await toolbox.call("support-calls___create_call", {"title": "Demo"})
        self.assertEqual(methods, ["initialize", "notifications/initialized", "tools/call"])


class SharedClientTests(unittest.IsolatedAsyncioTestCase):
    async def test_model_and_toolbox_share_cached_token_refresh_and_http_transport(self):
        now = int(time())
        credential = SimpleNamespace(
            get_token=AsyncMock(
                side_effect=[
                    AccessToken("private-token-1", now + 3600),
                    AccessToken("private-token-2", now + 7200),
                ]
            )
        )
        requests = []

        def rpc(request):
            requests.append(request)
            body = json.loads(request.content)
            if body["method"] == "notifications/initialized":
                return httpx.Response(204)
            result = {"protocolVersion": "2025-03-26"} if body["method"] == "initialize" else {"tools": []}
            return httpx.Response(200, json={"jsonrpc": "2.0", "id": body["id"], "result": result})

        async with httpx.AsyncClient(transport=httpx.MockTransport(rpc)) as http:
            toolbox = Toolbox("https://example.test/mcp", main.bearer_token, http)
            with patch.object(
                main, "token_provider", get_bearer_token_provider(credential, "https://ai.azure.com/.default")
            ):
                with self.assertLogs("toolbox", level="INFO") as logs:
                    await asyncio.gather(toolbox.list_tools(), toolbox.list_tools(), main.bearer_token({}))
                credential.get_token.assert_awaited_once()
                self.assertEqual(
                    [request.headers["Authorization"] for request in requests],
                    ["Bearer private-token-1"] * len(requests),
                )
                self.assertNotIn("private-token", "\n".join(logs.output))
                self.assertIn("token_ms=", "\n".join(logs.output))
                with patch("time.time", return_value=now + 3590):
                    self.assertEqual(await main.bearer_token({}), "private-token-2")
                    await toolbox.list_tools()
                self.assertEqual(credential.get_token.await_count, 2)
                self.assertEqual(requests[-1].headers["Authorization"], "Bearer private-token-2")

    async def test_shutdown_preserves_protocol_cleanup_and_closes_shared_clients_even_on_failure(self):
        with (
            patch.object(ResponsesAgentServerHost, "_dispatch_shutdown", new_callable=AsyncMock) as protocol_shutdown,
            patch.object(main.client, "stop", new_callable=AsyncMock, side_effect=RuntimeError("stop failed")) as stop,
            patch.object(main.http, "aclose", new_callable=AsyncMock) as close_http,
            patch.object(main.credential, "close", new_callable=AsyncMock) as close_credential,
        ):
            with self.assertRaisesRegex(RuntimeError, "stop failed"):
                await main.app._dispatch_shutdown()
            protocol_shutdown.assert_awaited_once()
            stop.assert_awaited_once()
            close_http.assert_awaited_once()
            close_credential.assert_awaited_once()


class ResponsesTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.host = ResponsesAgentServerHost(store=InMemoryResponseProvider())
        self.host.response_handler(main.respond)
        self.http = httpx.AsyncClient(transport=httpx.ASGITransport(app=self.host), base_url="http://test")
        self.addAsyncCleanup(self.http.aclose)
        self.state = patch.object(main, "sessions", {})
        self.state.start()
        self.addCleanup(self.state.stop)

    async def test_native_cancellation_stops_the_copilot_turn(self):
        started, stopped = asyncio.Event(), asyncio.Event()

        async def reply(_body, _on_message, _response_id, _platform_headers):
            started.set()
            try:
                await asyncio.Event().wait()
            finally:
                stopped.set()

        with patch.object(main, "ServiceDesk", return_value=SimpleNamespace(reply=reply)):
            response = await self.http.post("/responses", json={"input": "Wait", "background": True})
            self.assertEqual(response.status_code, 200, response.text)
            await asyncio.wait_for(started.wait(), timeout=5)
            cancelled = await self.http.post(f"/responses/{response.json()['id']}/cancel")
            self.assertEqual(cancelled.status_code, 200, cancelled.text)
            await asyncio.wait_for(stopped.wait(), timeout=5)

    async def test_native_json_and_sse_follow_up_share_the_copilot_conversation(self):
        async def reply(_body, on_message, _response_id, _platform_headers):
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="Hel"))
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="lo"))
            message = AssistantMessageData(message_id="answer", content="Hello")
            on_message(message)
            return {"message": message, "approval_required": None, "tools_called": []}

        desk = SimpleNamespace(reply=AsyncMock(side_effect=reply))
        with patch.object(main, "ServiceDesk", return_value=desk) as create:
            first = await self.http.post(
                "/responses",
                headers={"x-agent-foundry-call-id": "opaque/first", "x-agent-user-id": "user-one"},
                json={"input": "Hello"},
            )
            self.assertEqual(first.status_code, 200, first.text)
            response = first.json()
            self.assertEqual(response["status"], "completed", response)
            self.assertEqual(response["output"][0]["content"][0]["text"], "Hello")
            follow_up = await self.http.post(
                "/responses",
                headers={"x-agent-foundry-call-id": "opaque/second", "x-agent-user-id": "user-one"},
                json={
                    "previous_response_id": response["id"],
                    "stream": True,
                    "input": [{"role": "user", "content": [{"type": "input_text", "text": "Again"}]}],
                },
            )
            self.assertEqual(follow_up.status_code, 200, follow_up.text)
            self.assertIn("text/event-stream", follow_up.headers["content-type"])
            self.assertIn("response.completed", follow_up.text)
            create.assert_called_once()
            self.assertEqual(desk.reply.await_args_list[-1].args[0], {"input": "Again"})
            self.assertEqual(desk.reply.await_args_list[0].args[3], {"x-agent-foundry-call-id": "opaque/first"})
            self.assertEqual(desk.reply.await_args_list[1].args[3], {"x-agent-foundry-call-id": "opaque/second"})
            local = await self.http.post(
                "/responses",
                headers={"x-agent-user-id": "user-one"},
                json={"previous_response_id": response["id"], "input": "Without caller header"},
            )
            self.assertEqual(local.json()["status"], "completed", local.text)
            self.assertEqual(desk.reply.await_args_list[-1].args[3], {})

    async def test_text_delta_arrives_before_model_completion_and_is_not_duplicated(self):
        finished = asyncio.Event()
        handlers = []
        desk = SimpleNamespace()

        async def reply(_body, on_message, _response_id, _platform_headers):
            on_message(AssistantMessageDeltaData(message_id="preface", delta_content="Checking."))
            on_message(AssistantMessageData(message_id="preface", content="Checking."))
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="Hel"))
            await finished.wait()
            on_message(AssistantMessageDeltaData(message_id="answer", delta_content="lo"))
            message = AssistantMessageData(message_id="answer", content="Hello")
            on_message(message)
            return {"message": message, "approval_required": None, "tools_called": []}

        desk.reply = reply
        context = SimpleNamespace(
            response_id="resp-streaming",
            conversation_id=None,
            platform_context=SimpleNamespace(user_id_key="user"),
            get_input_items=AsyncMock(return_value=[]),
            get_input_text=AsyncMock(return_value="Hello"),
        )
        with patch.object(main, "ServiceDesk", return_value=desk):
            events = main.respond({"input": "Hello", "stream": True}, context, asyncio.Event())
            try:
                async with asyncio.timeout(5):
                    async for event in events:
                        handlers.append(event)
                        if event["type"] == "response.output_text.delta" and event["delta"] == "Hel":
                            break
                self.assertFalse(finished.is_set())
                finished.set()
                handlers.extend([event async for event in events])
            finally:
                finished.set()
                await events.aclose()
        self.assertEqual(
            [event["delta"] for event in handlers if event["type"] == "response.output_text.delta"],
            ["Checking.", "Hel", "lo"],
        )
        messages = [event["item"] for event in handlers if event["type"] == "response.output_item.done"]
        self.assertEqual([item["content"][0]["text"] for item in messages], ["Checking.", "Hello"])
        self.assertEqual(handlers[-1]["type"], "response.completed")

    async def test_native_approvals_dispatch_exact_arguments_once_and_reject_other_conversations(self):
        for approve in (False, True):
            with (
                self.subTest(approve=approve),
                patch.dict("os.environ", {"TOOLBOX_ENDPOINT": "https://example.test/mcp"}),
            ):
                desk = main.ServiceDesk()
                desk.connect = AsyncMock()
                desk.toolbox.call = AsyncMock(return_value={"content": [{"type": "text", "text": "Created"}]})
                arguments = {"customer_id": "DEMO", "call_id": "demo-call"}

                async def model_reply(prompt, timeout, request_headers):
                    if prompt == "Create demo":
                        desk.approvals.propose("support-calls___create_call", arguments)
                    return SimpleNamespace(
                        data=AssistantMessageData(
                            message_id="answer", content="Await approval" if desk.approvals.pending else "Done"
                        )
                    )

                desk.session = SimpleNamespace(
                    on=Mock(return_value=Mock()), send_and_wait=AsyncMock(side_effect=model_reply)
                )
                with patch.object(main, "ServiceDesk", return_value=desk):
                    first = await self.http.post(
                        "/responses", headers={"x-agent-foundry-call-id": "proposal"}, json={"input": "Create demo"}
                    )
                    response = first.json()
                    self.assertEqual(response["status"], "completed", response)
                    approval = next(item for item in response["output"] if item["type"] == "mcp_approval_request")
                    self.assertEqual(json.loads(approval["arguments"]), arguments)
                    desk.toolbox.call.assert_not_called()
                    item = {"type": "mcp_approval_response", "approval_request_id": approval["id"], "approve": approve}
                    foreign = await self.http.post("/responses", json={"input": [item]})
                    self.assertEqual(foreign.json()["status"], "failed", foreign.text)
                    desk.toolbox.call.assert_not_called()
                    decision = {"previous_response_id": response["id"], "input": [item]}
                    resolved = await self.http.post(
                        "/responses", headers={"x-agent-foundry-call-id": "decision"}, json=decision
                    )
                    self.assertEqual(resolved.json()["status"], "completed", resolved.text)
                    if approve:
                        desk.toolbox.call.assert_awaited_once_with(
                            "support-calls___create_call", arguments, {"x-agent-foundry-call-id": "decision"}
                        )
                        call = next(item for item in resolved.json()["output"] if item["type"] == "mcp_call")
                        self.assertEqual(json.loads(call["arguments"]), arguments)
                    else:
                        desk.toolbox.call.assert_not_called()
                    replay = await self.http.post("/responses", json=decision)
                    self.assertEqual(replay.json()["status"], "failed", replay.text)
                    self.assertEqual(desk.toolbox.call.await_count, int(approve))


if __name__ == "__main__":
    unittest.main()
