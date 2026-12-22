#!/bin/bash
# ==========================================================================
# ARRANQUE Y APAGADO DE SQL SERVER 2025 EN RAILWAY
# ==========================================================================

SQLCMD_BIN=/opt/mssql-tools18/bin/sqlcmd

# La contraseña va a sqlcmd por SQLCMDPASSWORD y no con -P: asi no queda
# visible en la lista de procesos (ps). Los scripts hijos la heredan.
export SQLCMDPASSWORD="${MSSQL_SA_PASSWORD:-}"

# sqlcmd contra la instancia local. stdin a /dev/null: si faltara la
# contraseña, sqlcmd la pediria por teclado y el arranque se colgaria.
sqlcmd_local() {
    "$SQLCMD_BIN" -S localhost -U sa -C "$@" < /dev/null
}

# Una consulta de un solo valor por fila, sin cabeceras ni espacios.
# Si sqlcmd falla devuelve 1 y nada mas: sqlcmd escribe sus errores en
# stdout y se confundirian con datos (un "Msg 208" pasaria por un id).
sql_valor() {
    local s
    s="$(sqlcmd_local -b -h -1 -W -Q "SET NOCOUNT ON; $1" 2>/dev/null)" || return 1
    printf '%s\n' "$s" | tr -d '\r'
}

# --------------------------------------------------------------------------
# REPARACION DESTRUCTIVA (solo con MSSQL_ALLOW_DATA_LOSS_REPAIR=true)
# --------------------------------------------------------------------------
# Por cada base que siga dañada tras la escalera no destructiva:
#   1. OFFLINE, para que SQL Server cierre sus archivos.
#   2. Copia en frio de esos archivos a /var/opt/mssql/backup/PRE_REPAIR_*/,
#      comprobando antes el espacio libre y despues cada copia (cmp).
#   3. EMERGENCY otra vez y REPAIR_ALLOW_DATA_LOSS (auto_repair_dataloss.sql).
# Si la copia no se puede hacer o no coincide, esa base NO se repara: lo que
# borre el repair se perderia para siempre.
# No se usa BACKUP DATABASE: SQL Server lo rechaza en EMERGENCY (error 3033)
# y una base dañada no se abre de otro modo.
# Las copias no se borran solas (la limpieza solo toca *.bak y *.trn de la
# raiz de la carpeta de backups). Una copia verificada impide repetir la
# copia y la reparacion de esa base en los arranques siguientes.
DIR_COPIAS=/var/opt/mssql/backup

# cambiar_estado <database_id> <EMERGENCY|OFFLINE> [clausula]
# Reintenta hasta 30 s: justo despues de un intento fallido de abrir una
# base, SQL Server rechaza por un instante los ALTER DATABASE sobre ella.
cambiar_estado() {
    local id="$1" destino="$2" clausula="${3:-}"
    sqlcmd_local -Q "SET NOCOUNT ON;
DECLARE @SQL nvarchar(400) = N'ALTER DATABASE ' + QUOTENAME(DB_NAME($id)) + N' SET $destino $clausula;', @i int = 0;
WHILE @i < 15 AND (SELECT state_desc FROM sys.databases WHERE database_id = $id) <> N'$destino'
BEGIN
    SET @i += 1;
    BEGIN TRY EXEC sp_executesql @SQL; END TRY
    BEGIN CATCH WAITFOR DELAY '00:00:02'; END CATCH
END" > /dev/null 2>&1
    [ "$(sql_valor "SELECT state_desc FROM sys.databases WHERE database_id = $id;")" = "$destino" ]
}

