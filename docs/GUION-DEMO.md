# Guion de la demo (20 minutos)

**Historia:** Contoso Orders es una API de pedidos en Azure Container Apps que usa Azure SQL, Blob Storage,
Key Vault y, opcionalmente, un modelo de Microsoft Foundry. Vamos a verla sana en Grafana, romperla en vivo y
dejar que la IA de Azure Monitor encuentre la causa.

**Mensaje para el cliente:** una sola plataforma (Azure Monitor) recibe toda la telemetría en estándares abiertos
(OpenTelemetry, PromQL, KQL); Grafana la muestra; la IA la detecta, la correlaciona y la investiga; y un agente
puede consultarla en lenguaje natural.

## Preparación

### Tres días antes (recomendado)

Los dynamic thresholds no disparan hasta tener **3 días y 30 muestras** de historia, y Failure Anomalies aprende
durante 24 horas. Para que el acto 3 muestre la alerta dinámica real:

```bash
azd env set ENABLE_BASELINE_TRAFFIC true
```

```bash
azd up
```

Esto mantiene SQL despierto (unos USD 6 más al día). Si aprovisionas el mismo día, la demo funciona igual: las
alertas gemelas de umbral estático disparan en 2 a 5 minutos y la banda dinámica se enseña en el portal.

### 30 minutos antes

1. Genera tráfico, que además despierta la base de datos serverless:

   ```bash
   ./scripts/traffic.sh 45 3
   ```

2. Abre en pestañas, con la cuenta del tenant donde desplegaste:
   - Grafana, carpeta **Azure Monitor AI Demo** (la URL la imprime `./scripts/show-urls.sh`)
   - Portal de Azure: Application Insights y la página **Alerts** del resource group
   - VS Code con el repo abierto y `.vscode/mcp.json` iniciado, o Claude Code con el MCP agregado
     (`./scripts/grafana-mcp.sh`)
3. Confirma que no hay fallas activas:

   ```bash
   ./scripts/chaos.sh status
   ```

4. En Grafana deja los dashboards con auto-refresh de 30 segundos.

## Acto 1. Estado sano en Grafana (3 min)

Dashboard **1. Golden signals**.

- Las cuatro señales doradas: tráfico, latencia p95, tasa de error y saturación por operación.
- Disponibilidad: una prueba sintética llama a `/health` desde tres regiones.
- Dependencias: SQL, Blob Storage, Key Vault y el modelo. Todo sale de trazas OpenTelemetry; no hay agentes ni
  SDK propietario.
- Última fila: las mismas métricas OpenTelemetry consultadas con **PromQL** desde el Azure Monitor Workspace.
  La app las envía por OTLP directo, sin colector ni Kubernetes.

Di: *"Ningún secreto en esta app. La identidad administrada autentica contra SQL, Storage, Key Vault, el modelo y
también contra Application Insights."*

Pasa rápido por **2. Infrastructure**: métricas de plataforma y logs de recursos de cada servicio, más los
dashboards prebuilt de Azure que trae Managed Grafana.

## Acto 2. Inyectar la falla (2 min)

```bash
./scripts/chaos.sh latency
```

Cada consulta SQL tarda ahora de 2 a 4 segundos (un `WAITFOR` real en la base de datos). Vuelve a Grafana:

- La anotación roja marca el momento exacto del cambio.
- La latencia p95 sube; en **Dependencies** se ve que la culpable es SQL y no Storage ni la app.

Variante si quieres errores en vez de lentitud: `./scripts/chaos.sh errors` (30% de HTTP 500 con excepción) o
`./scripts/chaos.sh dependency` (Storage devuelve 404 y la API responde 502).

## Acto 3. La alerta dispara (3 min)

Portal de Azure, **Alerts** del resource group.

- `contoso-orders-response-time-static` dispara en 2 a 5 minutos.
- Abre `contoso-orders-response-time-dynamic`: enseña la **banda de dynamic thresholds**. Azure Monitor aprende
  el patrón de la métrica (hora del día, día de la semana) y no hay que adivinar umbrales. Con 3 días de historia
  esta regla es la que dispara.
- Si usaste `errors`: también dispara `contoso-orders-exception-rate`, una alerta de logs escrita en KQL.
- Menciona Failure Anomalies (smart detection): detecta subidas anómalas de fallas sin configurar nada.

## Acto 4. El Observability Agent investiga (5 min)

En la alerta disparada selecciona **Investigate**. El Azure Copilot Observability Agent crea un **issue** de
Azure Monitor, correlaciona alertas, métricas, logs, trazas y cambios, y devuelve hipótesis con evidencia.

- La primera vez pide un Azure Monitor Workspace para guardar los issues: el hook de `azd` ya asoció la
  suscripción, así que no debe preguntar.
- Enseña el resumen, las hipótesis, la evidencia (la dependencia SQL lenta) y la línea de tiempo.
- Con `ENABLE_OBSERVABILITY_AGENT=true` (preview) el issue ya existe: el agente agrupó las alertas solo.

### Prompts para el Observability Agent

Escríbelos en Azure Copilot, con el recurso de Application Insights o el issue en contexto:

