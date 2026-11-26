"""Product recommendations.

With Azure OpenAI / Microsoft Foundry configured, the recommendation comes from a small chat
model and the call is recorded with the OpenTelemetry GenAI semantic conventions (model,
token usage, latency). Without it, a rule-based answer keeps the endpoint working.
"""

import logging
import random
import time
from urllib.parse import urlparse

import httpx
from opentelemetry.trace import SpanKind

from .settings import settings
from .telemetry import credential, meter, tracer

logger = logging.getLogger("contoso.genai")

COGNITIVE_SCOPE = "https://cognitiveservices.azure.com/.default"

CATALOG = {
    "laptop": 1299.00,
    "monitor": 329.00,
    "keyboard": 89.00,
    "mouse": 39.00,
    "headset": 149.00,
    "webcam": 99.00,
    "dock": 219.00,
}

_token_usage = meter.create_histogram(
    "gen_ai.client.token.usage", unit="{token}", description="Tokens used per GenAI call"
)
_operation_duration = meter.create_histogram(
    "gen_ai.client.operation.duration", unit="s", description="Duration of GenAI calls"
)


def is_enabled() -> bool:
    return bool(settings.openai_endpoint and settings.openai_deployment)


def _rule_based(product: str) -> dict:
    others = [name for name in CATALOG if name != product]
    picks = random.sample(others, k=2)
    return {
        "product": product,
        "source": "rules",
        "recommendation": f"Customers who buy a {product} usually add a {picks[0]} and a {picks[1]}.",
    }


def recommend(product: str) -> dict:
    if not is_enabled():
        return _rule_based(product)

    model = settings.openai_deployment
    attributes = {
        "gen_ai.operation.name": "chat",
        "gen_ai.system": "az.ai.openai",
        "gen_ai.provider.name": "azure.ai.openai",
        "gen_ai.request.model": model,
        "server.address": urlparse(settings.openai_endpoint).hostname or "",
    }
    body = {
        "model": model,
        "messages": [
            {
                "role": "system",
                "content": "You are a concise retail assistant for Contoso. Answer in one sentence.",
            },
            {
                "role": "user",
                "content": (
                    f"A customer is buying a {product}. Recommend two complementary products "
                    f"from this catalog: {', '.join(CATALOG)}."
                ),
            },
        ],
        "max_completion_tokens": 600,
    }

    started = time.perf_counter()
    with tracer.start_as_current_span(f"chat {model}", kind=SpanKind.CLIENT, attributes=attributes) as span:
        token = credential.get_token(COGNITIVE_SCOPE).token
        response = httpx.post(
            f"{settings.openai_endpoint}/openai/v1/chat/completions",
            headers={"Authorization": f"Bearer {token}"},
            json=body,
            timeout=60,
        )
        response.raise_for_status()
        payload = response.json()

        usage = payload.get("usage") or {}
        input_tokens = int(usage.get("prompt_tokens", 0))
        output_tokens = int(usage.get("completion_tokens", 0))
        choice = (payload.get("choices") or [{}])[0]

        span.set_attribute("gen_ai.response.model", payload.get("model", model))
        span.set_attribute("gen_ai.response.id", payload.get("id", ""))
        span.set_attribute("gen_ai.response.finish_reasons", [choice.get("finish_reason") or "unknown"])
        span.set_attribute("gen_ai.usage.input_tokens", input_tokens)
        span.set_attribute("gen_ai.usage.output_tokens", output_tokens)

    _operation_duration.record(time.perf_counter() - started, attributes)
    _token_usage.record(input_tokens, {**attributes, "gen_ai.token.type": "input"})
    _token_usage.record(output_tokens, {**attributes, "gen_ai.token.type": "output"})

    text = ((choice.get("message") or {}).get("content") or "").strip()
    return {
        "product": product,
        "source": "azure-openai",
        "model": payload.get("model", model),
        "recommendation": text or _rule_based(product)["recommendation"],
        "usage": {"input_tokens": input_tokens, "output_tokens": output_tokens},
    }