# copia_en_frio <database_id> <carpeta>: copia y verifica los archivos de
# la base (que debe estar OFFLINE). Devuelve 0 solo si todo salio bien, y
# entonces deja COPIA_OK dentro de la carpeta. Si falla, borra la carpeta.
# Falla cerrado: solo tolera que falte el archivo de LOG (type 1), que el
# repair rehace. Si falta un archivo de datos, o alguno no es un archivo
# regular (los contenedores FILESTREAM o In-Memory son carpetas), no copia
# y esa base hay que repararla a mano.
copia_en_frio() {
    local id="$1" carpeta="$2" lista linea tipo f nombre tam total=0 libre margen copiados=0 n=0
    # El "|" final protege la ruta: sqlcmd -W recorta los espacios del final.
    lista="$(sql_valor "SELECT CONCAT(type, '|', physical_name, '|') FROM sys.master_files WHERE database_id = $id ORDER BY file_id;")" \
        || { echo "no pude consultar sus archivos en sys.master_files."; return 1; }
    if [ -z "$lista" ]; then
        echo "no encontre sus archivos en sys.master_files."
        return 1
    fi
    while IFS= read -r linea; do
        tipo="${linea%%|*}"; f="${linea#*|}"; f="${f%|}"
        if ! [[ "$tipo" =~ ^[0-9]+$ ]] || [ "${linea: -1}" != "|" ]; then
            echo "no entiendo la ruta de uno de sus archivos: ${linea}"
            return 1
        fi
        if [ -f "$f" ]; then
            tam="$(stat -c %s -- "$f")" && [[ "$tam" =~ ^[0-9]+$ ]] \
                || { echo "no pude leer el tamaño de $f."; return 1; }
            total=$((total + tam))
        elif [ -e "$f" ]; then
            echo "$f no es un archivo regular (FILESTREAM o In-Memory): esta base hay que repararla a mano."
            return 1
        elif [ "$tipo" != 1 ]; then
            echo "falta su archivo de datos $f."
            return 1
        fi
    done <<< "$lista"
    libre="$(df -B1 --output=avail "$DIR_COPIAS" 2>/dev/null | tail -1 | tr -d ' ')"
    if ! [[ "$libre" =~ ^[0-9]+$ ]]; then
        echo "no pude medir el espacio libre en ${DIR_COPIAS}."
        return 1
    fi
    # Margen para que data, log, tempdb y los backups sigan creciendo:
    # el 10 % de la copia, y nunca menos de 1 GiB.
    margen=$((total / 10))
    [ "$margen" -lt $((1024 * 1024 * 1024)) ] && margen=$((1024 * 1024 * 1024))
    if [ $((total + margen)) -gt "$libre" ]; then
        echo "no hay espacio: la copia ocupa ${total} bytes, el margen es de ${margen} y quedan ${libre} libres."
        return 1
    fi
    # Sin -p en la carpeta final: si ya existiera, falla, y los rm -rf de
    # abajo solo pueden borrar una carpeta creada en esta llamada.
    mkdir -p -- "$DIR_COPIAS" && mkdir -- "$carpeta" \
        || { echo "no pude crear ${carpeta}."; return 1; }
    while IFS= read -r linea; do
        tipo="${linea%%|*}"; f="${linea#*|}"; f="${f%|}"
        n=$((n + 1))
        if [ -f "$f" ]; then
            nombre="${n}_$(basename -- "$f")"
            if ! cp -p -- "$f" "$carpeta/$nombre" || ! cmp -s -- "$f" "$carpeta/$nombre"; then
                echo "fallo la copia de $f."
                rm -rf -- "$carpeta"
                return 1
            fi
            echo "$nombre <- $f" >> "$carpeta/ARCHIVOS.txt"
            copiados=$((copiados + 1))
        elif [ "$tipo" = 1 ]; then
            echo "(no existe; es el log y el repair lo rehace) $f" >> "$carpeta/ARCHIVOS.txt"
        else
            echo "$f desaparecio durante la copia."
            rm -rf -- "$carpeta"
            return 1
        fi
    done <<< "$lista"
    if [ "$copiados" -eq 0 ]; then
        echo "no existe ninguno de sus archivos."
        rm -rf -- "$carpeta"
        return 1
    fi
    # Al disco antes del repair, y la marca de copia completa al final.
    sync
    date '+%F %T' > "$carpeta/COPIA_OK" && sync
}

