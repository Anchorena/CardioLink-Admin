-- CardioLink · Gestión de usuarios V1 · INCREMENTAL 40001 -> 55000 · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_incr_revision_55000_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: se ejecuta en UNA transacción y termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa4s_* sintéticas, el incremental aplicado, la auditoría de prueba).
-- RESULTADO ESPERADO: error final "ENSAYO_INCR_OK: ..." (éxito + rollback). Cualquier otro mensaje "FALLA ..." indica la prueba que no pasó.
-- Orden: foto -> fixtures y línea base (40001) -> APLICAR incremental -> pruebas (55000) -> ROLLBACK incremental -> pruebas (40001) -> la foto debe coincidir exactamente -> veredicto.
CREATE TEMP TABLE t_antes_fn AS SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl, p.proconfig::text AS cfg FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace;
CREATE TEMP TABLE t_antes_pol AS SELECT tablename, policyname, cmd, permissive, roles::text AS roles, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage');
CREATE TEMP TABLE t_antes_acl AS SELECT relname, relacl::text AS acl FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v');
CREATE TEMP TABLE t_antes_dat AS SELECT (SELECT count(*) FROM public.cardiolink_pacientes) AS pac, (SELECT count(*) FROM public.cardiolink_user_roles) AS roles, (SELECT count(*) FROM public.cardiolink_secretaria_medicos) AS asoc, (SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') AS cfg, (SELECT count(*) FROM auth.users) AS cuentas;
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
-- ===== APLICAR el incremental =====
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL · conflictos de revisión: SQLSTATE 40001 -> 55000 (SQL GENERADO por pending_review_usuarios_v1_incr_revision_55000_generar.py: no editar a mano)
-- POR QUÉ: con 40001 (serialization_failure) la plataforma reintenta el pedido durante ~15 minutos, responde 500 tras ~2 minutos y satura el pool de PostgREST
-- (observado en el QA real de STAGING). Con 55000 el error llega de inmediato; el conflicto sigue inequívoco por su HINT ('REVISION' / 'CREDENCIAL_CAMBIO').
-- QUÉ CAMBIA: exclusivamente 5 líneas RAISE EXCEPTION de 3 funciones del módulo (estado_v1, credencial_emitir_v1, credencial_confirmar_v1): ERRCODE 40001 -> 55000, mismo HINT y mismo mensaje.
-- QUÉ NO CAMBIA: tablas, datos, privilegios, propietario, search_path, SECURITY DEFINER, el resto de las funciones, ni nada existente fuera del módulo. NO reaplica el Bloque 1.
-- Una sola transacción. Se NIEGA si las 3 funciones no son exactamente las del Bloque 1 aplicado (md5 del código) o si ya está corregido. Rollback: pending_review_usuarios_v1_incr_revision_55000_rollback.sql
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE r record; v_md5 text;
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL THEN RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '8075a43d9e5e3e4f01c65a0c9c722779'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'bb856313711f8c3f29e80b3fae6c9789'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '645301350679204c778e01aa88d72723')) v(f, h_esperado) LOOP
    SELECT md5(p.prosrc) INTO v_md5 FROM pg_proc p WHERE p.oid = to_regprocedure(r.f);
    IF v_md5 IS NULL THEN RAISE EXCEPTION 'Precondición: falta %', r.f; END IF;
    IF v_md5 = (SELECT h FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '9513a5df40a9a59011a96f4c4b97b4e5'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'e03d4f00dd265e5d9b89c0567d520a55'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '6de0fd6df244eee2e93ffca5e8f3ead1')) n(f2, h) WHERE f2 = r.f) THEN RAISE EXCEPTION 'La corrección ya está aplicada en %: no se repite', r.f; END IF;
    IF v_md5 <> r.h_esperado THEN RAISE EXCEPTION 'Precondición: % no es la versión esperada del Bloque 1 (md5 %, esperado %): el estado difiere, no se modifica nada', r.f, v_md5, r.h_esperado; END IF;
  END LOOP;
END $$;
CREATE TEMP TABLE t_incr_acl_a ON COMMIT DROP AS SELECT p.oid::regprocedure::text AS f, p.proacl::text AS acl, p.proconfig::text AS cfg, p.prosecdef AS definer, p.proowner::regrole::text AS owner FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1');


