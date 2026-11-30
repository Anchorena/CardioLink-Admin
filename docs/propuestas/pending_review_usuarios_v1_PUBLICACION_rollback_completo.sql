-- CardioLink · Gestión de usuarios V1 · ROLLBACK COMPLETO en orden inverso (GENERADO: no editar). El rollback del maestro exige antes: SELECT set_config('cardiolink.rollback_confirmado','si',false);

-- ================= ROLLBACK 1 · atenciones_mensajes_lectura_secretaria_v1_rollback =================
-- Rollback del aislamiento de lectura de mensajes para secretaría (PROPUESTA). Quita la política restrictiva y las 2 funciones; no toca datos ni otras políticas.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'public.cardiolink_atenciones'::regclass AND polname = 'cardiolink_atenciones_mensajes_lectura_v1') THEN RAISE EXCEPTION 'Rollback: el aislamiento de lectura no está aplicado'; END IF; END $$;
DROP POLICY cardiolink_atenciones_mensajes_lectura_v1 ON public.cardiolink_atenciones;
DROP FUNCTION public.cardiolink_mensaje_visible_secretaria_v1(jsonb, text, text, uuid);
DROP FUNCTION public.cardiolink_login_propio_v1();
COMMIT;

-- ================= ROLLBACK 2 · atenciones_mensajes_secretaria_v1_rollback =================
-- Rollback de la guarda de mensajes para secretaría (PROPUESTA). Quita el trigger y la función; no toca datos, políticas ni otras funciones.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_atenciones_guard_mensajes_secretaria_v1()') IS NULL THEN RAISE EXCEPTION 'Rollback: la guarda de mensajes no está aplicada'; END IF; END $$;
DROP TRIGGER cardiolink_atenciones_guard_mensajes_secretaria_v1 ON public.cardiolink_atenciones;
DROP FUNCTION public.cardiolink_atenciones_guard_mensajes_secretaria_v1();
COMMIT;

-- ================= ROLLBACK 3 · usuarios_v1_sesiones_PROPUESTA_gancho_rollback =================
-- Rollback del COMPONENTE 2 (gancho db-pre-request de PostgREST) de la seguridad de sesiones (PROPUESTA). INDEPENDIENTE: no toca la tabla, las funciones ni Storage; no borra datos.
-- Es reversible al instante: PostgREST deja de ejecutar la función de control en el próximo `reload config`.
BEGIN;
ALTER ROLE authenticator RESET pgrst.db_pre_request;
NOTIFY pgrst, 'reload config';
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_db_role_setting s JOIN pg_roles r ON r.oid = s.setrole, unnest(s.setconfig) c WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%') THEN
    RAISE EXCEPTION 'Rollback: el gancho sigue configurado'; END IF;
END $$;
COMMIT;

-- ================= ROLLBACK 4 · usuarios_v1_sesiones_PROPUESTA_storage_rollback =================
-- Rollback de la política restrictiva de Storage (PROPUESTA). No toca ninguna otra política ni función.
BEGIN;
DO $$
BEGIN
  IF to_regclass('storage.objects') IS NULL OR NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'storage.objects'::regclass AND polname = 'cardiolink_token_vigente_v1_restrictiva') THEN RAISE EXCEPTION 'Rollback: la política no existe'; END IF;
END $$;
DROP POLICY cardiolink_token_vigente_v1_restrictiva ON storage.objects;
COMMIT;

-- ================= ROLLBACK 5 · usuarios_v1_sesiones_PROPUESTA_rollback =================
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

-- ================= ROLLBACK 6 · usuarios_v1_incr_nombres_rollback =================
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

-- ================= ROLLBACK 7 · usuarios_v1_rollback =================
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

-- ================= ROLLBACK 8 · acl_funciones_anon_v1_rollback =================
-- Rollback exacto del cierre a anon de las 3 funciones (PROPUESTA): devuelve EXECUTE a PUBLIC y anon (el ACL original de Production: =X, postgres, anon, authenticated, service_role). No toca nada más.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE
  v_f text[] := ARRAY['public.cardiolink_es_admin_u_owner()', 'public.cardiolink_es_propio_profesional(text)', 'public.cardiolink_has_communications_access()'];
  v_s text; v_n int := 0; v_oid oid;
BEGIN
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    IF has_function_privilege('anon', v_oid, 'EXECUTE') THEN RAISE EXCEPTION 'Rollback: el cierre a anon no está aplicado en % (estado inesperado)', v_s; END IF;
    v_n := v_n + 1;
  END LOOP;
  IF v_n = 0 THEN RAISE NOTICE 'No existe ninguna de las 3 funciones en esta base; no se hace nada.'; RETURN; END IF;
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC, anon, authenticated, service_role', v_s);
  END LOOP;
END $$;
COMMIT;

-- ================= ROLLBACK 9 · padron_acceso_rol_v1_b_legacy_cierre_total_rollback =================
-- CardioLink · Bloque 0B · ROLLBACK EXACTO del cierre total de las tablas heredadas (PROPUESTA). Devuelve a `anon` y `authenticated` todos los privilegios de tabla y re-crea la política abierta original. No toca datos.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
DO $$
DECLARE
  v_map text[][] := ARRAY[['atenciones', 'Usuarios logueados pueden usar atenciones'], ['medicos', 'Usuarios logueados pueden usar medicos'], ['obras_sociales', 'Usuarios logueados pueden usar obras sociales'],
                          ['pacientes', 'Usuarios logueados pueden usar pacientes'], ['prestaciones', 'Usuarios logueados pueden usar prestaciones']];
  v_auth oid := (SELECT oid FROM pg_roles WHERE rolname = 'authenticated');
  v_oid oid; v_t text; v_old text; i int; n int := 0;
BEGIN
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 0 OR has_table_privilege('authenticated', v_oid, 'SELECT') THEN RAISE EXCEPTION 'Rollback: el cierre total no está aplicado en % (estado inesperado)', v_t; END IF;
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE NOTICE 'PARTE B: no existe ninguna tabla heredada en esta base; no se hace nada.'; RETURN; END IF;
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_old := v_map[i][2]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('GRANT ALL ON TABLE public.%I TO anon, authenticated', v_t);
    EXECUTE format('CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated USING (true) WITH CHECK (true)', v_old, v_t);
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 1 OR NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = v_oid AND polname = v_old AND polpermissive AND polcmd = '*' AND polroles = ARRAY[v_auth]::oid[] AND pg_get_expr(polqual, polrelid) = 'true' AND pg_get_expr(polwithcheck, polrelid) = 'true') THEN
      RAISE EXCEPTION 'Postcondición: no se restauró la política original de %', v_t; END IF;
  END LOOP;
END $$;
COMMIT;