# Si un arranque anterior se corto (SIGTERM, OOM, redeploy) con una base
# OFFLINE a mitad de la copia, la devuelve a EMERGENCY. Sin esto quedaria
# OFFLINE para siempre: SQL Server guarda ese estado y la escalera no toca
# las bases OFFLINE, porque suelen estar asi a proposito.
restaurar_tras_corte() {
    local marca id nombre actual estado
    for marca in "$DIR_COPIAS"/.reparando_*; do
        [ -f "$marca" ] || continue
        id="${marca##*/.reparando_}"
        if ! [[ "$id" =~ ^[0-9]+$ ]]; then
            rm -f -- "$marca"
            continue
        fi
        nombre="$(head -n 1 -- "$marca")"
        actual="$(sql_valor "SELECT name FROM sys.databases WHERE database_id = $id;")" || continue
        estado="$(sql_valor "SELECT state_desc FROM sys.databases WHERE database_id = $id;")" || continue
        if [ "$actual" = "$nombre" ] && [ "$estado" = "OFFLINE" ]; then
            if cambiar_estado "$id" EMERGENCY; then
                echo "${nombre}: un arranque anterior se corto con la base OFFLINE a mitad de la copia en frio. Vuelve a EMERGENCY."
            else
                echo "!!! ${nombre}: sigue OFFLINE tras un corte a mitad de la copia en frio y no pude devolverla a EMERGENCY."
                echo "!!! Hazlo a mano (como sysadmin): ALTER DATABASE [${nombre}] SET EMERGENCY."
                continue
            fi
        fi
        rm -f -- "$marca"
    done
}

