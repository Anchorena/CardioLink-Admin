-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES (componente 1) · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_sesiones_PROPUESTA_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: una sola transacción que termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa6s_*, filas de sesión de prueba, el componente aplicado).
-- RESULTADO ESPERADO: error final "ENSAYO_SESIONES_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No ejecutar sin autorización.
CREATE TEMP TABLE t_foto AS SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuarios_revocar_v1','cardiolink_usuarios_trg_revocar_v1','cardiolink_usuarios_guard_token_v1','cardiolink_usuarios_token_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') AND relname <> 'cardiolink_usuarios_revocaciones_v1') AS acl,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid::regclass::text LIKE 'public.cardiolink%' AND tgname NOT IN ('cucr1_revocar_alta','cucr1_revocar_emision','cardiolink_usuarios_revocar_desactivar')) AS trg,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa6s\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa6s\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM auth.sessions x WHERE x.user_id NOT IN (SELECT id FROM auth.users WHERE email LIKE 'qa6s\_%' ESCAPE '\')) AS sesiones,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac;
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- ¿El token de (cuenta, sesión) es vigente para el rol authenticated? (claims simulados, rol authenticated)
CREATE FUNCTION pg_temp.vig(uid uuid, sid uuid) RETURNS boolean LANGUAGE plpgsql AS $f$
DECLARE v boolean;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated', 'session_id', sid, 'iat', extract(epoch FROM now())::bigint + 3600)::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated'; v := public.cardiolink_usuarios_token_vigente_v1(); EXECUTE 'RESET ROLE';
  PERFORM set_config('request.jwt.claims', '', true); RETURN v;
END $f$;
CREATE FUNCTION pg_temp.guard(uid uuid, sid uuid) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE st text;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated', 'session_id', sid)::text, true);
  BEGIN EXECUTE 'SET LOCAL ROLE authenticated'; PERFORM public.cardiolink_usuarios_guard_token_v1(); EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN 'ok';
  EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN st; END;
END $f$;
DO $t$
DECLARE a uuid := gen_random_uuid(); m uuid := gen_random_uuid(); n uuid := gen_random_uuid(); sv uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa6s\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa6s_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at, last_sign_in_at) VALUES (a, 'qa6s_adm@cardiolink.local', now(), now()), (m, 'qa6s_sec@cardiolink.local', now(), now()), (n, 'qa6s_nueva@cardiolink.local', now(), NULL);
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (a, 'qa6s_adm@cardiolink.local', 'admin', true), (m, 'qa6s_sec@cardiolink.local', 'secretaria', true), (n, 'qa6s_nueva@cardiolink.local', 'secretaria', true);
  INSERT INTO auth.sessions (id, user_id, created_at, updated_at) VALUES (sv, m, now() - interval '1 hour', now());
  INSERT INTO t_i VALUES ('adm', a::text), ('sec', m::text), ('nueva', n::text), ('vieja', sv::text);
