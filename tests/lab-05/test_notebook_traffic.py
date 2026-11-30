import contextlib
import io
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch


class RateLimitError(Exception):
    pass


class NotebookTrafficTests(unittest.TestCase):
    def run_traffic(self, errors=None, creation_error=False, response_errors=None):
        lab_dir = Path(__file__).resolve().parents[2] / "labs" / "05-integrate"
        path = lab_dir / "notebooks" / "00-agent-test-traffic.ipynb"
        notebook = json.loads(path.read_text(encoding="utf-8"))
        source = next("".join(cell["source"]) for cell in notebook["cells"] if cell["id"] == "traffic")
        self.requests = []
        self.conversations = []
        self.sleep = Mock()
        self.namespace = {
            "CASES": [{"id": "H1", "query": "Read history."}, {"id": "A1", "query": "Propose only; no approval."}],
            "AGENT_NAMES": ("lab5-support-agent", "lab5-support-agent-copilot"),
            "AGENT_VERSIONS": {"lab5-support-agent": "10", "lab5-support-agent-copilot": "2"},
            "CLIENT_OPTIONS": {"lab5-support-agent": {}, "lab5-support-agent-copilot": {"agent_name": "lab5-support-agent-copilot"}},
            "time": SimpleNamespace(sleep=self.sleep),
        }

        def create_conversation():
            self.conversations.append(f"conv-{len(self.conversations)}")
            if creation_error and len(self.conversations) == 1:
                raise RateLimitError("429")
            return SimpleNamespace(id=self.conversations[-1])

        def create_response(**kwargs):
            self.requests.append(kwargs)
            error = (errors or {}).get(len(self.requests))
            if error:
                raise error
            response_error = (response_errors or {}).get(len(self.requests))
            if response_error:
                return SimpleNamespace(
                    id=f"resp-{len(self.requests)}", status="failed", error=SimpleNamespace(code=response_error)
                )
            return SimpleNamespace(id=f"resp-{len(self.requests)}", status="completed", output_text="Answer", output=[])

        client = SimpleNamespace(
            conversations=SimpleNamespace(create=create_conversation),
            responses=SimpleNamespace(create=create_response),
        )
        project = SimpleNamespace(get_openai_client=lambda **kwargs: contextlib.nullcontext(client))
        self.namespace["connect"] = lambda: contextlib.nullcontext(project)
        with patch.dict(sys.modules, {"openai": SimpleNamespace(RateLimitError=RateLimitError)}):
            with contextlib.redirect_stdout(io.StringIO()) as output:
                exec(compile(source, str(path), "exec"), self.namespace)
        return output.getvalue()

    def test_retries_only_failed_request_in_same_conversation(self):
        output = self.run_traffic({2: RateLimitError("429"), 3: RateLimitError("429")})
        self.assertEqual(len(self.requests), 4)
        self.assertEqual(self.requests[1], self.requests[2])
        self.assertEqual(self.requests[2], self.requests[3])
        self.assertEqual(len(self.conversations), 2)
        self.assertEqual(self.namespace["COMPLETED_REQUESTS"], 2)
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 2)
        self.assertEqual([call.args[0] for call in self.sleep.call_args_list], [5, 60, 60, 5])
        self.assertIn("Completed requests: 2 | 429 responses: 2", output)
        for request in self.requests:
            self.assertEqual(set(request), {"conversation", "input", "store", "extra_body"})

    def test_stops_after_three_retries(self):
        with self.assertRaises(RateLimitError):
            self.run_traffic({index: RateLimitError("429") for index in range(1, 5)})
        self.assertEqual(len(self.requests), 4)
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 4)
        self.assertEqual(self.namespace["COMPLETED_REQUESTS"], 0)
        self.assertEqual([call.args[0] for call in self.sleep.call_args_list], [60, 60, 60])

    def test_does_not_retry_other_errors(self):
        with self.assertRaisesRegex(RuntimeError, "503"):
            self.run_traffic({1: RuntimeError("503")})
        self.assertEqual(len(self.requests), 1)
        self.sleep.assert_not_called()
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 0)

    def test_retries_rate_limited_conversation_creation(self):
        self.run_traffic(creation_error=True)
        self.assertEqual(len(self.conversations), 3)
        self.assertEqual(len(self.requests), 2)
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 1)
        self.assertEqual(self.sleep.call_args_list[0].args, (60,))

    def test_retries_returned_rate_limit_error_without_counting_it_as_success(self):
        self.run_traffic(response_errors={2: "rate_limit_exceeded"})
        self.assertEqual(self.requests[1], self.requests[2])
        self.assertEqual(len(self.requests), 3)
        self.assertEqual(self.namespace["COMPLETED_REQUESTS"], 2)
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 1)

    def test_stops_after_returned_rate_limit_retry_limit(self):
        with self.assertRaisesRegex(RuntimeError, "Retry limit reached"):
            self.run_traffic(response_errors={index: "rate_limit_exceeded" for index in range(1, 5)})
        self.assertEqual(self.namespace["COMPLETED_REQUESTS"], 0)
        self.assertEqual(self.namespace["RATE_LIMIT_HITS"], 4)
        self.assertEqual(len(self.requests), 4)

    def test_does_not_retry_unrelated_returned_failure(self):
        with self.assertRaisesRegex(RuntimeError, "server_error"):
            self.run_traffic(response_errors={1: "server_error"})
        self.assertEqual(self.namespace["COMPLETED_REQUESTS"], 0)
        self.sleep.assert_not_called()

    def test_dataset_never_calls_copilot(self):
        output = self.run_traffic()
        self.assertEqual(len(self.requests), 2)
        self.assertEqual([request["input"] for request in self.requests],
                         ["Read history.", "Propose only; no approval."])
        for request in self.requests:
            self.assertEqual(request["extra_body"]["agent_reference"]["name"], "lab5-support-agent")
        self.assertIn("Agent requests: 2", output)


if __name__ == "__main__":
    unittest.main()