reparar_con_perdida() {
    local ids id nombre seguro carpeta copia motivo estado previa p resto marca
    local stamp
    stamp="$(date +%Y%m%d_%H%M%S)"
    ids="$(sql_valor "SELECT database_id FROM sys.databases WHERE database_id > 4 AND state_desc IN ('SUSPECT','RECOVERY_PENDING','EMERGENCY') ORDER BY database_id;")" \
        || { echo "!!! No pude consultar el estado de las bases. No se repara nada."; return 1; }
    if [ -z "$ids" ]; then
        echo "Ninguna base de usuario dañada. Nada que reparar."
        return 0
    fi
    echo "############################################################"
    echo "REPARACION DESTRUCTIVA AUTORIZADA POR VARIABLE DE ENTORNO"
    echo "Se perderan los datos de las paginas corruptas."
    echo "############################################################"
    for id in $ids; do
        [[ "$id" =~ ^[0-9]+$ ]] || continue
        nombre="$(sql_valor "SELECT name FROM sys.databases WHERE database_id = $id;")" || continue
        seguro="$(printf '%s' "$nombre" | tr -c 'A-Za-z0-9_.-' '_')"
        # Recortado: un nombre largo con acentos pasaria del limite de 255
        # bytes de un nombre de carpeta y esa base nunca se podria copiar.
        seguro="${seguro:0:64}"
        carpeta="${DIR_COPIAS}/PRE_REPAIR_${id}_${seguro}_${stamp}"
        marca="${DIR_COPIAS}/.reparando_${id}"
        echo "--- ${nombre} (database_id ${id}) ---"

        # La lista se tomo al principio y la base anterior pudo tardar
        # minutos en copiarse: si alguien ya arreglo esta, no se toca.
        estado="$(sql_valor "SELECT state_desc FROM sys.databases WHERE database_id = $id;")" || estado=""
        case "$estado" in
            SUSPECT|RECOVERY_PENDING|EMERGENCY) ;;
            *)
                echo "${nombre}: ahora esta en '${estado:-?}'. No se toca."
                continue
                ;;
        esac

        # Un intento anterior ya dejo una copia verificada: no se repiten ni
        # la copia ni el repair. Cada copia ocupa lo que la base, en el mismo
        # volumen, y la variable puede seguir activa en muchos arranques.
        previa=""
        for p in "${DIR_COPIAS}/PRE_REPAIR_${id}_"*/COPIA_OK; do
            [ -f "$p" ] && previa="${p%/COPIA_OK}" && break
        done
        if [ -n "$previa" ]; then
            echo "!!! ${nombre}: ya hay una copia verificada de un intento anterior en ${previa}."
            echo "!!! ${nombre}: NO se repiten ni la copia ni la reparacion. Revisa esa carpeta;"
            echo "!!! para reintentar, muevela o borrala y redespliega."
            continue
        fi
        # Restos de una copia cortada (sin COPIA_OK): el repair no llego a
        # correr, los originales estan intactos y esos restos no sirven.
        for resto in "${DIR_COPIAS}/PRE_REPAIR_${id}_"*/; do
            # Un enlace simbolico no se sigue: rm -rf "enlace/" vaciaria su destino.
            [ -L "${resto%/}" ] && continue
            if [ -d "$resto" ] && [ ! -f "${resto}COPIA_OK" ]; then
                rm -rf -- "$resto" && echo "${nombre}: borre una copia incompleta de un intento cortado (${resto})."
            fi
        done

        # La marca le dice al siguiente arranque que devuelva la base a
        # EMERGENCY si este se corta con ella OFFLINE (restaurar_tras_corte).
        if ! printf '%s\n' "$nombre" > "$marca"; then
            echo "!!! ${nombre}: no pude escribir ${marca}. NO se repara."
            continue
        fi
        if ! cambiar_estado "$id" OFFLINE "WITH ROLLBACK IMMEDIATE"; then
            rm -f -- "$marca"
            echo "!!! ${nombre}: no se pudo poner OFFLINE para copiar sus archivos. NO se repara."
            continue
        fi
        copia=0
        if motivo="$(copia_en_frio "$id" "$carpeta")"; then
            copia=1
            echo "${nombre}: copia en frio verificada en ${carpeta}"
        else
            echo "!!! ${nombre}: la copia en frio FALLO: ${motivo}"
        fi
        if ! cambiar_estado "$id" EMERGENCY; then
            echo "!!! ${nombre}: quedo OFFLINE y no volvio a EMERGENCY. NO se repara."
            echo "!!! El proximo arranque lo reintenta. A mano: ALTER DATABASE [${nombre}] SET EMERGENCY (como sysadmin)."
            continue
        fi
        rm -f -- "$marca"
        if [ "$copia" -ne 1 ]; then
            echo "!!! ${nombre}: NO se repara. Sin copia previa, lo que borre el repair se perderia para siempre."
            echo "!!! ${nombre}: queda en EMERGENCY (solo lectura, solo sysadmin). Libera espacio o revisa el error y redespliega."
            continue
        fi
        sqlcmd_local -v DBID="$id" -i /usr/local/bin/auto_repair_dataloss.sql 2>&1
    done
    echo "=== Terminado. Apaga MSSQL_ALLOW_DATA_LOSS_REPAIR. ==="
}

# --------------------------------------------------------------------------
# MODO SUSPENDIDO
# --------------------------------------------------------------------------
# Permite apagar la base fuera de horario sin destruir el servicio, para
# pagar solo las horas de uso. Un cron externo cambia MSSQL_SUSPEND y
# Railway reinicia el contenedor; aqui bloqueamos el arranque del motor.
#
# Mientras esta suspendido no corre el backup programado. Lo compensa
# backup_to_r2.sh: al volver a arrancar, si el ultimo backup tiene mas de
# BACKUP_MAX_AGE_HOURS, respalda enseguida.
if [ "${MSSQL_SUSPEND:-}" == "true" ] || [ "${MSSQL_SUSPEND:-}" == "1" ]; then
    echo "Modo suspension activo. SQL Server NO va a arrancar."
    echo "   El contenedor queda dormido consumiendo casi 0 RAM."
    echo "   Para reanudar: cambia MSSQL_SUSPEND a false."
    # 'sleep' va en segundo plano y esperamos con 'wait': bash no ejecuta
    # un trap mientras espera a un comando en primer plano, pero 'wait' si
    # se interrumpe con la señal. Con 'sleep infinity' a secas, SIGTERM se
    # ignoraba y Railway terminaba el contenedor con SIGKILL.
    trap 'kill "$sleep_pid" 2>/dev/null; exit 0' SIGINT SIGTERM
    sleep infinity &
    sleep_pid=$!
    wait "$sleep_pid"
    exit 0
