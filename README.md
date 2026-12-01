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
8. Opcional, **Azure Arc**: servidores Linux y Windows on-prem operados desde Azure con el mismo monitoreo,
   Azure Update Manager y Azure Policy.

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

  law --> grafana[Azure Managed Grafana<br/>dashboards + MCP]
  amw --> grafana
  grafana --> mcp([Agente por MCP<br/>VS Code, Claude Code, Foundry])

  subgraph onprem[Datacenter on-prem simulado, opcional]
    servers[Servidores Linux y Windows<br/>agente de Azure Arc + Azure Monitor Agent]
  end
  servers -- solo salida HTTPS --> arc[Azure Arc<br/>Policy, Update Manager, run command]
  servers -- syslog y eventos --> law
  servers -- métricas OpenTelemetry --> amw
  arc --> grafana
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
| `ENABLE_ARC` | Datacenter on-prem simulado: 2 servidores Linux y 2 Windows conectados con Azure Arc, con monitoreo, Azure Update Manager y Azure Policy. Ver [Azure Arc](#azure-arc-servidores-on-prem) | Suma USD 8 a 15 al día y unos 10 minutos |

Otras variables: `ALERT_EMAIL` (correo del action group), `DEMO_OWNER` (tag `owner`), `API_MIN_REPLICAS`
(1 por defecto; 0 permite escalar a cero), `GRAFANA_MAJOR_VERSION`, `ENABLE_OTLP_METRICS` (true por defecto),
`ARC_LINUX_SERVER_COUNT` y `ARC_WINDOWS_SERVER_COUNT` (0 a 2 cada una), `ARC_LINUX_VM_SIZE` y
`ARC_WINDOWS_VM_SIZE` (si no las defines, el preflight elige un tamaño permitido en la región).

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
| 0. Command Center - nube híbrida + IA | Vista para proyectar: KPIs, mapa de servicios en vivo, anomalías de latencia con KQL, mapa de los datacenters con Arc, heatmap de latencia, CPU on-prem, tokens de Azure OpenAI, conectividad Arc y alertas. Los paneles de Arc quedan vacíos sin `ENABLE_ARC` |
| 1. Golden signals | Requests, p95, tasa de error, disponibilidad, dependencias, excepciones y paneles PromQL |
| 2. Infrastructure | Métricas de plataforma y logs de Container Apps, SQL, Storage y Key Vault |
| 3. AI insights | Anomalías y forecast con KQL, alertas por Azure Resource Graph, bitácora de fallas, telemetría GenAI |
| 4. Observability FinOps | Ingesta por tabla, costo estimado, proyección mensual, uso del daily cap |
| 5. Hybrid - Azure Arc servers | Inventario, métricas, logs, updates pendientes y cumplimiento de policy de los servidores on-prem (con `ENABLE_ARC`) |

Cada dashboard marca con una anotación roja el momento en que se inyectó una falla.

El Command Center está pensado para pantalla completa: agrega `?kiosk&_dash.hideTimePicker=true&_dash.hideVariables=true`
a su URL. La detección de anomalías compara contra el resto de la ventana de tiempo, así que marca la falla mientras
ocupa menos de una cuarta parte del rango; si el incidente lleva mucho tiempo, amplía el rango o usa uno fijo que
empiece antes de la falla.

Las métricas que llegan por OTLP al Azure Monitor workspace conservan los nombres de OpenTelemetry, con puntos.
En PromQL van entre comillas: `sum by (product) ({"contoso.orders.created"})`. Son deltas por intervalo de
exportación (1 minuto) e histogramas nativos, así que se consultan con `histogram_quantile` y `histogram_count`
directamente, sin `rate()`.

## Azure Arc: servidores on-prem

Con `ENABLE_ARC=true` la plantilla agrega un datacenter simulado y lo conecta a Azure con Azure Arc, para mostrar
que un servidor fuera de Azure se inventaría, monitorea, parcha y gobierna con las mismas herramientas.

```bash
azd env set ENABLE_ARC true
```

```bash
azd provision
```

| Pieza | Qué hace |
|---|---|
| Resource group `rg-<ambiente>-onprem` | VMs de Azure que hacen de hardware: 2 Linux (Ubuntu 22.04 y 24.04) y 2 Windows (Server 2022 y 2025), sin IP pública ni puertos de entrada, con salida por NAT gateway |
| Onboarding | `scripts/arc-onboard.sh` apaga el guest agent de Azure, bloquea el servicio de metadatos e instala el agente de Azure Arc, como indica [la guía de Microsoft](https://learn.microsoft.com/azure/azure-arc/servers/plan-evaluate-on-azure-virtual-machine). Sin secretos: usa un token de identidad administrada |
| Servidores Arc | Aparecen en el resource group principal con los tags `Datacenter`, `City` y `Workload` |
| Monitoreo | Azure Monitor Agent y una data collection rule: métricas OpenTelemetry del sistema operativo al Azure Monitor workspace (PromQL), syslog y eventos de Windows a Log Analytics (KQL) |
| Alertas | `onprem-server-cpu-high` (regla de Prometheus) y `onprem-server-heartbeat-lost` (logs, con el servidor como recurso afectado) |
| Azure Update Manager | Evaluación periódica, un schedule semanal con dynamic scope y una evaluación inicial |
| Azure Policy | Seis políticas integradas en el resource group, entre ellas el baseline de seguridad de Linux y Windows y la postura de SSH (machine configuration) |
| Grafana | Dashboard **5. Hybrid - Azure Arc servers** |

Scripts:

```bash
./scripts/arc-chaos.sh status
```

Estado de conexión de cada servidor.

```bash
./scripts/arc-chaos.sh cpu dc1-lnx-web01 10
```

Satura el CPU del servidor durante 10 minutos con el run command de Azure Arc (preview). Dispara
`onprem-server-cpu-high` en unos 4 minutos. `./scripts/arc-chaos.sh stop dc1-lnx-web01` lo termina antes.

```bash
./scripts/arc-chaos.sh offline dc2-lnx-db01
```

Apaga un servidor (`online` lo enciende). Con `all` apaga o enciende todos: úsalo entre demos, porque un servidor
apagado no cobra cómputo.

```bash
./scripts/arc-patch.sh status
```

Updates pendientes por servidor. `assess` vuelve a evaluar e `install <servidor>` instala los críticos y de
seguridad en ese momento.

Qué tiene costo: las VMs, sus discos y el NAT gateway siempre. Azure Update Manager (USD 5 por servidor al mes) y
machine configuration (USD 6 por servidor al mes) se cobran en servidores Arc, salvo que la suscripción tenga
Defender for Servers Plan 2, que los incluye. El plano de control de Arc, el inventario y el run command no
tienen costo. El guion está en [docs/GUION-DEMO.md](docs/GUION-DEMO.md#módulo-híbrido-azure-arc-10-minutos-opcional).

No incluido en la plantilla: Change Tracking and Inventory, Microsoft Defender for Servers, SSH por Arc,
Windows Admin Center, SQL Server habilitado por Arc y Kubernetes habilitado por Arc.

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
| Con `ENABLE_ARC`: 4 servidores encendidos 24 horas, discos y NAT gateway | suma 8 (serie B) a 15 (serie D) |
| Con `ENABLE_ARC` y los servidores apagados (`./scripts/arc-chaos.sh offline all`) | suma 2 |

El daily cap limita Log Analytics a 1 GB al día. Las investigaciones del Observability Agent consumen Azure Agent
Credits por uso; consulta su precio en la página de Azure Monitor.

## Limpieza

```bash
azd down --purge --force
```

Elimina los resource groups (el principal y, con `ENABLE_ARC`, el del datacenter simulado), purga Key Vault y
Foundry, y quita la asociación de la suscripción con el Azure Monitor workspace de la demo.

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

**El despliegue falla con `SkuNotAvailable` en las VMs de Arc.** Los tamaños de VM se restringen por
suscripción y región. El preflight elige el primero permitido de una lista ordenada por costo; `azd provision
--preview` no ejecuta el preflight, así que ahí puedes ver el error. Para fijar uno:
`azd env set ARC_LINUX_VM_SIZE <tamaño>` y `azd env set ARC_WINDOWS_VM_SIZE <tamaño>`.

**Un servidor no se conecta a Azure Arc.** El onboarding escribe su avance en la consola serie de la VM (líneas
`arc-demo:` en Linux) y en `C:\ArcDemo\onboard.log` en Windows:
`az vm boot-diagnostics get-boot-log -g rg-<ambiente>-onprem -n <servidor>`. Reintenta con
`./scripts/arc-onboard.sh`, que solo trabaja sobre los servidores que faltan.

**Quiero recrear un servidor de Arc.** Una vez conectado, su VM queda fuera de los despliegues siguientes: con el
guest agent apagado Azure no puede aplicarle cambios y la operación no termina. Para reconstruirlo, elimina el
servidor Arc del resource group principal y la VM del resource group `-onprem`, y ejecuta `azd provision`.

**Aparecen extensiones que no instalé (por ejemplo `MDE.Linux`).** Si la suscripción tiene Microsoft Defender for
Servers, Defender instala su agente en cada servidor Arc nuevo. Es otro beneficio que puedes mostrar.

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
- Servidores de Arc: sin IP pública ni reglas de entrada. La contraseña del administrador local se genera al
  azar en cada despliegue y no se guarda en ningún lado; se administran por Azure Arc. La identidad que los
  conecta solo tiene el rol Azure Connected Machine Onboarding sobre el resource group de la demo.

## Estructura

```
azure.yaml                 Servicios y hooks de azd
infra/                     main.bicep y módulos; arc-machines.bicep configura los servidores Arc ya conectados
src/api/                   API Contoso Orders (FastAPI, OpenTelemetry)
grafana/dashboards/        Dashboards como código
scripts/                   preflight, postprovision, traffic, chaos, MCP, load test
scripts/arc*               Onboarding a Azure Arc, incidentes on-prem y Azure Update Manager
loadtest/                  Prueba Locust para Azure Load Testing
docs/                      Guion de la demo y prompt
```

## Licencia

MIT. Contoso Orders es una aplicación ficticia.
