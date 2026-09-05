#!/bin/bash
# ==========================================================================
# ARRANQUE Y APAGADO DE SQL SERVER 2025 EN RAILWAY
# ==========================================================================

# --------------------------------------------------------------------------
# MODO SUSPENDIDO
# --------------------------------------------------------------------------
# Permite apagar la base fuera de horario sin destruir el servicio, para
# pagar solo las horas de uso. Un cron externo cambia MSSQL_SUSPEND y
# Railway reinicia el contenedor; aqui bloqueamos el arranque del motor.
if [ "${MSSQL_SUSPEND:-}" == "true" ] || [ "${MSSQL_SUSPEND:-}" == "1" ]; then
    echo "Modo suspension activo. SQL Server NO va a arrancar."
    echo "   El contenedor queda dormido consumiendo casi 0 RAM."
    echo "   Para reanudar: cambia MSSQL_SUSPEND a false."
    trap 'exit 0' SIGINT SIGTERM
    sleep infinity
    exit 0
fi

echo "Arrancando contenedor de SQL Server 2025..."

# --------------------------------------------------------------------------
# PERMISOS DEL VOLUMEN
# --------------------------------------------------------------------------
# Railway monta los volumenes con owner root. Como corremos nativamente como
# mssql (UID 10001) para preservar PR_SET_DUMPABLE, usamos el sudo acotado
# del Dockerfile para corregir el owner en runtime.
echo "Configurando permisos del volumen..."
sudo /usr/bin/mkdir -p /var/opt/mssql/data /var/opt/mssql/log/mssql-conf \
                       /var/opt/mssql/backup /var/opt/mssql/secrets /log /.system
sudo /usr/bin/chown -R 10001:0 /var/opt/mssql /.system /log &> /dev/null
sudo /usr/bin/chmod -R 770 /var/opt/mssql /.system /log &> /dev/null

# --------------------------------------------------------------------------
# MITIGACION DEL CRASH DE TOPOLOGIA DE CPU
# --------------------------------------------------------------------------
# Ver el bloque largo en el Dockerfile. Resumen: SQLPAL aborta si el numero
# de procesadores visibles no divide limpio en la topologia detectada.
# Fijamos la afinidad a una potencia de dos, que siempre divide limpio.
#
# Railway no expone --cpuset-cpus, pero taskset hace lo mismo desde dentro
# del contenedor: SQLPAL lee la mascara de afinidad del proceso.
calcular_cpus_seguras() {
    local disponibles
    disponibles="$(nproc 2>/dev/null || echo 1)"

    # Override manual: si sabes lo que haces, manda tu numero.
    if [ -n "${MSSQL_CPU_COUNT:-}" ] && [ "${MSSQL_CPU_COUNT}" -gt 0 ] 2>/dev/null; then
        echo "${MSSQL_CPU_COUNT}"
        return
    fi

    local techo="${MSSQL_MAX_CPUS:-4}"
    local n=1
    while [ $((n * 2)) -le "$disponibles" ] && [ $((n * 2)) -le "$techo" ]; do
        n=$((n * 2))
    done
    echo "$n"
}

CPUS_VISIBLES="$(nproc 2>/dev/null || echo 1)"
CPUS_SEGURAS="$(calcular_cpus_seguras)"
ULTIMA_CPU=$((CPUS_SEGURAS - 1))

echo "CPU: el nodo expone ${CPUS_VISIBLES} procesadores; fijando afinidad a ${CPUS_SEGURAS} (0-${ULTIMA_CPU})."
if [ "$CPUS_VISIBLES" != "$CPUS_SEGURAS" ]; then
    echo "CPU: esto evita el crash de SQLPAL (microsoft/mssql-docker#954)."
    echo "CPU: ajustable con MSSQL_MAX_CPUS o MSSQL_CPU_COUNT."
fi