fi

echo "Arrancando contenedor de SQL Server 2025..."

if [ -z "${MSSQL_SA_PASSWORD:-}" ]; then
    echo "AVISO: MSSQL_SA_PASSWORD no esta definida. Sin ella no se puede"
    echo "AVISO: comprobar el arranque, reparar bases ni hacer backups."
fi

# --------------------------------------------------------------------------
# PERMISOS DEL VOLUMEN
# --------------------------------------------------------------------------
# Railway monta los volumenes con owner root. Como corremos nativamente como
# mssql (UID 10001) para preservar PR_SET_DUMPABLE, un script fijo de root
# (autorizado en sudoers sin argumentos) corrige el owner en runtime.
echo "Configurando permisos del volumen..."
sudo /usr/local/sbin/fix_volume_perms.sh \
    || echo "AVISO: no se pudieron corregir los permisos del volumen."

# --------------------------------------------------------------------------
# MITIGACION DEL CRASH DE TOPOLOGIA DE CPU
# --------------------------------------------------------------------------
# Ver el bloque largo en el Dockerfile. Resumen: SQLPAL aborta si el numero
# de procesadores visibles no divide limpio en la topologia detectada.
# Fijamos la afinidad a una potencia de dos, que siempre divide limpio.
#
# Railway no expone --cpuset-cpus, pero taskset hace lo mismo desde dentro
# del contenedor: SQLPAL lee la mascara de afinidad del proceso.

# CPUs que este proceso puede usar, una por linea (ej. "0-3,8" -> 0 1 2 3 8).
# Se toman de la mascara real y no se asume que empiecen en 0: si el nodo
# reserva las primeras, 'taskset -c 0-N' fallaria y el motor no arrancaria.
cpus_permitidas() {
    local lista parte a b i
    local -a partes
    lista="$(awk '/^Cpus_allowed_list:/ {print $2}' /proc/self/status 2>/dev/null)"
    [ -n "$lista" ] || return 1
    IFS=',' read -ra partes <<< "$lista"
    for parte in "${partes[@]}"; do
        if [[ "$parte" == *-* ]]; then
            a="${parte%-*}"
            b="${parte#*-}"
            for ((i = a; i <= b; i++)); do echo "$i"; done
        else
            echo "$parte"
        fi
    done
}

mapfile -t CPUS_LISTA < <(cpus_permitidas)
if [ "${#CPUS_LISTA[@]}" -eq 0 ]; then
    total="$(nproc 2>/dev/null || echo 1)"
    CPUS_LISTA=()
    for ((i = 0; i < total; i++)); do CPUS_LISTA+=("$i"); done
fi
CPUS_VISIBLES="${#CPUS_LISTA[@]}"

calcular_cpus_seguras() {
    local disponibles="$1"

    # Override manual: si sabes lo que haces, manda tu numero.
    if [[ "${MSSQL_CPU_COUNT:-}" =~ ^[0-9]+$ ]] && [ "$MSSQL_CPU_COUNT" -gt 0 ]; then
        if [ "$MSSQL_CPU_COUNT" -gt "$disponibles" ]; then
            echo "$disponibles"
        else
            echo "$MSSQL_CPU_COUNT"
        fi
        return
    fi

    local techo="${MSSQL_MAX_CPUS:-4}"
    if ! [[ "$techo" =~ ^[0-9]+$ ]] || [ "$techo" -lt 1 ]; then
        techo=4
    fi
    local n=1
    while [ $((n * 2)) -le "$disponibles" ] && [ $((n * 2)) -le "$techo" ]; do
        n=$((n * 2))
    done
    echo "$n"
}

