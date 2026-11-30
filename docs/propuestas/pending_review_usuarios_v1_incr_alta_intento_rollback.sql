-- Rollback de la concesión atómica de intentos (PROPUESTA). Elimina las 2 funciones y las columnas `intento_en` e `intento_id` (sólo timestamps de control). No toca nada más.
-- Antes de aplicarlo hay que desactivar `usarLease` en admin-users (si no, la recuperación de altas fallaría por falta de la función).
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NULL THEN RAISE EXCEPTION 'Rollback: la concesión de intentos no está aplicada'; END IF; END $$;
DROP FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid);
DROP FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer);
ALTER TABLE public.cardiolink_usuarios_altas_v1 DROP COLUMN intento_id;
ALTER TABLE public.cardiolink_usuarios_altas_v1 DROP COLUMN intento_en;
COMMIT;
