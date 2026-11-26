# Azure Monitor + Azure Managed Grafana + IA: demo de observabilidad

Demo lista para clientes que se aprovisiona con un solo `azd up` (de 10 a 15 minutos) y se elimina con
`azd down --purge`. Muestra observabilidad full-stack sobre varios recursos de Azure, visualizada en
**Azure Managed Grafana**, y cómo la IA de **Azure Monitor** detecta, correlaciona e investiga un incidente
que tú inyectas en vivo.

- **Guion de 20 minutos:** [docs/GUION-DEMO.md](docs/GUION-DEMO.md)
- **Consultas KQL para mostrar en Log Analytics:** [docs/CONSULTAS-KQL.md](docs/CONSULTAS-KQL.md)
- **Prompt con el que se generó (validado):** [docs/PROMPT.md](docs/PROMPT.md)

## Qué vas a mostrar

1. Señales doradas de una API real en Grafana, a partir de trazas OpenTelemetry.
2. Una falla inyectada (SQL lenta, errores 500 o Storage caído) y cómo aparece en cada capa.
3. Alertas con **dynamic thresholds**, una alerta de logs en KQL y smart detection.
4. El **Azure Copilot Observability Agent** investigando la alerta y creando un issue.
5. Detección de anomalías y forecast con KQL (`series_decompose_anomalies`, `series_decompose_forecast`).
6. Un agente (VS Code, Claude Code o Microsoft Foundry) consultando la telemetría en lenguaje natural por el
   **servidor MCP integrado de Grafana**.
7. FinOps de la observabilidad: cuánto ingieres, qué tabla pesa y cuánto cuesta.

## Arquitectura

```mermaid
flowchart LR
  user([Tráfico y fallas<br/>scripts/traffic.sh, chaos.sh]) --> api

  subgraph vnet[Virtual network]
    api[Container Apps<br/>API Contoso Orders<br/>Python + FastAPI + OpenTelemetry]
    pe[Private endpoints]
  end

  api --> pe
  pe --> sql[(Azure SQL<br/>serverless)]
  pe --> blob[(Blob Storage<br/>recibos)]
  pe --> kv[Key Vault<br/>llave de chaos]
  api -. opcional .-> oai[Microsoft Foundry<br/>modelo pequeño]

  api -- trazas, logs, métricas --> appi[Application Insights]
  api -- métricas OTLP --> amw[Azure Monitor workspace<br/>Prometheus + issues]
  appi --> law[(Log Analytics)]
  sql & blob & kv & oai -- diagnostic settings --> law

  law --> alerts[Alertas<br/>dynamic thresholds, KQL,<br/>smart detection]
  alerts --> agent[Azure Copilot<br/>Observability Agent]
  agent --> amw

  law --> grafana[Azure Managed Grafana<br/>4 dashboards + MCP]
  amw --> grafana
  grafana --> mcp([Agente por MCP<br/>VS Code, Claude Code, Foundry])
```

Todo usa identidad administrada. No hay passwords, llaves de almacenamiento ni connection strings secretos:
SQL es solo Entra, Storage no acepta shared keys y Application Insights rechaza telemetría sin token de Entra.
SQL, Storage y Key Vault no tienen acceso público; la API los alcanza por private endpoints.

## Recursos

| Recurso | Para qué | Notas |
|---|---|---|
| Log Analytics workspace | Logs, trazas y diagnósticos | Retención 30 días, daily cap 1 GB |
| Application Insights | APM de la API | Basado en workspace, autenticación local deshabilitada |
| Azure Monitor workspace | Métricas Prometheus y almacén de issues | Recibe métricas OpenTelemetry por OTLP directo |
| Azure Managed Grafana (Standard) | Dashboards y servidor MCP | Identidad administrada, integrado al Azure Monitor workspace |
| Container Apps y Container Registry | API Contoso Orders | La imagen se construye en ACR: no necesitas Docker |
| Azure SQL Database serverless | Pedidos | Auto-pause, solo Entra, private endpoint |
| Storage account y Key Vault | Recibos y la llave de `/admin/chaos` | Private endpoints, RBAC |
| Alertas, action group y prueba de disponibilidad | AIOps | 2 dinámicas, 2 estáticas, 1 de logs, Failure Anomalies |
| Virtual network, 3 private endpoints y 3 zonas DNS privadas | Camino de datos privado | Necesario en suscripciones con políticas que apagan el acceso público |

### Opcionales

Se activan con `azd env set <VARIABLE> true` antes de `azd up`. Todos están apagados por defecto.

