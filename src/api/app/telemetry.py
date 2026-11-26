"""OpenTelemetry setup.

Traces, logs and metrics go to Application Insights through the Azure Monitor
OpenTelemetry Distro, authenticated with the managed identity (local auth is disabled
on the Application Insights resource).

When OTLP_METRICS_ENDPOINT is set, the same metrics are also exported over OTLP/HTTP to
the Azure Monitor workspace, where Azure Managed Grafana queries them with PromQL.
"""

import logging

import requests
from azure.identity import AzureCliCredential, ManagedIdentityCredential
from azure.monitor.opentelemetry import configure_azure_monitor
from opentelemetry import metrics, trace
from opentelemetry.exporter.otlp.proto.http.metric_exporter import OTLPMetricExporter
from opentelemetry.sdk.metrics import (
    Counter,
    Histogram,
    ObservableCounter,
    ObservableGauge,
    ObservableUpDownCounter,
    UpDownCounter,
)
from opentelemetry.sdk.metrics.export import AggregationTemporality, PeriodicExportingMetricReader
from opentelemetry.sdk.metrics.view import ExponentialBucketHistogramAggregation

from .settings import settings

MONITOR_SCOPE = "https://monitor.azure.com/.default"

logger = logging.getLogger("contoso.telemetry")


def build_credential():
    """Managed identity in Azure; the developer's `az login` session locally."""
    if settings.client_id:
        return ManagedIdentityCredential(client_id=settings.client_id)
    return AzureCliCredential()


credential = build_credential()


class EntraSession(requests.Session):
    """requests.Session that adds a Microsoft Entra bearer token to every call.

    azure-identity caches and refreshes the token, so asking for it per request is cheap.
    """

    def __init__(self, token_credential, scope: str) -> None:
        super().__init__()
        self._credential = token_credential
        self._scope = scope

    def request(self, method, url, **kwargs):  # type: ignore[override]
        headers = dict(kwargs.pop("headers", None) or {})
        headers["Authorization"] = f"Bearer {self._credential.get_token(self._scope).token}"
        return super().request(method, url, headers=headers, **kwargs)


def _otlp_metric_reader(endpoint: str) -> PeriodicExportingMetricReader:
    # Azure Monitor expects delta temporality and exponential histograms for OTLP metrics.
    exporter = OTLPMetricExporter(
        endpoint=endpoint,
        session=EntraSession(credential, MONITOR_SCOPE),
        preferred_temporality={
            Counter: AggregationTemporality.DELTA,
            ObservableCounter: AggregationTemporality.DELTA,
            Histogram: AggregationTemporality.DELTA,
            UpDownCounter: AggregationTemporality.CUMULATIVE,
            ObservableUpDownCounter: AggregationTemporality.CUMULATIVE,
            ObservableGauge: AggregationTemporality.CUMULATIVE,
        },
        preferred_aggregation={Histogram: ExponentialBucketHistogramAggregation()},
    )
    return PeriodicExportingMetricReader(exporter, export_interval_millis=60_000)


def setup_telemetry() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
    # The Azure SDK logs every HTTP call at INFO; keep the console readable.
    logging.getLogger("azure").setLevel(logging.WARNING)

    if not settings.appinsights_connection_string:
        logger.warning("APPLICATIONINSIGHTS_CONNECTION_STRING is not set: telemetry is disabled")
        return

    readers = []
    if settings.otlp_metrics_endpoint:
        readers.append(_otlp_metric_reader(settings.otlp_metrics_endpoint))

    configure_azure_monitor(
        connection_string=settings.appinsights_connection_string,
        credential=credential,
        # Only loggers under "contoso" become Application Insights traces.
        logger_name="contoso",
        enable_live_metrics=True,
        # Keep every trace: a demo needs exact counts, not statistical ones.
        sampling_ratio=1.0,
        metric_readers=readers,
        # FastAPI is instrumented explicitly in main.py to drop the noisy ASGI event spans.
        instrumentation_options={"fastapi": {"enabled": False}},
    )
    logger.info(
        "telemetry configured (otlp metrics to Azure Monitor workspace: %s)",
        bool(settings.otlp_metrics_endpoint),
    )


tracer = trace.get_tracer("contoso.orders")
meter = metrics.get_meter("contoso.orders")
