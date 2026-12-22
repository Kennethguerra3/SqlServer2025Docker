-- ==========================================================
-- AUTO-REPARACION NO DESTRUCTIVA
-- ==========================================================
-- Corre en CADA arranque. Por diseño no borra datos:
--   1. SET ONLINE: reintenta abrir la base.
--   2. Si no abre: EMERGENCY, que la deja legible (solo lectura,
--      solo sysadmin) sin modificar una sola pagina.
--   3. CHECKDB de diagnostico (solo lectura): dice que nivel de
--      reparacion haria falta.
--
-- No intenta REPAIR_REBUILD: SQL Server no lo permite en EMERGENCY
-- (error 7901), y una base SUSPECT o RECOVERY_PENDING no se abre de
-- otro modo. Para ellas la unica reparacion es REPAIR_ALLOW_DATA_LOSS,
-- que solo corre si MSSQL_ALLOW_DATA_LOSS_REPAIR=true (ver el
-- entrypoint y auto_repair_dataloss.sql). Nunca por defecto.
--
-- Una base en EMERGENCY no se queda asi para siempre: en el siguiente
-- arranque el paso 1 vuelve a intentar SET ONLINE, que la recupera si
-- la causa (por ejemplo, el volumen) ya se resolvio.
--
-- Los mensajes no llevan prefijo: el entrypoint antepone
-- "[auto_repair]" a cada linea. sqlcmd borra un "[...]" al inicio de
-- un PRINT, asi que ponerlo aqui no serviria.
--
-- NOTA: la configuracion de memoria salio de aqui a proposito.
-- El unico dueño del limite es MSSQL_MEMORY_LIMIT_MB (Dockerfile).
-- Tener dos sitios configurando lo mismo causaba que SQL arrancara
-- apuntando a 8 GB dentro de un contenedor de 5 GB -> OOMKill.
-- ==========================================================
SET NOCOUNT ON;
GO

SET NOCOUNT ON;

PRINT '=== Revision de estado de bases de datos ===';

-- ----------------------------------------------------------
-- Las bases en RECOVERING estan haciendo su recuperacion normal
-- tras un apagado brusco: no estan dañadas. Tocarlas (SET ONLINE,
-- EMERGENCY, CHECKDB) en ese momento las interrumpe. Esperamos
-- hasta 5 minutos a que terminen; las que sigan en RECOVERING se
-- dejan en paz porque no entran en el filtro de abajo.
-- Solo se tocan estados que SQL Server no resuelve solo:
-- SUSPECT, RECOVERY_PENDING y EMERGENCY. OFFLINE y RESTORING
-- suelen ser intencionales y tampoco se tocan.
-- (Mismo criterio que la plantilla 2022, commit 3c26e58.)
-- ----------------------------------------------------------
DECLARE @EsperaSeg INT = 0;
WHILE EXISTS (SELECT 1 FROM sys.databases
              WHERE database_id > 4 AND state_desc = 'RECOVERING')
      AND @EsperaSeg < 300
BEGIN
    IF @EsperaSeg % 30 = 0
        PRINT 'Esperando a que terminen las bases en RECOVERING...';
    WAITFOR DELAY '00:00:05';
    SET @EsperaSeg += 5;
END
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id > 4 AND state_desc = 'RECOVERING')
    PRINT 'Aun hay bases en RECOVERING tras 5 min. No se tocan.';

DECLARE @Bad INT = (
    SELECT COUNT(*) FROM sys.databases
    WHERE state_desc IN ('SUSPECT', 'RECOVERY_PENDING', 'EMERGENCY') AND database_id > 4
);

IF @Bad = 0
BEGIN
    PRINT 'Ninguna base de usuario dañada. Nada que hacer.';