END $t$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE m uuid := (SELECT v FROM t_i WHERE k = 'sec')::uuid; n uuid := (SELECT v FROM t_i WHERE k = 'nueva')::uuid; sv uuid := (SELECT v FROM t_i WHERE k = 'vieja')::uuid; snueva uuid := gen_random_uuid(); scerr uuid := gen_random_uuid(); d timestamptz;
BEGIN
  PERFORM pg_temp.exige(pg_temp.vig(m, sv), 'B1 cuenta sin revocación: su sesión vale');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_revocaciones_v1) = 0, 'B2 aplicar no revocó a nadie');
  UPDATE public.cardiolink_user_roles SET active = false WHERE user_id = m;
  SELECT tokens_desde INTO d FROM public.cardiolink_usuarios_revocaciones_v1 WHERE user_id = m; PERFORM pg_temp.exige(d IS NOT NULL AND d > now(), 'B3 desactivar registra la revocación (' || coalesce(d::text, 'NULL') || ')');
  PERFORM pg_temp.exige(NOT pg_temp.vig(m, sv), 'B4 la sesión anterior (aunque el token tenga iat nuevo) deja de valer');
  PERFORM pg_temp.exige(pg_temp.guard(m, sv) = 'PT401', 'B5 el gancho la rechaza con PT401');
  PERFORM pg_temp.exige(NOT pg_temp.vig(m, scerr), 'B6 una sesión inexistente (cerrada) no vale');
  INSERT INTO auth.sessions (id, user_id, created_at, updated_at) VALUES (snueva, m, d + interval '1 second', now());
  PERFORM pg_temp.exige(pg_temp.vig(m, snueva), 'B7 una sesión creada después del margen vale de inmediato');
  UPDATE public.cardiolink_user_roles SET active = true WHERE user_id = m; PERFORM pg_temp.exige((SELECT tokens_desde FROM public.cardiolink_usuarios_revocaciones_v1 WHERE user_id = m) = d, 'B8 reactivar no mueve la fecha');
  PERFORM pg_temp.exige(NOT pg_temp.vig(m, sv), 'B9 con la cuenta ACTIVA de nuevo, la sesión anterior sigue rechazada');
  PERFORM pg_temp.exige(pg_temp.vig(n, NULL), 'B10 una cuenta sin revocación (nueva, sin ingresos) vale aun sin session_id');
  PERFORM pg_temp.exige(NOT has_function_privilege('authenticated', 'public.cardiolink_usuarios_revocar_v1(uuid,text)', 'EXECUTE') AND NOT has_table_privilege('authenticated', 'public.cardiolink_usuarios_revocaciones_v1', 'SELECT') AND NOT has_table_privilege('service_role', 'public.cardiolink_usuarios_revocaciones_v1', 'INSERT'), 'B11 privilegios mínimos');
END $f$;
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.exige(to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NULL AND to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NULL AND to_regprocedure('public.cardiolink_usuarios_guard_token_v1()') IS NULL, 'R0 tabla y funciones retiradas');
END $f$;
-- ===== APLICAR el componente 1 =====
-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · COMPONENTE 1 (BASE) · VERSIÓN DEFINITIVA PROPUESTA (NO EJECUTAR sin autorización expresa)
-- Impide que un token (JWT) emitido ANTES de un restablecimiento de contraseña o de una desactivación recupere acceso cuando la cuenta vuelve a estar activa, incluso si su sesión ya se cerró
-- o si la sesión anterior se renueva. NO modifica cardiolink_ctx_rol_v1 ni ninguna función, política o tabla existente.
--
-- REGLA (token_vigente_v1): para una cuenta con revocación, un token sirve SÓLO si su sesión (claim session_id) EXISTE en auth.sessions, es de esa cuenta, no venció, y NACIÓ en o después de `tokens_desde`.
--   * Se compara la fecha de CREACIÓN DE LA SESIÓN, no el `iat` del token: la renovación de una sesión anterior genera un token nuevo (iat nuevo) pero la misma sesión, así que NO evita el control.
--   * Una sesión cerrada (fila borrada) o inexistente: token rechazado. Un ingreso nuevo (sesión nueva) pasa de inmediato: la persona legítima vuelve a trabajar sin esperar.
--   * Cuentas SIN revocación: no hacen ninguna otra consulta (una búsqueda por clave primaria en una tabla pequeña).
--   * FALLA CERRADA para el rol de usuarios (authenticated). Tres situaciones distintas:
--       A. Cuenta legítima SIN revocación (o anon/service_role, que este control no gobierna): permitido, sin otra consulta.
--       B. Token revocado o sesión inválida (cerrada, inexistente, vencida, de otra cuenta, anterior a la revocación, sin session_id): DENEGADO.
--       C. Error interno, NULL inesperado, claims ilegibles o ausentes con rol authenticated, sub inválido, o imposibilidad de consultar la revocación: DENEGADO (nunca habilita acceso).
--     Costo asumido: si el propio control falla, los usuarios autenticados reciben 401 hasta retirar el gancho (rollback instantáneo); es preferible a exponer datos clínicos.
-- RELOJ: tokens_desde = segundo entero actual + 2 s (margen para diferencias de reloj entre Auth y la base: una sesión anterior creada hasta ~2 s después de la revocación según el reloj de Auth igual se rechaza).
--   Una sesión nueva creada dentro de ese margen se rechaza hasta el próximo ingreso (nunca horas). El QA 2B mide la diferencia real de reloj (bloque S0 del plan).
-- La cuenta NUEVA (nunca ingresó) NO se revoca: su primera sesión debe valer. Sí se revoca la incorporación con cambio forzado de una cuenta que ya había ingresado.
-- Componentes independientes (cada uno con su rollback): (1) este archivo; (2) gancho de PostgREST (_activar / _gancho_rollback); (3) política de Storage (_storage / _storage_rollback).

DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_credenciales_v1') IS NULL OR to_regprocedure('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)') IS NULL THEN
    RAISE EXCEPTION 'Precondición: falta el Bloque 1 de Gestión de usuarios'; END IF;
  IF to_regclass('auth.sessions') IS NULL THEN RAISE EXCEPTION 'Precondición: falta auth.sessions'; END IF;
  IF to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_guard_token_v1()') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NOT NULL THEN
    RAISE EXCEPTION 'La propuesta de sesiones ya está aplicada (o parcialmente): no se repite'; END IF;
END $$;

-- Fecha desde la cual las SESIONES de cada cuenta valen. Sólo se escribe desde funciones del módulo; los clientes no tienen acceso.
CREATE TABLE public.cardiolink_usuarios_revocaciones_v1 (
  user_id uuid NOT NULL,
  tokens_desde timestamptz NOT NULL,
  motivo text NOT NULL,
  actualizado_en timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cardiolink_usuarios_revocaciones_v1_pkey PRIMARY KEY (user_id),
  CONSTRAINT cardiolink_usuarios_revocaciones_v1_user_fkey FOREIGN KEY (user_id) REFERENCES auth.users (id) ON DELETE CASCADE,
  CONSTRAINT cure1_motivo CHECK (motivo IN ('restablecimiento', 'desactivacion'))
);
ALTER TABLE public.cardiolink_usuarios_revocaciones_v1 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cardiolink_usuarios_revocaciones_v1 FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.cardiolink_usuarios_revocaciones_v1 TO service_role;

-- Revoca: las sesiones anteriores a "ahora + margen" dejan de valer. Nunca retrocede (greatest).
CREATE FUNCTION public.cardiolink_usuarios_revocar_v1(p_user_id uuid, p_motivo text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
  INSERT INTO public.cardiolink_usuarios_revocaciones_v1 (user_id, tokens_desde, motivo)
  VALUES (p_user_id, date_trunc('second', now()) + interval '2 seconds', p_motivo)
  ON CONFLICT (user_id) DO UPDATE SET tokens_desde = greatest(public.cardiolink_usuarios_revocaciones_v1.tokens_desde, excluded.tokens_desde), motivo = excluded.motivo, actualizado_en = now()
$f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_revocar_v1(uuid, text) FROM PUBLIC, anon, authenticated, service_role;

-- Disparadores: todo restablecimiento (nueva emisión; o credencial nueva de una cuenta que YA había ingresado) y toda desactivación (por la función del módulo o por SQL manual) revocan.
CREATE FUNCTION public.cardiolink_usuarios_trg_revocar_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF tg_table_name = 'cardiolink_user_roles' THEN PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'desactivacion');
  ELSIF tg_op = 'INSERT' THEN
    IF EXISTS (SELECT 1 FROM auth.users u WHERE u.id = new.user_id AND u.last_sign_in_at IS NOT NULL) THEN PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'restablecimiento'); END IF;   -- alta nueva: sin ingresos previos, nada que revocar
  ELSE PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'restablecimiento'); END IF;
  RETURN new;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_trg_revocar_v1() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER cucr1_revocar_alta AFTER INSERT ON public.cardiolink_usuarios_credenciales_v1 FOR EACH ROW EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();
