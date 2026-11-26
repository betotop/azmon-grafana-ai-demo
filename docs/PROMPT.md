# Prompt de la demo (validado)

Este es el prompt con el que se generó el repositorio, ya corregido con lo que arrojó la
validación contra la documentación de Microsoft Learn y un despliegue real (noviembre de 2026).
Sirve para regenerar o extender la demo con un agente de código (Claude Code, GitHub Copilot, etc.).

## Qué cambió respecto al prompt original

| Tema | Prompt original | Corrección | Motivo |
|---|---|---|---|
| Región | East US 2 | Parámetro, con verificación previa. Probado en **Central US** | El Observability Agent se documenta solo para 9 regiones (East US 2 no está) y Azure SQL está restringido por región en muchas suscripciones internas y de sandbox |
| Dynamic thresholds | "Dispara el dynamic threshold" en vivo | Alertas dinámicas **más** alertas estáticas gemelas | Una regla dinámica no dispara hasta tener 3 días y 30 muestras de historia |
| Smart detection | "activo" | Regla Failure Anomalies declarada y ligada al action group | Se crea sola, pero aprende 24 h antes de detectar |
| Azure Monitor Workspace | "Managed Prometheus" | La API le envía métricas OpenTelemetry por **OTLP directo** | Sin AKS nadie escribe en el workspace y los paneles PromQL quedarían vacíos |
| Observability Agent | "preview" | Chat e investigaciones: **GA** (junio 2026, facturado en Azure Agent Credits). Operación autónoma (recurso `observabilityAgents`): **preview**, opcional | Cambió el estado del producto |
| Asociación suscripción y workspace | "automatiza o documenta" | Automatizada en el hook postprovision con `Microsoft.Monitor/settings/default` | Existe API REST; no hay recurso Bicep documentado |
| Grafana MCP | "configura" | Viene integrado en `<endpoint>/api/azure-mcp`; solo se documenta el cliente | No requiere habilitarse |
| Docker | (implícito) | `remoteBuild: true` (ACR Tasks) | Sandbox y equipos sin Docker Desktop |
| SQL sin passwords | Entra-only | Entra-only con la identidad administrada de la API como administrador | Evita `sqlcmd` y scripts con shared keys, bloqueados por política |
| Logs de Container Apps | (implícito) | Destino `azure-monitor` y diagnostic setting | Evita la shared key del workspace |
| Modelo pequeño | (no especificado) | `gpt-5.4-mini` por parámetro | `gpt-4o-mini` está en retiro |
| Red | Acceso público | Virtual network, private endpoints para SQL, Storage y Key Vault, y Container Apps integrado a la red | Las suscripciones gobernadas (MCAPS) apagan el acceso público de esos servicios aunque la plantilla pida lo contrario; el primer despliegue falló por eso |
| Llave de `/admin/chaos` | Solo en Key Vault | En Key Vault (la lee la API) y en el ambiente local de azd | Con Key Vault privado, el script no puede leerla desde el equipo de quien presenta |

## Prompt

