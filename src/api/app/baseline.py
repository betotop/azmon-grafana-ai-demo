"""Optional low-volume synthetic traffic generated from inside the API.

Dynamic thresholds, smart detection and KQL anomaly detection all need history. When
BASELINE_TRAFFIC_RPM > 0 this thread calls the API's own endpoints around the clock so a
freshly provisioned demo has a baseline. Requests carry `x-synthetic: baseline`.
"""

import json
import logging
import random
import threading
import time
import urllib.request

from opentelemetry.instrumentation.utils import suppress_http_instrumentation

from .genai import CATALOG
from .settings import settings

logger = logging.getLogger("contoso.baseline")

CUSTOMERS = ("Fabrikam", "Northwind", "Adatum", "Tailspin", "Wingtip", "Litware", "Proseware")
_recent_ids: list = []


def _call(method: str, path: str, body=None) -> dict:
    request = urllib.request.Request(
        f"http://127.0.0.1:{settings.port}{path}",
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Content-Type": "application/json", "x-synthetic": "baseline"},
    )
    # Do not record these loopback calls as outgoing dependencies of the API.
    with suppress_http_instrumentation():
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.loads(response.read() or b"{}")


def _one_request() -> None:
    roll = random.random()
    if roll < 0.55 or not _recent_ids:
        product = random.choice(list(CATALOG))
        order = _call(
            "POST",
            "/orders",
            {"customer": random.choice(CUSTOMERS), "product": product, "quantity": random.randint(1, 4)},
        )
        if order.get("id"):
            _recent_ids.append(order["id"])
            del _recent_ids[:-50]
    elif roll < 0.85:
        _call("GET", f"/orders/{random.choice(_recent_ids)}")
    else:
        _call("GET", f"/recommend?product={random.choice(list(CATALOG))}")


def _loop(rpm: int) -> None:
    time.sleep(20)  # let the server finish starting
    logger.info("baseline traffic started at ~%d requests per minute", rpm)
    while True:
        try:
            _one_request()
        except Exception as exc:  # noqa: BLE001 - failures already show up as failed requests
            logger.debug("baseline request failed: %s", exc)
        time.sleep(random.uniform(0.5, 1.5) * 60.0 / rpm)


def start() -> None:
    if settings.baseline_traffic_rpm > 0:
        threading.Thread(target=_loop, args=(settings.baseline_traffic_rpm,), daemon=True, name="baseline").start()
