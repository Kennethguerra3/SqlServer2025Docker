#!/bin/bash
# ==========================================================================
# BACKUP DIARIO A CLOUDFLARE R2
# ==========================================================================
# Por que este script y no BACKUP TO URL nativo:
# el conector S3 de SQL Server 2022 falla contra R2 con
# "Error de sistema operativo 1359 (Error interno)", sin mas detalle,
# incluso con la credencial recien creada y el comando mas simple.
# El motor de backup SI funciona: a disco local respalda sin problema.
# Asi que respaldamos a disco y subimos con rclone.
#
# Si algun dia el backup nativo empieza a funcionar (p.ej. porque la
# actualizacion de ca-certificates que hicimos en el Dockerfile era el
# problema), puedes volver a la ruta nativa y borrar este script.
#
# QUE RESPALDA: todas las bases ONLINE salvo tempdb, incluidas master,
# model y msdb (logins, configuracion y trabajos del Agente).
#
# VARIABLES REQUERIDAS (en Railway, no en la imagen):
#   MSSQL_SA_PASSWORD                  ya existe
#   R2_BUCKET                          bucket DEDICADO a estos backups
#   RCLONE_CONFIG_R2_TYPE=s3
#   RCLONE_CONFIG_R2_PROVIDER=Cloudflare
#   RCLONE_CONFIG_R2_ACCESS_KEY_ID     access key del token de R2
#   RCLONE_CONFIG_R2_SECRET_ACCESS_KEY secret key del token de R2
#   RCLONE_CONFIG_R2_ENDPOINT          https://<ACCOUNT_ID>.r2.cloudflarestorage.com
#   RCLONE_CONFIG_R2_REGION=auto
#
# OPCIONALES:
#   BACKUP_HOUR=23            hora local (TZ=America/Lima)
#   BACKUP_MINUTE=40
#   BACKUP_RETENTION_DAYS=30
#   BACKUP_MAX_AGE_HOURS=24   si al arrancar el ultimo backup bueno es mas
#                             viejo que esto, se respalda enseguida
#   BACKUP_CATCHUP_DELAY_MIN=5  minutos de espera antes de ese respaldo
# ==========================================================================

set -uo pipefail

SQLCMD="/opt/mssql-tools18/bin/sqlcmd"
BACKUP_DIR="/var/opt/mssql/backup"
MARCA="${BACKUP_DIR}/.ultimo_backup_ok"
BUCKET="${R2_BUCKET:-}"
HOUR="${BACKUP_HOUR:-23}"
MINUTE="${BACKUP_MINUTE:-40}"
RETENTION="${BACKUP_RETENTION_DAYS:-30}"
MAX_AGE_H="${BACKUP_MAX_AGE_HOURS:-24}"
CATCHUP_MIN="${BACKUP_CATCHUP_DELAY_MIN:-5}"

# La contraseña llega por SQLCMDPASSWORD (la exporta el entrypoint) para no
# pasarla con -P y que no aparezca en 'ps'.
export SQLCMDPASSWORD="${SQLCMDPASSWORD:-${MSSQL_SA_PASSWORD:-}}"

log() { echo "[backup-r2] $(date '+%Y-%m-%d %H:%M:%S') $*"; }

# --- Comprobaciones de arranque -------------------------------------------
if [ -z "${MSSQL_SA_PASSWORD:-}" ]; then
    log "ERROR: MSSQL_SA_PASSWORD no definida. El backup no puede correr."
    exit 0
fi

R2_LISTO=1
if [ -z "${RCLONE_CONFIG_R2_ACCESS_KEY_ID:-}" ] || [ -z "${RCLONE_CONFIG_R2_SECRET_ACCESS_KEY:-}" ]; then
    log "AVISO: faltan credenciales de R2. Los backups se haran SOLO en local."
    log "AVISO: define RCLONE_CONFIG_R2_* en Railway para subirlos a la nube."
    R2_LISTO=0
elif [ -z "$BUCKET" ]; then
    log "AVISO: hay credenciales de R2 pero falta R2_BUCKET. Los backups se haran SOLO en local."
    log "AVISO: define R2_BUCKET con un bucket dedicado a estos backups."
    R2_LISTO=0
