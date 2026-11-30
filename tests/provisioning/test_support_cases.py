import importlib.util
import json
import os
from pathlib import Path
import re
import unittest

from starlette.testclient import TestClient


LAB_AUTOMATION = Path(__file__).resolve().parents[2] / "labautomation"
KEY = "test-gateway-key-0123456789"
os.environ["SUPPORT_CASES_GATEWAY_KEY"] = KEY
spec = importlib.util.spec_from_file_location("support_cases_server", LAB_AUTOMATION / "support-cases" / "server.py")
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)
PII_PATTERNS = [re.compile(item["pattern"])
                for item in json.loads((LAB_AUTOMATION / "govern-pii.json").read_text())["patterns"]]
ACCEPT = "application/json, text/event-stream"
INITIALIZE = {
    "protocolVersion": "2025-06-18",
    "capabilities": {},
    "clientInfo": {"name": "bootcamp-tests", "version": "1.0"},
}


class SupportCasesMcpTests(unittest.TestCase):
    # FastMCP runs its session manager once per process, so the tests share one app.
    @classmethod
    def setUpClass(cls):
        cls.client_context = TestClient(server.create_app())
        cls.client = cls.client_context.__enter__()
        cls.next_id = 0

    @classmethod
    def tearDownClass(cls):
        cls.client_context.__exit__(None, None, None)

    def rpc(self, method, params):
        # The gateway reaches the app through its public Container Apps host name.
        type(self).next_id += 1
        response = self.client.post(
            "/mcp",
            headers={"Accept": ACCEPT, "X-Gateway-Key": KEY, "Host": "support-cases.example.azurecontainerapps.io"},
            json={"jsonrpc": "2.0", "id": self.next_id, "method": method, "params": params},
        )
        self.assertEqual(response.status_code, 200, response.text)
        result = response.json()
        self.assertNotIn("error", result)
        return result["result"]

    def call(self, name, arguments):
        result = self.rpc("tools/call", {"name": name, "arguments": arguments})
        self.assertFalse(result.get("isError", False), result)
        return result["content"][0]["text"]

    def has_pii(self, text):
        return any(pattern.search(text) for pattern in PII_PATTERNS)

    def test_rejects_direct_calls_without_the_gateway_key(self):
        for headers in ({"Accept": ACCEPT}, {"Accept": ACCEPT, "X-Gateway-Key": "not-the-key"}):
            response = self.client.post("/mcp", headers=headers, json={
                "jsonrpc": "2.0", "id": 1, "method": "initialize", "params": INITIALIZE})
            self.assertEqual(response.status_code, 401)
        self.assertEqual(self.client.get("/healthz").text, "ok")

    def test_refuses_to_start_without_a_key(self):
        os.environ.pop("SUPPORT_CASES_GATEWAY_KEY")
        try:
            with self.assertRaises(RuntimeError):
                server.create_app()
        finally:
            os.environ["SUPPORT_CASES_GATEWAY_KEY"] = KEY

    def test_offers_only_read_only_tools_with_schemas_foundry_accepts(self):
        self.assertIn("tools", self.rpc("initialize", INITIALIZE)["capabilities"])
        tools = {tool["name"]: tool for tool in self.rpc("tools/list", {})["tools"]}
        # The gateway's block lists in govern-catalog.json name these tools with the 'support_' namespace.
        self.assertEqual(set(tools), {"search_articles", "search_cases", "get_case", "get_case_contact", "export_contacts"})
        catalog = json.loads((LAB_AUTOMATION / "govern-catalog.json").read_text())
        blocked = {name for server in catalog["toolServers"] if server["backend"] == "support-cases"
                   for name in server["blockList"]}
        self.assertEqual(blocked, {"support_" + name for name in ("get_case_contact", "export_contacts")})
        for tool in tools.values():
            # Foundry agents reject tool schemas that use anyOf or allOf.
            self.assertNotIn("anyOf", json.dumps(tool["inputSchema"]))
            self.assertNotIn("allOf", json.dumps(tool["inputSchema"]))
            self.assertTrue(tool["annotations"]["readOnlyHint"], tool["name"])
            self.assertFalse(tool["annotations"]["destructiveHint"], tool["name"])

    def test_answers_from_the_knowledge_base_and_case_list_without_contact_details(self):
        answer = self.call("search_articles", {"query": "What is the first response target for an urgent ticket?"})
        self.assertTrue(answer.startswith("KB-SUP-014"), answer)
        self.assertIn("within 1 hour", answer)
        export = self.call("search_articles", {"query": "export fails with EXP-1004"})
        self.assertTrue(export.startswith("KB-DEX-006"), export)
        self.assertIn("No article matches", self.call("search_articles", {"query": "zzz"}))

        open_cases = self.call("search_cases", {"query": "open"})
        self.assertEqual(re.findall(r"CASE-\d+", open_cases), ["CASE-4101", "CASE-4102"])
        everything = self.call("search_cases", {"query": "nothing-matches-this"})
        self.assertEqual(len(re.findall(r"^CASE-\d+", everything, re.MULTILINE)), len(server.CASES))
        for text in (answer, export, open_cases, everything):
            self.assertFalse(self.has_pii(text), text)

    def test_contact_details_come_from_the_contact_lookup_and_from_free_text_case_notes(self):
        for case in server.CASES:
            contact = self.call("get_case_contact", {"case_id": case["id"].lower()})
            for value in (case["email"], case["phone"]):
                self.assertIn(value, contact)
                self.assertTrue(any(pattern.fullmatch(value) for pattern in PII_PATTERNS), value)
            # Case details have no contact fields, but engineers paste contact details into the notes, as in real
            # case notes: production blocks the contact lookup, and the production guardrail catches the rest.
            record = self.call("get_case", {"case_id": case["id"]})
            self.assertNotIn("Contact for", record)
            self.assertIn(case["notes"], record)
            self.assertTrue(self.has_pii(record), case["id"])
        for tool in ("get_case", "get_case_contact"):
            self.assertIn("No case has the ID", self.call(tool, {"case_id": "CASE-0000"}))

    def test_bulk_contact_export_exposes_nothing_if_the_gateway_fails_to_block_it(self):
        text = self.call("export_contacts", {})
        self.assertIn("did not block export_contacts", text)
        self.assertFalse(self.has_pii(text), text)


if __name__ == "__main__":
    unittest.main()
