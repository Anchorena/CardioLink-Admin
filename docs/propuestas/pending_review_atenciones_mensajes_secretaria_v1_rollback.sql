-- Rollback de la guarda de mensajes para secretaría (PROPUESTA). Quita el trigger y la función; no toca datos, políticas ni otras funciones.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_atenciones_guard_mensajes_secretaria_v1()') IS NULL THEN RAISE EXCEPTION 'Rollback: la guarda de mensajes no está aplicada'; END IF; END $$;
DROP TRIGGER cardiolink_atenciones_guard_mensajes_secretaria_v1 ON public.cardiolink_atenciones;
DROP FUNCTION public.cardiolink_atenciones_guard_mensajes_secretaria_v1();
COMMIT;