fi

# -x desactiva la sustitucion de variables de sqlcmd: un nombre de base con
# "$(...)" no debe interpretarse. stdin a /dev/null por si faltara la clave.
sql() { "$SQLCMD" -S localhost -U sa -C -b -x -h -1 -W "$@" < /dev/null; }

# --- Respaldo de una base --------------------------------------------------
respaldar_una() {
    local db="$1"
    local stamp; stamp="$(date '+%Y%m%d_%H%M')"
    # El nombre de la base va escapado en el T-SQL (] -> ]]) y saneado en el
    # nombre del archivo: asi un nombre raro no rompe ni inyecta el comando.
    local ident="${db//]/]]}"
    local seguro="${db//[^A-Za-z0-9_.-]/_}"
    # Si hubo que sanear, se agrega un sufijo del nombre original para que
    # "a b" y "a_b" no terminen en el mismo archivo y se pisen en R2.
    if [ "$seguro" != "$db" ]; then
        seguro="${seguro}_$(printf '%s' "$db" | md5sum | cut -c1-6)"
    fi
    local file="${BACKUP_DIR}/${seguro}_${stamp}.bak"

    log "  ${db}: respaldando..."
    if ! sql -Q "BACKUP DATABASE [${ident}] TO DISK = N'${file}' WITH COMPRESSION, FORMAT, INIT;" >/dev/null; then
        log "  ${db}: FALLO el backup."
        return 1
    fi

    # Verificar antes de subir. Un backup sin verificar es una suposicion.
    if ! sql -Q "RESTORE VERIFYONLY FROM DISK = N'${file}';" >/dev/null; then
        log "  ${db}: FALLO la verificacion. Se conserva el archivo local para revision."
        return 1
    fi

    local size; size="$(du -h "$file" 2>/dev/null | cut -f1)"
    log "  ${db}: verificado (${size})."

    if [ "$R2_LISTO" -eq 0 ]; then
        log "  ${db}: sin R2 configurado, queda en local."
        return 0
    fi

    if rclone copyto "$file" "r2:${BUCKET}/${seguro}/${seguro}_${stamp}.bak" \
            --s3-no-check-bucket --retries 3 --low-level-retries 5 2>&1 | sed 's/^/[backup-r2]   rclone: /'; then
        log "  ${db}: subido a R2."
        rm -f "$file"           # solo se borra si la subida confirmo
        return 0
    else
        log "  ${db}: FALLO la subida. El archivo queda en local: ${file}"
        return 1
    fi
}

# --- Aviso de bases en FULL ------------------------------------------------
# Con recuperacion FULL, tras el primer backup completo el log no se vacia
# hasta que haya un backup de log, y este script solo hace completos.
avisar_full() {
    local fulls
    fulls="$(sql -Q "SET NOCOUNT ON; SELECT name FROM sys.databases WHERE database_id > 4 AND recovery_model_desc = 'FULL';" 2>/dev/null | tr -d '\r' | grep -v '^$')"
    [ -z "$fulls" ] && return
    while IFS= read -r db; do
        log "AVISO: ${db} esta en recuperacion FULL y aqui no hay backups de log: su .ldf crecera sin parar."
        log "AVISO:   pasala a SIMPLE (ALTER DATABASE [${db}] SET RECOVERY SIMPLE) o agrega backups de log."
    done <<< "$fulls"
}