-- cardiolink_usuario_estado_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_estado_v1(p_actor uuid, p_user_id uuid, p_activo boolean, p_revision_esperada integer, p_motivo text DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_estado text; v_cambio boolean := false;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL OR p_activo IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se modifica desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  IF p_activo THEN
    IF v_tiene_c AND c.debe_cambiar THEN
      IF c.activar_al_confirmar THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision); END IF;
      IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = true WHERE user_id = p_user_id;   -- sigue inactiva hasta que cambie la contraseña
      PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'activar', p_actor, 'servicio', jsonb_build_object('estado', 'desactivada'), jsonb_build_object('estado', 'pendiente_cambio_password'), p_motivo, NULL);
      RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision);
    END IF;
    IF r.active THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'activa', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_actor WHERE user_id = p_user_id;
    v_cambio := true;
  ELSE
    IF NOT r.active AND (NOT v_tiene_c OR NOT c.debe_cambiar OR NOT c.activar_al_confirmar) THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'desactivada', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
    IF v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar THEN
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = false WHERE user_id = p_user_id;
      IF NOT r.active THEN PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'desactivar', p_actor, 'servicio', jsonb_build_object('estado', 'pendiente_cambio_password'), jsonb_build_object('estado', 'desactivada'), p_motivo, NULL); END IF;
    END IF;
    v_cambio := true;
  END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id; v_tiene_c := FOUND;
  v_estado := public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN v_tiene_c THEN c.debe_cambiar END, CASE WHEN v_tiene_c THEN c.activar_al_confirmar END, CASE WHEN v_tiene_c THEN c.expira_en END);
  RETURN jsonb_build_object('ok', true, 'cambio', v_cambio, 'estado', v_estado, 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_emitir_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_emitir_v1(p_actor uuid, p_user_id uuid, p_revision_esperada integer, p_motivo text DEFAULT NULL, p_vence_horas integer DEFAULT 72, p_enfriamiento_seg integer DEFAULT 0, p_jwt_exp_seg integer DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_activar boolean; v_exp timestamptz; v_act timestamptz; v_ult timestamptz;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF p_jwt_exp_seg IS NOT NULL AND p_jwt_exp_seg NOT BETWEEN 300 AND 172800 THEN RAISE EXCEPTION 'Vigencia del JWT fuera de rango (300-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_vence_horas, 72) NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Vigencia de la contraseña temporal fuera de rango (1-168 horas)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_enfriamiento_seg, 0) NOT BETWEEN 0 AND 172800 THEN RAISE EXCEPTION 'Enfriamiento fuera de rango (0-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se restablece desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  v_activar := r.active OR (v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar);   -- una cuenta desactivada por el administrador NO se reactiva sola al cambiar la contraseña
  v_exp := now() + make_interval(hours => coalesce(p_vence_horas, 72));
  -- Habilitación diferida: (a) enfriamiento fijo opcional; (b) ventana residual CALCULADA: si se informa la vigencia del JWT, la cuenta no se habilita hasta que ningún token emitido a las sesiones que existían al restablecer pueda seguir vigente (última actividad de la sesión + vigencia). Sin sesiones o con actividad antigua, la espera es 0.
  v_act := now() + make_interval(secs => coalesce(p_enfriamiento_seg, 0));
  IF p_jwt_exp_seg IS NOT NULL THEN
    SELECT max(greatest(s.created_at, s.updated_at, s.refreshed_at AT TIME ZONE 'UTC')) INTO v_ult FROM auth.sessions s WHERE s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
    IF v_ult IS NOT NULL THEN v_act := greatest(v_act, v_ult + make_interval(secs => p_jwt_exp_seg)); END IF;
  END IF;
  v_act := greatest(v_act, now());
  PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, coalesce(nullif(btrim(p_motivo), ''), 'restablecimiento de contraseña'));
  IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
  IF v_tiene_c THEN UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = true, activar_al_confirmar = v_activar, emitida_en = now(), emitida_por = p_actor, expira_en = v_exp, cambiada_en = NULL,
                      emision_id = gen_random_uuid(), activable_desde = v_act WHERE user_id = p_user_id;
  ELSE INSERT INTO public.cardiolink_usuarios_credenciales_v1 (user_id, debe_cambiar, activar_al_confirmar, emitida_por, expira_en, activable_desde) VALUES (p_user_id, true, v_activar, p_actor, v_exp, v_act); END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_emitida', p_actor, 'servicio', NULL, jsonb_build_object('expira_en', v_exp, 'activar_al_confirmar', v_activar, 'enfriamiento_seg', coalesce(p_enfriamiento_seg, 0), 'espera_hasta', v_act), p_motivo, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT revision INTO r.revision FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, v_activar, v_exp), 'expira_en', v_exp, 'activable_desde', v_act, 'emision_id', (SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id), 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_confirmar_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_confirmar_v1(p_user_id uuid, p_emision uuid, p_session_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_activada boolean := false; v_sc timestamptz;
BEGIN
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR r.base_role IN ('owner', 'admin') THEN RAISE EXCEPTION 'La cuenta no está gestionada por este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR NOT c.debe_cambiar THEN
    RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN FOUND THEN c.debe_cambiar END, CASE WHEN FOUND THEN c.activar_al_confirmar END, CASE WHEN FOUND THEN c.expira_en END));
  END IF;
  IF p_emision IS NULL OR p_session_id IS NULL THEN RAISE EXCEPTION 'Faltan la emisión y la sesión que confirman el cambio' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  -- (1) la confirmación debe referirse a la emisión que el usuario vio: si el administrador restableció de nuevo mientras tanto, la contraseña actual en Auth NO es la que cambió el usuario
  IF p_emision <> c.emision_id THEN RAISE EXCEPTION 'La contraseña temporal fue restablecida mientras tanto: ingresá con la nueva' USING ERRCODE = '55000', HINT = 'CREDENCIAL_CAMBIO'; END IF;
  IF c.expira_en < now() THEN RAISE EXCEPTION 'La contraseña temporal venció: el administrador debe restablecerla' USING ERRCODE = '55000', HINT = 'CREDENCIAL_VENCIDA'; END IF;
  IF now() < c.activable_desde THEN RAISE EXCEPTION 'La cuenta se habilitará recién el %', c.activable_desde USING ERRCODE = '55000', HINT = 'ENFRIAMIENTO'; END IF;
  -- (2) la sesión que confirma debe haberse creado DESPUÉS del restablecimiento (un JWT/sesión anterior no puede confirmar) y (3) no debe quedar ninguna otra sesión viva de la cuenta (la Edge Function las revoca con la API soportada antes de confirmar)
  SELECT s.created_at INTO v_sc FROM auth.sessions s WHERE s.id = p_session_id AND s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
  IF NOT FOUND OR v_sc IS NULL THEN RAISE EXCEPTION 'La sesión que confirma no existe o venció' USING ERRCODE = '55000', HINT = 'SESION_INVALIDA'; END IF;
  IF v_sc < c.emitida_en THEN RAISE EXCEPTION 'La sesión es anterior al restablecimiento: ingresá de nuevo con la contraseña temporal' USING ERRCODE = '55000', HINT = 'SESION_ANTERIOR'; END IF;
  IF EXISTS (SELECT 1 FROM auth.sessions o WHERE o.user_id = p_user_id AND o.id <> p_session_id AND (o.not_after IS NULL OR o.not_after > now())) THEN
    RAISE EXCEPTION 'Quedan sesiones anteriores vivas: hay que revocarlas antes de habilitar la cuenta' USING ERRCODE = '55000', HINT = 'SESIONES_ANTERIORES'; END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(p_user_id, 'usuario', NULL, 'cambio de contraseña temporal');
  UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = false, cambiada_en = now() WHERE user_id = p_user_id;
  IF c.activar_al_confirmar AND NOT r.active THEN UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_user_id WHERE user_id = p_user_id; v_activada := true; END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_confirmada', p_user_id, 'usuario', NULL, jsonb_build_object('activada', v_activada), NULL, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, false, c.activar_al_confirmar, c.expira_en), 'revision', r.revision);
