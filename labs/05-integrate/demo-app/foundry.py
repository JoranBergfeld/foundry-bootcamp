"""The only AI integration: call a saved agent, never create or reconfigure one."""

import json
import logging
import math
import os
import random
import re
import time
from datetime import UTC, datetime
from email.utils import parsedate_to_datetime
from pathlib import Path

from azure.ai.projects import AIProjectClient
from azure.ai.projects.models import VersionRefIndicator
from azure.identity import AzureCliCredential, ManagedIdentityCredential
from openai import RateLimitError

CALLERS = json.loads(Path(__file__).with_name("callers.json").read_text())
LABELS = {
    "support": "Support agent",
    "copilot": "Copilot agent (preview)",
    "hosted": "Hosted Copilot SDK agent",
}
logger = logging.getLogger(__name__)


def rate_limit_retry(operation, *args, **kwargs):
    for attempt in range(4):
        try:
            return operation(*args, **kwargs)
        except RateLimitError as error:
            if attempt == 3:
                logger.warning("Foundry rate limit persists after three retries.")
                raise
            headers = error.response.headers
            delay = None
            for header, scale in (("retry-after-ms", 0.001), ("retry-after", 1)):
                value = headers.get(header)
                if value is None:
                    continue
                try:
                    delay = float(value) * scale
                except ValueError:
                    if header == "retry-after":
                        try:
                            date = parsedate_to_datetime(value)
                            delay = (date - datetime.now(UTC)).total_seconds()
                        except (ValueError, TypeError, OverflowError):
                            pass
                if delay is not None and math.isfinite(delay) and delay >= 0:
                    break
                delay = None
            if delay is None:
                delay = 2 ** (attempt + 1) + random.uniform(0, 1)
            if delay > 60:
                logger.warning(
                    "Foundry requests a %.1f-second wait; automatic retries are limited to 60 seconds per wait.", delay
                )
                raise
            logger.warning("Foundry rate limit; retry %s/3 in %.1f seconds.", attempt + 1, delay)
            time.sleep(delay)


def validate_input(caller, agent, message):
    if not isinstance(caller, str) or not isinstance(agent, str) or caller not in CALLERS or agent not in LABELS:
        raise ValueError("Select a valid demo caller and agent.")
    if not isinstance(message, str) or not 1 <= len(message.strip()) <= 4000:
        raise ValueError("The question must contain between 1 and 4000 characters.")
    return message.strip()


def summarize(response):
    data = response.model_dump(mode="json", warnings=False)
    tools, citations = [], []
    for item in data.get("output", []):
        kind = item.get("type", "")
        if kind == "message":
            for content in item.get("content", []):
                citations.extend(content.get("annotations", []))
        elif kind != "reasoning":
            tools.append(item)
    return {
        "text": response.output_text or "No text answer received; check the tool results.",
        "response_id": data["id"],
        "status": data.get("status"),
        "tools": tools,
        "citations": citations,
        "approval_required": any(t.get("type") == "mcp_approval_request" for t in tools),
    }