CREATE TRIGGER cucr1_revocar_emision AFTER UPDATE OF emision_id ON public.cardiolink_usuarios_credenciales_v1 FOR EACH ROW WHEN (old.emision_id IS DISTINCT FROM new.emision_id) EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();
CREATE TRIGGER cardiolink_usuarios_revocar_desactivar AFTER UPDATE OF active ON public.cardiolink_user_roles FOR EACH ROW WHEN (old.active IS TRUE AND new.active IS NOT TRUE) EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();

-- Lógica ÚNICA de validez (la usan el gancho de PostgREST y la política restrictiva de Storage).
CREATE FUNCTION public.cardiolink_usuarios_token_vigente_v1() RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_rol_sesion text := current_setting('role', true); v_json text; v_claims jsonb; v_rol text; v_uid uuid; v_sid uuid; v_desde timestamptz; v_sc timestamptz;
BEGIN
  BEGIN
    v_json := nullif(current_setting('request.jwt.claims', true), '');
    IF v_json IS NOT NULL THEN
      BEGIN v_claims := v_json::jsonb; EXCEPTION WHEN OTHERS THEN v_claims := NULL; END;
    END IF;
    IF v_claims IS NULL OR jsonb_typeof(v_claims) <> 'object' THEN
      RETURN v_rol_sesion IS DISTINCT FROM 'authenticated';                       -- sin claims utilizables: sólo se permite a quien NO es un usuario final (conexiones internas); un authenticated sin claims se deniega
    END IF;
    v_rol := v_claims ->> 'role';
    IF v_rol IS DISTINCT FROM 'authenticated' AND v_rol_sesion IS DISTINCT FROM 'authenticated' THEN RETURN true; END IF;   -- anon / service_role: fuera del alcance de este control
    BEGIN v_uid := (v_claims ->> 'sub')::uuid; EXCEPTION WHEN OTHERS THEN RETURN false; END;
    IF v_uid IS NULL THEN RETURN false; END IF;
    SELECT r.tokens_desde INTO v_desde FROM public.cardiolink_usuarios_revocaciones_v1 r WHERE r.user_id = v_uid;
    IF NOT FOUND THEN RETURN true; END IF;                                        -- A. cuenta sin revocaciones: comportamiento normal
    IF v_desde IS NULL THEN RETURN false; END IF;
    BEGIN v_sid := nullif(v_claims ->> 'session_id', '')::uuid; EXCEPTION WHEN OTHERS THEN RETURN false; END;
    IF v_sid IS NULL THEN RETURN false; END IF;
    SELECT s.created_at INTO v_sc FROM auth.sessions s WHERE s.id = v_sid AND s.user_id = v_uid AND (s.not_after IS NULL OR s.not_after > now());
    IF NOT FOUND OR v_sc IS NULL THEN RETURN false; END IF;
    RETURN coalesce(v_sc >= v_desde, false);
  EXCEPTION WHEN OTHERS THEN
    RETURN v_rol_sesion IS DISTINCT FROM 'authenticated';                         -- C. error interno: se deniega a los usuarios finales
  END;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_token_vigente_v1() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_token_vigente_v1() TO anon, authenticated, service_role;

-- Función de control para db-pre-request (componente 2): HTTP 401 TOKEN_REVOCADO (SQLSTATE PT401) cuando el token no es vigente.
CREATE FUNCTION public.cardiolink_usuarios_guard_token_v1() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false) THEN RAISE EXCEPTION 'La sesión fue revocada: ingresá de nuevo' USING ERRCODE = 'PT401', HINT = 'TOKEN_REVOCADO'; END IF;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_guard_token_v1() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_guard_token_v1() TO anon, authenticated, service_role;

