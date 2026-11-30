-- Rollback del COMPONENTE 1 (base) de la seguridad de sesiones (PROPUESTA). INDEPENDIENTE: se NIEGA si todavía están activos los componentes que dependen de él
-- (el gancho de PostgREST o la política restrictiva de Storage), que se retiran antes con sus propios rollbacks (_gancho_rollback.sql y _storage_rollback.sql).
-- La tabla sólo contiene fechas de control: si tiene filas, se pide confirmación explícita (SET LOCAL cardiolink.rollback_confirmado = 'si'). No toca datos existentes.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE v_n bigint;
BEGIN
  IF to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NULL THEN RAISE EXCEPTION 'Rollback: la propuesta de sesiones no está aplicada'; END IF;
  IF EXISTS (SELECT 1 FROM pg_db_role_setting s JOIN pg_roles r ON r.oid = s.setrole, unnest(s.setconfig) c WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%') THEN
    RAISE EXCEPTION 'Rollback abortado: el gancho db-pre-request sigue activo; ejecutá antes pending_review_usuarios_v1_sesiones_PROPUESTA_gancho_rollback.sql'; END IF;
  IF to_regclass('storage.objects') IS NOT NULL AND EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = to_regclass('storage.objects') AND polname = 'cardiolink_token_vigente_v1_restrictiva') THEN
    RAISE EXCEPTION 'Rollback abortado: la política restrictiva de Storage sigue aplicada; ejecutá antes pending_review_usuarios_v1_sesiones_PROPUESTA_storage_rollback.sql'; END IF;
  SELECT count(*) INTO v_n FROM public.cardiolink_usuarios_revocaciones_v1;
  IF v_n > 0 AND coalesce(current_setting('cardiolink.rollback_confirmado', true), '') <> 'si' THEN
    RAISE EXCEPTION 'Rollback abortado: hay % revocaciones registradas. Para eliminarlas: SET LOCAL cardiolink.rollback_confirmado = ''si''; y reintentar.', v_n; END IF;
END $$;
DROP TRIGGER cucr1_revocar_alta ON public.cardiolink_usuarios_credenciales_v1;
DROP TRIGGER cucr1_revocar_emision ON public.cardiolink_usuarios_credenciales_v1;
DROP TRIGGER cardiolink_usuarios_revocar_desactivar ON public.cardiolink_user_roles;
DROP FUNCTION public.cardiolink_usuarios_trg_revocar_v1();
DROP FUNCTION public.cardiolink_usuarios_guard_token_v1();
DROP FUNCTION public.cardiolink_usuarios_token_vigente_v1();
DROP FUNCTION public.cardiolink_usuarios_revocar_v1(uuid, text);
DROP TABLE public.cardiolink_usuarios_revocaciones_v1;
COMMIT;
