"""Runtime configuration. Every value is an endpoint or a name: there are no secrets here."""

import os
from dataclasses import dataclass


def _env(name: str, default: str = "") -> str:
    return os.getenv(name, default).strip()


@dataclass(frozen=True)
class Settings:
    service_name: str = _env("OTEL_SERVICE_NAME", "contoso-orders-api")
    service_version: str = "1.0.0"

    # Managed identity (user-assigned). Empty when running locally with `az login`.
    client_id: str = _env("AZURE_CLIENT_ID")

    appinsights_connection_string: str = _env("APPLICATIONINSIGHTS_CONNECTION_STRING")
    otlp_metrics_endpoint: str = _env("OTLP_METRICS_ENDPOINT")

    sql_server_fqdn: str = _env("SQL_SERVER_FQDN")
    sql_database: str = _env("SQL_DATABASE", "orders")

    storage_blob_endpoint: str = _env("STORAGE_BLOB_ENDPOINT")
    receipts_container: str = _env("RECEIPTS_CONTAINER", "receipts")

    key_vault_uri: str = _env("KEY_VAULT_URI")
    chaos_secret_name: str = _env("CHAOS_SECRET_NAME", "chaos-api-key")

    openai_endpoint: str = _env("AZURE_OPENAI_ENDPOINT").rstrip("/")
    openai_deployment: str = _env("AZURE_OPENAI_DEPLOYMENT")

    baseline_traffic_rpm: int = int(_env("BASELINE_TRAFFIC_RPM", "0") or 0)
    port: int = int(_env("PORT", "8080") or 8080)


settings = Settings()