CPUS_SEGURAS="$(calcular_cpus_seguras "$CPUS_VISIBLES")"
CPUS_ELEGIDAS="$(IFS=','; echo "${CPUS_LISTA[*]:0:CPUS_SEGURAS}")"

echo "CPU: el contenedor puede usar ${CPUS_VISIBLES} procesadores; fijando afinidad a ${CPUS_SEGURAS} (${CPUS_ELEGIDAS})."
if [ "$CPUS_VISIBLES" != "$CPUS_SEGURAS" ]; then
    echo "CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#951)."
    echo "CPU: ajustable con MSSQL_MAX_CPUS o MSSQL_CPU_COUNT."
fi

if command -v taskset >/dev/null 2>&1; then
    LANZADOR=(taskset -c "$CPUS_ELEGIDAS")
else
    echo "AVISO: taskset no esta disponible. Si SQL Server crashea al arrancar"
    echo "AVISO: con un ASSERT en sosnumap.cpp, esa es la causa."
    LANZADOR=()
fi

# --------------------------------------------------------------------------
# APAGADO LIMPIO
# --------------------------------------------------------------------------
# Se usa SHUTDOWN a secas, NO 'SHUTDOWN WITH NOWAIT'.
#
# WITH NOWAIT apaga sin hacer checkpoint en las bases y sin esperar a las
# transacciones: el siguiente arranque tiene que hacer crash recovery de
# CADA base. Con un ciclo de encendido/apagado diario eso significa forzar
# recovery todos los dias.
#
# SHUTDOWN a secas hace checkpoint y deja el proximo arranque limpio. Solo
# si tarda demasiado caemos al modo sucio, que es peor pero mejor que un
# SIGKILL a medias.
#
# MSSQL_SHUTDOWN_TIMEOUT debe ser menor que el tiempo que Railway espera
# entre SIGTERM y SIGKILL (RAILWAY_DEPLOYMENT_DRAINING_SECONDS). Si Railway
# corta antes, el apagado nunca es limpio.
ESPERA_APAGADO="${MSSQL_SHUTDOWN_TIMEOUT:-90}"
if ! [[ "$ESPERA_APAGADO" =~ ^[0-9]+$ ]]; then
    ESPERA_APAGADO=90
fi

apagado_limpio() {
    echo "Recibida SIGTERM. Apagando SQL Server..."

    # La señal llego antes de lanzar el motor: no hay nada que apagar.
    if [ -z "${pid:-}" ]; then
        exit 0
    fi

    if [ -n "${MSSQL_SA_PASSWORD:-}" ]; then
        echo "Intentando apagado limpio (checkpoint + shutdown, max ${ESPERA_APAGADO}s)..."

        # El codigo de salida de sqlcmd no sirve para saber si funciono:
        # SQL Server corta la conexion al apagarse y sqlcmd puede salir con
        # error aunque el SHUTDOWN haya ido bien. Lo que cuenta es si el
        # proceso sqlservr termino.
        timeout "$ESPERA_APAGADO" "$SQLCMD_BIN" -S localhost -U sa -C \
            -Q "SHUTDOWN" < /dev/null > /dev/null 2>&1
        local rc=$?
        for _ in $(seq 1 10); do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done

        if ! kill -0 "$pid" 2>/dev/null; then
            echo "Apagado limpio completado. El proximo arranque no necesita recovery."
        else
            echo "SQL Server sigue vivo tras el SHUTDOWN (sqlcmd rc=${rc}). Forzando WITH NOWAIT."
            echo "El proximo arranque hara crash recovery."
            sqlcmd_local -Q "SHUTDOWN WITH NOWAIT" > /dev/null 2>&1 || true
        fi
    else
        kill -s TERM "$pid" 2>/dev/null
    fi

    wait "$pid"
    exit 0
}
trap apagado_limpio SIGINT SIGTERM

