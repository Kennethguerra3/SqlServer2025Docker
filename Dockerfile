# ==========================================================================
# SQL SERVER 2025 PARA RAILWAY
# ==========================================================================
# Derivado de la plantilla de SQL Server 2022, con dos diferencias criticas
# que vienen explicadas donde corresponde:
#
#   1. NO existe imagen de 2025 sobre Ubuntu 20.04. La plantilla de 2022 se
#      anclaba a 20.04 para esquivar el bug de I/O sincrono de sqlpal
#      package6. Aqui no hay esa salida: dependemos de writethrough,
#      alternateosync y los traceflags de I/O.
#
#   2. SQL Server 2025 tiene un crash de arranque CONFIRMADO Y ABIERTO
#      cuando el contenedor ve un numero de CPUs que no divide limpio en la
#      topologia detectada. Ver el bloque de ARRANQUE mas abajo.
# ==========================================================================

# --------------------------------------------------------------------------
# 1. IMAGEN BASE
# --------------------------------------------------------------------------
# Se ancla a CU4 sobre Ubuntu 24.04 y NO a 2025-latest, por dos razones:
#   - 2025-latest se mueve solo; un dia despliegas y el motor cambio.
#   - El issue microsoft/mssql-docker#954 confirma que RTM, CU1 y CU2
#     crashean por el bug de topologia de CPU. CU4 es la mas reciente y
#     puede traerlo corregido, pero la mitigacion sigue activa por si acaso.
FROM mcr.microsoft.com/mssql/server:2025-CU4-ubuntu-24.04

LABEL maintainer="kenneth" \
      version="2025-CU4" \
      base-os="ubuntu-24.04" \
      description="SQL Server 2025 optimizado para Railway"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# --------------------------------------------------------------------------
# 2. DEPENDENCIAS
# --------------------------------------------------------------------------
USER root