END $f$;

DO $$
DECLARE r record; n int;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '9513a5df40a9a59011a96f4c4b97b4e5'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'e03d4f00dd265e5d9b89c0567d520a55'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '6de0fd6df244eee2e93ffca5e8f3ead1')) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Postcondición: % no quedó con el código esperado', r.f; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM t_incr_acl_a a JOIN pg_proc p ON p.oid::regprocedure::text = a.f
              WHERE p.proacl::text IS DISTINCT FROM a.acl OR p.proconfig::text IS DISTINCT FROM a.cfg OR p.prosecdef IS DISTINCT FROM a.definer OR p.proowner::regrole::text IS DISTINCT FROM a.owner)
     OR (SELECT count(*) FROM t_incr_acl_a) <> 3 THEN RAISE EXCEPTION 'Postcondición: cambiaron privilegios, configuración o propietario de las funciones'; END IF;
  SELECT count(*) INTO n FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\') AND prosrc LIKE '%ERRCODE = ''40001''%';
  IF n <> 0 THEN RAISE EXCEPTION 'Postcondición: quedan % funciones del módulo con ERRCODE 40001', n; END IF;
END $$;
CALL pg_temp.despues();
-- ===== ROLLBACK incremental =====
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL · ROLLBACK de la corrección 40001 -> 55000 (SQL GENERADO: no editar a mano).
-- Restaura el código EXACTO del Bloque 1 original en las 3 funciones. Se NIEGA si las funciones no están en la versión corregida. No toca datos, privilegios ni otras funciones.
-- ATENCIÓN: restaura el comportamiento que degrada la API ante conflictos de revisión; usarlo sólo si la corrección causara otro problema.
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '9513a5df40a9a59011a96f4c4b97b4e5'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'e03d4f00dd265e5d9b89c0567d520a55'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '6de0fd6df244eee2e93ffca5e8f3ead1')) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Rollback abortado: % no está en la versión corregida', r.f; END IF;
  END LOOP;
