# 🗄️ SQL Server 2025 en Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/sql-server-2025-en-1?referralCode=DFuuA2&utm_medium=integration&utm_source=template&utm_campaign=generic)

**SQL Server 2025 en Railway, listo para producción: backups diarios verificados a Cloudflare R2, apagado seguro, recuperación automática no destructiva y apagado programado para pagar solo las horas de uso.**

Tiene las mismas funciones que la [plantilla de SQL Server 2022](https://github.com/Kennethguerra3/SqlServer2022Docker). La diferencia está en el motor: SQL Server 2025 tiene dos problemas conocidos al correr en Railway, y abajo se explica cómo los trata esta plantilla.

---

## 🤔 ¿2022 o 2025?

| Tu caso | Usa |
|---|---|
| Necesitas funciones de SQL Server 2025 | **2025** (esta) |
| Empiezas un proyecto nuevo y quieres el motor más reciente | **2025** (esta) |
| Tu aplicación ya funciona con 2022 y no necesitas nada de 2025 | **[2022](https://github.com/Kennethguerra3/SqlServer2022Docker)**, que lleva más tiempo en producción sobre Railway |

---

## 🛑 Lee esto antes de desplegar

SQL Server 2025 tiene **un bug abierto de Microsoft** que hace que el contenedor crashee al arrancar en muchos servidores. Esta plantilla trae la mitigación; conviene que sepas cómo funciona.

### El problema

[Issue #951](https://github.com/microsoft/mssql-docker/issues/951) del repositorio oficial, sin corregir (el [#954](https://github.com/microsoft/mssql-docker/issues/954) se cerró como duplicado):

```text
Reason: 0x00000004
Message: ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
File=LibOS\Windows\Kernel\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
Processors: 45
```

En castellano: SQL Server 2025 da por hecho que el número de procesadores que ve encaja perfectamente en la topología del servidor. Si no encaja — por ejemplo, si ve 45 CPUs — **crashea antes de llegar a funcionar**.

Reportado en las versiones RTM, CU1 y CU2, y el issue sigue abierto. **SQL Server 2022 no tiene este problema.**

### Cómo lo resuelve esta plantilla

El arreglo oficial de Microsoft es arrancar Docker con `--cpuset-cpus`, pero **Railway no permite pasar ese parámetro**.

Esta plantilla lo resuelve desde dentro del contenedor con `taskset`, que limita el proceso a un número de CPUs que siempre encaja (1, 2, 4, 8...). En los logs verás:

```text
CPU: el contenedor puede usar 48 procesadores; fijando afinidad a 4 (0,1,2,3).
CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#951).
```

Se controla con la variable `MSSQL_MAX_CPUS` (por defecto `4`). Comprobado en Railway con `2025-CU11`: el contenedor veía 48 procesadores y arrancó sin el ASSERT.

### Si aun así crashea

Baja `MSSQL_MAX_CPUS` a `2`, y si sigue, a `1`. El contenedor te lo dice en los logs:

```text
!!! SQL Server termino durante el arranque.
!!! Si el log muestra un ASSERT en sosnumap.cpp, es el bug de
!!! topologia de CPU: baja MSSQL_MAX_CPUS a 2 (o 1) y reintenta.
```

### El segundo punto: la escritura en el disco de Railway

La plantilla de SQL Server 2022 se ancla a **Ubuntu 20.04** a propósito, porque las imágenes sobre Ubuntu 22.04 tuvieron un bug de I/O contra el almacenamiento de Railway.

**Para SQL Server 2025 no existe imagen sobre Ubuntu 20.04.** Solo 22.04 y 24.04. Por eso esta plantilla aplica la configuración que Microsoft recomienda para discos sin FUA (*Forced Unit Access*), que es el caso de Railway: `writethrough = 1`, `alternatewritethrough = 1` y **sin** el traceflag 3979, que solo es para discos con FUA comprobado.

### 👉 Qué significa esto en producción

**El de CPU es ruidoso.** Si ocurre, el contenedor no arranca y lo ves de inmediato. Bajas `MSSQL_MAX_CPUS` y listo.

**El de I/O sería silencioso.** No apareció en las pruebas hechas, pero 2025 lleva menos tiempo que 2022 sobre Railway. Por eso, en producción:

- **Configura los backups a R2 desde el primer día** ([cómo](#-backups-automáticos)). Son tu red de seguridad si una base se daña.
- **Mira el log después de cada reinicio.** La revisión de bases avisa si alguna quedó dañada y la deja legible para que saques tus datos.

---

## 🚦 Antes de empezar

| Requisito | Por qué |
|---|---|
| Cuenta en [Railway](https://railway.app) **con plan de pago** | SQL Server necesita ~2 GB de RAM. El plan gratuito no alcanza. |
| Una herramienta para conectarte | [SSMS](https://learn.microsoft.com/es-es/ssms/download-sql-server-management-studio-ssms) (gratis, Windows), Azure Data Studio o DBeaver |

### ⚠️ Aviso sobre la licencia

Por defecto la plantilla arranca con `MSSQL_PID=Developer`, que en SQL Server 2025 levanta la edición **Enterprise Developer**: gratuita y completa, **pero Microsoft solo permite usarla para desarrollo y pruebas — no para producción.**

Para producción, cambia `MSSQL_PID` en la pestaña **Variables** del servicio:

| Valor | Costo | Para qué |
|---|---|---|
| `Developer` | Gratis | Solo desarrollo y pruebas. Es el valor por defecto. |
| `StandardDeveloper` | Gratis | Solo desarrollo y pruebas, con las funciones de Standard. Sirve para probar lo mismo que tendrás en producción con Standard. |
| `Express` | Gratis | Producción pequeña: hasta 50 GB por base y 1 socket o 4 núcleos. |
| `Standard` | Licencia de pago | Producción: hasta 4 sockets o 32 núcleos y 256 GB de memoria para datos. |
| `EnterpriseCore` | Licencia de pago | Producción sin límites del motor. Es la opción para Enterprise: `Enterprise` es la licencia antigua por CAL, limitada a 20 núcleos y ya no se vende. |
| Tu clave de producto | Licencia de pago | En la forma `#####-#####-#####-#####-#####`. |

Puedes empezar con `Developer` y cambiar después: al redesplegar con otro `MSSQL_PID`, el motor toma la edición nueva sobre el mismo volumen y lo anota en el log ("El PID de licencias se ha procesado correctamente"). Se comprobó de `Developer` a `Standard` y a `EnterpriseCore`.

Con `Standard`, `EnterpriseCore` o una clave declaras que tienes la licencia. Revisa con tu proveedor de licencias cuántos núcleos debes cubrir: Railway le muestra al contenedor muchos más procesadores de los que usa el motor (en la prueba, 48 visibles y 4 en uso por `MSSQL_MAX_CPUS`).

**No es una recomendación técnica, es una obligación legal.**

---

## 🚀 Desplegar paso a paso

### Paso 1 — Crear el servicio

Haz clic en el botón **Deploy on Railway** de arriba. La plantilla crea el servicio con el volumen ya montado y solo te pide la contraseña de `sa`: con eso cubres los pasos 2 y 3.

Si prefieres armarlo a mano: en Railway, **New Project** → **Deploy from GitHub repo** → elige este repositorio, y sigue con los pasos 2 y 3.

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
CPU: el contenedor puede usar 32 procesadores; fijando afinidad a 4 (0,1,2,3).
CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#951).
Iniciando SQL Server...
Ejecutando auto-reparacion no destructiva...
[auto_repair] Ninguna base de usuario dañada. Nada que hacer.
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

Cada día, por cada base ONLINE (las tuyas y también `master`, `model` y `msdb`, que guardan logins, configuración y trabajos del Agente; solo se excluye `tempdb`):

1. Respalda comprimido (ocupa ~5 veces menos)
2. **Verifica** que el archivo sea válido
3. Lo sube a Cloudflare R2
4. Borra la copia local **solo si la subida se confirmó**
5. Elimina de R2 los `.bak` más viejos que los días configurados (solo los que están dentro de una carpeta por base, que es como los deja el script)

Si algo falla, el archivo se queda en el volumen y el error sale en los logs. **Nunca borra algo que no llegó a destino.**

**Si la base estuvo apagada a la hora del backup** (por ejemplo, con el apagado nocturno), al volver a arrancar el script mira cuándo fue el último backup bueno. Si tiene más de `BACKUP_MAX_AGE_HOURS` (24 h por defecto), respalda a los `BACKUP_CATCHUP_DELAY_MIN` minutos (5 por defecto) sin esperar a la hora programada.

### Configurarlo

**A) Crear el bucket**

1. [dash.cloudflare.com](https://dash.cloudflare.com) → **R2 Object Storage**
2. **Create bucket** → ponle un nombre, ej. `mis-backups-sql`. **Úsalo solo para estos backups:** la retención borra los `.bak` viejos que encuentre en él.

**B) Copiar tu Account ID**

Mira la barra de direcciones del navegador estando en R2:

```text
dash.cloudflare.com/0123456789abcdef0123456789abcdef/r2/overview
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
| `BACKUP_MAX_AGE_HOURS` | `24` *(opcional)* |
| `BACKUP_CATCHUP_DELAY_MIN` | `5` *(opcional)* |

`R2_BUCKET` es obligatoria para subir a R2: sin ella el backup se queda en local aunque pongas las credenciales.

**Si no pones las credenciales o el bucket**, el backup se hace igual pero se queda en el volumen y avisa:

```text
[backup-r2] AVISO: faltan credenciales de R2. Los backups se haran SOLO en local.
```

> ⚠️ Un backup que solo está en el volumen no te protege si pierdes el volumen: vive en el mismo disco que la base.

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

Si prefieres apagar antes de las 23:40, no pasa nada grave: al encender, el script ve que el último backup tiene más de 24 h y respalda a los 5 minutos. Pero lo más limpio es poner `BACKUP_HOUR` dentro del horario encendido.

### ⚠️ Dale tiempo a Railway para apagar limpio

Cuando el cron cambia `MSSQL_SUSPEND`, Railway redespliega: manda SIGTERM al contenedor y, pasado su **tiempo de drenado**, lo mata con SIGKILL. Si lo mata antes de que SQL Server termine su `SHUTDOWN`, el siguiente arranque hace *crash recovery* de cada base.

Crea la variable `RAILWAY_DEPLOYMENT_DRAINING_SECONDS=120` (o súbelo en **Settings** → *Deployment teardown*). Debe ser mayor que `MSSQL_SHUTDOWN_TIMEOUT` (90 s) más un margen. Si falta o se queda corta, el contenedor lo avisa en los logs al arrancar.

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
| `MSSQL_SHUTDOWN_TIMEOUT` | `90` | Segundos de espera al apagar antes de forzar. Debe ser menor que `RAILWAY_DEPLOYMENT_DRAINING_SECONDS`. |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | *(de Railway)* | Segundos que Railway espera entre SIGTERM y SIGKILL. **Ponla en `120`** para que el apagado sea limpio. |
| `MSSQL_MODEL_RECOVERY` | `SIMPLE` | Modo de recuperación de `model`, es decir, de las bases nuevas. Con `FULL` el log crece sin parar si no haces backups de log, y esta plantilla solo hace backups completos. |

### La que NO debes poner

| Variable | Por qué |
|---|---|
| `MSSQL_ALLOW_DATA_LOSS_REPAIR` | Autoriza **borrar datos** durante una reparación. No la crees salvo que sepas exactamente por qué. |

---

## 🏥 Qué pasa cuando algo se rompe

### Si una base queda dañada (`SUSPECT`)

Solo se tocan las bases en `SUSPECT`, `RECOVERY_PENDING` o `EMERGENCY`. Las que están en `RECOVERING` (recuperándose solas tras un apagado brusco) se esperan hasta 5 minutos y no se tocan; las `OFFLINE` o `RESTORING` tampoco, porque suelen estar así a propósito.

El contenedor intenta arreglarla **sin borrar nada**, en tres pasos:

| # | Qué hace | ¿Puede perder datos? |
|---|---|---|
| 1 | Volver a ponerla en línea | ❌ No |
| 2 | Si no abre, pasarla a `EMERGENCY`: queda legible (solo lectura, solo para `sysadmin`) | ❌ No |
| 3 | Revisarla con `CHECKDB` en modo solo lectura y decirte qué nivel de reparación haría falta (el log muestra el resumen; el detalle por página lo ves corriendo tú el mismo `CHECKDB`) | ❌ No |

En Railway la causa más común **no es corrupción real**, sino que el disco tardó en montarse. El paso 1 resuelve ese caso. Una base que quedó en `EMERGENCY` vuelve a intentar el paso 1 en cada arranque, así que se recupera sola si la causa desaparece.

**Si la base sigue dañada, se detiene ahí y te avisa.** No hace nada más. No intenta `REPAIR_REBUILD`: SQL Server no lo permite en `EMERGENCY`, y una base dañada no se abre de otro modo.

En cada arranque el log también avisa de las bases `OFFLINE` y de las que quedaron en `SINGLE_USER`, con el comando para devolverlas a la normalidad.

### El botón rojo

Existe otro nivel, `REPAIR_ALLOW_DATA_LOSS`, que arregla la base **borrando las partes dañadas**. **Nunca se ejecuta solo.** Requiere crear `MSSQL_ALLOW_DATA_LOSS_REPAIR=true`.

Antes de usarlo, **intenta restaurar un backup**. Un backup de ayer casi siempre es mejor que una base reparada a la que le faltan filas que nadie sabe cuáles eran.

Si aun así lo usas, antes de tocar cada base el contenedor la pone `OFFLINE`, copia sus archivos (`.mdf`, `.ndf`, `.ldf`) a `/var/opt/mssql/backup/PRE_REPAIR_<id>_<base>_<fecha>/` y compara cada copia byte a byte. **Si la copia no se puede hacer completa, no repara esa base**: sin copia, lo que se borre se perdería para siempre. Eso pasa cuando:

- no hay espacio para la copia más un margen (el 10 % de la copia, mínimo 1 GiB);
- falta un archivo de datos (`.mdf` o `.ndf`);
- la base tiene archivos que no son archivos comunes, como los de FILESTREAM o In-Memory OLTP: esas bases se reparan a mano.

Solo se acepta que falte el archivo de log (`.ldf`), porque la reparación lo vuelve a crear; `ARCHIVOS.txt`, dentro de la carpeta, lo deja anotado. La copia es de archivos y no un `BACKUP` porque SQL Server no permite hacer backup de una base en `EMERGENCY`. Después de reparar, un `CHECKDB` de solo lectura comprueba el resultado: si en el log no aparece ningún `Msg` debajo, la base quedó consistente.

Ten en cuenta:

- **Apaga la variable en cuanto termine.** Mientras siga activa, el proceso corre en cada arranque. Acepta `true` o `1`.
- **No se repite.** Si ya hay una copia completa de esa base (con el archivo `COPIA_OK`), no vuelve a copiar ni a reparar, aunque la reparación anterior haya fallado. Para reintentar, mueve o borra esa carpeta y redespliega.
- **Si el contenedor se corta a mitad de la copia** (un redeploy, por ejemplo al cambiar una variable), la base puede quedar `OFFLINE`. El arranque siguiente la devuelve a `EMERGENCY` y borra la copia incompleta.
- **Las copias están en el mismo volumen que la base.** Protegen de la reparación, no de perder el volumen: para eso están los backups en R2.
- **No se borran solas.** Cuando confirmes que la base reparada está bien, bórralas a mano para recuperar el espacio. Si el log se rehízo durante la reparación, la cadena de backups se rompió: haz un backup completo nuevo.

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

Verifica en los logs que aparezca `Limpieza automatica de logs iniciada`. Las bases nuevas nacen en `SIMPLE` (ver `MSSQL_MODEL_RECOVERY`), pero si tienes bases en recuperación `FULL` sin backups de log, el log crece sin parar. El backup diario te avisa de cuáles son. Para pasarlas a `SIMPLE`:

```sql
ALTER DATABASE [MiBase] SET RECOVERY SIMPLE;
```

---

## 🔧 Para desarrolladores

### Estructura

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

### Diferencias con la plantilla de SQL Server 2022

| | 2022 | 2025 |
|---|---|---|
| Imagen | `2022-CU23-ubuntu-20.04` | `2025-CU11-ubuntu-24.04` |
| Bug de I/O de sqlpal | Evitado con Ubuntu 20.04 | Configuración para discos sin FUA (no hay imagen sobre 20.04) |
| Bug de topología de CPU | No aplica | Mitigado con `taskset` (comprobado en Railway) |
| Edición por defecto (`Developer`) | Developer | Enterprise Developer |
| Tiempo en producción sobre Railway | Más largo | Menor: configura los backups a R2 desde el inicio |

### Decisiones de implementación

- Se ancla a un **CU específico**, no a `2025-latest`. Un tag móvil cambia el motor bajo tus pies.
- El contenedor arranca **nativamente como UID 10001**, no con `gosu`, para preservar el flag `PR_SET_DUMPABLE`. Sin él, SQL Server no puede leer su propio `/proc/self/maps` y el sistema de memoria de SQLOS colapsa.
- Se reinstala `ca-certificates` en el build: el bundle queda congelado en la fecha del tag y uno viejo rompe los handshakes TLS.
- Los backups usan `rclone` y no `BACKUP TO URL`, porque el conector S3 de SQL Server falla contra R2 con `1359` sin más detalle.
- La memoria se controla **solo** desde `MSSQL_MEMORY_LIMIT_MB`. No la fijes también por `sp_configure`: dos fuentes de verdad crean una ventana en la que SQL pide más RAM de la disponible y muere por OOM.
- Disco: `writethrough = 1` y `alternatewritethrough = 1`, **sin** traceflag `3979`, que es la configuración que Microsoft indica para discos sin FUA.
- Core dumps desactivados en `mssql.conf` (`coredump.disablecoredump`): un crash con dumps activos puede llenar el volumen.
- Traceflags: `1800` (sector 4K), `3226` (no anota cada backup en el errorlog), `3023` (backups con CHECKSUM), y `1706` y `2505`, heredados de la plantilla 2022 y pendientes de revisar. Se quitó `3656`, que es de depuración.
- `sudo` solo permite ejecutar `fix_volume_perms.sh`, sin argumentos. Antes permitía `chown` y `chmod` libres, lo que equivalía a dar root.
- `rclone` va con versión fija y se verifica su SHA256 en el build.

### Facturación en Railway

- El **volumen se cobra por tamaño reservado**, no usado.
- El contenedor se cobra por tiempo encendido — de ahí el apagado programado.

---

## 🔗 Referencias

- [mssql-docker#951 — crash de topología de CPU (abierto)](https://github.com/microsoft/mssql-docker/issues/951)
- [mssql-docker#954 — duplicado del anterior (cerrado)](https://github.com/microsoft/mssql-docker/issues/954)
- [SQL Server en Linux — FUA y configuración de I/O](https://learn.microsoft.com/es-es/sql/linux/configure/performance-best-practices-operating-system)
- [SQL Server en Docker — documentación oficial](https://learn.microsoft.com/es-es/sql/linux/sql-server-linux-docker-container-deployment)
- [Tags disponibles en Microsoft Container Registry](https://mcr.microsoft.com/en-us/artifact/mar/mssql/server/tags)
- [Railway — documentación](https://docs.railway.app)
- [Cloudflare R2 — API S3](https://developers.cloudflare.com/r2/api/s3/api/)
- [DBCC CHECKDB — opciones de reparación](https://learn.microsoft.com/es-es/sql/t-sql/database-console-commands/dbcc-checkdb-transact-sql)
