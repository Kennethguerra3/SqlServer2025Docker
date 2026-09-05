# 🧪 SQL Server 2025 en Railway — Plantilla de pruebas

> ## ⚠️ ESTA PLANTILLA ES PARA ENTORNOS DE PRUEBA
>
> **No la uses para producción ni para datos de clientes.**
>
> SQL Server 2025 tiene un bug de arranque abierto en Microsoft (detallado abajo) y, a diferencia de la versión 2022, no existe una imagen base que esquive el problema de I/O con el almacenamiento de Railway.
>
> **Para producción usa la plantilla de SQL Server 2022:**
> 👉 [github.com/Kennethguerra3/SqlServer2022Docker](https://github.com/Kennethguerra3/SqlServer2022Docker)
>
> Esa está probada en producción y anclada a una imagen base que evita ambos problemas.

Esta plantilla existe para **proyectos internos, pruebas de concepto y validar funciones nuevas de SQL Server 2025** antes de considerar una migración. Trae mitigaciones para los bugs conocidos, pero no hay garantía de estabilidad.

Incluye lo mismo que la de 2022: apagado seguro, recuperación automática no destructiva, backups diarios a Cloudflare R2, y apagado programado para pagar solo las horas de uso.

---

## 🤔 ¿Cuál plantilla debo usar?

| Tu caso | Usa |
|---|---|
| Datos de clientes o de tu empresa | **[2022](https://github.com/Kennethguerra3/SqlServer2022Docker)** |
| Cualquier cosa que no puedas perder | **[2022](https://github.com/Kennethguerra3/SqlServer2022Docker)** |
| Algo que tiene que funcionar hoy | **[2022](https://github.com/Kennethguerra3/SqlServer2022Docker)** |
| Probar funciones nuevas de 2025 | **2025** (esta) |
| Proyecto interno o PoC desechable | **2025** (esta) |
| Entorno de QA que puedes recrear | **2025** (esta) |

**La regla simple:** si te dolería perder los datos, usa la de 2022.

---

## 🛑 LEE ESTO ANTES DE NADA

SQL Server 2025 tiene **un bug abierto de Microsoft** que hace que el contenedor crashee al arrancar en muchos servidores. Esta plantilla trae una mitigación, pero necesitas saberlo antes de decidir.

### El problema

[Issue #954](https://github.com/microsoft/mssql-docker/issues/954) del repositorio oficial, reportado en marzo de 2026 y sin corregir:

```text
Reason: 0x00000004
Message: ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
File=LibOS\Windows\Kernel\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
Processors: 45
```

En castellano: SQL Server 2025 da por hecho que el número de procesadores que ve encaja perfectamente en la topología del servidor. Si no encaja — por ejemplo, si ve 45 CPUs — **crashea antes de llegar a funcionar**.

Confirmado en las versiones RTM, CU1 y CU2. **SQL Server 2022 no tiene este problema.**

### Cómo lo resuelve esta plantilla

El arreglo oficial de Microsoft es arrancar Docker con `--cpuset-cpus`, pero **Railway no permite pasar ese parámetro**.

Esta plantilla lo resuelve desde dentro del contenedor con `taskset`, que limita el proceso a un número de CPUs que siempre encaja (1, 2, 4, 8...). En los logs verás:

```text
CPU: el nodo expone 32 procesadores; fijando afinidad a 4 (0-3).
CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#954).
```

Se controla con la variable `MSSQL_MAX_CPUS` (por defecto `4`).

### Si aun así crashea

Baja `MSSQL_MAX_CPUS` a `2`, y si sigue, a `1`. El contenedor te lo dice en los logs:

```text
!!! SQL Server termino durante el arranque.
!!! Si el log muestra un ASSERT en sosnumap.cpp, es el bug de
!!! topologia de CPU: baja MSSQL_MAX_CPUS a 2 (o 1) y reintenta.
```

### El segundo riesgo, del que no hay escape

La plantilla de SQL Server 2022 se ancla a **Ubuntu 20.04** a propósito, porque las imágenes sobre Ubuntu 22.04 tienen un bug de I/O que revienta contra el almacenamiento de Railway.

**Para SQL Server 2025 no existe imagen sobre Ubuntu 20.04.** Solo 22.04 y 24.04. Esta plantilla usa las mitigaciones documentadas (`writethrough`, `alternateosync`, traceflags 3979 y 1800), pero no hay garantía.

### 👉 Qué significa esto en la práctica

Los dos riesgos son de naturaleza distinta:

**El de CPU es ruidoso.** Si ocurre, el contenedor no arranca y lo ves de inmediato. Molesto pero inofensivo — bajas `MSSQL_MAX_CPUS` y listo.

**El de I/O es silencioso.** Puede tardar semanas en manifestarse y aparecer como corrupción de datos. Ese es el motivo real por el que esta plantilla no debe tocar nada importante.

Por eso: úsala para lo que puedas recrear desde cero sin perder nada. Y **aun en pruebas, configura los backups** — te ahorra rehacer el trabajo si la base se corrompe.

---

## 🚦 Antes de empezar

| Requisito | Por qué |
|---|---|
| Cuenta en [Railway](https://railway.app) **con plan de pago** | SQL Server necesita ~2 GB de RAM. El plan gratuito no alcanza. |
| Una herramienta para conectarte | [SSMS](https://learn.microsoft.com/es-es/ssms/download-sql-server-management-studio-ssms) (gratis, Windows), Azure Data Studio o DBeaver |

### ⚠️ Aviso sobre la licencia

Esta plantilla usa la edición **Developer**. Es gratuita y completa, **pero Microsoft solo permite usarla para desarrollo y pruebas — no para producción.**

Si vas a guardar datos reales, cambia `MSSQL_PID`:

| Valor | Costo | Límites |
|---|---|---|
| `Developer` | Gratis | Solo desarrollo y pruebas |
| `Express` | Gratis | 10 GB por base, 1.4 GB de RAM |
| `Standard` | Licencia de pago | Sin límites prácticos |

**No es una recomendación técnica, es una obligación legal.**

---

## 🚀 Desplegar paso a paso

### Paso 1 — Crear el servicio

En Railway: **New Project** → **Deploy from GitHub repo** → elige este repositorio.

### Paso 2 — Poner la contraseña de `sa`

`sa` es el usuario administrador. En **Variables**, crea `MSSQL_SA_PASSWORD`.

**La contraseña DEBE cumplir esto** o SQL Server no arranca:

- Mínimo 8 caracteres
- Al menos una MAYÚSCULA
- Al menos una minúscula
- Al menos un número
- Al menos un símbolo (`@ # $ % ! * . -`)

✅ Válidas: `MiClave@2024!`, `Peru#Lima2025`, `Xk9$mQz7Ab`

❌ Inválidas: `password` (sin mayúscula, número ni símbolo), `12345678` (solo números), `Clave123` (sin símbolo)

> 💡 Guárdala en tu gestor de contraseñas **ahora**. La necesitarás para conectarte y no se puede recuperar.

### Paso 3 — Añadir el volumen ⚠️ NO TE SALTES ESTE PASO

**Sin esto pierdes todas tus bases de datos en cada actualización.**

1. Tu servicio → pestaña **Settings**
2. Sección **Volumes** → **Add Volume**
3. En **Mount Path** escribe exactamente:

```text
/var/opt/mssql
```

> ⚠️ Exactamente así. Ni `/var/opt/mssql/` con barra al final, ni `/data`, ni nada más.

**¿Qué tamaño?** Empieza con 10 GB. Railway cobra por el tamaño **reservado**, no por el usado, así que no pongas 100 GB "por si acaso". Se puede agrandar después.

### Paso 4 — Esperar

La primera construcción tarda **entre 5 y 10 minutos**. Ve a **Deployments** y espera a que pase de `Building` a `Success`.

### Paso 5 — Abrir el puerto

Por defecto la base solo se ve desde dentro de Railway.

1. **Settings** → **Networking** → **Public Networking**
2. **Add TCP Proxy**
3. Puerto: **`1433`**

Railway te da un host y un puerto. Anótalos.

> 🔒 Al abrir el puerto, tu base queda accesible desde todo internet. Los bots escanean sin parar buscando SQL Servers con usuario `sa`. Por eso el Paso 2 insiste en una contraseña fuerte.
>
> Si tu aplicación vive en el mismo proyecto de Railway, **no abras el puerto** — usa la red privada.

---

## ✅ Cómo saber si funcionó

En **Deploy Logs** deberías ver:

```text
Arrancando contenedor de SQL Server 2025...
Configurando permisos del volumen...
CPU: el nodo expone 32 procesadores; fijando afinidad a 4 (0-3).
CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#954).
Iniciando SQL Server...
Ejecutando auto-reparacion no destructiva...
[auto_repair] Todas las bases de usuario estan ONLINE. Nada que hacer.
Motor de base de datos listo.
Limpieza automatica de logs iniciada (cada 24 h).
Backup diario programado (23:40 hora local).
[backup-r2] Proximo backup en 4h 12m.
```

**La línea de `CPU:` es la importante.** Confirma que la mitigación se aplicó.

---

## 🔌 Conectarte desde SSMS o Power BI

### SSMS

| Campo | Qué escribir |
|---|---|
| **Server name** | `tu-host.proxy.rlwy.net,38350` ← *host, **coma**, puerto* |
| **Authentication** | `SQL Server Authentication` |
| **Login** | `sa` |
| **Password** | La del Paso 2 |

Luego **Options** → **Connection Properties** → marca **Trust server certificate**.

> ⚠️ Error más común: usar **dos puntos** en vez de **coma**. SSMS usa `host,puerto`, no `host:puerto`.

### Power BI

Servidor: `tu-host.proxy.rlwy.net,38350`, y en la cadena de conexión añade `TrustServerCertificate=True`.

> 💡 Si usas actualización programada, **configúrala como incremental**. Un refresco completo diario sobre una base de varios GB mueve muchísimos datos sin necesidad.

---

## 🔐 Backups automáticos

**Opcional, pero si guardas algo que te importe, hazlo.**

### Qué hace

Cada día, por cada base:

1. Respalda comprimido (ocupa ~5 veces menos)
2. **Verifica** que el archivo sea válido
3. Lo sube a Cloudflare R2
4. Borra la copia local **solo si la subida se confirmó**
5. Elimina de R2 lo más viejo que los días configurados

Si algo falla, el archivo se queda en el volumen y el error sale en los logs. **Nunca borra algo que no llegó a destino.**

### Configurarlo

**A) Crear el bucket**

1. [dash.cloudflare.com](https://dash.cloudflare.com) → **R2 Object Storage**
2. **Create bucket** → ponle un nombre, ej. `mis-backups-sql`

**B) Copiar tu Account ID**

Mira la barra de direcciones del navegador estando en R2:

```text
dash.cloudflare.com/5a439b04d2defeef988bd221415bf1b4/r2/overview
                    └──────── esto es tu Account ID ────────┘
```

**C) Crear el token**

1. En R2 → **Manage API Tokens** → **Create API Token**
2. **Permissions:** `Object Read & Write`
3. **Specify bucket(s):** solo tu bucket, no "todos"

Cloudflare muestra **dos valores**: un **Access Key ID** (~32 caracteres) y un **Secret Access Key** (~64).

> ⚠️ **Cópialos ya.** El Secret **solo se muestra una vez**. Si cierras la ventana, hay que crear otro token.

> ⚠️ No lo confundas con un "Cloudflare API Token" tipo bearer. Necesitas estas dos llaves de R2.

**D) Variables en Railway**

| Variable | Valor |
|---|---|
| `R2_BUCKET` | `mis-backups-sql` |
| `RCLONE_CONFIG_R2_TYPE` | `s3` |
| `RCLONE_CONFIG_R2_PROVIDER` | `Cloudflare` |
| `RCLONE_CONFIG_R2_REGION` | `auto` |
| `RCLONE_CONFIG_R2_ENDPOINT` | `https://TU_ACCOUNT_ID.r2.cloudflarestorage.com` |
| `RCLONE_CONFIG_R2_ACCESS_KEY_ID` | *el del paso C* |
| `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` | *el del paso C* |
| `BACKUP_HOUR` | `23` |
| `BACKUP_MINUTE` | `40` |
| `BACKUP_RETENTION_DAYS` | `30` |

**Si no pones las credenciales**, el backup se hace igual pero se queda en el volumen y avisa:

```text
[backup-r2] AVISO: faltan credenciales de R2. Los backups se haran SOLO en local.
```

### Restaurar

**Pruébalo una vez ahora.** Un backup que nunca restauraste no es un backup, es una suposición.

```sql
-- 1. Ver qué contiene
RESTORE FILELISTONLY
FROM DISK = '/var/opt/mssql/backup/MiBase_20260905_2340.bak';

-- 2. Restaurar con OTRO nombre, sin tocar la original
RESTORE DATABASE [MiBase_PRUEBA]
FROM DISK = '/var/opt/mssql/backup/MiBase_20260905_2340.bak'
WITH MOVE 'MiBase'     TO '/var/opt/mssql/data/MiBase_PRUEBA.mdf',
     MOVE 'MiBase_log' TO '/var/opt/mssql/data/MiBase_PRUEBA_log.ldf',
     RECOVERY;

-- 3. Comprobar y limpiar
SELECT COUNT(*) FROM MiBase_PRUEBA.sys.tables;
DROP DATABASE [MiBase_PRUEBA];
```

> ℹ️ Se usa `RESTORE FROM DISK` y no `FROM URL` porque el conector S3 nativo de SQL Server falla contra R2 con `Error de sistema operativo 1359`. Por eso la plantilla usa rclone.

---

## ⏳ Pagar menos: apagar la base por las noches

Railway cobra por horas encendidas. Si tu base solo se usa de día, apagarla de noche puede reducir la factura a la mitad.

Con `MSSQL_SUSPEND=true`, el contenedor arranca pero **no inicia SQL Server**, quedándose en menos de 1 MB de RAM.

> ❌ **El modo Serverless de Railway NO sirve.** Detecta inactividad mirando paquetes de red salientes, y SQL Server nunca deja de enviarlos (hora, Agente SQL, healthcheck). Nunca dormiría.

### Con cron-job.org (gratis)

**A) Datos que necesitas**

1. **Token:** Railway → **Account Settings** → **Tokens** → crear
2. **Los tres IDs**, de la barra de direcciones:

```text
railway.app/project/AAAA-1111/service/BBBB-2222?environmentId=CCCC-3333
                    └ProjectID┘        └ServiceID┘             └EnvironmentID┘
```

**B) Trabajo de APAGADO**

En [cron-job.org](https://console.cron-job.org) → **Create cronjob**:

- **COMMON** → URL: `https://backboard.railway.app/graphql/v2`, y la hora de apagado
- **ADVANCED** → método `POST`, y dos headers:
  - `Authorization` → `Bearer TU_TOKEN` *(la palabra Bearer, espacio, token)*
  - `Content-Type` → `application/json`
- **Request body:**

```json
{
  "query": "mutation variableUpsert($input: VariableUpsertInput!) { variableUpsert(input: $input) }",
  "variables": {
    "input": {
      "projectId": "AAAA-1111",
      "environmentId": "CCCC-3333",
      "serviceId": "BBBB-2222",
      "name": "MSSQL_SUSPEND",
      "value": "true"
    }
  }
}
```

**C) Trabajo de ENCENDIDO**

Igual, con la hora de encendido y `"value": "false"`.

### ⚠️ Coordina el backup con el apagado

Si el backup corre a las 23:40 y el cron apaga a las 23:45, **el backup se corta**. Deja al menos 30 minutos:

```text
08:00  enciende
23:40  backup
01:00  apaga        ← 1h20 de margen
```

---

## 📋 Variables

### Obligatoria

| Variable | Ejemplo |
|---|---|
| `MSSQL_SA_PASSWORD` | `MiClave@2024!` |

### Específicas de SQL Server 2025

| Variable | Por defecto | Qué hace |
|---|---|---|
| `MSSQL_MAX_CPUS` | `4` | Techo de CPUs para la mitigación del crash. Se redondea hacia abajo a potencia de dos. **Si el contenedor crashea al arrancar, baja esto a `2` o `1`.** |
| `MSSQL_CPU_COUNT` | *(vacío)* | Fuerza un número exacto e ignora la detección automática. Solo si sabes lo que haces. |

### Ajustables

| Variable | Por defecto | Qué hace |
|---|---|---|
| `MSSQL_MEMORY_LIMIT_MB` | `3500` | RAM del motor. **Ponlo en ~70% de la RAM del contenedor.** Si tu plan da 2 GB, pon `1400`. |
| `TZ` | `America/Lima` | Zona horaria. Ej. `America/Mexico_City`, `Europe/Madrid`. |
| `MSSQL_PID` | `Developer` | Edición. Lee el [aviso de licencia](#️-aviso-sobre-la-licencia). |
| `MSSQL_COLLATION` | `Modern_Spanish_CI_AS` | Cómo ordena y compara texto. Correcta para español. |
| `MSSQL_SUSPEND` | `false` | `true` deja la base dormida. La maneja el cron. |
| `MSSQL_SHUTDOWN_TIMEOUT` | `20` | Segundos de espera al apagar antes de forzar. Súbelo si tus bases son grandes. |

### La que NO debes poner

| Variable | Por qué |
|---|---|
| `MSSQL_ALLOW_DATA_LOSS_REPAIR` | Autoriza **borrar datos** durante una reparación. No la crees salvo que sepas exactamente por qué. |

---

## 🏥 Qué pasa cuando algo se rompe

### Si una base queda dañada (`SUSPECT`)

El contenedor intenta arreglarla **sin borrar nada**, en tres intentos:

| # | Qué prueba | ¿Puede perder datos? |
|---|---|---|
| 1 | Volver a ponerla en línea | ❌ No |
| 2 | Revisarla en modo solo lectura | ❌ No |
| 3 | Reconstruir índices (`REPAIR_REBUILD`) | ❌ No |

En Railway la causa más común **no es corrupción real**, sino que el disco tardó en montarse. El intento 1 resuelve ese caso.

**Si los tres fallan, se detiene ahí y te avisa.** No hace nada más.

### El botón rojo

Existe un cuarto nivel, `REPAIR_ALLOW_DATA_LOSS`, que arregla la base **borrando las partes dañadas**. **Nunca se ejecuta solo.** Requiere crear `MSSQL_ALLOW_DATA_LOSS_REPAIR=true`.

Antes de usarlo, **intenta restaurar un backup**. Un backup de ayer casi siempre es mejor que una base reparada a la que le faltan filas que nadie sabe cuáles eran.

Si aun así lo usas, el script hace una copia del archivo dañado antes de tocarlo.

---

## 🐛 Problemas comunes

### «El contenedor crashea al arrancar con un ASSERT en sosnumap.cpp»

Es el bug de topología de CPU. Baja `MSSQL_MAX_CPUS` a `2`, y si sigue, a `1`. Redespliega.

### «El servicio se reinicia solo, una y otra vez»

La contraseña de `sa` no cumple los requisitos, o `MSSQL_MEMORY_LIMIT_MB` supera la RAM de tu plan.

### «Perdí todas mis bases tras actualizar»

No añadiste el volumen, o lo montaste en otra ruta. No hay recuperación posible si no había volumen. Añádelo (Paso 3).

### «SSMS no se conecta»

1. ¿Usaste **coma** entre host y puerto? `host,puerto`
2. ¿Marcaste **Trust server certificate**?
3. ¿Creaste el TCP Proxy?
4. ¿El servicio está encendido, o el cron lo tiene dormido?

### «Login failed for user 'sa'»

Contraseña incorrecta. Si la olvidaste, cambia `MSSQL_SA_PASSWORD` y redespliega.

### «Error de sistema operativo 1359 al hacer backup»

Aparece si intentas `BACKUP TO URL` nativo contra R2. Ese camino no funciona; usa el sistema incluido.

### «El disco se llena»

Verifica en los logs que aparezca `Limpieza automatica de logs iniciada`. Si tienes bases en recuperación `FULL` sin backups de log, el log crece sin parar:

```sql
ALTER DATABASE [MiBase] SET RECOVERY SIMPLE;
```

---

## 🔧 Para desarrolladores

### Estructura

```text
.
├── Dockerfile                          # Imagen 2025-CU4 con mitigación de CPU
└── scripts/
    ├── entrypoint.sh                   # taskset, apagado limpio, tareas de fondo
    ├── auto_repair.sql                 # Escalera de reparación NO destructiva
    ├── auto_repair_dataloss.sql        # Reparación destructiva (tras variable)
    ├── backup_to_r2.sh                 # Backup diario comprimido y verificado
    └── clean_old_logs.sh               # Purga de logs y backups antiguos
```

### Diferencias con la plantilla de SQL Server 2022

| | 2022 | 2025 |
|---|---|---|
| Imagen | `2022-CU23-ubuntu-20.04` | `2025-CU4-ubuntu-24.04` |
| Bug de I/O de sqlpal | Evitado con Ubuntu 20.04 | **Sin escape** — solo mitigaciones |
| Bug de topología de CPU | No aplica | Mitigado con `taskset` |
| Estabilidad | Probado en producción | **A validar** |

### Decisiones de implementación

- Se ancla a un **CU específico**, no a `2025-latest`. Un tag móvil cambia el motor bajo tus pies.
- El contenedor arranca **nativamente como UID 10001**, no con `gosu`, para preservar el flag `PR_SET_DUMPABLE`. Sin él, SQL Server no puede leer su propio `/proc/self/maps` y el sistema de memoria de SQLOS colapsa.
- Se reinstala `ca-certificates` en el build: el bundle queda congelado en la fecha del tag y uno viejo rompe los handshakes TLS.
- Los backups usan `rclone` y no `BACKUP TO URL`, porque el conector S3 de SQL Server falla contra R2 con `1359` sin más detalle.
- La memoria se controla **solo** desde `MSSQL_MEMORY_LIMIT_MB`. No la fijes también por `sp_configure`: dos fuentes de verdad crean una ventana en la que SQL pide más RAM de la disponible y muere por OOM.
- Traceflags: `3979` (I/O), `1800` (sector 4K), `3226`, `1706`, `2505`, `3023`, `3656`.

### Facturación en Railway

- El **volumen se cobra por tamaño reservado**, no usado.
- El contenedor se cobra por tiempo encendido — de ahí el apagado programado.

---

## 🔗 Referencias

- [mssql-docker#954 — crash de topología de CPU](https://github.com/microsoft/mssql-docker/issues/954)
- [mssql-docker#951 — issue de seguimiento](https://github.com/microsoft/mssql-docker/issues/951)
- [SQL Server en Docker — documentación oficial](https://learn.microsoft.com/es-es/sql/linux/sql-server-linux-docker-container-deployment)
- [Tags disponibles en Microsoft Container Registry](https://mcr.microsoft.com/en-us/artifact/mar/mssql/server/tags)
- [Railway — documentación](https://docs.railway.app)
- [Cloudflare R2 — API S3](https://developers.cloudflare.com/r2/api/s3/api/)
- [DBCC CHECKDB — opciones de reparación](https://learn.microsoft.com/es-es/sql/t-sql/database-console-commands/dbcc-checkdb-transact-sql)