if command -v taskset >/dev/null 2>&1; then
    LANZADOR=(taskset -c "0-${ULTIMA_CPU}")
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
# recovery todos los dias, y al fondo de una recovery fallida espera la
# reparacion destructiva.
#
# SHUTDOWN a secas hace checkpoint y deja el proximo arranque limpio. Solo
# si tarda demasiado (Railway manda SIGKILL tras su periodo de gracia)
# caemos al modo sucio, que es peor pero mejor que un SIGKILL a medias.
apagado_limpio() {
    echo "Recibida SIGTERM. Apagando SQL Server..."
    local espera="${MSSQL_SHUTDOWN_TIMEOUT:-20}"

    if [ -n "${MSSQL_SA_PASSWORD:-}" ]; then
        echo "Intentando apagado limpio (checkpoint + shutdown, max ${espera}s)..."
        if timeout "$espera" /opt/mssql-tools18/bin/sqlcmd \
              -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -Q "SHUTDOWN"; then
            echo "Apagado limpio completado. El proximo arranque no necesita recovery."
        else
            echo "El apagado limpio excedio ${espera}s. Forzando WITH NOWAIT."
            echo "El proximo arranque hara crash recovery."
            /opt/mssql-tools18/bin/sqlcmd \
                -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C \
                -Q "SHUTDOWN WITH NOWAIT" 2>&1 || true
        fi
    else
        kill -s TERM "$pid" 2>/dev/null
    fi

    wait "$pid"
    exit 0
}
trap apagado_limpio SIGINT SIGTERM

# --------------------------------------------------------------------------
# CONFIGURACION DE I/O
# --------------------------------------------------------------------------
# Critico en Railway. Su almacenamiento no ofrece la semantica de O_DIRECT
# y fsync que SQL Server espera; sin estos ajustes el motor puede caer en
# rutas de I/O sincrono y colapsar.
#
# La plantilla de SQL Server 2022 evitaba esto anclandose a Ubuntu 20.04
# (sqlpal package4). Para 2025 NO existe imagen 20.04, asi que estos
# ajustes son la unica defensa. Si ves corrupcion o caidas de I/O, este
# bloque es el primer sospechoso.
cat <<'EOF' > /var/opt/mssql/mssql.conf
[filelocation]
defaultdatadir = /var/opt/mssql/data
defaultlogdir = /var/opt/mssql/log
errorlogfile = /var/opt/mssql/log/errorlog
defaultbackupdir = /var/opt/mssql/backup
defaultdumpdir = /var/opt/mssql/log

[control]
writethrough = 1
alternateosync = 1

[errorlog]
severitylevel = 3

[traceflag]
traceflag0 = 3979
traceflag1 = 1800
traceflag2 = 3226
traceflag3 = 1706
traceflag4 = 2505
traceflag5 = 3023
traceflag6 = 3656
EOF

# 3979 I/O - 1800 alineacion de sector 4K - 3226 silencia backups
# 1706 Agente - 2505 avisos de BD - 3023 backup/restore - 3656 info del Agente
export MSSQL_TRACE_FLAGS="3979,1800,3226,1706,2505,3023,3656"

# --------------------------------------------------------------------------
# ARRANQUE DEL MOTOR
# --------------------------------------------------------------------------
echo "Iniciando SQL Server..."
"${LANZADOR[@]}" /opt/mssql/bin/sqlservr &
pid=$!

# Esperar a que acepte conexiones. 2025 tarda mas que 2022 en frio.
LISTO=0
for i in {1..90}; do
    if /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "${MSSQL_SA_PASSWORD}" \
          -Q "SELECT 1" -C -t 1 &> /dev/null; then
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
    # AUTO-REPARACION EN DOS NIVELES
    # ----------------------------------------------------------------------
    # Siempre corre la escalera NO destructiva, con la salida visible en los
    # logs. La destructiva vive en otro archivo y solo se invoca si tu la
    # autorizas: nunca por defecto.
    echo "Ejecutando auto-reparacion no destructiva..."
    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost -U sa -P "${MSSQL_SA_PASSWORD}" -C \
        -i /usr/local/bin/auto_repair.sql 2>&1

    if [ "${MSSQL_ALLOW_DATA_LOSS_REPAIR:-}" == "true" ] || [ "${MSSQL_ALLOW_DATA_LOSS_REPAIR:-}" == "1" ]; then
        echo "AVISO: MSSQL_ALLOW_DATA_LOSS_REPAIR esta activa: se permite reparacion DESTRUCTIVA."
        echo "AVISO: apagala en cuanto termines."
        /opt/mssql-tools18/bin/sqlcmd \
            -S localhost -U sa -P "${MSSQL_SA_PASSWORD}" -C \
            -i /usr/local/bin/auto_repair_dataloss.sql 2>&1
    fi

    echo "Motor de base de datos listo."
else
    echo "AVISO: SQL Server no respondio en 90 s. Revisa el log de arriba."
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