-- Postcondiciones
DO $$
DECLARE f text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cardiolink_usuarios_revocaciones_v1'::regclass) OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_revocaciones_v1', 'SELECT')
     OR has_table_privilege('anon', 'public.cardiolink_usuarios_revocaciones_v1', 'SELECT') OR has_table_privilege('service_role', 'public.cardiolink_usuarios_revocaciones_v1', 'INSERT') THEN
    RAISE EXCEPTION 'Postcondición: privilegios de la tabla de revocaciones'; END IF;
  FOREACH f IN ARRAY ARRAY['public.cardiolink_usuarios_revocar_v1(uuid,text)', 'public.cardiolink_usuarios_trg_revocar_v1()'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE') OR has_function_privilege('service_role', f, 'EXECUTE') OR has_function_privilege('public', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'Postcondición: % no debe ser ejecutable por la API', f; END IF;
  END LOOP;
  FOREACH f IN ARRAY ARRAY['public.cardiolink_usuarios_token_vigente_v1()', 'public.cardiolink_usuarios_guard_token_v1()'] LOOP
    IF NOT has_function_privilege('anon', f, 'EXECUTE') OR NOT has_function_privilege('authenticated', f, 'EXECUTE') OR NOT has_function_privilege('service_role', f, 'EXECUTE') OR has_function_privilege('public', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'Postcondición: % debe ejecutarlo anon/authenticated/service_role y no PUBLIC', f; END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_user_roles'::regclass AND NOT tgisinternal) <> 3 THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles debe tener 3 triggers'; END IF;
  IF (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN ('cardiolink_usuarios_revocar_v1', 'cardiolink_usuarios_trg_revocar_v1', 'cardiolink_usuarios_token_vigente_v1', 'cardiolink_usuarios_guard_token_v1') AND prosecdef AND proconfig::text LIKE '%search_path=pg_catalog, public%') <> 4 THEN
    RAISE EXCEPTION 'Postcondición: las 4 funciones deben ser SECURITY DEFINER con search_path fijo'; END IF;
END $$;
CALL pg_temp.despues();
-- ===== ROLLBACK del componente 1 (con confirmación: la tabla tiene filas de prueba) =====
SET LOCAL cardiolink.rollback_confirmado = 'si';
-- Rollback del COMPONENTE 1 (base) de la seguridad de sesiones (PROPUESTA). INDEPENDIENTE: se NIEGA si todavía están activos los componentes que dependen de él
-- (el gancho de PostgREST o la política restrictiva de Storage), que se retiran antes con sus propios rollbacks (_gancho_rollback.sql y _storage_rollback.sql).
-- La tabla sólo contiene fechas de control: si tiene filas, se pide confirmación explícita (SET LOCAL cardiolink.rollback_confirmado = 'si'). No toca datos existentes.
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
CALL pg_temp.tras_rollback();
DO $$
DECLARE f record; n record;
BEGIN
  SELECT * INTO f FROM t_foto;
  SELECT * INTO n FROM (SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuarios_revocar_v1','cardiolink_usuarios_trg_revocar_v1','cardiolink_usuarios_guard_token_v1','cardiolink_usuarios_token_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') AND relname <> 'cardiolink_usuarios_revocaciones_v1') AS acl,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid::regclass::text LIKE 'public.cardiolink%' AND tgname NOT IN ('cucr1_revocar_alta','cucr1_revocar_emision','cardiolink_usuarios_revocar_desactivar')) AS trg,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa6s\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa6s\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM auth.sessions x WHERE x.user_id NOT IN (SELECT id FROM auth.users WHERE email LIKE 'qa6s\_%' ESCAPE '\')) AS sesiones,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac) z;
  IF n IS DISTINCT FROM f THEN RAISE EXCEPTION 'FALLA R1: tras el rollback el estado no coincide con la foto inicial: % vs %', n, f; END IF;
  RAISE EXCEPTION 'ENSAYO_SESIONES_OK: 11 pruebas pasaron con el componente 1 aplicado; el rollback lo retiró dejando funciones, políticas, privilegios, disparadores y datos exactamente como antes; esta excepción revierte además las cuentas y las sesiones de prueba';
END $$;
