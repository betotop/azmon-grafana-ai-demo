# Consultas KQL para la demo

Consultas listas para ejecutar en **Log Analytics** frente al cliente. Cuentan la misma historia que el
[guion](GUION-DEMO.md): estado del servicio, diagnóstico de la falla, analítica con machine learning, impacto en el
negocio, recursos de Azure y costo.

**Dónde ejecutarlas:** portal de Azure, el workspace `log-...` del resource group de la demo, sección **Logs**, en
modo KQL. No uses la vista Logs de Application Insights: ahí las tablas se llaman distinto (`requests` en vez de
`AppRequests`).

**Antes de mostrarlas:** genera datos con `./scripts/traffic.sh 30 3` y recorre al menos un modo de falla con
`./scripts/chaos.sh`. Cada consulta empieza con `let periodo = 3h;`: ajústalo a la ventana que quieras mostrar.

Las consultas marcadas con gráfica usan `render`; el portal dibuja el resultado en la pestaña **Chart**.


## 1. Estado del servicio

### Señales doradas por operación

Una fila por operación con tráfico, errores y latencia. Es la foto del servicio en una sola consulta.

```kusto
let periodo = 3h;
AppRequests
| where TimeGenerated > ago(periodo) and Name !has "/health"
| summarize Solicitudes = sum(ItemCount),
            Fallidas = sumif(ItemCount, Success == false),
            PromedioMs = round(avg(DurationMs), 0),
            P95Ms = round(percentile(DurationMs, 95), 0)
    by Operacion = Name
| extend PorcentajeError = round(100.0 * Fallidas / Solicitudes, 2)
| order by Solicitudes desc
```

### Latencia p95 por modo de falla (gráfica)

Cada color es un modo de falla. La serie `latency` se separa del resto en cuanto se inyecta la falla.

```kusto
let periodo = 3h;
AppRequests
| where TimeGenerated > ago(periodo) and Name !has "/health"
| summarize P95Ms = percentile(DurationMs, 95)
    by bin(TimeGenerated, 1m), Modo = tostring(Properties["chaos.mode"])
| render timechart with (title = "Latencia p95 por modo de falla")
```

### Porcentaje de error por minuto (gráfica)

La tasa de error sube al 25-30% con `errors` y por encima del 50% con `dependency`.

```kusto
let periodo = 3h;
AppRequests
| where TimeGenerated > ago(periodo) and Name !has "/health"
| summarize Solicitudes = sum(ItemCount), Fallidas = sumif(ItemCount, Success == false)
    by bin(TimeGenerated, 1m)
| project TimeGenerated, PorcentajeError = round(100.0 * Fallidas / Solicitudes, 1)
| render timechart with (title = "Porcentaje de error")
```

### Disponibilidad sintética por región

La prueba de disponibilidad llama a `/health` desde tres regiones. Las fallas inyectadas no la mueven (solo baja si la app deja de responder, por ejemplo durante un despliegue): una prueba de ping no basta para medir la experiencia real.

```kusto
let periodo = 3h;
AppAvailabilityResults
| where TimeGenerated > ago(periodo)
| summarize Pruebas = count(), Exitosas = countif(Success == true), LatenciaMs = round(avg(DurationMs), 0)
    by Region = Location
| extend Disponibilidad = round(100.0 * Exitosas / Pruebas, 2)
```


## 2. Diagnóstico de la falla

### ¿Qué dependencia es la culpable?

Cruza cada dependencia con el modo de falla del request que la originó. Con `latency` el p95 de SQL pasa de milisegundos a 4 segundos; con `dependency` las fallas aparecen en Azure blob.

```kusto
let periodo = 3h;
AppDependencies
| where TimeGenerated > ago(periodo) and DependencyType != "InProc"
| join kind=inner (
    AppRequests
    | where TimeGenerated > ago(periodo)
    | project OperationId, Modo = tostring(Properties["chaos.mode"])
  ) on OperationId
| extend Fallo = Success == false or toint(ResultCode) >= 400
| summarize Llamadas = sum(ItemCount),
            Fallidas = sumif(ItemCount, Fallo),
            P95Ms = round(percentile(DurationMs, 95), 0)
    by Dependencia = DependencyType, Modo
| order by Dependencia asc, Modo asc
```

