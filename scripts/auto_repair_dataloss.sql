-- ==========================================================
-- REPARACION DESTRUCTIVA DE UNA BASE - ULTIMO RECURSO
-- ==========================================================
-- Este script BORRA DATOS. Desasigna paginas corruptas para
-- devolver consistencia a la base. Lo que habia en esas paginas
-- se pierde y no se puede recuperar.
--
-- ANTES de autorizarlo, evalua restaurar desde un backup sano.
-- Un backup de ayer casi siempre es mejor que una base "reparada"
-- a la que le faltan filas que nadie sabe cuales eran.
--
-- No se ejecuta solo. Lo invoca el entrypoint (reparar_con_perdida),
-- una vez por base, SOLO si MSSQL_ALLOW_DATA_LOSS_REPAIR=true y SOLO
-- despues de haber copiado en frio y verificado los archivos de la
-- base en /var/opt/mssql/backup/PRE_REPAIR_<id>_<base>_<fecha>/.
-- La copia se hace con archivos y no con BACKUP DATABASE porque
-- SQL Server no permite BACKUP en EMERGENCY (error 3033), y una base
-- dañada no se abre de otro modo.
--
-- Recibe la base por su database_id en la variable de sqlcmd DBID
-- (sqlcmd -v DBID=7). El entrypoint comprueba que sea un numero.
-- Los mensajes no llevan prefijo: el entrypoint antepone "[dataloss]".
-- ==========================================================
SET NOCOUNT ON;

DECLARE @Id INT = $(DBID);
DECLARE @Db SYSNAME = DB_NAME(@Id), @Estado NVARCHAR(60), @SQL NVARCHAR(MAX);

SELECT @Estado = state_desc FROM sys.databases WHERE database_id = @Id;

IF @Db IS NULL OR @Id <= 4
BEGIN
    PRINT 'database_id ' + CAST(@Id AS NVARCHAR(10)) + ' no es una base de usuario. Nada que hacer.';
    RETURN;
END

-- REPAIR_ALLOW_DATA_LOSS sobre una base que no abre necesita EMERGENCY.
-- El entrypoint la deja asi tras la copia; si no lo esta, no se toca.
IF @Estado <> N'EMERGENCY'
BEGIN
    PRINT '!!! ' + @Db + ': esta en ' + @Estado + ', no en EMERGENCY. No se repara.';
    RETURN;
END

BEGIN TRY
    SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET SINGLE_USER WITH ROLLBACK IMMEDIATE;';
    EXEC sp_executesql @SQL;

    PRINT @Db + ': ejecutando REPAIR_ALLOW_DATA_LOSS...';
    SET @SQL = N'DBCC CHECKDB (' + QUOTENAME(@Db) + N', REPAIR_ALLOW_DATA_LOSS) WITH NO_INFOMSGS;';
    EXEC sp_executesql @SQL;

    SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET MULTI_USER;';
    EXEC sp_executesql @SQL;

    SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET ONLINE;';
    EXEC sp_executesql @SQL;
END TRY
BEGIN CATCH
    PRINT @Db + ': la reparacion FALLO -> ' + ERROR_MESSAGE();
    BEGIN TRY
        SET @SQL = N'ALTER DATABASE ' + QUOTENAME(@Db) + N' SET MULTI_USER;';
        EXEC sp_executesql @SQL;
    END TRY
    BEGIN CATCH
        PRINT @Db + ': no se pudo devolver a MULTI_USER.';
    END CATCH
END CATCH

-- El resultado se decide por el estado final, no por los mensajes:
-- el repair avisa (por ejemplo, que rehizo el log) aunque termine bien.
SELECT @Estado = state_desc FROM sys.databases WHERE database_id = @Id;
IF @Estado = N'ONLINE'
BEGIN
    PRINT @Db + ': reparada y ONLINE. REVISA CONTEOS DE FILAS: lo que borro el repair no avisa.';
    PRINT @Db + ': si el log se rehizo, la cadena de backups se rompio: haz un backup completo nuevo.';
    -- ONLINE no garantiza integridad: el repair puede dejar errores que no
    -- supo arreglar. Va sin TRY/CATCH y al final para que el log muestre
    -- todos los mensajes de CHECKDB, no solo el primero.
    PRINT @Db + ': CHECKDB de comprobacion (solo lectura). Si no aparece ningun Msg debajo, la base quedo consistente.';
    SET @SQL = N'DBCC CHECKDB (' + QUOTENAME(@Db) + N') WITH NO_INFOMSGS;';
    EXEC sp_executesql @SQL;
    PRINT @Db + ': CHECKDB de comprobacion terminado.';
END
ELSE
    PRINT '!!! ' + @Db + ': sigue en ' + @Estado + ' tras el intento de reparacion.';
GO