# Solo dentro de Railway: avisar si el periodo de gracia no alcanza.
if [ -n "${RAILWAY_PROJECT_ID:-}" ]; then
    DRENADO="${RAILWAY_DEPLOYMENT_DRAINING_SECONDS:-}"
    if ! [[ "$DRENADO" =~ ^[0-9]+$ ]]; then
        echo "AVISO: no veo RAILWAY_DEPLOYMENT_DRAINING_SECONDS. Si tampoco ajustaste"
        echo "AVISO: el tiempo de drenado en Settings, Railway puede matar el motor"
        echo "AVISO: a los pocos segundos de pedirle que se apague. Ponla en $((ESPERA_APAGADO + 30))."
    elif [ "$DRENADO" -lt $((ESPERA_APAGADO + 15)) ]; then
        echo "AVISO: RAILWAY_DEPLOYMENT_DRAINING_SECONDS=${DRENADO} es menor que"
        echo "AVISO: MSSQL_SHUTDOWN_TIMEOUT (${ESPERA_APAGADO}) + 15. Subela a $((ESPERA_APAGADO + 30))."
    fi
fi

# --------------------------------------------------------------------------
# CONFIGURACION DE I/O
# --------------------------------------------------------------------------
# El almacenamiento de Railway no garantiza FUA (Forced Unit Access). Para
# ese caso Microsoft recomienda (SQL Server on Linux, "Forced Unit Access
# I/O subsystem capability"):
#   - control.writethrough = 1
#   - control.alternatewritethrough = 1
#   - NO activar el traceflag 3979 (solo es para discos con FUA probado:
#     XFS o ext4 con kernel >= 5.6 y hardware que lo soporte).
#
# La version anterior activaba 3979 y escribia 'alternateosync', una
# opcion que no existe. Si ves corrupcion o caidas de I/O, este bloque
# es el primer sospechoso.
#
# Core dumps: se desactivan aqui (coredump.disablecoredump). Un crash con
# dumps activos puede llenar el volumen en minutos. Las variables
# MSSQL_ENABLE_COREDUMP y MSSQL_DUMP_ON_ERROR que habia antes no existen.
cat <<'EOF' > /var/opt/mssql/mssql.conf
[filelocation]
defaultdatadir = /var/opt/mssql/data
defaultlogdir = /var/opt/mssql/log
errorlogfile = /var/opt/mssql/log/errorlog
defaultbackupdir = /var/opt/mssql/backup
defaultdumpdir = /var/opt/mssql/log

[control]
writethrough = 1
alternatewritethrough = 1

[coredump]
disablecoredump = true

[errorlog]
severitylevel = 3

[traceflag]
traceflag0 = 1800
traceflag1 = 3226
traceflag2 = 1706
traceflag3 = 2505
traceflag4 = 3023
EOF

# 1800 alineacion de log a sector de 4K - 3226 no anota cada backup en el
# errorlog - 3023 backups con CHECKSUM por defecto.
# 1706 y 2505 vienen de la plantilla 2022 y no estan en la lista publica de
# traceflags de Microsoft: revisar si hacen falta.
# Se quito 3656: resuelve simbolos en volcados de pila (depuracion en
# Windows) y Microsoft lo marca como no apto para produccion.

# --------------------------------------------------------------------------
# ARRANQUE DEL MOTOR
# --------------------------------------------------------------------------
echo "Iniciando SQL Server..."
"${LANZADOR[@]}" /opt/mssql/bin/sqlservr &
pid=$!

# Esperar a que acepte conexiones. 2025 tarda mas que 2022 en frio.
# -l 2 acota cada intento: sin el, un intento podia tardar 8 s.
LISTO=0
for _ in {1..90}; do
    if sqlcmd_local -l 2 -t 1 -Q "SELECT 1" &> /dev/null; then
        LISTO=1
        break
    fi
    # Si el proceso murio, no tiene sentido seguir esperando.
    if ! kill -0 "$pid" 2>/dev/null; then
        echo "!!! SQL Server termino durante el arranque."
        echo "!!! Si el log muestra un ASSERT en sosnumap.cpp, es el bug de"
        echo "!!! topologia de CPU: baja MSSQL_MAX_CPUS a 2 (o 1) y reintenta."
        wait "$pid"
        exit 1
    fi
    sleep 1
