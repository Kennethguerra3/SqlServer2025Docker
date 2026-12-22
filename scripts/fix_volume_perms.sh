#!/bin/bash
# ==========================================================================
# PERMISOS DEL VOLUMEN (se ejecuta como root via sudo)
# ==========================================================================
# Railway monta el volumen con owner root y SQL Server corre como mssql
# (UID 10001). Este script deja la estructura con el owner correcto.
#
# Por que un script fijo y no 'sudo chown' / 'sudo chmod' sueltos:
# permitir chown o chmod con cualquier argumento equivale a dar root
# (basta 'sudo chmod u+s /bin/bash'). sudoers solo autoriza ESTE archivo,
# sin argumentos, y el archivo es de root y no se puede modificar como
# mssql. Las rutas estan fijas aqui dentro.
#
# chown -R y chmod -R no siguen enlaces simbolicos al recorrer carpetas,
# asi que un enlace plantado dentro del volumen no redirige el cambio.
# ==========================================================================
set -u

mkdir -p /var/opt/mssql/data \
         /var/opt/mssql/log/mssql-conf \
         /var/opt/mssql/backup \
         /var/opt/mssql/secrets \
         /log \
         /.system

chown -R 10001:0 /var/opt/mssql /.system /log
chmod -R 770 /var/opt/mssql /.system /log
