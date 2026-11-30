# Copyright (c) Microsoft. All rights reserved.
"""Deploy It release-loop agent hosted with the Responses protocol."""

import os

from agent_framework import Agent
from agent_framework.foundry import FoundryChatClient
from agent_framework_foundry_hosting import ResponsesHostServer
from azure.identity import DefaultAzureCredential
from dotenv import load_dotenv

load_dotenv()

RELEASE_MARKER = os.getenv("DEMO_RELEASE_MARKER", "candidate-release")
SCENARIO_NAME = os.getenv("FOUNDRY_SCENARIO_NAME", "IT support policy assistant")
ROLE_RESPONSE = (
    f"I am the {SCENARIO_NAME} for the Foundry Bootcamp Deploy It session "
    f"({RELEASE_MARKER})."
)


def build_agent() -> Agent:
    """Create the agent from environment-provided Foundry configuration."""
    model_name = os.getenv("AZURE_AI_MODEL_DEPLOYMENT_NAME")
    if not model_name:
        raise RuntimeError(
            "Model deployment name is not configured. Set AZURE_AI_MODEL_DEPLOYMENT_NAME."
        )

    project_endpoint = os.getenv("FOUNDRY_PROJECT_ENDPOINT")
    if not project_endpoint:
        raise RuntimeError(
            "Foundry project endpoint is not configured. Set FOUNDRY_PROJECT_ENDPOINT."
        )

    client = FoundryChatClient(
        project_endpoint=project_endpoint,
        model=model_name,
        credential=DefaultAzureCredential(),
    )

    return Agent(
        client=client,
        instructions=(
            f"{ROLE_RESPONSE} "
            "Be concise, calm, and practical. "
            "If asked for your role or release, repeat the exact role statement above. "
            "You have no access to enterprise documents; say so when a question "
            "needs them, and do not invent policy details. "
            "Do not claim that a deployment, activation, or rollback succeeded unless "
            "the user provides evidence that it did."
        ),
        # Conversation history is managed by the hosting infrastructure.
        default_options={"store": False},
    )


def main() -> None:
    ResponsesHostServer(build_agent()).run()


if __name__ == "__main__":
    main()
