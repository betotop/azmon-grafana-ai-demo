"""Fault injection used during the demo.

Modes:
  off         normal behaviour
  latency     every SQL statement waits 2-4 seconds (a genuinely slow SQL dependency)
  errors      30% of business requests fail with an unhandled exception (HTTP 500)
  dependency  receipts are written to a blob container that does not exist (Storage 404)

The state lives in memory, so the API runs with a single replica.
The key that protects the endpoint is read from Key Vault with the managed identity.
"""

import hmac
import logging
import random
import threading
import time
from typing import Optional

from azure.keyvault.secrets import SecretClient

from .settings import settings
from .telemetry import credential, meter

logger = logging.getLogger("contoso.chaos")

MODES = ("off", "latency", "errors", "dependency")
ERROR_RATE = 0.30

_lock = threading.Lock()
_mode = "off"
_since = time.time()

_secret_client: Optional[SecretClient] = None
_cached_key: Optional[str] = None
_cached_at = 0.0
_KEY_TTL_SECONDS = 60


class InventoryReservationError(RuntimeError):
    """Raised by the injected 'errors' fault."""


def current_mode() -> str:
    return _mode


def state() -> dict:
    return {"mode": _mode, "since_epoch": int(_since), "error_rate": ERROR_RATE if _mode == "errors" else 0}


def set_mode(mode: str) -> dict:
    global _mode, _since
    if mode not in MODES:
        raise ValueError(f"mode must be one of {', '.join(MODES)}")
    with _lock:
        previous, _mode, _since = _mode, mode, time.time()
    # This trace is the "what changed" breadcrumb that dashboards and the agent can find.
    logger.warning("chaos mode changed from %s to %s", previous, mode, extra={"chaos.mode": mode})
    return state()


def sql_delay_seconds() -> int:
    return random.randint(2, 4) if _mode == "latency" else 0


def maybe_fail_request(operation: str) -> None:
    if _mode == "errors" and random.random() < ERROR_RATE:
        raise InventoryReservationError(
            f"inventory backend rejected the reservation during {operation} (injected fault: errors)"
        )


def receipts_container() -> str:
    if _mode == "dependency":
        return f"{settings.receipts_container}-unavailable"
    return settings.receipts_container


def _expected_key() -> Optional[str]:
    global _secret_client, _cached_key, _cached_at
    if not settings.key_vault_uri:
        return None
    if _cached_key and time.time() - _cached_at < _KEY_TTL_SECONDS:
        return _cached_key
    if _secret_client is None:
        _secret_client = SecretClient(vault_url=settings.key_vault_uri, credential=credential)
    _cached_key = _secret_client.get_secret(settings.chaos_secret_name).value
    _cached_at = time.time()
    return _cached_key


def is_authorized(presented_key: Optional[str]) -> bool:
    expected = _expected_key()
    if not expected or not presented_key:
        return False
    return hmac.compare_digest(expected.encode(), presented_key.encode())


def _observe_chaos(_options):
    from opentelemetry.metrics import Observation

    return [Observation(0 if _mode == "off" else 1, {"mode": _mode})]


meter.create_observable_gauge(
    "contoso.chaos.active",
    callbacks=[_observe_chaos],
    description="1 while a fault is being injected, 0 otherwise",
)
