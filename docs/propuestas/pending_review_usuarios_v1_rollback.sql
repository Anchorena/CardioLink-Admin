-- CardioLink · Gestión de usuarios V1 · Bloque 1 · ROLLBACK
-- Elimina TODO lo que agregó pending_review_usuarios_v1.sql (trigger de auditoría, funciones y las 3 tablas). No toca cardiolink_user_roles (salvo quitar el trigger de auditoría), las asociaciones, la configuración legacy ni Auth.
-- ATENCIÓN: borra la auditoría (cardiolink_usuarios_eventos_v1) y las banderas de contraseña temporal. Por eso se NIEGA si hay datos, salvo confirmación explícita:
--     SET LOCAL cardiolink.rollback_confirmado = 'si';   (inmediatamente después de BEGIN; en la misma transacción)
-- Cuentas creadas por el módulo que sigan "pendientes de cambio de contraseña" quedarían con active=false y sin forma de activarse desde la aplicación: revisarlas ANTES (checks) y resolverlas (activar por SQL o dejar que cambien la contraseña).
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';
DO $$
DECLARE v_pend int := 0; v_ev int := 0; v_alt int := 0; v_cred int := 0;
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL OR to_regclass('public.cardiolink_usuarios_credenciales_v1') IS NULL OR to_regclass('public.cardiolink_usuarios_altas_v1') IS NULL THEN
    RAISE EXCEPTION 'El Bloque 1 no está aplicado (o lo está parcialmente): nada que revertir con este script'; END IF;
  IF coalesce(current_setting('cardiolink.rollback_confirmado', true), '') <> 'si' THEN
    SELECT count(*) INTO v_ev FROM public.cardiolink_usuarios_eventos_v1;
    SELECT count(*) INTO v_cred FROM public.cardiolink_usuarios_credenciales_v1;
    SELECT count(*) INTO v_alt FROM public.cardiolink_usuarios_altas_v1;
    SELECT count(*) INTO v_pend FROM public.cardiolink_usuarios_credenciales_v1 WHERE debe_cambiar;
    IF v_ev + v_cred + v_alt > 0 THEN
      RAISE EXCEPTION 'Rollback abortado: hay % eventos de auditoría, % credenciales (% pendientes de cambio de contraseña) y % altas. Para eliminarlos: SET LOCAL cardiolink.rollback_confirmado = ''si'' tras el BEGIN.', v_ev, v_cred, v_pend, v_alt; END IF;
  END IF;
END $$;

DROP TRIGGER cardiolink_usuarios_auditar_roles_v1 ON public.cardiolink_user_roles;
DROP TABLE public.cardiolink_usuarios_credenciales_v1;
DROP TABLE public.cardiolink_usuarios_altas_v1;
DROP TABLE public.cardiolink_usuarios_eventos_v1;
DO $$
DECLARE f text;
BEGIN
  FOR f IN SELECT format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
            AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    EXECUTE format('DROP FUNCTION %s', f);
  END LOOP;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'cardiolink\_usuarios\_%' ESCAPE '\')
     OR EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')) THEN
    RAISE EXCEPTION 'Postcondición: quedaron objetos del Bloque 1'; END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_user_roles'::regclass AND NOT tgisinternal) <> 1 THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles debe volver a tener sólo su trigger de sellado'; END IF;
END $$;
COMMIT;