class Foundry:
    def __init__(self, config=None):
        config = os.environ if config is None else config
        endpoint = config.get("AZURE_AI_PROJECT_ENDPOINT", "").rstrip("/")
        if not re.fullmatch(r"https://[^/]+/api/projects/[^/]+", endpoint):
            raise ValueError("Set AZURE_AI_PROJECT_ENDPOINT to the Foundry project endpoint.")
        self.agents = {
            "support": {
                "name": config.get("AGENT_LAB5_SUPPORT_AGENT_NAME", "lab5-support-agent"),
                "version": config.get("AGENT_LAB5_SUPPORT_AGENT_VERSION", "1"),
            },
            "copilot": {
                "name": config.get("AGENT_LAB5_SUPPORT_AGENT_COPILOT_NAME", "lab5-support-agent-copilot"),
                "version": config.get("AGENT_LAB5_SUPPORT_AGENT_COPILOT_VERSION", "1"),
            },
            "hosted": {
                "name": config.get("AGENT_LAB5_SUPPORT_AGENT_HOSTED_NAME", "lab5-support-agent-hosted"),
                "version": config.get("AGENT_LAB5_SUPPORT_AGENT_HOSTED_VERSION", "1"),
            },
        }
        for target in self.agents.values():
            if not re.fullmatch(r"[A-Za-z0-9_-]+", target["name"]) or not re.fullmatch(
                r"[1-9][0-9]*", target["version"]
            ):
                raise ValueError("Use a valid agent name and an exact saved version.")
        self.credential = (
            ManagedIdentityCredential(client_id=config.get("AZURE_CLIENT_ID"))
            if config.get("DEMO_AUTH_MODE", "local") == "entra"
            else AzureCliCredential(
                **(
                    {"subscription": config["AZURE_SUBSCRIPTION_ID"]}
                    if config.get("AZURE_SUBSCRIPTION_ID")
                    else {"tenant_id": config.get("AZURE_TENANT_ID")}
                )
            )
        )
        self.project = AIProjectClient(endpoint=endpoint, credential=self.credential)
        self.base = self.project.get_openai_client().with_options(timeout=90, max_retries=0)
        self.clients = {
            "support": self.base,
            "copilot": self.base.with_options(
                base_url=f"{endpoint}/agents/{self.agents['copilot']['name']}/endpoint/protocols/openai",
                default_query={"api-version": "v1"},
                default_headers={"Foundry-Features": "MicrosoftCopilot=V1Preview"},
            ),
            "hosted": self.base.with_options(
                base_url=f"{endpoint}/agents/{self.agents['hosted']['name']}/endpoint/protocols/openai",
                default_query={"api-version": "v1"},
                timeout=210,
            ),
        }

    def ask(self, state, caller, agent, message):
        message = validate_input(caller, agent, message)
        client = self.clients[agent]
        target = self.agents[agent]
        selection = [caller, agent, target["version"]]
        if state.get("selection") != selection:
            state.clear()
        prompt = (
            f"This is a synthetic support-call demo. The operator has caller {caller} on the line. "
            f"Use customer_id {caller} for the actual support-call tools. This selected demo ID "
            "is NOT the authenticated employee's identity. Use genuine tool evidence for history; "
            "do not invent calls, statuses or successful actions. Help the operator assist this caller. "
            "No create, update or delete is approved. Do not change any records. "
            "Respond in English.\n\n"
            f"Operator's question:\n{message}"
        )
        options = {"max_output_tokens": 2500, "max_tool_calls": 6} if agent == "support" else {}
        started = time.monotonic()
        try:
            extra_body = {"agent_reference": {"type": "agent_reference", **target}}
            if agent == "hosted":
                if not state.get("agent_session_id"):
                    session = self.project.agents.create_session(
                        target["name"], version_indicator=VersionRefIndicator(agent_version=target["version"])
                    )
                    state["agent_session_id"] = session.agent_session_id
                extra_body = {"agent_session_id": state["agent_session_id"]}
            if not state.get("conversation"):
                state["conversation"] = rate_limit_retry(client.conversations.create).id
                state["selection"] = selection
            response = rate_limit_retry(
                client.responses.create,
                input=prompt,
                conversation=state["conversation"],
                extra_body=extra_body,
                **options,
            )
            while response.status in ("queued", "in_progress"):
                if time.monotonic() - started > 120:
                    raise TimeoutError("The agent is still running; do not retry automatically.")
                time.sleep(1)
                response = rate_limit_retry(client.responses.retrieve, response.id)
            result = summarize(response)
            result.update(agent=target, caller=caller, elapsed_seconds=round(time.monotonic() - started, 1))
            return result
        except Exception:
            # Other failures may have reached the service; do not replay them.
            state.clear()
            raise

    def close(self):
        for client in self.clients.values():
            client.close()
        self.project.close()
        self.credential.close()
