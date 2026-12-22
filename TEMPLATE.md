# 🧪 SQL Server 2025 en Railway — Plantilla de pruebas

**SQL Server 2025 en Railway, con mitigación para el bug de arranque que afecta a esta versión. Para entornos de prueba, no para producción.**

> ## ⚠️ Lee esto antes de desplegar
>
> SQL Server 2025 tiene un **bug de arranque abierto en Microsoft** ([mssql-docker#951](https://github.com/microsoft/mssql-docker/issues/951)) que hace crashear el contenedor en muchos servidores. Esta plantilla lo mitiga, pero hay un segundo riesgo que **no tiene solución disponible** en esta versión.
>
> **Si necesitas SQL Server para producción, usa la plantilla de 2022:**
> 👉 **[SQL Server 2022 en Railway](https://github.com/Kennethguerra3/SqlServer2022Docker)**
>
> Esa está probada en producción, anclada a una imagen base que evita ambos problemas, y tiene exactamente las mismas funciones.

---

## 🤔 ¿Es esta plantilla para ti?

| Tu caso | Plantilla |
|---|---|
| Datos de clientes o de tu empresa | **2022** |
| Cualquier cosa que no puedas perder | **2022** |
| Algo que tiene que funcionar hoy | **2022** |
| Probar funciones nuevas de SQL Server 2025 | **2025** ✅ |
| Prueba de concepto desechable | **2025** ✅ |
| Entorno de QA que puedes recrear | **2025** ✅ |

**La regla simple: si te dolería perder los datos, usa la de 2022.**

---

## 🐛 Los dos riesgos, explicados

### 1. El crash de topología de CPU — mitigado ✅

SQL Server 2025 da por hecho que el número de procesadores que ve encaja en la topología del servidor. Si no encaja — por ejemplo, si ve 45 CPUs — **aborta antes de arrancar**:

```text
ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
File=LibOS\Windows\Kernel\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
Processors: 45
```

Reportado en RTM, CU1 y CU2, y el issue sigue abierto. SQL Server 2022 no lo tiene.

El arreglo oficial de Microsoft es arrancar Docker con `--cpuset-cpus`, **que Railway no permite pasar**. Esta plantilla lo resuelve desde dentro con `taskset`, fijando la afinidad del proceso a una potencia de dos — un número que siempre encaja. En los logs verás:

```text
CPU: el contenedor puede usar 32 procesadores; fijando afinidad a 4 (0,1,2,3).
```

Si aun así crashea, bajas `MSSQL_MAX_CPUS` a `2` o `1`. **Este riesgo es ruidoso: si ocurre lo ves de inmediato.**

### 2. El bug de I/O — sin mitigación completa ⚠️

La plantilla de 2022 se ancla a **Ubuntu 20.04** a propósito, porque las imágenes sobre 22.04 tienen un bug de I/O síncrono que revienta contra el almacenamiento de Railway.

**Para SQL Server 2025 no existe imagen sobre Ubuntu 20.04.** Solo 22.04 y 24.04. Esta plantilla aplica la configuración que Microsoft recomienda para discos sin FUA (*Forced Unit Access*): `writethrough = 1`, `alternatewritethrough = 1` y **sin** el traceflag 3979, que solo es para discos con FUA comprobado. Aun así, no hay garantía.

**Este riesgo es silencioso.** Puede tardar semanas y manifestarse como corrupción de datos. Es la razón real por la que esta plantilla está acotada a entornos desechables.

---

## ✨ Qué incluye

Todo lo de la plantilla de 2022, más la mitigación de CPU:

**🔐 Backups diarios y verificados** — de tus bases y de `master`, `model` y `msdb`. Comprime, verifica con `RESTORE VERIFYONLY`, sube a Cloudflare R2 y solo entonces borra la copia local. Con retención configurable, y si la base estuvo apagada a la hora del backup, respalda al volver a encender.

**🛡️ Reparación que no destruye datos** — ante una base `SUSPECT` o `RECOVERY_PENDING`, reintenta abrirla y, si no puede, la deja legible en `EMERGENCY` y te dice qué tan dañada está. No toca las bases que solo se están recuperando. La opción que borra páginas corruptas requiere que tú la autorices por variable, y no actúa si antes no pudo copiar y verificar los archivos de la base.

**⚡ Apagado limpio** — `SHUTDOWN` con checkpoint, no `WITH NOWAIT`, para que el siguiente arranque no necesite *crash recovery*.

**💰 Apagado programado** — modo suspensión para pagar solo las horas de uso.

**🧹 Purga automática** de logs y backups antiguos.

**🏷️ Anclada a `2025-CU11-ubuntu-24.04`** y no a `2025-latest`: un tag móvil te cambia el motor sin avisar.

---

## 🌍 Deploy and Host

### About Hosting

Railway construye la imagen desde el `Dockerfile` del repositorio en cada `push` y monta un volumen persistente que sobrevive a los despliegues. El servicio queda en la red privada del proyecto salvo que expongas un proxy TCP.

Para una plantilla de pruebas eso da algo valioso: puedes destruir y recrear el entorno completo en minutos, que es exactamente lo que quieres al validar una versión nueva del motor.

### Why Deploy

**Evaluar SQL Server 2025 sin tocar tu producción.** Las funciones nuevas del motor se prueban contra tus datos reales copiados, no contra la base viva.

**Entornos de QA desechables.** Levantar y tirar sin ceremonia.

**Validar la migración antes de comprometerte.** Si tu aplicación depende de comportamientos específicos del motor, aquí lo compruebas.

### Common Use Cases

- **Evaluación de SQL Server 2025** — probar funciones nuevas antes de planear una migración.
- **Entornos de QA y staging** — con datos que se pueden regenerar.
- **Pruebas de concepto** — demos y prototipos con vida corta.
- **Pruebas de compatibilidad** — verificar que tu aplicación funciona contra el motor nuevo.

### Dependencies for

#### Deployment Dependencies

- **Cuenta de Railway con plan de pago.** SQL Server necesita ~2 GB de RAM.
- **Un volumen persistente.** Sin él pierdes las bases en cada despliegue.
- **Cliente SQL** — SSMS, Azure Data Studio o DBeaver.
- **Tolerancia a fallos.** Esta plantilla puede caerse. Ese es el punto de un entorno de pruebas.

---

## 🚀 Configuración en 3 pasos

### 1. Contraseña de `sa`

Única variable obligatoria. **Debe** tener mínimo 8 caracteres, con mayúscula, minúscula, número y símbolo.

✅ `MiClave@2024!` · `Peru#Lima2025`
❌ `password` · `12345678` · `Clave123`

### 2. Volumen persistente

**Settings → Volumes → Add Volume**, y en **Mount Path** exactamente:

```text
/var/opt/mssql
```

### 3. Abrir el puerto (si te conectas desde fuera)

**Settings → Networking → Add TCP Proxy → puerto `1433`**

En SSMS el host y el puerto se escriben separados por **coma**: `host,puerto`.

---

## ⚙️ Variables

### Obligatoria

| Variable | Ejemplo |
|---|---|
| `MSSQL_SA_PASSWORD` | `MiClave@2024!` |

### Específicas de SQL Server 2025

| Variable | Por defecto | Qué hace |
|---|---|---|
| `MSSQL_MAX_CPUS` | `4` | Techo para la mitigación del crash. **Si el contenedor no arranca, bájalo a `2` o `1`.** |
| `MSSQL_CPU_COUNT` | *(vacío)* | Fuerza un número exacto de CPUs |

### Ajustables

| Variable | Por defecto | Qué hace |
|---|---|---|
| `MSSQL_MEMORY_LIMIT_MB` | `3500` | RAM del motor. **~70% de la RAM del contenedor.** |
| `TZ` | `America/Lima` | Zona horaria |
| `MSSQL_PID` | `Developer` | Edición — ver aviso de licencia |
| `MSSQL_SUSPEND` | `false` | `true` deja la base dormida |
| `MSSQL_SHUTDOWN_TIMEOUT` | `90` | Segundos de espera al apagar |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | `120` *(recomendado)* | Tiempo que Railway espera antes de matar el contenedor. Debe superar `MSSQL_SHUTDOWN_TIMEOUT` para que el apagado sea limpio. |
| `MSSQL_MODEL_RECOVERY` | `SIMPLE` | Modo de recuperación de las bases nuevas. `FULL` solo si vas a hacer backups de log. |

### Backups a R2 (opcional, pero úsalo igual)

Aunque sea un entorno de pruebas, un backup te ahorra rehacer el trabajo si la base se corrompe — que es un escenario más probable aquí que en la plantilla de 2022.

| Variable | Ejemplo |
|---|---|
| `R2_BUCKET` | `mis-backups-sql` *(obligatoria para subir; usa un bucket dedicado)* |
| `RCLONE_CONFIG_R2_TYPE` | `s3` |
| `RCLONE_CONFIG_R2_PROVIDER` | `Cloudflare` |
| `RCLONE_CONFIG_R2_REGION` | `auto` |
| `RCLONE_CONFIG_R2_ENDPOINT` | `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` |
| `RCLONE_CONFIG_R2_ACCESS_KEY_ID` | *(token de R2)* |
| `RCLONE_CONFIG_R2_SECRET_ACCESS_KEY` | *(token de R2)* |
| `BACKUP_HOUR` / `BACKUP_MINUTE` | `23` / `40` |
| `BACKUP_RETENTION_DAYS` | `30` |

---

## ⚠️ Aviso de licencia

Esta plantilla usa la edición **Developer**: gratuita y completa, pero **Microsoft solo permite usarla para desarrollo y pruebas.**

Dado que esta plantilla ya está acotada a entornos de prueba, Developer es la edición correcta. Si en algún momento la usaras con datos reales — cosa que no deberías — tendrías que cambiar `MSSQL_PID` a una edición con licencia.

---

## 🐛 Problemas frecuentes

| Síntoma | Causa habitual |
|---|---|
| **Crashea con ASSERT en `sosnumap.cpp`** | El bug de topología de CPU. Baja `MSSQL_MAX_CPUS` a `2` o `1`. |
| Se reinicia en bucle | Contraseña sin símbolo/mayúscula, o `MSSQL_MEMORY_LIMIT_MB` mayor que la RAM del plan |
| Perdí las bases al actualizar | Falta el volumen, o el Mount Path no es exacto |
| SSMS no conecta | Usaste `host:puerto` en vez de `host,puerto` |
| Unhealthy al inicio | Normal los primeros 90 s — 2025 arranca más lento que 2022 |
| Corrupción o errores de I/O extraños | Probablemente el riesgo #2. Reporta lo que veas y considera volver a 2022. |

---

## 📁 Qué hay dentro

```text
.
├── Dockerfile                          # Imagen 2025-CU11 con mitigación de CPU
└── scripts/
    ├── entrypoint.sh                   # taskset, apagado limpio, tareas de fondo
    ├── fix_volume_perms.sh             # Permisos del volumen (único comando con sudo)
    ├── auto_repair.sql                 # Escalera de reparación NO destructiva
    ├── auto_repair_dataloss.sql        # Reparación destructiva (tras variable)
    ├── backup_to_r2.sh                 # Backup diario comprimido y verificado
    └── clean_old_logs.sh               # Purga de logs y backups antiguos
```

---

## 🔗 Enlaces

- 📖 **[Documentación completa en GitHub](https://github.com/Kennethguerra3/SqlServer2025Docker)** — guía paso a paso y detalles de las mitigaciones
- ✅ **[Versión SQL Server 2022 — para producción](https://github.com/Kennethguerra3/SqlServer2022Docker)**
- 🐛 [mssql-docker#951 — el bug de topología de CPU](https://github.com/microsoft/mssql-docker/issues/951)
- [SQL Server en Docker — Microsoft](https://learn.microsoft.com/es-es/sql/linux/sql-server-linux-docker-container-deployment)
- [Railway — documentación](https://docs.railway.app)