END $$;
CREATE TEMP TABLE t_incr_acl_r ON COMMIT DROP AS SELECT p.oid::regprocedure::text AS f, p.proacl::text AS acl, p.proconfig::text AS cfg, p.prosecdef AS definer, p.proowner::regrole::text AS owner FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1');


-- cardiolink_usuario_estado_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_estado_v1(p_actor uuid, p_user_id uuid, p_activo boolean, p_revision_esperada integer, p_motivo text DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_estado text; v_cambio boolean := false;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL OR p_activo IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se modifica desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  IF p_activo THEN
    IF v_tiene_c AND c.debe_cambiar THEN
      IF c.activar_al_confirmar THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision); END IF;
      IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = true WHERE user_id = p_user_id;   -- sigue inactiva hasta que cambie la contraseña
      PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'activar', p_actor, 'servicio', jsonb_build_object('estado', 'desactivada'), jsonb_build_object('estado', 'pendiente_cambio_password'), p_motivo, NULL);
      RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision);
    END IF;
    IF r.active THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'activa', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_actor WHERE user_id = p_user_id;
    v_cambio := true;
  ELSE
    IF NOT r.active AND (NOT v_tiene_c OR NOT c.debe_cambiar OR NOT c.activar_al_confirmar) THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'desactivada', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
    IF v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar THEN
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = false WHERE user_id = p_user_id;
      IF NOT r.active THEN PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'desactivar', p_actor, 'servicio', jsonb_build_object('estado', 'pendiente_cambio_password'), jsonb_build_object('estado', 'desactivada'), p_motivo, NULL); END IF;
    END IF;
    v_cambio := true;
  END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id; v_tiene_c := FOUND;
  v_estado := public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN v_tiene_c THEN c.debe_cambiar END, CASE WHEN v_tiene_c THEN c.activar_al_confirmar END, CASE WHEN v_tiene_c THEN c.expira_en END);
  RETURN jsonb_build_object('ok', true, 'cambio', v_cambio, 'estado', v_estado, 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_emitir_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_emitir_v1(p_actor uuid, p_user_id uuid, p_revision_esperada integer, p_motivo text DEFAULT NULL, p_vence_horas integer DEFAULT 72, p_enfriamiento_seg integer DEFAULT 0, p_jwt_exp_seg integer DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_activar boolean; v_exp timestamptz; v_act timestamptz; v_ult timestamptz;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF p_jwt_exp_seg IS NOT NULL AND p_jwt_exp_seg NOT BETWEEN 300 AND 172800 THEN RAISE EXCEPTION 'Vigencia del JWT fuera de rango (300-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_vence_horas, 72) NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Vigencia de la contraseña temporal fuera de rango (1-168 horas)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_enfriamiento_seg, 0) NOT BETWEEN 0 AND 172800 THEN RAISE EXCEPTION 'Enfriamiento fuera de rango (0-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se restablece desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  v_activar := r.active OR (v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar);   -- una cuenta desactivada por el administrador NO se reactiva sola al cambiar la contraseña
  v_exp := now() + make_interval(hours => coalesce(p_vence_horas, 72));
  -- Habilitación diferida: (a) enfriamiento fijo opcional; (b) ventana residual CALCULADA: si se informa la vigencia del JWT, la cuenta no se habilita hasta que ningún token emitido a las sesiones que existían al restablecer pueda seguir vigente (última actividad de la sesión + vigencia). Sin sesiones o con actividad antigua, la espera es 0.
  v_act := now() + make_interval(secs => coalesce(p_enfriamiento_seg, 0));
  IF p_jwt_exp_seg IS NOT NULL THEN
    SELECT max(greatest(s.created_at, s.updated_at, s.refreshed_at AT TIME ZONE 'UTC')) INTO v_ult FROM auth.sessions s WHERE s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
    IF v_ult IS NOT NULL THEN v_act := greatest(v_act, v_ult + make_interval(secs => p_jwt_exp_seg)); END IF;
  END IF;
  v_act := greatest(v_act, now());
  PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, coalesce(nullif(btrim(p_motivo), ''), 'restablecimiento de contraseña'));
  IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
  IF v_tiene_c THEN UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = true, activar_al_confirmar = v_activar, emitida_en = now(), emitida_por = p_actor, expira_en = v_exp, cambiada_en = NULL,
                      emision_id = gen_random_uuid(), activable_desde = v_act WHERE user_id = p_user_id;
  ELSE INSERT INTO public.cardiolink_usuarios_credenciales_v1 (user_id, debe_cambiar, activar_al_confirmar, emitida_por, expira_en, activable_desde) VALUES (p_user_id, true, v_activar, p_actor, v_exp, v_act); END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_emitida', p_actor, 'servicio', NULL, jsonb_build_object('expira_en', v_exp, 'activar_al_confirmar', v_activar, 'enfriamiento_seg', coalesce(p_enfriamiento_seg, 0), 'espera_hasta', v_act), p_motivo, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT revision INTO r.revision FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, v_activar, v_exp), 'expira_en', v_exp, 'activable_desde', v_act, 'emision_id', (SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id), 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_confirmar_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_confirmar_v1(p_user_id uuid, p_emision uuid, p_session_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_activada boolean := false; v_sc timestamptz;
BEGIN
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR r.base_role IN ('owner', 'admin') THEN RAISE EXCEPTION 'La cuenta no está gestionada por este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR NOT c.debe_cambiar THEN
    RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN FOUND THEN c.debe_cambiar END, CASE WHEN FOUND THEN c.activar_al_confirmar END, CASE WHEN FOUND THEN c.expira_en END));
  END IF;
  IF p_emision IS NULL OR p_session_id IS NULL THEN RAISE EXCEPTION 'Faltan la emisión y la sesión que confirman el cambio' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  -- (1) la confirmación debe referirse a la emisión que el usuario vio: si el administrador restableció de nuevo mientras tanto, la contraseña actual en Auth NO es la que cambió el usuario
  IF p_emision <> c.emision_id THEN RAISE EXCEPTION 'La contraseña temporal fue restablecida mientras tanto: ingresá con la nueva' USING ERRCODE = '40001', HINT = 'CREDENCIAL_CAMBIO'; END IF;
  IF c.expira_en < now() THEN RAISE EXCEPTION 'La contraseña temporal venció: el administrador debe restablecerla' USING ERRCODE = '55000', HINT = 'CREDENCIAL_VENCIDA'; END IF;
  IF now() < c.activable_desde THEN RAISE EXCEPTION 'La cuenta se habilitará recién el %', c.activable_desde USING ERRCODE = '55000', HINT = 'ENFRIAMIENTO'; END IF;
  -- (2) la sesión que confirma debe haberse creado DESPUÉS del restablecimiento (un JWT/sesión anterior no puede confirmar) y (3) no debe quedar ninguna otra sesión viva de la cuenta (la Edge Function las revoca con la API soportada antes de confirmar)
  SELECT s.created_at INTO v_sc FROM auth.sessions s WHERE s.id = p_session_id AND s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
  IF NOT FOUND OR v_sc IS NULL THEN RAISE EXCEPTION 'La sesión que confirma no existe o venció' USING ERRCODE = '55000', HINT = 'SESION_INVALIDA'; END IF;
  IF v_sc < c.emitida_en THEN RAISE EXCEPTION 'La sesión es anterior al restablecimiento: ingresá de nuevo con la contraseña temporal' USING ERRCODE = '55000', HINT = 'SESION_ANTERIOR'; END IF;
  IF EXISTS (SELECT 1 FROM auth.sessions o WHERE o.user_id = p_user_id AND o.id <> p_session_id AND (o.not_after IS NULL OR o.not_after > now())) THEN
    RAISE EXCEPTION 'Quedan sesiones anteriores vivas: hay que revocarlas antes de habilitar la cuenta' USING ERRCODE = '55000', HINT = 'SESIONES_ANTERIORES'; END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(p_user_id, 'usuario', NULL, 'cambio de contraseña temporal');
  UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = false, cambiada_en = now() WHERE user_id = p_user_id;
  IF c.activar_al_confirmar AND NOT r.active THEN UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_user_id WHERE user_id = p_user_id; v_activada := true; END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_confirmada', p_user_id, 'usuario', NULL, jsonb_build_object('activada', v_activada), NULL, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, false, c.activar_al_confirmar, c.expira_en), 'revision', r.revision);
