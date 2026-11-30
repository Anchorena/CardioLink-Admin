#!/bin/sh
# Genera pending_review_usuarios_v1_sesiones_PROPUESTA_ensayo_reversible.sql = foto -> fixtures sintéticos (qa6s_*, con filas de auth.sessions de prueba) -> APLICAR componente 1 -> pruebas -> ROLLBACK componente 1 -> la foto debe coincidir -> EXCEPTION final.
# NO incluye el gancho (db-pre-request es configuración global, no transaccional) ni la política de Storage (storage.objects pertenece a Supabase: se ensaya aparte, ver el plan 2B).
# Uso: sh pending_review_usuarios_v1_sesiones_PROPUESTA_generar_ensayo.sh (desde docs/propuestas). Se ejecuta en STAGING SÓLO con autorización; termina SIEMPRE en error "ENSAYO_SESIONES_OK: ..." (éxito + rollback).
cd "$(dirname "$0")" || exit 1
P=pending_review_usuarios_v1_sesiones_PROPUESTA
OUT=${P}_ensayo_reversible.sql
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' -e '/^SET LOCAL lock_timeout/d' "$1"; }
FOTO="SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuarios_revocar_v1','cardiolink_usuarios_trg_revocar_v1','cardiolink_usuarios_guard_token_v1','cardiolink_usuarios_token_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') AND relname <> 'cardiolink_usuarios_revocaciones_v1') AS acl,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid::regclass::text LIKE 'public.cardiolink%' AND tgname NOT IN ('cucr1_revocar_alta','cucr1_revocar_emision','cardiolink_usuarios_revocar_desactivar')) AS trg,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa6s\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa6s\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM auth.sessions x WHERE x.user_id NOT IN (SELECT id FROM auth.users WHERE email LIKE 'qa6s\_%' ESCAPE '\')) AS sesiones,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac"
{
cat <<'HDR'
-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES (componente 1) · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_sesiones_PROPUESTA_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: una sola transacción que termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa6s_*, filas de sesión de prueba, el componente aplicado).
-- RESULTADO ESPERADO: error final "ENSAYO_SESIONES_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No ejecutar sin autorización.
HDR
echo "CREATE TEMP TABLE t_foto AS $FOTO;"
cat <<'FIX'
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
FIX
strip ${P}.sql
echo "CALL pg_temp.despues();"
echo "-- ===== ROLLBACK del componente 1 (con confirmación: la tabla tiene filas de prueba) ====="
echo "SET LOCAL cardiolink.rollback_confirmado = 'si';"
strip ${P}_rollback.sql
echo "CALL pg_temp.tras_rollback();"
cat <<'FIN'
DO $$
DECLARE f record; n record;
BEGIN
  SELECT * INTO f FROM t_foto;
FIN
echo "  SELECT * INTO n FROM ($FOTO) z;"
cat <<'FIN'
  IF n IS DISTINCT FROM f THEN RAISE EXCEPTION 'FALLA R1: tras el rollback el estado no coincide con la foto inicial: % vs %', n, f; END IF;
  RAISE EXCEPTION 'ENSAYO_SESIONES_OK: 11 pruebas pasaron con el componente 1 aplicado; el rollback lo retiró dejando funciones, políticas, privilegios, disparadores y datos exactamente como antes; esta excepción revierte además las cuentas y las sesiones de prueba';
END $$;
FIN
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas)"