### Traza de punta a punta de la transacción con el SQL más lento

Busca la llamada a SQL más lenta y muestra cada paso de esa transacción. Con `latency`, la columna Detalle revela la causa: la sentencia trae un `WAITFOR DELAY`.

```kusto
let periodo = 3h;
let operacion = toscalar(
    AppDependencies
    | where TimeGenerated > ago(periodo) and DependencyType == "SQL"
    | top 1 by DurationMs desc
    | project OperationId);
union AppRequests, AppDependencies
| where TimeGenerated > ago(periodo) and OperationId == operacion
| where Type == "AppRequests" or DependencyType != "InProc"
| project TimeGenerated,
          Tipo = iff(Type == "AppRequests", "Request", DependencyType),
          Nombre = Name,
          DuracionMs = round(DurationMs, 0),
          Exito = Success,
          Detalle = substring(coalesce(Data, Url), 0, 110)
| order by TimeGenerated asc
```

### Excepciones: cuáles, cuántas y desde cuándo

Una fila por tipo de excepción, con la primera y la última aparición y un mensaje de ejemplo. Sirve para fechar el inicio del incidente.

```kusto
let periodo = 3h;
AppExceptions
| where TimeGenerated > ago(periodo)
| summarize Total = sum(ItemCount),
            Primera = min(TimeGenerated),
            Ultima = max(TimeGenerated),
            Ejemplo = take_any(substring(OuterMessage, 0, 110))
    by Tipo = ExceptionType
| order by Total desc
```

### ¿Qué cambió? Bitácora de fallas inyectadas

Cada cambio de modo deja una traza. Es el rastro que conecta el síntoma con el cambio que lo causó.

```kusto
let periodo = 3h;
AppTraces
| where TimeGenerated > ago(periodo) and Message startswith "chaos mode changed"
| project TimeGenerated, Cambio = Message
| order by TimeGenerated asc
```


## 3. Analítica con machine learning integrado

### Detección de anomalías en la latencia (gráfica)

`series_decompose_anomalies` aprende la línea base y marca los puntos que se salen de ella, sin definir umbrales. Es la misma idea de los dynamic thresholds de las alertas.

```kusto
let periodo = 3h;
AppRequests
| where TimeGenerated > ago(periodo) and Name !has "/health"
| make-series P95Ms = percentile(DurationMs, 95) default = 0
    on TimeGenerated from ago(periodo) to now() step 2m
| extend (Anomalia, Puntaje, LineaBase) = series_decompose_anomalies(P95Ms, 2.5, -1, "linefit")
| render anomalychart with (anomalycolumns = Anomalia, title = "Latencia p95: anomalías detectadas")
```

### Pronóstico de tráfico a una hora (gráfica)

`series_decompose_forecast` proyecta la serie hacia adelante. Útil para planear capacidad; se ve mejor con varias horas de tráfico continuo.

```kusto
let periodo = 3h;
let paso = 5m;
let horizonte = 1h;
AppRequests
| where TimeGenerated > ago(periodo) and Name !has "/health"
| make-series Solicitudes = sum(ItemCount) default = 0
    on TimeGenerated from ago(periodo) to now() + horizonte step paso
| extend Pronostico = series_decompose_forecast(Solicitudes, toint(horizonte / paso))
| render timechart with (title = "Tráfico: real y pronóstico a 1 hora")
```

### Consumo del modelo de IA: tokens y latencia

Telemetría GenAI de OpenTelemetry: llamadas, tokens de entrada y salida y latencia por modelo. Requiere `ENABLE_OPENAI=true`.