END
ELSE
BEGIN
    PRINT 'ATENCION: ' + CAST(@Bad AS NVARCHAR(10))
        + ' base(s) dañada(s) (SUSPECT, RECOVERY_PENDING o EMERGENCY). Iniciando escalera no destructiva.';

    DECLARE @Db SYSNAME, @State NVARCHAR(60), @Ahora NVARCHAR(60), @SQL NVARCHAR(MAX),
            @Intento INT, @Error NVARCHAR(4000);

    DECLARE BadDbCursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT name, state_desc
        FROM sys.databases
        WHERE state_desc IN ('SUSPECT', 'RECOVERY_PENDING', 'EMERGENCY') AND database_id > 4;

    OPEN BadDbCursor;
    FETCH NEXT FROM BadDbCursor INTO @Db, @State;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        PRINT '--- ' + @Db + ' (estado: ' + @State + ') ---';

        -- ------------------------------------------------------
        -- PELDAÑO 1: intentar ONLINE directo.
        -- Cubre el caso mas comun en Railway: el volumen monto tarde
        -- o con permisos incorrectos y SQL no pudo abrir los archivos.
        -- No hay corrupcion real; solo hay que reintentar.
        -- ------------------------------------------------------
        BEGIN TRY
            SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET ONLINE;';
            EXEC sp_executesql @SQL;
        END TRY
        BEGIN CATCH
            PRINT @Db + ': SET ONLINE fallo -> ' + ERROR_MESSAGE();
        END CATCH

        SELECT @Ahora = state_desc FROM sys.databases WHERE name = @Db;

        IF @Ahora = N'ONLINE'
        BEGIN
            PRINT @Db + ': recuperada con SET ONLINE. Sin perdida de datos.';
        END
        ELSE
        BEGIN
            -- --------------------------------------------------
            -- PELDAÑO 2: EMERGENCY, con reintentos.
            -- Justo despues de un intento fallido de abrir la base
            -- (el arranque, el SET ONLINE de arriba) SQL Server
            -- rechaza por un instante los ALTER DATABASE sobre ella
            -- (error 5011). Probado con 2025-CU11: el intento
            -- siguiente, 1-2 s despues, funciona. Se reintenta 30 s.
            -- --------------------------------------------------
            SET @Intento = 0;
            SET @Error = NULL;
            WHILE @Intento < 15 AND @Ahora <> N'EMERGENCY'
            BEGIN
                SET @Intento += 1;
                BEGIN TRY
                    SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET EMERGENCY;';
                    EXEC sp_executesql @SQL;
                END TRY
                BEGIN CATCH
                    SET @Error = ERROR_MESSAGE();
                    WAITFOR DELAY '00:00:02';
                END CATCH
                SELECT @Ahora = state_desc FROM sys.databases WHERE name = @Db;
            END

            IF @Ahora = N'EMERGENCY'
            BEGIN
                -- ----------------------------------------------
                -- PELDAÑO 3: CHECKDB de diagnostico, solo lectura.
                -- En EMERGENCY si puede abrir la base. No cambia
                -- nada; dice si hay corrupcion y de que nivel.
                -- ----------------------------------------------
                PRINT @Db + ': en EMERGENCY. Ejecutando CHECKDB de diagnostico (solo lectura)...';
                BEGIN TRY
                    SET @SQL = N'DBCC CHECKDB (' + QUOTENAME(@Db) + N') WITH NO_INFOMSGS;';
                    EXEC sp_executesql @SQL;
                END TRY
                BEGIN CATCH
                    PRINT @Db + ': CHECKDB no pudo terminar -> ' + ERROR_MESSAGE();
                END CATCH
                -- Dentro de TRY, CHECKDB solo deja ver su resumen: los Msg
                -- 89xx con el detalle por pagina no llegan al log
                -- (comprobado en 2025-CU11 con una pagina corrompida).
                PRINT @Db + ': fin del diagnostico. Si CHECKDB encontro errores, arriba va su resumen con el nivel minimo de reparacion;'
                    + ' si no aparece nada, los archivos de datos estan bien y el problema esta en otra parte (por ejemplo, el log).';
                PRINT @Db + ': el detalle por pagina no sale aqui. Para verlo: DBCC CHECKDB (' + QUOTENAME(@Db) + N') WITH NO_INFOMSGS;';
            END
            ELSE
                PRINT @Db + ': no se pudo poner en EMERGENCY tras ' + CAST(@Intento AS NVARCHAR(10))
                    + ' intentos -> ' + ISNULL(@Error, N'sin detalle');

            PRINT '!!! ' + @Db + ' SIGUE DAÑADA (estado: ' + ISNULL(@Ahora, N'?') + ').';
            PRINT '!!! En EMERGENCY se puede leer (solo sysadmin) para copiar lo que se pueda.';
            PRINT '!!! Lo mas seguro es restaurar el ultimo backup bueno.';
            PRINT '!!! La otra salida es REPAIR_ALLOW_DATA_LOSS, que BORRA datos y no corre sola.';
            PRINT '!!! Para autorizarla: MSSQL_ALLOW_DATA_LOSS_REPAIR=true y redesplegar.';
        END

        FETCH NEXT FROM BadDbCursor INTO @Db, @State;
    END

    CLOSE BadDbCursor;
    DEALLOCATE BadDbCursor;
END

-- ----------------------------------------------------------
-- Avisos de estados que la escalera no toca, para que no pasen
-- inadvertidos. Una base OFFLINE suele estarlo a proposito, pero
-- tambien puede venir de una reparacion destructiva cortada a
-- mitad de la copia. Una en SINGLE_USER, de un repair cortado.
-- ----------------------------------------------------------
DECLARE @Aviso NVARCHAR(MAX);

SELECT @Aviso = STRING_AGG(CONVERT(NVARCHAR(MAX), QUOTENAME(name)), N', ')
FROM sys.databases WHERE database_id > 4 AND state_desc = 'OFFLINE';
IF @Aviso IS NOT NULL
BEGIN
    PRINT 'Aviso: base(s) OFFLINE: ' + @Aviso + '. No se tocan (suele ser a proposito).';
    PRINT 'Aviso: si no lo es: ALTER DATABASE <base> SET ONLINE, y si no abre, SET EMERGENCY.';
END

SET @Aviso = NULL;
SELECT @Aviso = STRING_AGG(CONVERT(NVARCHAR(MAX), QUOTENAME(name)), N', ')
FROM sys.databases WHERE database_id > 4 AND user_access_desc = 'SINGLE_USER';
IF @Aviso IS NOT NULL
    PRINT 'Aviso: base(s) en SINGLE_USER: ' + @Aviso
        + '. Si quedo asi por una reparacion cortada: ALTER DATABASE <base> SET MULTI_USER.';

PRINT '=== Revision terminada ===';
GO
