#!/bin/sh
# Genera pending_review_usuarios_v1_incr_alta_intento_ensayo_reversible.sql = foto -> fixtures sintéticos (qa5l_*) -> APLICAR -> pruebas -> ROLLBACK -> la foto debe coincidir -> EXCEPTION final (revierte todo).
# Uso: sh pending_review_usuarios_v1_incr_alta_intento_generar_ensayo.sh (desde docs/propuestas). El resultado se ejecuta en STAGING SÓLO con autorización; termina SIEMPRE en error "ENSAYO_CONCESION_OK: ..." (éxito + rollback).
cd "$(dirname "$0")" || exit 1
P=pending_review_usuarios_v1_incr_alta_intento
OUT=${P}_ensayo_reversible.sql
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' "$1"; }
FOTO="SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuario_alta_intentar_v1','cardiolink_usuario_alta_intento_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')) AS acl,
 (SELECT md5(string_agg(column_name || ':' || data_type, '|' ORDER BY ordinal_position)) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name NOT IN ('intento_en','intento_id')) AS cols,
 (SELECT count(*) FROM public.cardiolink_usuarios_altas_v1 WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS altas,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5l\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac"
{
cat <<'HDR'
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL concesión atómica del intento · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_incr_alta_intento_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: una sola transacción que termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa5l_* sintéticas, reserva de prueba, el incremental aplicado).
-- RESULTADO ESPERADO: error final "ENSAYO_CONCESION_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No ejecutar sin autorización.
HDR
echo "CREATE TEMP TABLE t_foto AS $FOTO;"
cat <<'FIX'
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- Ejecuta una expresión como el rol dado y devuelve {ok, v} o {ok:false, st, hint}
CREATE FUNCTION pg_temp.como(rol text, p text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE st text; h text; v text;
BEGIN
  BEGIN
    EXECUTE 'SET LOCAL ROLE ' || rol; EXECUTE 'SELECT (' || p || ')::text' INTO v; EXECUTE 'RESET ROLE'; RETURN jsonb_build_object('ok', true, 'v', v::jsonb);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE, h = PG_EXCEPTION_HINT; EXECUTE 'RESET ROLE'; RETURN jsonb_build_object('ok', false, 'st', st, 'hint', h);
  END;
END $f$;
DO $t$
DECLARE a uuid := gen_random_uuid(); s uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa5l\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa5l_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at) VALUES (a, 'qa5l_adm@cardiolink.local', now()), (s, 'qa5l_sec@cardiolink.local', now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (a, 'qa5l_adm@cardiolink.local', 'admin', true), (s, 'qa5l_sec@cardiolink.local', 'secretaria', true);
  INSERT INTO t_i VALUES ('adm', a::text), ('sec', s::text), ('sol', gen_random_uuid()::text);
  PERFORM pg_temp.exige((pg_temp.como('service_role', format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L)', a, (SELECT v FROM t_i WHERE k = 'sol')::uuid, 'qa5l_u1', 'secretaria')) ->> 'ok')::boolean, 'fixture: reservar el alta de prueba');
END $t$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE a uuid := (SELECT v FROM t_i WHERE k = 'adm')::uuid; s uuid := (SELECT v FROM t_i WHERE k = 'sec')::uuid; sol uuid := (SELECT v FROM t_i WHERE k = 'sol')::uuid; r jsonb; id1 text; id2 text;
BEGIN
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); PERFORM pg_temp.exige((r -> 'v' ->> 'puede')::boolean = false AND (r -> 'v' ->> 'espera_s')::int > 0 AND NOT ((r -> 'v') ? 'intento_id'), 'A1 dentro de la ventana: no se concede ni se informa identificador (' || r::text || ')');
  UPDATE public.cardiolink_usuarios_altas_v1 SET creada_en = now() - interval '3 minutes', vence_en = now() + interval '27 minutes' WHERE solicitud_id = sol;
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); PERFORM pg_temp.exige((r -> 'v' ->> 'puede')::boolean = true AND r -> 'v' ->> 'intento_id' IS NOT NULL, 'A2 pasada la ventana: se concede un intento con identificador (' || r::text || ')'); id1 := r -> 'v' ->> 'intento_id';
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); PERFORM pg_temp.exige((r -> 'v' ->> 'puede')::boolean = false, 'A3 un segundo intento dentro de la ventana no se concede (idempotencia)');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', a, sol, id1)); PERFORM pg_temp.exige((r -> 'v' ->> 'vigente')::boolean = true, 'A4 el titular del intento es vigente');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', a, sol, gen_random_uuid())); PERFORM pg_temp.exige((r -> 'v' ->> 'vigente')::boolean = false, 'A5 otro identificador no es vigente');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', s, sol, id1)); PERFORM pg_temp.exige((r ->> 'ok')::boolean = false AND r ->> 'hint' = 'ACTOR_NO_AUTORIZADO', 'A6 una cuenta sin permiso de gestión no consulta ni obtiene concesiones (' || r::text || ')');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,5)', a, sol)); PERFORM pg_temp.exige((r ->> 'ok')::boolean = false AND r ->> 'hint' = 'PARAMETRO', 'A7 ventana fuera de rango rechazada');
  UPDATE public.cardiolink_usuarios_altas_v1 SET intento_en = now() - interval '3 minutes' WHERE solicitud_id = sol;
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); id2 := r -> 'v' ->> 'intento_id'; PERFORM pg_temp.exige(id2 IS NOT NULL AND id2 <> id1, 'A8 pasada la ventana se concede uno NUEVO (reemplaza)');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', a, sol, id1)); PERFORM pg_temp.exige((r -> 'v' ->> 'vigente')::boolean = false, 'A9 el intento anterior deja de ser vigente (no puede continuar)');
  r := pg_temp.como('authenticated', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); PERFORM pg_temp.exige((r ->> 'ok')::boolean = false AND r ->> 'st' = '42501', 'A10 authenticated no ejecuta la función');
  r := pg_temp.como('anon', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', a, sol, id2)); PERFORM pg_temp.exige((r ->> 'ok')::boolean = false AND r ->> 'st' = '42501', 'A11 anon no ejecuta la función');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', a, sol)); PERFORM pg_temp.exige((r ->> 'ok')::boolean, 'A12 cancelar la reserva');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intentar_v1(%L,%L,120)', a, sol)); PERFORM pg_temp.exige((r ->> 'ok')::boolean = false AND r ->> 'st' = '55000', 'A13 sobre una reserva cerrada no se concede');
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_alta_intento_vigente_v1(%L,%L,%L)', a, sol, id2)); PERFORM pg_temp.exige((r -> 'v' ->> 'vigente')::boolean = false, 'A14 sobre una reserva cerrada ningún intento es vigente');
  PERFORM pg_temp.exige(has_table_privilege('service_role', 'public.cardiolink_usuarios_altas_v1', 'UPDATE') = false, 'A15 service_role sigue sin escritura directa de la tabla');
END $f$;
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $f$
BEGIN
  PERFORM pg_temp.exige(to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NULL AND to_regprocedure('public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)') IS NULL, 'R0 las funciones se retiraron');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name IN ('intento_en', 'intento_id')), 'R0 las columnas se retiraron');
END $f$;
-- ===== APLICAR el incremental =====
FIX
strip ${P}.sql
echo "CALL pg_temp.despues();"
echo "-- ===== ROLLBACK del incremental ====="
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
  IF n IS DISTINCT FROM f THEN RAISE EXCEPTION 'FALLA R1: tras el rollback el estado no coincide con la foto inicial (funciones/políticas/privilegios/columnas/datos): % vs %', n, f; END IF;
  RAISE EXCEPTION 'ENSAYO_CONCESION_OK: 15 pruebas pasaron con el incremental aplicado; el rollback restauró funciones, políticas, privilegios, columnas y datos exactamente; esta excepción revierte además las cuentas y la reserva de prueba';
END $$;
FIN
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas)"