done

if [ "$LISTO" -eq 1 ]; then
    # ----------------------------------------------------------------------
    # MODO DE RECUPERACION DE LAS BASES NUEVAS
    # ----------------------------------------------------------------------
    # 'model' viene en FULL. Con FULL, despues del primer backup completo el
    # log no se vacia hasta que haya un backup de log, y esta plantilla solo
    # hace backups completos: el .ldf crece hasta llenar el volumen. SIMPLE
    # evita eso. Solo afecta a las bases que se creen desde ahora.
    # MSSQL_MODEL_RECOVERY=FULL lo deja en FULL (si vas a hacer backups de log).
    RECUPERACION="${MSSQL_MODEL_RECOVERY:-SIMPLE}"
    RECUPERACION="${RECUPERACION^^}"
    case "$RECUPERACION" in
        SIMPLE|FULL|BULK_LOGGED)
            if ! sqlcmd_local -b -Q "SET NOCOUNT ON; IF (SELECT recovery_model_desc FROM sys.databases WHERE name = 'model') <> '${RECUPERACION}' ALTER DATABASE model SET RECOVERY ${RECUPERACION};" > /dev/null 2>&1; then
                echo "AVISO: no se pudo poner 'model' en ${RECUPERACION}."
            fi
            ;;
        *)
            echo "AVISO: MSSQL_MODEL_RECOVERY='${MSSQL_MODEL_RECOVERY}' no es valido (SIMPLE, FULL o BULK_LOGGED). No se cambia 'model'."
            ;;
    esac

    # ----------------------------------------------------------------------
    # AUTO-REPARACION EN DOS NIVELES
    # ----------------------------------------------------------------------
    # Siempre corre la escalera NO destructiva, con la salida visible en los
    # logs. La destructiva (reparar_con_perdida, arriba) solo corre si tu la
    # autorizas: nunca por defecto.
    #
    # Corren en segundo plano con 'wait' para que una SIGTERM durante la
    # reparacion (que puede esperar minutos a bases en RECOVERING, o copiar
    # archivos grandes) dispare el apagado limpio enseguida.
    # El prefijo de cada linea lo pone sed: sqlcmd borra un "[...]" al
    # inicio de un PRINT.
    echo "Ejecutando auto-reparacion no destructiva..."
    restaurar_tras_corte 2>&1 | sed -u 's/^/[auto_repair] /' &
    wait $!
    sqlcmd_local -i /usr/local/bin/auto_repair.sql 2>&1 | sed -u 's/^/[auto_repair] /' &
    wait $!

    if [ "${MSSQL_ALLOW_DATA_LOSS_REPAIR:-}" == "true" ] || [ "${MSSQL_ALLOW_DATA_LOSS_REPAIR:-}" == "1" ]; then
        echo "AVISO: MSSQL_ALLOW_DATA_LOSS_REPAIR esta activa: se permite reparacion DESTRUCTIVA."
        echo "AVISO: apagala en cuanto termines."
        reparar_con_perdida 2>&1 | sed -u 's/^/[dataloss] /' &
        wait $!
    fi

    echo "Motor de base de datos listo."
else
    echo "AVISO: SQL Server no respondio en 90 intentos. Revisa el log de arriba."
fi

# --------------------------------------------------------------------------
# TAREAS DE FONDO
# --------------------------------------------------------------------------
if [ -f /usr/local/bin/clean_old_logs.sh ]; then
    /usr/local/bin/clean_old_logs.sh &
    echo "Limpieza automatica de logs iniciada (cada 24 h)."
fi

if [ -f /usr/local/bin/backup_to_r2.sh ]; then
    /usr/local/bin/backup_to_r2.sh &
    echo "Backup diario programado (${BACKUP_HOUR:-23}:${BACKUP_MINUTE:-40} hora local)."
else
    echo "AVISO: backup_to_r2.sh no esta en la imagen. NO HAY BACKUPS."
fi

wait "$pid"
exit $?
