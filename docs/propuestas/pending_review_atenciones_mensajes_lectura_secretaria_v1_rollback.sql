-- Rollback del aislamiento de lectura de mensajes para secretaría (PROPUESTA). Quita la política restrictiva y las 2 funciones; no toca datos ni otras políticas.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'public.cardiolink_atenciones'::regclass AND polname = 'cardiolink_atenciones_mensajes_lectura_v1') THEN RAISE EXCEPTION 'Rollback: el aislamiento de lectura no está aplicado'; END IF; END $$;
DROP POLICY cardiolink_atenciones_mensajes_lectura_v1 ON public.cardiolink_atenciones;
DROP FUNCTION public.cardiolink_mensaje_visible_secretaria_v1(jsonb, text, text, uuid);
DROP FUNCTION public.cardiolink_login_propio_v1();
COMMIT;
