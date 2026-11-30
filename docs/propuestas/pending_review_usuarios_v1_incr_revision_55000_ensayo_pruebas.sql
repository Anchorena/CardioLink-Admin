-- Pruebas del INCREMENTAL 40001 -> 55000 (cuentas sintéticas qa4s_*; todo dentro de la transacción del ensayo, que termina en EXCEPTION y revierte).
-- Se ensamblan en tres tramos por el generador: [fixtures + línea base ANTES] -> [apply incremental] -> [PRUEBAS DESPUÉS] -> [rollback incremental] -> [PRUEBAS TRAS ROLLBACK].
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE TEMP TABLE t_ires(nombre text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- Ejecuta una expresión como service_role y devuelve {ok} o {ok:false, st:SQLSTATE, hint}
CREATE FUNCTION pg_temp.svc(p text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE st text; h text;
BEGIN
  BEGIN
    EXECUTE 'SET LOCAL ROLE service_role'; EXECUTE 'SELECT ' || p; EXECUTE 'RESET ROLE'; RETURN jsonb_build_object('ok', true);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE, h = PG_EXCEPTION_HINT; EXECUTE 'RESET ROLE'; RETURN jsonb_build_object('ok', false, 'st', st, 'hint', h);
  END;
END $f$;
CREATE FUNCTION pg_temp.rev(p uuid) RETURNS int LANGUAGE sql AS $f$ SELECT revision FROM public.cardiolink_user_roles WHERE user_id = p $f$;

-- ===== FIXTURES (sintéticos): un administrador y una secretaria activos =====
DO $t$
DECLARE a uuid := gen_random_uuid(); s uuid := gen_random_uuid(); r jsonb;
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa4s\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa4s_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at) VALUES (a, 'qa4s_adm@cardiolink.local', now()), (s, 'qa4s_sec@cardiolink.local', now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (a, 'qa4s_adm@cardiolink.local', 'admin', true), (s, 'qa4s_sec@cardiolink.local', 'secretaria', true);
  INSERT INTO t_i VALUES ('adm', a::text), ('sec', s::text);
  -- LÍNEA BASE (antes del incremental): el conflicto usa 40001
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', a, s, pg_temp.rev(s) - 1));
  INSERT INTO t_i VALUES ('base_st', r ->> 'st'), ('base_hint', r ->> 'hint');
  PERFORM pg_temp.exige(r ->> 'st' = '40001' AND r ->> 'hint' = 'REVISION', 'línea base: antes del incremental el conflicto debía ser 40001/REVISION (' || r::text || ')');
END $t$;

-- ===== PRUEBAS DESPUÉS del incremental =====
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $t$
DECLARE a uuid := (SELECT v::uuid FROM t_i WHERE k = 'adm'); s uuid := (SELECT v::uuid FROM t_i WHERE k = 'sec'); r jsonb; em uuid; n int;
BEGIN
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', a, s, pg_temp.rev(s) - 1));
  PERFORM pg_temp.exige(r ->> 'st' = '55000' AND r ->> 'hint' = 'REVISION', 'estado_v1 con revisión vieja debe dar 55000/REVISION: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,NULL)', a, s));
  PERFORM pg_temp.exige(r ->> 'st' = '55000' AND r ->> 'hint' = 'REVISION', 'estado_v1 sin revisión debe dar 55000/REVISION: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', a, s, pg_temp.rev(s) - 1));
  PERFORM pg_temp.exige(r ->> 'st' = '55000' AND r ->> 'hint' = 'REVISION', 'credencial_emitir_v1 con revisión vieja: ' || r::text);
  PERFORM pg_temp.exige(NOT (r ->> 'st' LIKE '40%'), 'ningún conflicto de revisión debe estar en la clase 40 (reintentable por la plataforma)');
  PERFORM pg_temp.exige(pg_temp.rev(s) IS NOT NULL AND (SELECT active FROM public.cardiolink_user_roles WHERE user_id = s), 'los rechazos no cambian nada: la cuenta sigue activa');
  -- el camino feliz sigue igual: restablecer con la revisión correcta deja la cuenta pendiente con una emisión
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', a, s, pg_temp.rev(s)));
  PERFORM pg_temp.exige((r ->> 'ok')::boolean AND NOT (SELECT active FROM public.cardiolink_user_roles WHERE user_id = s), 'emitir con la revisión correcta debe funcionar: ' || r::text);
  SELECT emision_id INTO em FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = s;
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', s, gen_random_uuid(), gen_random_uuid()));
  PERFORM pg_temp.exige(r ->> 'st' = '55000' AND r ->> 'hint' = 'CREDENCIAL_CAMBIO', 'confirmar con una emisión distinta: 55000/CREDENCIAL_CAMBIO: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', a, s, pg_temp.rev(s)));
  PERFORM pg_temp.exige((r ->> 'ok')::boolean, 'desactivar con la revisión correcta debe funcionar: ' || r::text);
  -- los demás errores del módulo NO cambiaron de código ni de hint
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', a, a));
  PERFORM pg_temp.exige(r ->> 'st' = '42501' AND r ->> 'hint' = 'CUENTA_PROTEGIDA', 'cuenta protegida sigue 42501/CUENTA_PROTEGIDA: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', a, gen_random_uuid()));
  PERFORM pg_temp.exige(r ->> 'st' = '22023' AND r ->> 'hint' = 'NO_ENCONTRADO', 'objetivo inexistente sigue 22023/NO_ENCONTRADO: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', a, gen_random_uuid()));
  PERFORM pg_temp.exige(r ->> 'hint' IS NOT NULL AND r ->> 'hint' <> 'REVISION', 'otros errores conservan su propio hint: ' || r::text);
  SELECT count(*) INTO n FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\') AND prosrc LIKE '%ERRCODE = ''40001''%';
  PERFORM pg_temp.exige(n = 0, 'no debe quedar ninguna función del módulo con 40001 (' || n || ')');
  INSERT INTO t_ires VALUES ('DESPUÉS: los conflictos de revisión dan 55000 con HINT REVISION/CREDENCIAL_CAMBIO; el camino feliz y los demás errores no cambian; sin 40001 en el módulo');
END $t$;

-- ===== PRUEBAS TRAS EL ROLLBACK incremental: vuelve exactamente el comportamiento anterior =====
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $t$
DECLARE a uuid := (SELECT v::uuid FROM t_i WHERE k = 'adm'); s uuid := (SELECT v::uuid FROM t_i WHERE k = 'sec'); r jsonb;
BEGIN
  UPDATE public.cardiolink_user_roles SET active = true WHERE user_id = s;
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', a, s, pg_temp.rev(s) - 1));
  PERFORM pg_temp.exige(r ->> 'st' = '40001' AND r ->> 'hint' = 'REVISION', 'tras el rollback el conflicto vuelve a ser 40001: ' || r::text);
  INSERT INTO t_ires VALUES ('ROLLBACK: restaura el comportamiento anterior (40001) con el mismo HINT');
END $t$;