```
Actúa como arquitecto de soluciones Azure experto en observabilidad (Azure Monitor, Azure Managed Grafana,
OpenTelemetry) e IaC. Necesito una demo para clientes que se aprovisione con un solo `azd up` en menos de
20 minutos y se destruya con `azd down --purge`.

## Objetivo
Mostrar observabilidad full-stack sobre varios recursos de Azure, visualizada en Azure Managed Grafana, y cómo
la IA de Azure Monitor detecta, correlaciona e investiga un incidente inyectado en vivo.

## Antes de escribir código
1. Revisa la documentación actual de Microsoft Learn. Confirma API versions de Bicep, disponibilidad por región
   y si cada función está en GA o en preview. No confíes en tu memoria para funciones de menos de un año.
2. Verifica contra la suscripción real, no contra la documentación: providers registrados, permisos para asignar
   roles, cuota del modelo y sobre todo si Azure SQL se puede crear en la región
   (`Microsoft.Sql/locations/<region>/capabilities`).
3. Elige una región que cumpla todo: Azure SQL disponible para la suscripción y dentro de la lista del
   Azure Copilot Observability Agent (australiaeast, canadacentral, centralus, eastasia, eastus, southcentralus,
   uksouth, westcentralus, westeurope). Muéstrame el plan de recursos con tiempo y costo aproximado por día.

## Arquitectura (template azd + Bicep modular, scope de suscripción)
Núcleo (siempre):
- Log Analytics workspace (retención 30 días, daily cap 1 GB)
- Application Insights basado en workspace, con autenticación local deshabilitada (ingesta con Entra ID)
- Azure Monitor Workspace: almacén de Managed Prometheus y de los issues de Azure Monitor
- Data collection endpoint y rule para ingesta OTLP directa de métricas OpenTelemetry hacia ese workspace
- Azure Managed Grafana Standard, última versión mayor disponible, identidad administrada, integrado con el
  Azure Monitor Workspace
- Azure Container Registry Basic; la imagen se construye con ACR Tasks (`remoteBuild: true`), sin Docker local
- Azure Container Apps (environment y 1 app, 1 réplica): API "Contoso Orders" en Python 3.12 y FastAPI,
  instrumentada con Azure Monitor OpenTelemetry Distro. Logs del environment con destino `azure-monitor`
- Azure SQL Database serverless con auto-pause y autenticación solo Entra (la identidad de la API es admin)
- Storage Account (blob para recibos, sin shared keys) y Key Vault (RBAC)
- Virtual network con private endpoints y zonas DNS privadas para SQL, Blob y Key Vault, los tres sin acceso
  público; el environment de Container Apps integrado a esa red (ingress público)
- Diagnostic settings de todos los recursos hacia Log Analytics
Opcionales (parámetros bool, default false):
- enableOpenAI: Microsoft Foundry con un modelo pequeño vigente; la API lo usa en /recommend y emite telemetría
  con las convenciones semánticas GenAI de OpenTelemetry (tokens, latencia, trazas)
- enableAks: AKS Automatic con Managed Prometheus y Container insights
- enableLoadTesting: Azure Load Testing con una prueba Locust básica
- enableObservabilityAgent (preview): recurso Microsoft.Monitor/observabilityAgents que crea issues solo;
  investigación automática apagada por default porque consume Azure Agent Credits
- enableBaselineTraffic: tráfico sintético de bajo volumen para que dynamic thresholds y la detección de
  anomalías tengan línea base (mantiene SQL despierto, cuesta más)

## La app
- Endpoints: GET /health (no toca SQL), POST /orders (SQL y Blob), GET /orders, GET /orders/{id}, GET /products,
  GET /recommend (modelo si existe, reglas si no)
- /admin/chaos protegido con una llave guardada en Key Vault que la API lee con su identidad administrada.
  El preflight la genera una vez por ambiente y la deja también en el ambiente local de azd para chaos.sh.
  Modos: latency (WAITFOR real en SQL), errors (HTTP 500 al 30% con excepción), dependency (Storage 404), off
- Cada cambio de modo deja una traza "chaos mode changed" y un atributo chaos.mode en el span del request
- Todo con managed identity; ningún secreto en código ni en variables de entorno

## Alertas y AIOps
- Metric alerts con Dynamic Thresholds sobre tiempo de respuesta y requests fallidos
- Sus gemelas con umbral estático, que disparan en minutos en un despliegue nuevo
- Log alert (KQL) sobre tasa de excepciones, con scope en Application Insights
- Smart detection (Failure Anomalies) ligado al action group
- Prueba de disponibilidad estándar sobre /health
- Action group con correo (parámetro alertEmail)
- Hook postprovision: asocia la suscripción al Azure Monitor Workspace
  (PUT /subscriptions/{id}/providers/Microsoft.Monitor/settings/default) solo si no hay otro asociado, y la quita
  en predown. Es requisito para crear issues e investigar con el Observability Agent

## Grafana (dashboards como código en /grafana/dashboards, importados en el hook postprovision)
1. Golden signals: requests, p95, error rate, disponibilidad, dependencias (SQL, Storage, Key Vault, OpenAI)
   y paneles PromQL sobre las métricas OTLP
2. Infra: Container Apps, SQL, Storage, Key Vault (y referencia a los dashboards prebuilt de Azure)
3. AI Insights: KQL con series_decompose_anomalies y series_decompose_forecast sobre latencia y errores, alertas
   activas vía Azure Resource Graph, bitácora de fallas inyectadas y telemetría GenAI
4. FinOps de observabilidad: ingesta por tabla (_BilledSize y tabla Usage), costo estimado y top tablas
Todos con una anotación que marca cada falla inyectada.
Roles: la MI de Grafana recibe Monitoring Reader en el RG y Monitoring Data Reader en el AMW; quien despliega
recibe Grafana Admin. La importación usa solo `az rest` (sin extensiones ni jq).
Documenta el servidor MCP integrado de Azure Managed Grafana (<endpoint>/api/azure-mcp) para VS Code, Claude Code
y Microsoft Foundry.

## Scripts
- scripts/preflight.sh (preprovision): providers, disponibilidad de SQL en la región, región del agente
- scripts/traffic.sh: genera tráfico realista durante N minutos
- scripts/chaos.sh <modo>: activa o desactiva las fallas leyendo la llave de Key Vault
- scripts/postprovision.sh: asocia la suscripción, importa dashboards, genera .vscode/mcp.json e imprime URLs
- Todos los `az` que no van a ARM llevan --subscription explícito (equipos con varias cuentas)

## Entregables
- azure.yaml, infra/ (main.bicep y módulos), src/api, grafana/, scripts/, .devcontainer
- README.md en español: prerequisitos, azd up, costos, limpieza, solución de problemas
- docs/GUION-DEMO.md en español: demo de 20 minutos por actos, con 5 prompts para el Observability Agent,
  5 para el agente con Grafana MCP y un plan B por si una función no está disponible en el tenant

## Reglas
- Código y comentarios en inglés; documentación en español
- Nombres basados en el environment de azd, con tags (demo=azmon-grafana-ai, owner)
- Idempotente, mínimo privilegio, sin secretos
- Marca claramente qué está en preview y qué tiene costo extra
- Valida con `bicep build` y `azd provision --preview` sin errores, y después con un despliegue real:
  prueba cada modo de falla y comprueba con consultas que cada panel devuelve datos
```
