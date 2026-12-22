# Deploy and Host SQL Server 2025 en Railway

**SQL Server 2025 listo para producción, con backups diarios verificados, apagado seguro y recuperación ante fallos. Desplegado en 10 minutos.**

Tiene las mismas funciones que la plantilla de [SQL Server 2022 en Railway](https://railway.com/deploy/sql-server-2022-en-railway-optimizado), más la mitigación de un bug de arranque propio de 2025.

---

## ✨ Qué incluye

**🔐 Backups diarios y verificados** — de tus bases y de `master`, `model` y `msdb`. Comprime, verifica con `RESTORE VERIFYONLY`, sube a Cloudflare R2 y solo entonces borra la copia local. Con retención configurable, y si la base estuvo apagada a la hora del backup, respalda al volver a encender.

**🛡️ Reparación que no destruye datos** — ante una base `SUSPECT` o `RECOVERY_PENDING`, reintenta abrirla y, si no puede, la deja legible en `EMERGENCY` y te dice qué tan dañada está. No toca las bases que solo se están recuperando. La opción que borra páginas corruptas requiere que tú la autorices por variable, y no actúa si antes no pudo copiar y verificar los archivos de la base.

**⚡ Apagado limpio** — `SHUTDOWN` con checkpoint, no `WITH NOWAIT`, para que el siguiente arranque no necesite *crash recovery*.

**💰 Apagado programado** — modo suspensión para pagar solo las horas de uso.

**🧹 Purga automática** de logs y backups antiguos.

**🏷️ Anclada a `2025-CU11-ubuntu-24.04`** y no a `2025-latest`: un tag móvil te cambia el motor sin avisar.

---

## 🐛 Lo que hay que saber de SQL Server 2025 en Railway

### 1. Crash de arranque por topología de CPU — mitigado ✅

SQL Server 2025 aborta al arrancar si el número de procesadores que ve no encaja en la topología del servidor ([mssql-docker#951](https://github.com/microsoft/mssql-docker/issues/951), abierto):

```text
ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
File=LibOS\Windows\Kernel\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
```

El arreglo de Microsoft es `--cpuset-cpus`, **que Railway no permite pasar**. Esta plantilla fija la afinidad del proceso con `taskset` a una potencia de dos. Comprobado en Railway: el contenedor veía 48 procesadores y arrancó sin error.

```text
CPU: el contenedor puede usar 48 procesadores; fijando afinidad a 4 (0,1,2,3).
```

Si aun así crashea, baja `MSSQL_MAX_CPUS` a `2` o `1`.

### 2. Escritura en el disco — configurada para Railway

La plantilla de 2022 usa una imagen sobre Ubuntu 20.04 para esquivar un bug de I/O contra el almacenamiento de Railway. **Para 2025 no existe imagen sobre 20.04**, así que esta aplica la configuración que Microsoft recomienda para discos sin FUA: `writethrough = 1`, `alternatewritethrough = 1` y **sin** el traceflag 3979.

No apareció en las pruebas, pero 2025 lleva menos tiempo que 2022 sobre Railway. **En producción, configura los backups a R2 desde el primer día.**

---

## About Hosting SQL Server 2025

Railway construye la imagen desde el `Dockerfile` del repositorio y monta un volumen persistente en `/var/opt/mssql` que sobrevive a los despliegues. El servicio queda en la red privada del proyecto, así que tus aplicaciones en Railway se conectan sin exponerlo; para entrar desde fuera abres un proxy TCP.

## Why Deploy SQL Server 2025 on Railway

**El motor más reciente sin administrar servidores.** Railway se encarga de la máquina; la plantilla, de los backups, el apagado limpio y la recuperación.

**Pagas por uso.** Con el apagado programado, la base duerme cuando nadie la usa.

**Backups fuera de Railway.** Las copias van a Cloudflare R2, así que no dependen del volumen.

## Common Use Cases

- **Base de datos de aplicaciones** — APIs, sistemas internos y webs que necesitan SQL Server.
- **Origen de reportes** — Power BI o Excel conectados a una base en la nube.
- **Migración a SQL Server 2025** — con las funciones nuevas del motor.
- **Desarrollo y QA** — con la edición Developer, gratuita.

## Dependencies for SQL Server 2025 Hosting

### Deployment Dependencies

- **Cuenta de Railway con plan de pago.** SQL Server necesita ~2 GB de RAM.
- **El volumen persistente** que crea la plantilla. Sin él pierdes las bases en cada despliegue.
- **Cliente SQL** — SSMS, Azure Data Studio o DBeaver.
- **Un bucket de Cloudflare R2** para los backups (recomendado en producción).

---

## 🚀 Configuración en 3 pasos

### 1. Contraseña de `sa`

Única variable obligatoria. **Debe** tener mínimo 8 caracteres, con mayúscula, minúscula, número y símbolo.

✅ `MiClave@2024!` · `Peru#Lima2025`
❌ `password` · `12345678` · `Clave123`

### 2. Volumen persistente

La plantilla ya lo crea, montado en `/var/opt/mssql`. No lo quites ni cambies la ruta: ahí viven tus bases.

### 3. Abrir el puerto (si te conectas desde fuera)

**Settings → Networking → Add TCP Proxy → puerto `1433`**

En SSMS el host y el puerto se escriben separados por **coma**: `host,puerto`.

---

## ⚠️ Licencia: elige la edición

Por defecto arranca con `MSSQL_PID=Developer` (en 2025, **Enterprise Developer**): gratis y completa, pero **Microsoft solo permite usarla para desarrollo y pruebas.** Para producción, cambia `MSSQL_PID` en **Variables**:

| Valor | Costo | Para qué |
|---|---|---|
| `Developer` | Gratis | Solo desarrollo y pruebas (por defecto) |
| `Express` | Gratis | Producción pequeña: 50 GB por base, 4 núcleos |
| `Standard` | Licencia de pago | Producción: hasta 32 núcleos y 256 GB de memoria |
| `EnterpriseCore` | Licencia de pago | Producción sin límites del motor |
| Tu clave de producto | Licencia de pago | Formato `#####-#####-#####-#####-#####` |

Con `Standard`, `EnterpriseCore` o una clave declaras que tienes la licencia. Puedes cambiarla después: al redesplegar, el motor toma la edición nueva sobre el mismo volumen.

---

## ⚙️ Variables opcionales

| Variable | Por defecto | Qué hace |
|---|---|---|
| `MSSQL_PID` | `Developer` | Edición (ver Licencia) |
| `MSSQL_MAX_CPUS` | `4` | Techo de CPUs para evitar el crash. Si no arranca, bájalo a `2` o `1`. |
| `MSSQL_MEMORY_LIMIT_MB` | `3500` | RAM del motor. **~70% de la RAM del contenedor.** |
| `TZ` | `America/Lima` | Zona horaria |
| `MSSQL_SUSPEND` | `false` | `true` deja la base dormida |
| `MSSQL_SHUTDOWN_TIMEOUT` | `90` | Segundos de espera al apagar |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | `120` *(recomendado)* | Debe superar `MSSQL_SHUTDOWN_TIMEOUT` para que el apagado sea limpio |
| `MSSQL_MODEL_RECOVERY` | `SIMPLE` | Recuperación de las bases nuevas. `FULL` solo con backups de log. |

### Backups a R2

Agrégalas en la pestaña **Variables** del servicio; sin ellas, los backups se quedan en el volumen.

| Variable | Ejemplo |
|---|---|
| `R2_BUCKET` | `mis-backups-sql` *(usa un bucket dedicado)* |
| `RCLONE_CONFIG_R2_TYPE` | `s3` |
| `RCLONE_CONFIG_R2_PROVIDER` | `Cloudflare` |
| `RCLONE_CONFIG_R2_REGION` | `auto` |
| `RCLONE_CONFIG_R2_ENDPOINT` | `https://TU_ACCOUNT_ID.r2.cloudflarestorage.com` |
| `RCLONE_CONFIG_R2_ACCESS_KEY_ID` | *(token de R2)* |
| `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` | *(token de R2)* |
| `BACKUP_HOUR` / `BACKUP_MINUTE` | `23` / `40` |
| `BACKUP_RETENTION_DAYS` | `30` |

---

## 🐛 Problemas frecuentes

| Síntoma | Causa habitual |
|---|---|
| **Crashea con ASSERT en `sosnumap.cpp`** | Bug de topología de CPU. Baja `MSSQL_MAX_CPUS` a `2` o `1`. |
| Se reinicia en bucle | Contraseña sin símbolo/mayúscula, o `MSSQL_MEMORY_LIMIT_MB` mayor que la RAM del plan |
| Perdí las bases al actualizar | Falta el volumen, o el Mount Path no es exacto |
| SSMS no conecta | Usaste `host:puerto` en vez de `host,puerto` |
| Unhealthy al inicio | Normal los primeros 90 s |
| Una base aparece en `EMERGENCY` | Estaba dañada: la plantilla la dejó legible. Revisa el log y restaura desde R2. |

---

## 🔗 Enlaces

- 📖 **[Documentación completa en GitHub](https://github.com/Kennethguerra3/SqlServer2025Docker)** — guía paso a paso y detalles de las mitigaciones
- [Plantilla de SQL Server 2022](https://railway.com/deploy/sql-server-2022-en-railway-optimizado)
- 🐛 [mssql-docker#951 — el bug de topología de CPU](https://github.com/microsoft/mssql-docker/issues/951)
- [Ediciones de SQL Server 2025 — Microsoft](https://learn.microsoft.com/es-es/sql/sql-server/editions-and-components-of-sql-server-2025)
- [Railway — documentación](https://docs.railway.app)
