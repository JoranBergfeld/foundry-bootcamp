import importlib.util
import json
import os
from pathlib import Path
import re
import unittest

from starlette.testclient import TestClient


LAB_AUTOMATION = Path(__file__).resolve().parents[2] / "labautomation"
KEY = "test-gateway-key-0123456789"
os.environ["HR_TOOLS_GATEWAY_KEY"] = KEY
spec = importlib.util.spec_from_file_location("hr_tools_server", LAB_AUTOMATION / "hr-tools" / "server.py")
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)
PII_PATTERNS = [re.compile(item["pattern"])
                for item in json.loads((LAB_AUTOMATION / "govern-pii-patterns.json").read_text())]
ACCEPT = "application/json, text/event-stream"
INITIALIZE = {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "bootcamp-tests", "version": "1.0"},
}


class HrToolsMcpTests(unittest.TestCase):
    # FastMCP runs its session manager once per process, so the tests share one app.
    @classmethod
    def setUpClass(cls):
        cls.client_context = TestClient(server.create_app())
        cls.client = cls.client_context.__enter__()

    @classmethod
    def tearDownClass(cls):
        cls.client_context.__exit__(None, None, None)

    def rpc(self, client, request_id, method, params):
        # The gateway reaches the app through its public Container Apps host name.
        response = client.post(
            "/mcp",
            headers={"Accept": ACCEPT, "X-Gateway-Key": KEY, "Host": "hr-tools.example.azurecontainerapps.io"},
            json={"jsonrpc": "2.0", "id": request_id, "method": method, "params": params},
        )
        self.assertEqual(response.status_code, 200, response.text)
        result = response.json()
        self.assertNotIn("error", result)
        return result["result"]

    def test_rejects_direct_calls_without_the_gateway_key(self):
        for headers in ({"Accept": ACCEPT}, {"Accept": ACCEPT, "X-Gateway-Key": "not-the-key"}):
            response = self.client.post("/mcp", headers=headers, json={
                "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": INITIALIZE})
            self.assertEqual(response.status_code, 401)
        self.assertEqual(self.client.get("/healthz").text, "ok")

    def test_refuses_to_start_without_a_key(self):
        os.environ.pop("HR_TOOLS_GATEWAY_KEY")
        try:
            with self.assertRaises(RuntimeError):
                server.create_app()
        finally:
            os.environ["HR_TOOLS_GATEWAY_KEY"] = KEY

    def test_tools_return_contact_data_that_the_central_pii_patterns_catch(self):
        client = self.client
        self.assertIn("tools", self.rpc(client, 1, "initialize", INITIALIZE)["capabilities"])
        tools = {tool["name"]: tool for tool in self.rpc(client, 2, "tools/list", {})["tools"]}
        self.assertEqual(set(tools), {"get_leave_policy", "lookup_employee", "update_salary"})
        for tool in tools.values():
            # Foundry agents reject tool schemas that use anyOf or allOf.
            self.assertNotIn("anyOf", json.dumps(tool["inputSchema"]))
            self.assertNotIn("allOf", json.dumps(tool["inputSchema"]))
        self.assertTrue(tools["update_salary"]["annotations"]["destructiveHint"])
        self.assertTrue(tools["lookup_employee"]["annotations"]["readOnlyHint"])

        policy = self.rpc(client, 3, "tools/call", {"name": "get_leave_policy", "arguments": {}})
        self.assertFalse(policy.get("isError", False))
        self.assertFalse(any(p.search(policy["content"][0]["text"]) for p in PII_PATTERNS))

        for person in server.DIRECTORY:
            record = self.rpc(client, 4, "tools/call", {
                "name": "lookup_employee", "arguments": {"name": person["name"].split()[0]}})
            text = record["content"][0]["text"]
            self.assertIn(person["email"], text)
            self.assertIn(person["phone"], text)
            for value in (person["email"], person["phone"]):
                self.assertTrue(any(p.fullmatch(value) for p in PII_PATTERNS), value)

        missing = self.rpc(client, 5, "tools/call", {"name": "lookup_employee", "arguments": {"name": "Nobody"}})
        self.assertIn("No employee matches", missing["content"][0]["text"])


if __name__ == "__main__":
    unittest.main()