| Variable | Qué agrega | Costo o estado |
|---|---|---|
| `ENABLE_OPENAI` | Microsoft Foundry con `gpt-5.4-mini`; `/recommend` genera telemetría GenAI | Pago por token |
| `ENABLE_BASELINE_TRAFFIC` | Tráfico sintético continuo para que dynamic thresholds y anomalías tengan línea base | Mantiene SQL despierto (unos USD 6 al día) |
| `ENABLE_OBSERVABILITY_AGENT` | Recurso del Observability Agent que agrupa alertas en issues por sí solo | **Preview** |
| `OBSERVABILITY_AGENT_AUTO_INVESTIGATE` | El agente además investiga solo cada issue | **Preview**, consume Azure Agent Credits |
| `ENABLE_AKS` | AKS Automatic con Managed Prometheus y Container insights | Costo alto, suma unos 10 minutos |
| `ENABLE_LOAD_TESTING` | Azure Load Testing y una prueba Locust (`scripts/loadtest.sh`) | Por hora de usuario virtual |

Otras variables: `ALERT_EMAIL` (correo del action group), `DEMO_OWNER` (tag `owner`), `API_MIN_REPLICAS`
(1 por defecto; 0 permite escalar a cero), `GRAFANA_MAJOR_VERSION`, `ENABLE_OTLP_METRICS` (true por defecto).

## Prerrequisitos

- Una suscripción de Azure donde seas **Owner**, o Contributor más User Access Administrator: la plantilla
  asigna roles.
