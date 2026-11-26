"""Contoso Orders API - the workload observed by the Azure Monitor + Grafana + AI demo."""

import json
import logging
import uuid
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from typing import Optional

from azure.core.exceptions import AzureError
from azure.storage.blob import BlobServiceClient, ContentSettings
from fastapi import FastAPI, Header, HTTPException, Query, Request
from opentelemetry import trace
from opentelemetry.instrumentation.fastapi import FastAPIInstrumentor
from pydantic import BaseModel, Field

from .telemetry import credential, meter, setup_telemetry

# Configure the exporters before any instrument or logger is used.
setup_telemetry()

from . import baseline, chaos, db, genai  # noqa: E402
from .settings import settings  # noqa: E402

logger = logging.getLogger("contoso.orders")

orders_created = meter.create_counter(
    "contoso.orders.created", unit="{order}", description="Orders accepted by the API"
)
order_value = meter.create_histogram("contoso.orders.value", unit="USD", description="Order total in USD")

_blob_service: Optional[BlobServiceClient] = None


def blob_service() -> BlobServiceClient:
    global _blob_service
    if _blob_service is None:
        _blob_service = BlobServiceClient(account_url=settings.storage_blob_endpoint, credential=credential)
    return _blob_service


@asynccontextmanager
async def lifespan(_app: FastAPI):
    baseline.start()
    logger.info("contoso orders api started")
    yield


app = FastAPI(
    title="Contoso Orders API",
    version=settings.service_version,
    description="Demo workload for Azure Monitor, Azure Managed Grafana and the Azure Copilot Observability Agent.",
    lifespan=lifespan,
)

# One server span per request. The per-event ASGI "send"/"receive" spans add volume and cost
# without adding insight, so they are left out.
FastAPIInstrumentor.instrument_app(app, exclude_spans=["receive", "send"])


@app.middleware("http")
async def tag_request(request: Request, call_next):
    """Adds demo context to the request span so KQL and Grafana can slice by it."""
    span = trace.get_current_span()
    span.set_attribute("chaos.mode", chaos.current_mode())
    if request.headers.get("x-synthetic"):
        span.set_attribute("synthetic.source", request.headers["x-synthetic"])
    return await call_next(request)


class OrderRequest(BaseModel):
    customer: str = Field(min_length=1, max_length=100)
    product: str = Field(min_length=1, max_length=100)
    quantity: int = Field(default=1, ge=1, le=100)


class ChaosRequest(BaseModel):
    mode: str


@app.get("/")
def root() -> dict:
    return {
        "service": settings.service_name,
        "version": settings.service_version,
        "endpoints": ["/health", "/products", "/orders", "/orders/{id}", "/recommend", "/docs"],
    }


@app.get("/health")
def health() -> dict:
    # Shallow on purpose: it must not wake up a paused serverless database.
    return {"status": "ok", "chaos": chaos.current_mode()}


@app.get("/products")
def products() -> dict:
    return {"products": [{"name": name, "unit_price": price} for name, price in genai.CATALOG.items()]}


@app.post("/orders", status_code=201)
def create_order(order: OrderRequest) -> dict:
    chaos.maybe_fail_request("create_order")

    unit_price = genai.CATALOG.get(order.product.lower(), 49.00)
    total = round(unit_price * order.quantity, 2)
    order_id = str(uuid.uuid4())
    receipt_blob = f"{datetime.now(timezone.utc):%Y/%m/%d}/{order_id}.json"

    db.execute(
        "INSERT",
        "INSERT INTO dbo.orders (id, customer, product, quantity, unit_price, total, status, receipt_blob) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
        order_id,
        order.customer,
        order.product,
        order.quantity,
        unit_price,
        total,
        "created",
        receipt_blob,
    )

    receipt = {
        "id": order_id,
        "customer": order.customer,
        "product": order.product,
        "quantity": order.quantity,
        "unit_price": unit_price,
        "total": total,
        "created_at": datetime.now(timezone.utc).isoformat(),
    }
    try:
        blob_service().get_blob_client(chaos.receipts_container(), receipt_blob).upload_blob(
            json.dumps(receipt),
            overwrite=True,
            content_settings=ContentSettings(content_type="application/json"),
        )
    except AzureError as exc:
        logger.error("receipt upload failed for order %s", order_id, exc_info=True)
        raise HTTPException(status_code=502, detail="receipt storage is unavailable") from exc

    orders_created.add(1, {"product": order.product.lower()})
    order_value.record(total, {"product": order.product.lower()})
    logger.info("order %s created for %s (%s x%d)", order_id, order.customer, order.product, order.quantity)
    return {**receipt, "status": "created", "receipt_blob": receipt_blob}


@app.get("/orders")
def list_orders(limit: int = Query(default=20, ge=1, le=100)) -> dict:
    chaos.maybe_fail_request("list_orders")
    rows = db.query(
        "SELECT",
        "SELECT TOP (?) id, customer, product, quantity, total, status, created_at "
        "FROM dbo.orders ORDER BY created_at DESC",
        limit,
    )
    return {"orders": rows}


@app.get("/orders/{order_id}")
def get_order(order_id: uuid.UUID) -> dict:
    chaos.maybe_fail_request("get_order")
    rows = db.query(
        "SELECT",
        "SELECT id, customer, product, quantity, unit_price, total, status, receipt_blob, created_at "
        "FROM dbo.orders WHERE id = ?",
        str(order_id),
    )
    if not rows:
        raise HTTPException(status_code=404, detail="order not found")
    return rows[0]


@app.get("/recommend")
def recommend(product: str = Query(default="laptop", min_length=1, max_length=100)) -> dict:
    chaos.maybe_fail_request("recommend")
    return genai.recommend(product.lower())


def _require_chaos_key(key: Optional[str]) -> None:
    if not chaos.is_authorized(key):
        raise HTTPException(status_code=401, detail="missing or invalid x-chaos-key")


@app.get("/admin/chaos")
def get_chaos(x_chaos_key: Optional[str] = Header(default=None)) -> dict:
    _require_chaos_key(x_chaos_key)
    return chaos.state()


@app.post("/admin/chaos")
def set_chaos(request: ChaosRequest, x_chaos_key: Optional[str] = Header(default=None)) -> dict:
    _require_chaos_key(x_chaos_key)
    try:
        return chaos.set_mode(request.mode.lower())
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
