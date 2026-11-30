-- CardioLink · Gestión de usuarios V1 · INCREMENTAL concesión atómica del intento · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_incr_alta_intento_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: una sola transacción que termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa5l_* sintéticas, reserva de prueba, el incremental aplicado).
-- RESULTADO ESPERADO: error final "ENSAYO_CONCESION_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No ejecutar sin autorización.
CREATE TEMP TABLE t_foto AS SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuario_alta_intentar_v1','cardiolink_usuario_alta_intento_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')) AS acl,
 (SELECT md5(string_agg(column_name || ':' || data_type, '|' ORDER BY ordinal_position)) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name NOT IN ('intento_en','intento_id')) AS cols,
 (SELECT count(*) FROM public.cardiolink_usuarios_altas_v1 WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS altas,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5l\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac;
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
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL (PROPUESTA, NO EJECUTAR sin autorización) · concesión atómica del intento de recuperación de un alta
-- POR QUÉ: la recuperación de una reserva vieja necesita que DOS recuperaciones simultáneas (o una recuperación y un intento anterior que Auth completa tarde) no cambien la contraseña de la misma cuenta
-- a la vez. Con sólo la ventana por edad de la reserva, dos recuperaciones que llegan después de la ventana pasan las dos. El control mínimo es una CONCESIÓN atómica en SQL: sólo un intento por ventana.
-- QUÉ AGREGA (sólo en el módulo, sin tocar nada existente fuera de él): columnas altas.intento_en e intento_id (nullables) + funciones cardiolink_usuario_alta_intentar_v1 (concede y devuelve un intento_id propio)
-- y cardiolink_usuario_alta_intento_vigente_v1 (la ejecución verifica que su concesión sigue siendo la vigente antes de tocar Auth y antes de confirmar). Ambas sólo para service_role. NO modifica ninguna función existente.
-- Se activa en admin-users con la opción de configuración `usarLease` (ADMIN_USERS_USAR_LEASE=si); sin el SQL, admin-users usa la ventana por edad.
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_altas_v1') IS NULL THEN RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name = 'intento_en')
     OR to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NOT NULL OR to_regprocedure('public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)') IS NOT NULL THEN RAISE EXCEPTION 'La concesión de intentos ya está aplicada: no se repite'; END IF;
END $$;
ALTER TABLE public.cardiolink_usuarios_altas_v1 ADD COLUMN intento_en timestamptz;   -- último intento de recuperación concedido (NULL = ninguno; se usa creada_en)
ALTER TABLE public.cardiolink_usuarios_altas_v1 ADD COLUMN intento_id uuid;      -- identificador de ese intento: sólo su titular puede seguir; otro intento posterior lo reemplaza

-- Concede el intento si pasó la ventana desde el último intento (o desde la creación de la reserva); si no, informa cuánto falta. Atómico: la fila se bloquea.
CREATE FUNCTION public.cardiolink_usuario_alta_intentar_v1(p_actor uuid, p_solicitud uuid, p_ventana_seg integer) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE; v_ref timestamptz; v_edad numeric; v_id uuid;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_ventana_seg IS NULL OR p_ventana_seg NOT BETWEEN 10 AND 3600 THEN RAISE EXCEPTION 'Parámetros inválidos' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La solicitud no existe' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF v.actor <> p_actor THEN RAISE EXCEPTION 'La reserva pertenece a otro administrador' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF v.estado <> 'reservada' THEN RAISE EXCEPTION 'La reserva ya no está vigente (%)', v.estado USING ERRCODE = '55000', HINT = 'ESTADO'; END IF;
  IF v.vence_en < now() THEN RAISE EXCEPTION 'La reserva venció: usá una solicitud nueva' USING ERRCODE = '55000', HINT = 'RESERVA_VENCIDA'; END IF;
  v_ref := coalesce(v.intento_en, v.creada_en); v_edad := extract(epoch FROM now() - v_ref);
  IF v_edad < p_ventana_seg THEN RETURN jsonb_build_object('ok', true, 'puede', false, 'espera_s', ceil(p_ventana_seg - v_edad)); END IF;
  v_id := gen_random_uuid();
  UPDATE public.cardiolink_usuarios_altas_v1 SET intento_en = now(), intento_id = v_id WHERE solicitud_id = p_solicitud;
  RETURN jsonb_build_object('ok', true, 'puede', true, 'espera_s', 0, 'intento_id', v_id);
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer) TO service_role;
-- Verifica que `p_intento` sigue siendo el intento concedido vigente de una reserva vigente. Sólo lee (sin bloquear); no modifica ni libera nada: una concesión no se "libera", se REEMPLAZA por la siguiente cuando pasa la ventana.
CREATE FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(p_actor uuid, p_solicitud uuid, p_intento uuid) RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_intento IS NULL THEN RAISE EXCEPTION 'Parámetros inválidos' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud;
  IF NOT FOUND OR v.actor <> p_actor THEN RETURN jsonb_build_object('ok', true, 'vigente', false, 'estado', null); END IF;
  RETURN jsonb_build_object('ok', true, 'estado', v.estado, 'vigente', (v.estado = 'reservada' AND v.vence_en >= now() AND v.intento_id IS NOT DISTINCT FROM p_intento));
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid) TO service_role;
DO $$
BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de intento_vigente_v1'; END IF;
  IF has_function_privilege('anon', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de alta_intentar_v1'; END IF;
  IF has_table_privilege('service_role', 'public.cardiolink_usuarios_altas_v1', 'UPDATE') OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_altas_v1', 'SELECT') THEN RAISE EXCEPTION 'Postcondición: la tabla de altas sigue sin escritura directa'; END IF;
END $$;
CALL pg_temp.despues();
-- ===== ROLLBACK del incremental =====
-- Rollback de la concesión atómica de intentos (PROPUESTA). Elimina las 2 funciones y las columnas `intento_en` e `intento_id` (sólo timestamps de control). No toca nada más.
-- Antes de aplicarlo hay que desactivar `usarLease` en admin-users (si no, la recuperación de altas fallaría por falta de la función).
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NULL THEN RAISE EXCEPTION 'Rollback: la concesión de intentos no está aplicada'; END IF; END $$;
DROP FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid);
DROP FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer);
ALTER TABLE public.cardiolink_usuarios_altas_v1 DROP COLUMN intento_id;
ALTER TABLE public.cardiolink_usuarios_altas_v1 DROP COLUMN intento_en;
CALL pg_temp.tras_rollback();
DO $$
DECLARE f record; n record;
BEGIN
  SELECT * INTO f FROM t_foto;
  SELECT * INTO n FROM (SELECT (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT IN ('cardiolink_usuario_alta_intentar_v1','cardiolink_usuario_alta_intento_vigente_v1')) AS fn,
 (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, permissive, roles::text, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')) AS acl,
 (SELECT md5(string_agg(column_name || ':' || data_type, '|' ORDER BY ordinal_position)) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name NOT IN ('intento_en','intento_id')) AS cols,
 (SELECT count(*) FROM public.cardiolink_usuarios_altas_v1 WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS altas,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5l\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5l\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac) z;
  IF n IS DISTINCT FROM f THEN RAISE EXCEPTION 'FALLA R1: tras el rollback el estado no coincide con la foto inicial (funciones/políticas/privilegios/columnas/datos): % vs %', n, f; END IF;
  RAISE EXCEPTION 'ENSAYO_CONCESION_OK: 15 pruebas pasaron con el incremental aplicado; el rollback restauró funciones, políticas, privilegios, columnas y datos exactamente; esta excepción revierte además las cuentas y la reserva de prueba';
END $$;