- [Azure CLI](https://aka.ms/azcli) 2.60 o superior y [Azure Developer CLI](https://aka.ms/azd) 1.20 o superior.
- Bash: macOS, Linux, WSL o **GitHub Codespaces**. El repo trae un dev container con todo instalado.
- No necesitas Docker, `jq`, `sqlcmd` ni extensiones de `az`.

## Despliegue

```bash
az login
```

```bash
azd auth login
```

```bash
azd init -t betotop/azmon-grafana-ai-demo
```

```bash
azd env set AZURE_LOCATION centralus
```

```bash
azd env set ALERT_EMAIL tu-correo@ejemplo.com
```

```bash
azd up
```

Si ya clonaste el repo, omite `azd init` y usa `azd env new <nombre>`.

`azd up` verifica la suscripción (providers, disponibilidad de SQL en la región), crea la infraestructura,
asocia la suscripción al Azure Monitor workspace, importa los dashboards, construye la imagen en ACR, despliega
la API e imprime las URLs.

**Región.** Usa una donde tu suscripción pueda crear Azure SQL y que esté en la lista del Observability Agent:
`australiaeast`, `canadacentral`, `centralus`, `eastasia`, `eastus`, `southcentralus`, `uksouth`,
`westcentralus` o `westeurope`. El preflight te avisa antes de crear nada. La demo se probó en `centralus`.

## Uso

```bash
./scripts/traffic.sh 15 3
```

Genera tráfico realista durante 15 minutos a 3 requests por segundo.

```bash
./scripts/chaos.sh latency
```

Inyecta una falla. Modos: `latency` (SQL tarda de 2 a 4 s), `errors` (30% de HTTP 500), `dependency`
(Storage falla y la API responde 502), `off` y `status`.

```bash
./scripts/show-urls.sh
```

Imprime las URLs de la API, Grafana, Application Insights y alertas.

```bash
./scripts/grafana-mcp.sh
```

Muestra cómo conectar VS Code, Claude Code o un agente de Foundry al servidor MCP de Grafana.
`./scripts/grafana-mcp.sh test` valida el endpoint y lista sus herramientas.

```bash
./scripts/import-dashboards.sh
```

Vuelve a importar los dashboards de `grafana/dashboards` (son la fuente de verdad).

### Dashboards

Carpeta **Azure Monitor AI Demo** en Grafana:

| Dashboard | Contenido |
|---|---|
| 1. Golden signals | Requests, p95, tasa de error, disponibilidad, dependencias, excepciones y paneles PromQL |
| 2. Infrastructure | Métricas de plataforma y logs de Container Apps, SQL, Storage y Key Vault |
| 3. AI insights | Anomalías y forecast con KQL, alertas por Azure Resource Graph, bitácora de fallas, telemetría GenAI |
| 4. Observability FinOps | Ingesta por tabla, costo estimado, proyección mensual, uso del daily cap |

Cada dashboard marca con una anotación roja el momento en que se inyectó una falla.

Las métricas que llegan por OTLP al Azure Monitor workspace conservan los nombres de OpenTelemetry, con puntos.
En PromQL van entre comillas: `sum by (product) ({"contoso.orders.created"})`. Son deltas por intervalo de
exportación (1 minuto) e histogramas nativos, así que se consultan con `histogram_quantile` y `histogram_count`
directamente, sin `rate()`.

## Costos aproximados

Estimaciones con precios de lista en dólares para Central US. Confírmalas en la
[calculadora de precios](https://azure.microsoft.com/pricing/calculator/); varios servicios tienen capa gratuita.

| Concepto | USD por día |
|---|---|
| Azure Managed Grafana Standard (instancia y un usuario activo) | 1.90 |
| Container Apps, 1 réplica de 0.5 vCPU y 1 GiB siempre encendida | 0.40 a 1.30 |
| Azure SQL serverless, unas 2 horas activas al día | 0.50 |
| Private endpoints (3) y zonas DNS privadas | 0.80 |
| Prueba de disponibilidad (3 regiones cada 5 minutos) | 0.50 |
| Container Registry Basic | 0.17 |
| Log Analytics, alertas, Storage, Key Vault, Azure Monitor workspace | 0.10 a 0.50 |
| **Total del núcleo** | **4 a 6** |
| Con `ENABLE_BASELINE_TRAFFIC` (SQL activo 24 horas) | 10 a 12 |
| Con `ENABLE_AKS` | suma 10 a 15 |

El daily cap limita Log Analytics a 1 GB al día. Las investigaciones del Observability Agent consumen Azure Agent
Credits por uso; consulta su precio en la página de Azure Monitor.

## Limpieza

```bash
azd down --purge --force
```

Elimina el resource group, purga Key Vault y Foundry, y quita la asociación de la suscripción con el Azure
Monitor workspace de la demo.

## Solución de problemas

**Azure SQL no se puede crear en la región.** Muchas suscripciones internas y de sandbox restringen SQL por
región. El preflight lo detecta. Cambia de región con `azd env set AZURE_LOCATION <region>`.

**`azd` no encuentra la suscripción.** Si tu sesión de `az` tiene varias cuentas o tenants, deja activa la
suscripción destino con `az account set --subscription <id>` y usa `azd config set auth.useAzCliAuth true`, o
ejecuta `azd auth login --tenant-id <tenant>`.

**No entro a Grafana o la importación de dashboards no tuvo acceso.** Entra con una cuenta del tenant de la
suscripción. El rol Grafana Admin tarda unos minutos en propagarse; después ejecuta `./scripts/import-dashboards.sh`.

**La alerta de dynamic thresholds no dispara.** Necesita 3 días y 30 muestras de historia. Las alertas `-static`
disparan en minutos. Para preparar una demo activa `ENABLE_BASELINE_TRAFFIC` tres días antes.

**Los primeros requests tardan o fallan.** La base de datos serverless estaba pausada y tarda cerca de un minuto
en reanudarse. La API reintenta sola.

**El Observability Agent pide asociar un Azure Monitor workspace.** El hook lo hace si tienes Contributor en la
suscripción y no había otro asociado. A mano:

```bash
az rest --method put --url "https://management.azure.com/subscriptions/<SUB_ID>/providers/Microsoft.Monitor/settings/default?api-version=2025-06-03-preview" --body '{"properties":{"defaultAzureMonitorWorkspace":"<AMW_RESOURCE_ID>"}}'
```

**No puedo abrir Key Vault, los blobs o la base de datos desde mi equipo.** Es por diseño: esos tres servicios
no tienen acceso público y solo la API los alcanza por private endpoints. `scripts/chaos.sh` no lo necesita
porque usa la copia local de la llave.

**Una política bloquea el despliegue.** La plantilla ya despliega SQL, Storage y Key Vault sin acceso público y
sin llaves. Si tu organización exige algo más (por ejemplo zonas de disponibilidad o CMK), ajusta el módulo en
`infra/modules`.

## Seguridad

- Identidad administrada para SQL, Storage, Key Vault, Foundry, Container Registry y la ingesta de telemetría.
- Mínimo privilegio: Grafana lee solo el resource group de la demo; la API solo escribe en sus recursos.
- Excepción documentada: la identidad de la API es administrador Entra del servidor SQL de la demo para crear su
  esquema sin scripts. En producción usa un usuario contenido con `db_datareader` y `db_datawriter`.
- La llave de `/admin/chaos` se genera por ambiente, se guarda en Key Vault (la API la lee ahí) y en el archivo
  local del ambiente de azd (`.azure/`, ignorado por git) para que `scripts/chaos.sh` funcione aunque Key Vault
  sea privado. No protege datos: solo evita que cualquiera active las fallas.
- La ingress de la API es pública y sin autenticación porque es una demo. No guardes datos reales.

## Estructura

```
azure.yaml                 Servicios y hooks de azd
infra/                     main.bicep y módulos
src/api/                   API Contoso Orders (FastAPI, OpenTelemetry)
grafana/dashboards/        Dashboards como código
scripts/                   preflight, postprovision, traffic, chaos, MCP, load test
loadtest/                  Prueba Locust para Azure Load Testing
docs/                      Guion de la demo y prompt
```

## Licencia

MIT. Contoso Orders es una aplicación ficticia.
