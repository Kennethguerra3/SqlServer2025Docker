# ==========================================================================
# SQL SERVER 2025 PARA RAILWAY
# ==========================================================================
# Derivado de la plantilla de SQL Server 2022, con dos diferencias criticas
# que vienen explicadas donde corresponde:
#
#   1. NO existe imagen de 2025 sobre Ubuntu 20.04. La plantilla de 2022 se
#      anclaba a 20.04 para esquivar el bug de I/O sincrono de sqlpal
#      package6. Aqui no hay esa salida: dependemos de la configuracion
#      de I/O para discos sin FUA (ver mssql.conf en el entrypoint).
#
#   2. SQL Server 2025 tiene un crash de arranque CONFIRMADO Y ABIERTO
#      (microsoft/mssql-docker#951) cuando el contenedor ve un numero de
#      CPUs que no divide limpio en la topologia detectada. Ver el bloque
#      de MITIGACION mas abajo.
# ==========================================================================

# --------------------------------------------------------------------------
# 1. IMAGEN BASE
# --------------------------------------------------------------------------
# Se ancla a un CU concreto sobre Ubuntu 24.04 y NO a 2025-latest:
# 2025-latest se mueve solo; un dia despliegas y el motor cambio.
# Para actualizar, cambia el CU aqui y en el LABEL, y prueba antes de publicar.
#
# El bug de topologia de CPU (microsoft/mssql-docker#951, abierto; el #954
# se cerro como duplicado) se reporto en RTM, CU1 y CU2. La mitigacion con
# taskset sigue activa en cualquier CU.
FROM mcr.microsoft.com/mssql/server:2025-CU11-ubuntu-24.04

LABEL maintainer="kenneth" \
      version="2025-CU11" \
      base-os="ubuntu-24.04" \
      description="SQL Server 2025 optimizado para Railway"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# --------------------------------------------------------------------------
# 2. DEPENDENCIAS
# --------------------------------------------------------------------------
USER root

# Para actualizar rclone: cambia la version y copia su linea de
# https://downloads.rclone.org/v<version>/SHA256SUMS
ARG RCLONE_VERSION=1.76.1
ARG RCLONE_SHA256=76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31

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
    # Version fija y verificada con su SHA256 oficial: 'rclone-current'
    # cambiaba solo y no se comprobaba lo descargado.
    # Se configura por variables RCLONE_CONFIG_R2_*, asi que la imagen
    # no contiene ningun secreto.
    curl -fsSL "https://downloads.rclone.org/v${RCLONE_VERSION}/rclone-v${RCLONE_VERSION}-linux-amd64.zip" -o /tmp/rclone.zip && \
    echo "${RCLONE_SHA256}  /tmp/rclone.zip" | sha256sum -c - && \
    unzip -j /tmp/rclone.zip '*/rclone' -d /usr/local/bin/ && \
    chmod +x /usr/local/bin/rclone && \
    rm -f /tmp/rclone.zip && \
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
    MSSQL_BACKUP_DIR="/var/opt/mssql/backup"

# Core dumps: se desactivan en mssql.conf (coredump.disablecoredump), que
# escribe el entrypoint. MSSQL_ENABLE_COREDUMP y MSSQL_DUMP_ON_ERROR no son
# variables de SQL Server y no tenian efecto.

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

# --------------------------------------------------------------------------
# MITIGACION DEL CRASH DE TOPOLOGIA DE CPU
# --------------------------------------------------------------------------
# microsoft/mssql-docker#951 (el #954 es duplicado): SQLPAL afirma que
#     sockets * nucleos_por_socket == total_procesadores
# y si el contenedor ve un numero que no divide limpio (ej. 45), SQL Server
# aborta ANTES de escuchar, con:
#     ASSERT: Expression=(result * DrtlGetProcessorCoreCount() == DrtlGetProcessorCount())
#     File=...\SQLPal\common\dk\sos\src\sosnumap.cpp Line=208
#
# Reportado en RTM, CU1 y CU2; el issue sigue abierto. SQL Server 2022 no lo tiene.
#
# El workaround oficial es --cpuset-cpus, que Railway NO expone: su
# limitOverride pone una cuota de CPU, no una mascara de afinidad, asi que
# el contenedor sigue viendo todos los procesadores del nodo.
#
# Solucion desde dentro: el entrypoint usa 'taskset' para fijar la afinidad
# del proceso a una potencia de dos antes de lanzar sqlservr, tomando las
# primeras CPUs de la mascara que el contenedor tiene permitida. SQLPAL lee
# la mascara de afinidad, asi que ve un numero que siempre divide limpio.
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
COPY scripts/fix_volume_perms.sh        /usr/local/sbin/fix_volume_perms.sh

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
                /usr/local/bin/backup_to_r2.sh \
    # sudo acotado de verdad: mssql solo puede ejecutar, como root y SIN
    # argumentos (el "" final), un script fijo que es de root y que mssql
    # no puede modificar. Antes se permitia chown/chmod con cualquier
    # argumento, lo que equivalia a dar root ('sudo chmod u+s /bin/bash').
    && chown root:root /usr/local/sbin/fix_volume_perms.sh \
    && chmod 0755 /usr/local/sbin/fix_volume_perms.sh \
    && echo 'mssql ALL=(root) NOPASSWD: /usr/local/sbin/fix_volume_perms.sh ""' > /etc/sudoers.d/mssql \
    && chmod 0440 /etc/sudoers.d/mssql \
    && visudo -cf /etc/sudoers.d/mssql

# --------------------------------------------------------------------------
# 5. HEALTHCHECK
# --------------------------------------------------------------------------
# start-period generoso: el arranque en frio de Railway con volumen tarda.
# -C acepta el certificado autofirmado, requerido por mssql-tools18.
# La contraseña va por SQLCMDPASSWORD y no con -P, para que no salga en 'ps'.
HEALTHCHECK --interval=30s --timeout=10s --start-period=90s --retries=3 \
    CMD SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -Q "SELECT 1" -C -l 5 < /dev/null > /dev/null 2>&1 || exit 1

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
