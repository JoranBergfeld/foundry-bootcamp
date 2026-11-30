import asyncio
import sys
import time
import unittest
from datetime import UTC, datetime
from pathlib import Path
from unittest.mock import AsyncMock, Mock, call, patch

import httpx2 as httpx
from aiohttp import web
from openai import RateLimitError

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "labs" / "05-integrate" / "demo-app"))
from app import COOKIE, chat
from foundry import CALLERS, Foundry, rate_limit_retry


def throttled(headers=None):
    response = httpx.Response(
        429,
        headers=headers,
        request=httpx.Request("POST", "https://example.com/responses"),
    )
    return RateLimitError("Too many requests", response=response, body=None)


class RateLimitTests(unittest.TestCase):
    def test_retry_preserves_request_and_uses_server_delay(self):
        operation = Mock(side_effect=[throttled({"retry-after-ms": "1500"}), "answer"])
        with patch("foundry.time.sleep") as sleep:
            self.assertEqual(rate_limit_retry(operation, conversation="same", input="question"), "answer")
        sleep.assert_called_once_with(1.5)
        self.assertEqual(operation.call_args_list, [call(conversation="same", input="question")] * 2)

    def test_exhaustion_uses_backoff_and_propagates_rate_limit(self):
        operation = Mock(side_effect=throttled({"retry-after": "invalid"}))
        with patch("foundry.time.sleep") as sleep, patch("foundry.random.uniform", return_value=0):
            with self.assertRaises(RateLimitError):
                rate_limit_retry(operation)
        self.assertEqual(operation.call_count, 4)
        self.assertEqual(sleep.call_args_list, [call(2), call(4), call(8)])

    def test_seconds_header_and_excessive_wait(self):
        for value, expected in (("3", 3), ("120", None)):
            operation = Mock(side_effect=[throttled({"retry-after": value}), "answer"])
            with patch("foundry.time.sleep") as sleep:
                if expected is None:
                    with self.assertRaises(RateLimitError):
                        rate_limit_retry(operation)
                    sleep.assert_not_called()
                    self.assertEqual(operation.call_count, 1)
                else:
                    self.assertEqual(rate_limit_retry(operation), "answer")
                    sleep.assert_called_once_with(expected)

    def test_non_rate_limit_failure_is_not_retried(self):
        operation = Mock(side_effect=TimeoutError("Request may already have been accepted"))
        with patch("foundry.time.sleep") as sleep:
            with self.assertRaises(TimeoutError):
                rate_limit_retry(operation)
        operation.assert_called_once()
        sleep.assert_not_called()

    def test_retry_after_http_date(self):
        operation = Mock(
            side_effect=[
                throttled({"retry-after": "Sun, 29 Nov 2026 18:11:10 GMT"}),
                "answer",
            ]
        )
        with patch("foundry.datetime") as clock, patch("foundry.time.sleep") as sleep:
            clock.now.return_value = datetime(2026, 11, 29, 18, 11, 0, tzinfo=UTC)
            self.assertEqual(rate_limit_retry(operation), "answer")
        sleep.assert_called_once_with(10)

    def test_agent_retry_reuses_conversation(self):
        foundry = Foundry.__new__(Foundry)
        client = Mock()
        client.responses.create.side_effect = [throttled({"retry-after": "0"}), Mock(status="completed")]
        foundry.clients = {"support": client}
        foundry.agents = {"support": {"name": "lab5-support-agent", "version": "1"}}
        caller = next(iter(CALLERS))
        state = {"conversation": "existing", "selection": [caller, "support", "1"]}
        with patch("foundry.time.sleep"), patch("foundry.summarize", return_value={"text": "answer"}):
            result = foundry.ask(state, caller, "support", "Read history")
        self.assertEqual(result["text"], "answer")
        self.assertEqual(state["conversation"], "existing")
        client.conversations.create.assert_not_called()
        self.assertEqual(client.responses.create.call_args_list[0], client.responses.create.call_args_list[1])


class ChatRateLimitTests(unittest.IsolatedAsyncioTestCase):
    async def test_exhausted_rate_limit_returns_http_429(self):
        caller = next(iter(CALLERS))
        request = Mock()
        request.host = "localhost:8080"
        request.cookies = {COOKIE: "session"}
        request.json = AsyncMock(return_value={"caller": caller, "agent": "support", "message": "Read history"})
        request.app = {
            "auth_mode": "local",
            "capacity": asyncio.Semaphore(1),
            "foundry": Mock(ask=Mock(side_effect=throttled())),
            "sessions": {
                "session": {
                    "owner": "local-operator",
                    "touched": time.monotonic(),
                    "lock": asyncio.Lock(),
                    "state": {},
                }
            },
        }
        with self.assertRaises(web.HTTPTooManyRequests) as raised:
            await chat(request)
        self.assertIn("rate-limited", raised.exception.text)


if __name__ == "__main__":
    unittest.main()
