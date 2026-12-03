import asyncio
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

import httpx2 as httpx
from openai import APITimeoutError, OpenAI

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "labs" / "05-integrate" / "demo-app"))
from app import new_session
from foundry import CALLERS, Foundry

ENDPOINT = "https://example.services.ai.azure.com/api/projects/lab5"


class DemoAgentTests(unittest.TestCase):
    def setUp(self):
        self.requests = []
        self.conversation_count = 0
        self.output = [
            {
                "type": "message",
                "id": "msg-1",
                "role": "assistant",
                "status": "completed",
                "content": [{"type": "output_text", "text": "Stored resolution found.", "annotations": []}],
            }
        ]
        self.openai = OpenAI(
            api_key="unit-test",
            base_url=f"{ENDPOINT}/openai/v1",
            http_client=httpx.Client(transport=httpx.MockTransport(self.respond)),
        )
        self.addCleanup(self.openai.close)
        self.project = Mock()
        self.project.get_openai_client.return_value = self.openai
        self.project.agents.create_session.side_effect = lambda *args, **kwargs: Mock(
            agent_session_id=f"sandbox-{self.project.agents.create_session.call_count}"
        )
        with patch("foundry.AIProjectClient", return_value=self.project), patch("foundry.AzureCliCredential"):
            self.foundry = Foundry(
                {
                    "AZURE_AI_PROJECT_ENDPOINT": ENDPOINT,
                    "AGENT_LAB5_SUPPORT_AGENT_HOSTED_NAME": "custom-hosted",
                    "AGENT_LAB5_SUPPORT_AGENT_HOSTED_VERSION": "7",
                }
            )
        self.addCleanup(self.foundry.close)
        self.caller = next(iter(CALLERS))

    def respond(self, request):
        self.requests.append(request)
        if request.url.path.endswith("/conversations"):
            self.conversation_count += 1
            return httpx.Response(200, json={"id": f"conv-{self.conversation_count}", "object": "conversation"})
        if request.url.path.endswith("/responses"):
            return httpx.Response(
                200, json={"id": "resp-1", "object": "response", "status": "completed", "output": self.output}
            )
        self.fail(f"Unexpected request: {request.method} {request.url}")

    def test_routes_all_three_agents_without_changing_existing_protocols(self):
        for agent in ("support", "copilot", "hosted"):
            with self.subTest(agent=agent):
                result = self.foundry.ask({}, self.caller, agent, "Read history; do not change any records.")
                conversation, response = self.requests[-2:]
                target = self.foundry.agents[agent]
                base = (
                    f"{ENDPOINT}/openai/v1"
                    if agent == "support"
                    else f"{ENDPOINT}/agents/{target['name']}/endpoint/protocols/openai"
                )
                self.assertEqual(str(conversation.url).split("?")[0], f"{base}/conversations")
                self.assertEqual(str(response.url).split("?")[0], f"{base}/responses")
                self.assertEqual(conversation.method, "POST")
                self.assertEqual(response.method, "POST")
                self.assertEqual(result["agent"], target)
                self.assertEqual(result["text"], "Stored resolution found.")
                body = json.loads(response.content)
                self.assertEqual(body["conversation"], f"conv-{self.conversation_count}")
                self.assertIn("No create, update or delete is approved.", body["input"])
                self.assertEqual("max_tool_calls" in body, agent == "support")
                self.assertEqual("max_output_tokens" in body, agent == "support")
                if agent == "hosted":
                    self.assertEqual(body["agent_session_id"], "sandbox-1")
                    self.assertNotIn("agent_reference", body)
                else:
                    self.assertEqual(body["agent_reference"], {"type": "agent_reference", **target})
                if agent != "support":
                    self.assertEqual(response.url.params["api-version"], "v1")
                self.assertEqual(
                    response.headers.get("Foundry-Features"),
                    "MicrosoftCopilot=V1Preview" if agent == "copilot" else None,
                )
        args, kwargs = self.project.agents.create_session.call_args
        self.assertEqual(args, ("custom-hosted",))
        self.assertEqual(kwargs["version_indicator"].as_dict(), {"type": "version_ref", "agent_version": "7"})

    def test_hosted_followup_reuses_pinned_session_and_conversation(self):
        state = {}
        self.foundry.ask(state, self.caller, "hosted", "Read my support history.")
        self.foundry.ask(state, self.caller, "hosted", "Read the resolution for that call.")
        self.assertEqual(self.project.agents.create_session.call_count, 1)
        self.assertEqual(self.conversation_count, 1)
        bodies = [json.loads(r.content) for r in self.requests if r.url.path.endswith("/responses")]
        self.assertEqual([body["conversation"] for body in bodies], ["conv-1", "conv-1"])
        self.assertEqual([body["agent_session_id"] for body in bodies], ["sandbox-1", "sandbox-1"])

    def test_switching_caller_agent_or_version_isolates_hosted_state(self):
        state = {}
        other_caller = next(caller for caller in CALLERS if caller != self.caller)
        for caller, agent in (
            (self.caller, "hosted"),
            (other_caller, "hosted"),
            (other_caller, "support"),
            (other_caller, "hosted"),
        ):
            self.foundry.ask(state, caller, agent, "Read history.")
        self.foundry.agents["hosted"]["version"] = "8"
        self.foundry.ask(state, other_caller, "hosted", "Read history.")
        self.assertEqual(self.conversation_count, 5)
        self.assertEqual(self.project.agents.create_session.call_count, 4)
        bodies = [json.loads(r.content) for r in self.requests if r.url.path.endswith("/responses")]
        self.assertEqual(
            [body.get("agent_session_id") for body in bodies],
            ["sandbox-1", "sandbox-2", None, "sandbox-3", "sandbox-4"],
        )
        self.assertEqual(self.project.agents.create_session.call_args.kwargs["version_indicator"].agent_version, "8")

    def test_hosted_approval_is_visible_but_never_approved(self):
        self.output = [
            {
                "type": "mcp_approval_request",
                "id": "approval-1",
                "name": "update_support_call",
                "server_label": "support-calls",
                "arguments": '{"call_id":"CALL-1002"}',
            }
        ]
        result = self.foundry.ask({}, self.caller, "hosted", "Read CALL-1002.")
        self.assertTrue(result["approval_required"])
        self.assertEqual(result["tools"], self.output)
        self.assertEqual(len(self.requests), 2)
        self.assertNotIn("mcp_approval_response", self.requests[-1].content.decode())

    def test_hosted_timeout_clears_state_without_replaying_request(self):
        state = {}
        with patch.object(
            self.foundry.clients["hosted"].responses, "create", side_effect=APITimeoutError(request=Mock())
        ) as create:
            with self.assertRaises(APITimeoutError):
                self.foundry.ask(state, self.caller, "hosted", "Read history.")
        self.assertEqual(state, {})
        create.assert_called_once()

    def test_browser_session_exposes_hosted_name_and_saved_version(self):
        request = Mock(
            host="localhost:8080",
            cookies={},
            app={"sessions": {}, "foundry": self.foundry, "auth_mode": "local"},
        )
        response = asyncio.run(new_session(request))
        agents = json.loads(response.text)["agents"]
        hosted = next(agent for agent in agents if agent["id"] == "hosted")
        self.assertEqual(hosted["name"], "custom-hosted")
        self.assertEqual(hosted["version"], "7")
        self.assertIn("Hosted", hosted["label"])


if __name__ == "__main__":
    unittest.main()
