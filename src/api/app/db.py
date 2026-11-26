"""Azure SQL Database access with Microsoft Entra authentication (no password).

Each statement runs inside a CLIENT span that follows the OpenTelemetry database
conventions, so Application Insights shows it as a SQL dependency.
"""

import logging
import queue
import struct
import threading
import time
from contextlib import contextmanager
from typing import Any, Optional, Sequence

import pyodbc
from opentelemetry.trace import SpanKind

from . import chaos
from .settings import settings
from .telemetry import credential, tracer

logger = logging.getLogger("contoso.db")

SQL_SCOPE = "https://database.windows.net/.default"
SQL_COPT_SS_ACCESS_TOKEN = 1256  # ODBC connection attribute that carries the Entra token
# Errors returned while a serverless database resumes from auto-pause, or on transient faults.
TRANSIENT_ERRORS = ("40613", "40197", "40501", "49918", "HYT00", "08001", "08S01")

_pool: "queue.LifoQueue[pyodbc.Connection]" = queue.LifoQueue(maxsize=8)
_schema_lock = threading.Lock()
_schema_ready = False

SCHEMA = """
IF OBJECT_ID('dbo.orders', 'U') IS NULL
CREATE TABLE dbo.orders (
    id            CHAR(36)       NOT NULL PRIMARY KEY,
    customer      NVARCHAR(100)  NOT NULL,
    product       NVARCHAR(100)  NOT NULL,
    quantity      INT            NOT NULL,
    unit_price    DECIMAL(10, 2) NOT NULL,
    total         DECIMAL(12, 2) NOT NULL,
    status        NVARCHAR(20)   NOT NULL,
    receipt_blob  NVARCHAR(400)  NULL,
    created_at    DATETIME2      NOT NULL DEFAULT SYSUTCDATETIME()
);
"""


def is_configured() -> bool:
    return bool(settings.sql_server_fqdn)


def _token_struct() -> bytes:
    token = credential.get_token(SQL_SCOPE).token.encode("utf-16-le")
    return struct.pack(f"<I{len(token)}s", len(token), token)


def _connect() -> pyodbc.Connection:
    connection_string = (
        "Driver={ODBC Driver 18 for SQL Server};"
        f"Server=tcp:{settings.sql_server_fqdn},1433;"
        f"Database={settings.sql_database};"
        "Encrypt=yes;TrustServerCertificate=no;"
    )
    last_error: Optional[Exception] = None
    # A paused serverless database takes up to a minute to resume.
    for attempt in range(8):
        try:
            return pyodbc.connect(
                connection_string,
                attrs_before={SQL_COPT_SS_ACCESS_TOKEN: _token_struct()},
                timeout=30,
                autocommit=True,
            )
        except pyodbc.Error as exc:
            last_error = exc
            if not any(code in str(exc) for code in TRANSIENT_ERRORS):
                raise
            wait = min(2 ** attempt, 15)
            logger.warning("database not ready (attempt %d), retrying in %ds", attempt + 1, wait)
            time.sleep(wait)
    assert last_error is not None
    raise last_error


@contextmanager
def _connection():
    try:
        connection = _pool.get_nowait()
    except queue.Empty:
        connection = _connect()
    try:
        yield connection
    except BaseException:
        # Never return a possibly broken connection to the pool.
        try:
            connection.close()
        except pyodbc.Error:
            pass
        raise
    else:
        try:
            _pool.put_nowait(connection)
        except queue.Full:
            connection.close()


def _run(operation: str, statement: str, params: Sequence[Any], fetch: bool) -> list:
    delay = chaos.sql_delay_seconds()
    sql = f"WAITFOR DELAY '00:00:0{delay}'; {statement}" if delay else statement
    with tracer.start_as_current_span(f"{operation} {settings.sql_database}", kind=SpanKind.CLIENT) as span:
        span.set_attribute("db.system", "mssql")
        span.set_attribute("db.name", settings.sql_database)
        span.set_attribute("db.operation", operation)
        span.set_attribute("db.statement", sql)
        span.set_attribute("server.address", settings.sql_server_fqdn)
        span.set_attribute("server.port", 1433)
        with _connection() as connection:
            cursor = connection.cursor()
            try:
                cursor.execute(sql, *params)
                if not fetch:
                    return []
                columns = [column[0] for column in cursor.description]
                return [dict(zip(columns, row)) for row in cursor.fetchall()]
            finally:
                cursor.close()


def ensure_schema() -> None:
    global _schema_ready
    if _schema_ready:
        return
    with _schema_lock:
        if not _schema_ready:
            _run("CREATE TABLE", SCHEMA, (), fetch=False)
            _schema_ready = True


def execute(operation: str, statement: str, *params: Any) -> None:
    ensure_schema()
    _run(operation, statement, params, fetch=False)


def query(operation: str, statement: str, *params: Any) -> list:
    ensure_schema()
    return _run(operation, statement, params, fetch=True)