```kusto
let periodo = 3h;
AppDependencies
| where TimeGenerated > ago(periodo) and isnotempty(Properties["gen_ai.request.model"])
| summarize Llamadas = sum(ItemCount),
            TokensEntrada = sum(tolong(Properties["gen_ai.usage.input_tokens"])),
            TokensSalida = sum(tolong(Properties["gen_ai.usage.output_tokens"])),
            P95Ms = round(percentile(DurationMs, 95), 0)
    by Modelo = tostring(Properties["gen_ai.request.model"])
```


## 4. Impacto en el negocio

### Ingresos por minuto (gráfica)

Una métrica de negocio emitida por la app con OpenTelemetry. Durante `errors` y `dependency` se ve cuánto ingreso se deja de capturar.

```kusto
let periodo = 3h;
AppMetrics
| where TimeGenerated > ago(periodo) and Name == "contoso.orders.value"
| summarize IngresosUSD = round(sum(Sum), 0) by bin(TimeGenerated, 1m)
| render columnchart with (title = "Ingresos por minuto (USD)")
```

### Pedidos por cliente y producto, extraídos de los logs

`parse` convierte texto libre de los logs en columnas. No hizo falta cambiar la aplicación.

```kusto
let periodo = 3h;
AppTraces
| where TimeGenerated > ago(periodo) and Message startswith "order "
| parse Message with "order " Pedido " created for " Cliente " (" Producto " x" Cantidad:int ")"
| summarize Pedidos = count(), Unidades = sum(Cantidad) by Cliente, Producto
| top 15 by Pedidos desc
```


## 5. Recursos de Azure

### Storage: operaciones y errores

Logs de recursos de Blob Storage. Con `dependency` aparecen los `PutBlob` con 404 (ContainerNotFound).

```kusto
let periodo = 3h;
StorageBlobLogs
| where TimeGenerated > ago(periodo)
| summarize Operaciones = count(), LatenciaMs = round(avg(DurationMs), 1)
    by Operacion = OperationName, Codigo = StatusCode, Estado = StatusText
| order by Operaciones desc
```

### Key Vault: quién leyó el secreto

Auditoría de acceso a secretos: qué identidad, desde qué IP y con qué resultado. La IP es privada porque la API entra por private endpoint.

```kusto
let periodo = 3h;
AZKVAuditLogs
| where TimeGenerated > ago(periodo)
| summarize Llamadas = count(), Ultima = max(TimeGenerated)
    by Operacion = OperationName, Resultado = ResultSignature,
       IdentidadAppId = tostring(Identity.claim.appid), IpOrigen = CallerIpAddress
| order by Ultima desc
```

### Azure SQL: métricas de plataforma (gráfica)

Las métricas de plataforma también llegan al workspace por diagnostic settings y se consultan con KQL junto a los logs.

```kusto
let periodo = 3h;
AzureMetrics
| where TimeGenerated > ago(periodo) and ResourceProvider == "MICROSOFT.SQL"
| where MetricName in ("cpu_percent", "connection_successful")
| summarize Valor = avg(Average) by bin(TimeGenerated, 5m), Metrica = MetricName
| render timechart with (title = "Azure SQL: CPU y conexiones")
```

### Container Apps: advertencias y errores del contenedor

Salida de consola del contenedor, filtrada a lo que importa.

```kusto
let periodo = 3h;
ContainerAppConsoleLogs
| where TimeGenerated > ago(periodo)
| where Log has_any ("WARNING", "ERROR", "Traceback")
| project TimeGenerated, Contenedor = ContainerName, Log = substring(Log, 0, 200)
| order by TimeGenerated desc
| take 50
```


## 6. FinOps de la observabilidad

### ¿Cuánto cuesta observar? Ingesta y costo por tabla

Volumen facturable por tabla en las últimas 24 horas y costo estimado a USD 2.30 por GB. Muestra dónde conviene muestrear o pasar a Basic logs: durante las fallas, los stack traces inflan los logs de consola del contenedor.

```kusto
union *
| where TimeGenerated > ago(24h) and _IsBillable == true
| summarize Registros = count(), MB = round(sum(_BilledSize) / 1e6, 2) by Tabla = Type
| extend CostoEstimadoUSD = round(MB / 1000 * 2.30, 4)
| order by MB desc
```