1. `What changed shortly before the incident started?`
2. `Which dependencies are most correlated with this latency spike?`
3. `Are there related alerts or configuration changes that explain this behavior?`
4. `Show me the slowest operations of the last 30 minutes and what they have in common.`
5. `Summarize this issue for an executive update: impact, probable cause and next steps.`

Di: *"El agente no remedia solo: propone, con evidencia, y cada investigación profunda consume Azure Agent Credits."*

## Acto 5. Grafana muestra la anomalía correlacionada (3 min)

Dashboard **3. AI insights**.

- **Anomalías**: puntos rojos calculados con `series_decompose_anomalies` en KQL sobre latencia y errores, contra
  una línea base punteada. Es la misma idea de los dynamic thresholds, pero en tu propia consulta.
- **Forecast**: `series_decompose_forecast` proyecta latencia y tráfico dos horas hacia adelante.
- **Alertas**: la tabla sale de Azure Resource Graph; la alerta del acto 3 aparece como `Fired`.
- **What changed**: la bitácora de fallas inyectadas coincide con el inicio de la anomalía.
- Con el modelo habilitado: tokens, latencia y llamadas por modelo (telemetría GenAI).

## Acto 6. Preguntarle al agente vía Grafana MCP (3 min)

Azure Managed Grafana trae un servidor MCP integrado en `<endpoint>/api/azure-mcp`. El agente consulta con tus
permisos de Grafana y a través de los data sources de Grafana.

En VS Code (Copilot en modo agente) o en Claude Code:

1. `Usa Grafana para decirme cuál fue la latencia p95 de la API Contoso Orders en la última hora y cuándo empezó a subir.`
2. `¿Qué dependencia de la API está fallando o lenta ahora mismo? Muéstrame evidencia de Application Insights.`
3. `Busca los dashboards de la carpeta "Azure Monitor AI Demo" y resume qué muestra cada uno.`
4. `Consulta Azure Resource Graph: ¿qué alertas están disparadas en el resource group de la demo?`
5. `Con PromQL sobre el Azure Monitor Workspace, grafica los pedidos creados por minuto por producto y dime cuál domina.`

Di: *"El dashboard ya no es solo para humanos. El mismo acceso gobernado sirve a un agente."*

## Acto 7. Resolver y cerrar con FinOps (1 min)

```bash
./scripts/chaos.sh off
```

- En Golden signals la latencia vuelve a la línea base; la alerta pasa a `Resolved` sola (auto-mitigate).
- Dashboard **4. Observability FinOps**: cuánto ingiere la demo, qué tablas pesan, costo estimado y proyección
  mensual. El daily cap de 1 GB evita sorpresas.

Cierre: *"Detectamos, correlacionamos, investigamos y resolvimos sin salir de Azure Monitor, y sabemos cuánto
cuesta observarlo."*

## Plan B

| Si falla | Haz esto |
|---|---|
| **Investigate** no aparece o Azure Copilot no está habilitado en el tenant | Enseña la correlación a mano: Application Insights, **Failures** y **Performance**, luego el dashboard 3. Usa los prompts del acto 6 con el agente de Grafana MCP, que no depende de Azure Copilot |
| El agente pide asociar un workspace | Elige el `amw-...` del resource group. Requiere Contributor en la suscripción. Comando manual en el README, sección Solución de problemas |
| La alerta dinámica no dispara | Es lo esperado con menos de 3 días de historia. Usa la alerta `-static` y enseña la banda dinámica en la regla |
| La alerta estática tarda | Las métricas de Application Insights tienen de 1 a 3 minutos de retraso. Mientras, enseña Live Metrics en Application Insights |
| El cliente MCP no conecta | `./scripts/grafana-mcp.sh test` valida el endpoint. Si el token venció (dura cerca de 1 hora) vuelve a agregar el servidor. Alternativa sin instancia: `https://mcp.dashboard.azure.com` |
| Los paneles PromQL están vacíos | El data source de Prometheus tarda unos minutos en aparecer tras el despliegue: `./scripts/import-dashboards.sh`. Los paneles KQL no dependen de él |
| Los primeros requests fallan o tardan | La base de datos serverless estaba pausada; se reanuda en cerca de un minuto. Por eso el tráfico se lanza 30 minutos antes |
| Grafana pide permisos | Entra con la cuenta del tenant donde desplegaste; el rol Grafana Admin tarda unos minutos en propagarse |
| El modo `errors` no genera suficientes fallas | Sube el tráfico: `./scripts/traffic.sh 10 6` |

## Estado de las funciones (noviembre de 2026)

| Función | Estado | Costo |
|---|---|---|
| Azure Managed Grafana Standard y su servidor MCP | GA | Por instancia y por usuario activo |
| Ingesta OTLP directa a Azure Monitor | GA | Por muestras de métricas |
| Dynamic thresholds en metric alerts | GA | Extra por serie con umbral dinámico |
| Smart detection (Failure Anomalies) | GA | Incluido |
| Observability Agent: chat e investigaciones | GA | Azure Agent Credits por uso |
| Azure Monitor issues | La documentación aún lo marca preview en algunas páginas | Incluido; las investigaciones consumen créditos |
| Observability Agent: operación autónoma (recurso) | **Preview** | Créditos si investiga solo |
| Azure SRE Agent dentro de Managed Grafana | **Preview** (no incluido en la plantilla) | Aparte |