END $f$;

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '8075a43d9e5e3e4f01c65a0c9c722779'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'bb856313711f8c3f29e80b3fae6c9789'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '645301350679204c778e01aa88d72723')) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Postcondición: % no quedó como el original', r.f; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM t_incr_acl_r a JOIN pg_proc p ON p.oid::regprocedure::text = a.f
              WHERE p.proacl::text IS DISTINCT FROM a.acl OR p.proconfig::text IS DISTINCT FROM a.cfg OR p.prosecdef IS DISTINCT FROM a.definer OR p.proowner::regrole::text IS DISTINCT FROM a.owner) THEN
    RAISE EXCEPTION 'Postcondición: cambiaron privilegios, configuración o propietario'; END IF;
END $$;
CALL pg_temp.tras_rollback();
DO $$
DECLARE n int;
BEGIN
  IF EXISTS (SELECT f, h, acl, cfg FROM (SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl, p.proconfig::text AS cfg FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) x EXCEPT SELECT f, h, acl, cfg FROM t_antes_fn)
     OR EXISTS (SELECT f, h, acl, cfg FROM t_antes_fn EXCEPT SELECT p.oid::regprocedure::text, md5(p.prosrc), p.proacl::text, p.proconfig::text FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) THEN
    RAISE EXCEPTION 'FALLA R1: tras el rollback cambiaron funciones (código, privilegios o configuración)'; END IF;
  IF EXISTS (SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage') EXCEPT SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol)
     OR EXISTS (SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol EXCEPT SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage')) THEN
    RAISE EXCEPTION 'FALLA R2: cambiaron las políticas'; END IF;
  IF EXISTS (SELECT relname, relacl::text FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') AND relname NOT LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' EXCEPT SELECT relname, acl FROM t_antes_acl) THEN
    RAISE EXCEPTION 'FALLA R3: cambiaron privilegios de tablas'; END IF;
  -- los datos reales no cambian (las cuentas qa4s_* se revierten con la transacción; aquí ya fueron insertadas, así que se descuentan)
  IF (SELECT count(*) FROM public.cardiolink_pacientes) <> (SELECT pac FROM t_antes_dat) OR (SELECT count(*) FROM public.cardiolink_secretaria_medicos) <> (SELECT asoc FROM t_antes_dat)
     OR (SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') <> (SELECT cfg FROM t_antes_dat)
     OR (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa4s\_%' ESCAPE '\') <> (SELECT roles FROM t_antes_dat)
     OR (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa4s\_%' ESCAPE '\') <> (SELECT cuentas FROM t_antes_dat) THEN
    RAISE EXCEPTION 'FALLA R4: cambiaron datos reales'; END IF;
  SELECT count(*) INTO n FROM t_ires;
  RAISE EXCEPTION 'ENSAYO_INCR_OK: % bloques de pruebas pasaron; el incremental cambia SÓLO las 3 funciones del módulo; el rollback restauró funciones, privilegios, políticas y datos exactamente; todo se revierte (esta EXCEPTION es la señal de éxito)', n;
END $$;