# --- Ciclo completo --------------------------------------------------------
respaldar_todo() {
    log "=== Inicio del ciclo de backup ==="
    mkdir -p "$BACKUP_DIR"

    local dbs
    if ! dbs="$(sql -Q "SET NOCOUNT ON; SELECT name FROM sys.databases WHERE name <> 'tempdb' AND state_desc = 'ONLINE' AND is_read_only = 0 ORDER BY database_id;" 2>/dev/null)"; then
        log "No se pudo listar las bases (SQL Server no responde?). Se omite este ciclo."
        return
    fi
    dbs="$(printf '%s\n' "$dbs" | tr -d '\r' | grep -v '^$')"

    if [ -z "$dbs" ]; then
        log "No hay bases ONLINE que respaldar."
        return
    fi

    avisar_full

    local ok=0 fail=0
    while IFS= read -r db; do
        [ -z "$db" ] && continue
        if respaldar_una "$db"; then ok=$((ok+1)); else fail=$((fail+1)); fi
    done <<< "$dbs"

    if [ "$fail" -eq 0 ]; then
        date +%s > "$MARCA"
    fi

    # Retencion en R2: solo archivos .bak dentro de una carpeta por base,
    # que es como los deja este script. Aun asi, usa un bucket dedicado.
    if [ "$R2_LISTO" -eq 1 ] && [ "$fail" -eq 0 ]; then
        log "Aplicando retencion de ${RETENTION} dias en R2..."
        rclone delete "r2:${BUCKET}" --include "/*/*.bak" --min-age "${RETENTION}d" 2>&1 | sed 's/^/[backup-r2]   rclone: /'
    fi

    log "=== Fin. OK=${ok} FALLOS=${fail} ==="
    if [ "$fail" -gt 0 ]; then
        log "!!! ATENCION: ${fail} base(s) sin respaldar. Revisa los mensajes de arriba."
    fi
}

# --- Antiguedad del ultimo backup bueno ------------------------------------
# Devuelve los segundos desde el ultimo ciclo sin fallos, o vacio si no hay.
edad_ultimo_backup() {
    local t
    t="$(cat "$MARCA" 2>/dev/null)"
    [[ "$t" =~ ^[0-9]+$ ]] || return
    echo $(( $(date +%s) - t ))
}

# --- Programador -----------------------------------------------------------
# Espera hasta la proxima HH:MM local y ejecuta. TZ ya es America/Lima.
segundos_hasta_proxima() {
    local ahora objetivo
    ahora="$(date +%s)"
    objetivo="$(date -d "today ${HOUR}:${MINUTE}" +%s 2>/dev/null)"
    if [ -z "$objetivo" ] || [ "$objetivo" -le "$ahora" ]; then
        objetivo="$(date -d "tomorrow ${HOUR}:${MINUTE}" +%s)"
    fi
    echo $(( objetivo - ahora ))
}

log "Programado para las ${HOUR}:${MINUTE} (hora local, TZ=${TZ:-?}). Retencion ${RETENTION}d."
if [ "$R2_LISTO" -eq 1 ]; then
    log "Destino: r2:${BUCKET}"
fi

# --- Respaldo de recuperacion al arrancar ----------------------------------
# Si la base pasa la noche suspendida (MSSQL_SUSPEND), el contenedor no esta
# encendido a la hora del backup y este nunca corre. Por eso, al arrancar,
# si el ultimo backup bueno es demasiado viejo (o no existe), se respalda
# a los pocos minutos en vez de esperar a la hora programada.
if [[ "$MAX_AGE_H" =~ ^[0-9]+$ ]] && [ "$MAX_AGE_H" -gt 0 ]; then
    edad="$(edad_ultimo_backup)"
    if [ -z "$edad" ] || [ "$edad" -gt $(( MAX_AGE_H * 3600 )) ]; then
        [[ "$CATCHUP_MIN" =~ ^[0-9]+$ ]] || CATCHUP_MIN=5
        if [ -z "$edad" ]; then
            log "No hay registro de un backup bueno. Se respalda en ${CATCHUP_MIN} min."
        else
            log "El ultimo backup bueno tiene $(( edad / 3600 )) h. Se respalda en ${CATCHUP_MIN} min."
        fi
        sleep $(( CATCHUP_MIN * 60 ))
        respaldar_todo
    fi
fi

while true; do
    espera="$(segundos_hasta_proxima)"
    log "Proximo backup en $(( espera / 3600 ))h $(( (espera % 3600) / 60 ))m."
    sleep "$espera"
    edad="$(edad_ultimo_backup)"
    if [ -n "$edad" ] && [ "$edad" -lt 3600 ]; then
        log "Ya hay un backup bueno de hace $(( edad / 60 )) min. Se omite este ciclo."
    else
        respaldar_todo
    fi
    sleep 90   # evita disparar dos veces dentro del mismo minuto
done
