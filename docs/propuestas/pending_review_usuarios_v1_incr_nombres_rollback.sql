-- Rollback del incremental de nombres (PROPUESTA). Elimina las 2 funciones, el CHECK y las columnas `nombre` y `apellido` de cardiolink_user_roles. No toca roles, permisos ni asociaciones.
-- Pierde los nombres cargados (sólo datos para mostrar; el historial de 'cambio_nombre' queda en la auditoría append-only, que NO se modifica).
-- 'cambio_nombre' permanece permitido en el CHECK de la auditoría a propósito: restaurar el CHECK original fallaría si ya existen eventos de ese tipo (la tabla es append-only). Es inocuo.
-- Antes de aplicarlo hay que volver a admin-users v7 (si no, "editar_nombre" y los nombres en el alta fallarían por falta de la función).
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NULL THEN RAISE EXCEPTION 'Rollback: el incremental de nombres no está aplicado'; END IF; END $$;
DROP FUNCTION public.cardiolink_usuarios_nombres_v1();
DROP FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer);
ALTER TABLE public.cardiolink_user_roles DROP CONSTRAINT cardiolink_user_roles_nombre_ck;
ALTER TABLE public.cardiolink_user_roles DROP COLUMN apellido;
ALTER TABLE public.cardiolink_user_roles DROP COLUMN nombre;
COMMIT;