RUN apt-get update && \
    # util-linux trae 'taskset', que es el corazon de la mitigacion del
    # crash de CPU. Sin el, esta imagen puede no arrancar en Railway.
    apt-get install -y sudo curl unzip util-linux && \
    # El bundle de CAs de la imagen queda congelado en la fecha del tag.
    # Uno viejo hace fallar los handshakes TLS hacia servicios externos y
    # SQL Server lo reporta como un opaco "error de sistema operativo 1359".
    apt-get install -y --reinstall ca-certificates && \
    update-ca-certificates && \
    # rclone: sube los backups a Cloudflare R2. Binario estatico.
    # Se configura por variables RCLONE_CONFIG_R2_*, asi que la imagen
    # no contiene ningun secreto.
    curl -fsSL https://downloads.rclone.org/rclone-current-linux-amd64.zip -o /tmp/rclone.zip && \
    unzip -j /tmp/rclone.zip '*/rclone' -d /usr/local/bin/ && \
    chmod +x /usr/local/bin/rclone && \
    rm -f /tmp/rclone.zip && \
    # sudo acotado: solo lo necesario para arreglar permisos del volumen
    # en runtime sin perder el flag PR_SET_DUMPABLE del kernel.
    if [ ! -f /etc/sudoers.d/mssql ]; then \
        echo "mssql ALL=(root) NOPASSWD: /usr/bin/mkdir, /usr/bin/chown, /usr/bin/chmod" > /etc/sudoers.d/mssql; \
        chmod 0440 /etc/sudoers.d/mssql; \
    fi && \
    rm -rf /var/lib/apt/lists/*

# --------------------------------------------------------------------------
# 3. CONFIGURACION DEL MOTOR
# --------------------------------------------------------------------------
ENV ACCEPT_EULA=Y \
    MSSQL_PID=Developer \
    TZ=America/Lima \
    MSSQL_LCID=3082 \
    MSSQL_COLLATION=Modern_Spanish_CI_AS \
    MSSQL_AGENT_ENABLED=true

# Rutas explicitas: evita que SQL Server intente escribir en / (ej: /log)
ENV MSSQL_DATA_DIR="/var/opt/mssql/data" \
    MSSQL_LOG_DIR="/var/opt/mssql/log" \
    MSSQL_BACKUP_DIR="/var/opt/mssql/backup" \
    MSSQL_SECRETS_DIR="/var/opt/mssql/secrets"

# Sin core dumps: un crash con dumps activos llena el volumen en minutos.
ENV MSSQL_ENABLE_COREDUMP=0 \
    MSSQL_DUMP_ON_ERROR=0

# --------------------------------------------------------------------------
# LIMITE DE MEMORIA — FUENTE UNICA DE VERDAD
# --------------------------------------------------------------------------
# Este es el UNICO lugar donde se configura la memoria. No la fijes tambien
# por sp_configure: con dos fuentes de verdad, SQL arranca apuntando a un
# valor y lo cambia despues, dejando una ventana en la que puede pedir mas
# RAM de la que el contenedor tiene y ser matado por OOM.
#
# Regla: ~70% de la RAM del contenedor. 3500 asume un contenedor de 5 GB.
# Si tu plan de Railway da menos, BAJALO o el contenedor no arranca.
ENV MSSQL_MEMORY_LIMIT_MB=3500

# Keep-alive TCP: evita que Power BI o SSMS pierdan la conexion por inactividad
ENV MSSQL_TCP_KEEPALIVE=30000 \
    MSSQL_TCP_KEEPALIVE_INTERVAL=1000

# --------------------------------------------------------------------------
# MITIGACION DEL CRASH DE TOPOLOGIA DE CPU
# --------------------------------------------------------------------------
# microsoft/mssql-docker#954 y #951: SQLPAL afirma que
#     sockets * nucleos_por_socket == total_procesadores
# y si el contenedor ve un numero que no divide limpio (ej. 45), SQL Server
# aborta ANTES de escuchar, con:
#     ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
#     File=...\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
#
# Confirmado en RTM, CU1 y CU2. SQL Server 2022 no lo tiene.
#
# El workaround oficial es --cpuset-cpus, que Railway NO expone: su
# limitOverride pone una cuota de CPU, no una mascara de afinidad, asi que
# el contenedor sigue viendo todos los procesadores del nodo.
#
# Solucion desde dentro: el entrypoint usa 'taskset' para fijar la afinidad
# del proceso a una potencia de dos antes de lanzar sqlservr. SQLPAL lee la
# mascara de afinidad, asi que ve un numero que siempre divide limpio.
#
# MSSQL_MAX_CPUS  techo de CPUs (se redondea hacia abajo a potencia de dos)
# MSSQL_CPU_COUNT fuerza un numero exacto e ignora la deteccion automatica
ENV MSSQL_MAX_CPUS=4

# --------------------------------------------------------------------------
# 4. SCRIPTS
# --------------------------------------------------------------------------
COPY scripts/entrypoint.sh              /usr/local/bin/entrypoint.sh
COPY scripts/auto_repair.sql            /usr/local/bin/auto_repair.sql
COPY scripts/auto_repair_dataloss.sql   /usr/local/bin/auto_repair_dataloss.sql
COPY scripts/clean_old_logs.sh          /usr/local/bin/clean_old_logs.sh
COPY scripts/backup_to_r2.sh            /usr/local/bin/backup_to_r2.sh

# Railway monta el volumen como root; creamos la estructura y cedemos el
# owner al usuario mssql (UID 10001). /.system lo usa SQL Server internamente
# y da Access Denied si no existe con el owner correcto.
RUN mkdir -p /var/opt/mssql/data \
             /var/opt/mssql/log \
             /var/opt/mssql/secrets \
             /var/opt/mssql/backup \
             /.system \
    && chown -R 10001:0 /var/opt/mssql /.system \
    && chmod -R 775 /var/opt/mssql /.system \
    && chmod +x /usr/local/bin/entrypoint.sh \
                /usr/local/bin/clean_old_logs.sh \
                /usr/local/bin/backup_to_r2.sh

# --------------------------------------------------------------------------
# 5. HEALTHCHECK
# --------------------------------------------------------------------------
# start-period generoso: el arranque en frio de Railway con volumen tarda.
# -C acepta el certificado autofirmado, requerido por mssql-tools18.
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 \
    CMD /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -Q "SELECT 1" -C > /dev/null 2>&1 || exit 1

# --------------------------------------------------------------------------
# 6. ARRANQUE
# --------------------------------------------------------------------------
EXPOSE 1433
STOPSIGNAL SIGTERM

# Arrancamos nativamente como 10001 en lugar de cambiar de UID en runtime
# con gosu: hacerlo elimina el flag PR_SET_DUMPABLE del kernel, y sin el
# SQL Server no puede leer su propio /proc/self/maps, lo que revienta el
# sistema de memoria de SQLOS con dumps constantes.
USER 10001

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
