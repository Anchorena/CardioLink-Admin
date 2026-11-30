-- ===== PRUEBAS Gestión de usuarios V1 · Bloque 1 (todo sintético qa1u_*; cada actor se simula con claims + SET LOCAL ROLE; el veredicto final es una EXCEPTION que revierte todo) =====
-- No usa cuentas reales: crea en la transacción cuentas de Auth y roles sintéticos (admin, owner, secretaria, médicos, huérfanas). No escribe la configuración legacy (la compara antes/después).
CREATE TEMP TABLE t_res(nombre text);
CREATE TEMP TABLE t_u(clave text PRIMARY KEY, uid uuid NOT NULL, email text);
CREATE TEMP TABLE t_prof(n int PRIMARY KEY, id text);
CREATE TEMP TABLE t_ctx(k text PRIMARY KEY, v text);

-- ---- ayudantes ----
CREATE FUNCTION pg_temp.uid(p text) RETURNS uuid LANGUAGE sql AS $f$ SELECT uid FROM t_u WHERE clave = p $f$;
CREATE FUNCTION pg_temp.exige(p boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', p_msg; END IF; END $f$;
-- Ejecuta una expresión escalar como el rol indicado (con claims del uid) y devuelve {ok:true,v:<resultado>} o {ok:false,estado,hint,msg}
CREATE FUNCTION pg_temp.run(p_role text, p_uid uuid, p_expr text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE v jsonb; st text; hint text; msg text;
BEGIN
  BEGIN
    PERFORM set_config('request.jwt.claims', CASE WHEN p_uid IS NULL THEN '' ELSE json_build_object('sub', p_uid, 'role', p_role)::text END, true);
    EXECUTE format('SET LOCAL ROLE %I', p_role);
    EXECUTE 'SELECT to_jsonb(r) FROM (SELECT ' || p_expr || ' AS r) x' INTO v;
    RESET ROLE;
    PERFORM set_config('request.jwt.claims', '', true);   -- sin claims residuales: lo que sigue corre como SQL manual (auth.uid() NULL)
    RETURN jsonb_build_object('ok', true, 'v', v);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE, hint = PG_EXCEPTION_HINT, msg = MESSAGE_TEXT;
    RETURN jsonb_build_object('ok', false, 'estado', st, 'hint', hint, 'msg', msg);
  END;
END $f$;
CREATE FUNCTION pg_temp.svc(p_expr text) RETURNS jsonb LANGUAGE sql AS $f$ SELECT pg_temp.run('service_role', NULL, p_expr) $f$;
CREATE FUNCTION pg_temp.ok(p jsonb) RETURNS boolean LANGUAGE sql AS $f$ SELECT (p ->> 'ok') = 'true' $f$;
CREATE FUNCTION pg_temp.es_err(p jsonb, p_estado text, p_hint text DEFAULT NULL) RETURNS boolean LANGUAGE sql AS $f$ SELECT (p ->> 'ok') = 'false' AND p ->> 'estado' = p_estado AND (p_hint IS NULL OR p ->> 'hint' = p_hint) $f$;
CREATE FUNCTION pg_temp.au(p_clave text, p_email text DEFAULT NULL, p_creada timestamptz DEFAULT now(), p_ultimo timestamptz DEFAULT NULL, p_solicitud uuid DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE v uuid := gen_random_uuid(); e text := coalesce(p_email, 'qa1u_' || p_clave || '@cardiolink.local');
BEGIN INSERT INTO auth.users (id, email, created_at, last_sign_in_at, raw_app_meta_data) VALUES (v, e, p_creada, p_ultimo, CASE WHEN p_solicitud IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('cardiolink_solicitud', p_solicitud) END);   -- p_solicitud = lo que la Edge Function escribe en app_metadata al crear la cuenta
      INSERT INTO t_u VALUES (p_clave, v, e); RETURN v; END $f$;
-- Sesiones de Auth sintéticas (sólo dentro de esta transacción de pruebas, sobre cuentas sintéticas)
CREATE FUNCTION pg_temp.sesion(p_uid uuid, p_creada timestamptz DEFAULT now()) RETURNS uuid LANGUAGE plpgsql AS $f$ DECLARE v uuid := gen_random_uuid(); BEGIN INSERT INTO auth.sessions (id, user_id, created_at) VALUES (v, p_uid, p_creada); RETURN v; END $f$;
CREATE FUNCTION pg_temp.emision(p_uid uuid) RETURNS uuid LANGUAGE sql AS $f$ SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_uid $f$;
-- Lo que hace la Edge Function al cambiar la contraseña: revoca las demás sesiones, queda la sesión nueva (creada después del restablecimiento) y confirma con la emisión vigente
CREATE FUNCTION pg_temp.cambiar(p_uid uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$ DECLARE s uuid; BEGIN DELETE FROM auth.sessions WHERE user_id = p_uid; s := pg_temp.sesion(p_uid);
  RETURN pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', p_uid, pg_temp.emision(p_uid), s)); END $f$;
CREATE FUNCTION pg_temp.rol(p_clave text, p_rol text, p_activo boolean, p_prof text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active, professional_id) SELECT uid, lower(email), p_rol, p_activo, p_prof FROM t_u WHERE clave = p_clave; END $f$;
CREATE FUNCTION pg_temp.rev(p_clave text) RETURNS int LANGUAGE sql AS $f$ SELECT revision FROM public.cardiolink_user_roles WHERE user_id = pg_temp.uid(p_clave) $f$;
-- Rol efectivo que ve la RLS para esa cuenta (cardiolink_ctx_rol_v1 con sus claims): NULL = sin acceso
CREATE FUNCTION pg_temp.ctx(p_clave text) RETURNS text LANGUAGE sql AS $f$ SELECT pg_temp.run('authenticated', pg_temp.uid(p_clave), 'public.cardiolink_ctx_rol_v1()') #>> '{v}' $f$;
CREATE FUNCTION pg_temp.asoc_md5() RETURNS text LANGUAGE sql AS $f$ SELECT md5(coalesce(string_agg(t::text, '|' ORDER BY t.secretaria_user_id, t.medico_user_id), '')) FROM public.cardiolink_secretaria_medicos t $f$;

-- ---- fixture ----
DO $$
DECLARE i int := 0; r record;
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa1u\_%' ESCAPE '\') OR EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE cardiolink_user_key ILIKE 'qa1u\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa1u_*: se aborta'; END IF;
  PERFORM pg_temp.au('adm');       PERFORM pg_temp.rol('adm', 'admin', true);
  PERFORM pg_temp.au('adm2');      PERFORM pg_temp.rol('adm2', 'admin', true);
  PERFORM pg_temp.au('own');       PERFORM pg_temp.rol('own', 'owner', true);
  PERFORM pg_temp.au('adm_inact'); PERFORM pg_temp.rol('adm_inact', 'admin', false);
  PERFORM pg_temp.au('sec_ext');   PERFORM pg_temp.rol('sec_ext', 'secretaria', true);
  PERFORM pg_temp.au('nadie');                                                                  -- cuenta de Auth SIN rol, creada ahora
  PERFORM pg_temp.au('pre', NULL, now() - interval '30 days', now() - interval '20 days');      -- cuenta de Auth preexistente SIN rol (huérfana)
  -- profesionales libres y activos del catálogo: hasta 2 "genéricos" (n=1,2) y, aparte y al final, humberto_drago (el caso de la futura incorporación de Humberto) si está libre
  FOR r IN SELECT k.id FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.activo AND k.id <> 'general' AND k.id <> 'humberto_drago' AND k.id ~ '^[a-z0-9_.-]{1,64}$'
              AND NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.professional_id = k.id) ORDER BY k.id LIMIT 2 LOOP
    i := i + 1; INSERT INTO t_prof VALUES (i, r.id);
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.activo AND k.id = 'humberto_drago' AND NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.professional_id = k.id)) THEN
    i := i + 1; INSERT INTO t_prof VALUES (i, 'humberto_drago');
  END IF;
  IF i < 1 THEN RAISE EXCEPTION 'Faltan profesionales activos y libres en el catálogo para probar'; END IF;
  INSERT INTO t_ctx SELECT 'cfg', md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1';
  IF NOT FOUND THEN RAISE EXCEPTION 'Falta la fila de configuración legacy'; END IF;
END $$;

-- ===== A · privilegios y autorización =====
DO $t$
DECLARE f record; r jsonb; adm uuid := pg_temp.uid('adm'); tabla text; ex text;
BEGIN
  FOR f IN SELECT p.oid, p.proname FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
           AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    PERFORM pg_temp.exige(NOT has_function_privilege('anon', f.oid, 'EXECUTE') AND NOT has_function_privilege('public', f.oid, 'EXECUTE'), 'A1 anon/PUBLIC puede ejecutar ' || f.proname);
    PERFORM pg_temp.exige(has_function_privilege('authenticated', f.oid, 'EXECUTE') = (f.proname IN ('cardiolink_usuarios_listar_v1', 'cardiolink_usuarios_cuentas_sin_rol_v1', 'cardiolink_usuarios_profesionales_disponibles_v1', 'cardiolink_usuarios_historial_v1', 'cardiolink_mi_credencial_v1')),
                          'A1 privilegio de authenticated inesperado en ' || f.proname);
    PERFORM pg_temp.exige(has_function_privilege('service_role', f.oid, 'EXECUTE') = (f.proname IN ('cardiolink_usuario_alta_reservar_v1', 'cardiolink_usuario_alta_confirmar_v1', 'cardiolink_usuario_alta_cancelar_v1', 'cardiolink_usuario_incorporar_v1', 'cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_evento_auth_v1', 'cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1')), 'A1 privilegio de service_role inesperado en ' || f.proname || ' (sólo las 8 de escritura; los helpers no son ejecutables por nadie)');
  END LOOP;
  FOREACH tabla IN ARRAY ARRAY['cardiolink_usuarios_eventos_v1', 'cardiolink_usuarios_credenciales_v1', 'cardiolink_usuarios_altas_v1'] LOOP
    r := pg_temp.run('authenticated', adm, format('(SELECT count(*) FROM public.%I)', tabla));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A2 authenticated lee ' || tabla || ' ' || r::text);
    r := pg_temp.run('anon', NULL, format('(SELECT count(*) FROM public.%I)', tabla));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501'), 'A2 anon lee ' || tabla);
    PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('(SELECT count(*) FROM public.%I)', tabla))), 'A2 service_role no lee ' || tabla);
  END LOOP;
  FOREACH tabla IN ARRAY ARRAY['cardiolink_usuarios_eventos_v1', 'cardiolink_usuarios_credenciales_v1', 'cardiolink_usuarios_altas_v1'] LOOP
    PERFORM pg_temp.exige(NOT has_table_privilege('service_role', 'public.' || tabla, 'INSERT') AND NOT has_table_privilege('service_role', 'public.' || tabla, 'UPDATE') AND NOT has_table_privilege('service_role', 'public.' || tabla, 'DELETE')
                          AND NOT has_table_privilege('service_role', 'public.' || tabla, 'TRUNCATE'), 'A3 service_role puede escribir ' || tabla || ' directamente (sólo debe leer)');
    FOREACH ex IN ARRAY ARRAY['INSERT INTO public.' || tabla || ' DEFAULT VALUES', 'UPDATE public.' || tabla || ' SET ' || CASE tabla WHEN 'cardiolink_usuarios_eventos_v1' THEN 'motivo' WHEN 'cardiolink_usuarios_credenciales_v1' THEN 'debe_cambiar' ELSE 'estado' END || ' = NULL', 'DELETE FROM public.' || tabla] LOOP
      EXECUTE 'SET LOCAL ROLE service_role';
      BEGIN EXECUTE ex; RESET ROLE; RAISE EXCEPTION 'FALLA A3 service_role ejecutó directo: %', ex;
      EXCEPTION WHEN insufficient_privilege THEN RESET ROLE; END;
    END LOOP;
  END LOOP;
  BEGIN UPDATE public.cardiolink_usuarios_eventos_v1 SET motivo = 'x' WHERE id = (SELECT min(id) FROM public.cardiolink_usuarios_eventos_v1); RAISE EXCEPTION 'FALLA A3 se pudo UPDATE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  BEGIN DELETE FROM public.cardiolink_usuarios_eventos_v1; RAISE EXCEPTION 'FALLA A3 se pudo DELETE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  BEGIN TRUNCATE public.cardiolink_usuarios_eventos_v1; RAISE EXCEPTION 'FALLA A3 se pudo TRUNCATE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  INSERT INTO t_res VALUES ('A1-A3 privilegios mínimos: anon/PUBLIC nada; authenticated sólo las 5 funciones de lectura; service_role sólo las 10 de escritura/control (los helpers no los ejecuta nadie) y sólo LEE las tablas; auditoría inmutable (UPDATE/DELETE/TRUNCATE rechazados incluso como postgres)');
END $t$;

DO $t$
DECLARE r jsonb; c text; adm uuid := pg_temp.uid('adm'); k text; ex text;
BEGIN
  -- lecturas: sólo owner/admin ACTIVO (sin sesión, secretaria, cuenta sin rol y admin inactivo reciben 42501 ACTOR_NO_AUTORIZADO)
  FOREACH ex IN ARRAY ARRAY['public.cardiolink_usuarios_listar_v1()', 'public.cardiolink_usuarios_cuentas_sin_rol_v1()', 'public.cardiolink_usuarios_profesionales_disponibles_v1()', 'public.cardiolink_usuarios_historial_v1(NULL, 10)'] LOOP
    FOREACH k IN ARRAY ARRAY['sec_ext', 'nadie', 'adm_inact'] LOOP
      r := pg_temp.run('authenticated', pg_temp.uid(k), ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A4 ' || ex || ' para ' || k || ': ' || r::text);
    END LOOP;
    r := pg_temp.run('authenticated', NULL, ex);
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A4 sin sesión ' || ex);
    PERFORM pg_temp.exige(pg_temp.ok(pg_temp.run('authenticated', adm, ex)) AND pg_temp.ok(pg_temp.run('authenticated', pg_temp.uid('own'), ex)), 'A4 owner/admin activos deben poder: ' || ex);
  END LOOP;
  -- un cliente (authenticated) nunca ejecuta las funciones de escritura, ni siquiera siendo admin
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_cli', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 un admin autenticado ejecutó una función de servicio: ' || r::text);
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', adm, pg_temp.uid('sec_ext')));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 estado ejecutado por un cliente');
  FOREACH ex IN ARRAY ARRAY['public.cardiolink_usuarios_actor_ok_v1(NULL)', 'public.cardiolink_usuarios_ctx_v1(NULL,NULL,NULL,NULL)', 'public.cardiolink_usuarios_catalogo_v1()', 'public.cardiolink_usuarios_estado_calc_v1(''secretaria'',true,false,false,NULL)'] LOOP
    FOREACH k IN ARRAY ARRAY['authenticated', 'service_role'] LOOP
      r := pg_temp.run(k, adm, ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5b helper ' || ex || ' ejecutable por ' || k || ': ' || r::text);
    END LOOP;
  END LOOP;
  r := pg_temp.run('anon', NULL, 'public.cardiolink_usuarios_listar_v1()');
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 anon ejecutó listar');
  -- las funciones de servicio revalidan al actor en SQL: ningún actor que no sea owner/admin ACTIVO sirve (secretaria, sin rol, admin inactivo, NULL)
  FOREACH k IN ARRAY ARRAY['sec_ext', 'nadie', 'adm_inact', 'NULL'] LOOP
    c := CASE WHEN k = 'NULL' THEN 'NULL' ELSE quote_literal(pg_temp.uid(k)) END;
    FOREACH ex IN ARRAY ARRAY[
      format('public.cardiolink_usuario_alta_reservar_v1(%s,%L,%L,%L,NULL)', c, gen_random_uuid(), 'qa1u_x', 'secretaria'),
      format('public.cardiolink_usuario_alta_confirmar_v1(%s,%L,%L)', c, gen_random_uuid(), gen_random_uuid()),
      format('public.cardiolink_usuario_alta_cancelar_v1(%s,%L)', c, gen_random_uuid()),
      format('public.cardiolink_usuario_incorporar_v1(%s,%L,%L,%L,%L,NULL)', c, gen_random_uuid(), pg_temp.uid('pre'), 'qa1u_pre@cardiolink.local', 'secretaria'),
      format('public.cardiolink_usuario_estado_v1(%s,%L,false,1)', c, pg_temp.uid('sec_ext')),
      format('public.cardiolink_usuario_credencial_emitir_v1(%s,%L,1)', c, pg_temp.uid('sec_ext')),
      format('public.cardiolink_usuario_evento_auth_v1(%s,%L,%L,true)', c, pg_temp.uid('sec_ext'), 'auth_bloqueo')] LOOP
      r := pg_temp.svc(ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A6 actor ' || k || ' aceptado en ' || left(ex, 60) || ': ' || r::text);
    END LOOP;
  END LOOP;
  INSERT INTO t_res VALUES ('A4-A6 autorización en el servidor: las lecturas exigen owner/admin ACTIVO (secretaria, sin rol, admin inactivo y sin sesión rechazados); las escrituras no son ejecutables por clientes ni los helpers por nadie, y revalidan al actor (secretaria, sin rol, admin inactivo, NULL rechazados)');
END $t$;

-- ayudante: alta completa (reservar + crear cuenta de Auth sintética + confirmar). Devuelve el uid. Deja la cuenta PENDIENTE de cambio de contraseña.
CREATE FUNCTION pg_temp.alta(p_clave text, p_usuario text, p_rol text, p_prof text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE s uuid := gen_random_uuid(); r jsonb; u uuid; adm uuid := pg_temp.uid('adm');
BEGIN
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s, p_usuario, p_rol, p_prof));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'alta(' || p_clave || ') reservar: ' || r::text);
  u := pg_temp.au(p_clave, p_usuario || '@cardiolink.local', now(), NULL, s);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'alta(' || p_clave || ') confirmar: ' || r::text);
  RETURN u;
END $f$;

-- ===== B · alta nueva: reserva (idempotente, sin adoptar huérfanas) y confirmación =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); s1 uuid := gen_random_uuid(); s2 uuid := gen_random_uuid(); r jsonb; u uuid; rec record;
        p1 text := (SELECT id FROM t_prof WHERE n = 1); pinact text := (SELECT id FROM public.cardiolink_usuarios_catalogo_v1() WHERE NOT activo LIMIT 1);
BEGIN
  INSERT INTO t_ctx VALUES ('sol_sec1', s1::text), ('sol_med1', s2::text);
  -- B1 reservar (normaliza mayúsculas y espacios), B2 idempotencia
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s1, ' QA1U_Sec1 ', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,email}' = 'qa1u_sec1@cardiolink.local' AND r #>> '{v,estado}' = 'reservada' AND r #>> '{v,repetida}' = 'false', 'B1 reservar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s1, 'qa1u_sec1', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'B2 la misma solicitud debe ser idempotente: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s1, 'qa1u_sec1', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'SOLICITUD_DISTINTA'), 'B2 misma solicitud con otros parámetros: ' || r::text);
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE solicitud_id = s1 AND accion = 'alta_reservada') = 1, 'B2 la reserva debe auditarse una sola vez');
  -- B3 negativas de la reserva (cada una con su solicitud nueva)
  FOR rec IN SELECT * FROM (VALUES
      ('qa1u_x1', 'owner', NULL, '42501', 'CUENTA_PROTEGIDA'), ('qa1u_x2', 'admin', NULL, '42501', 'CUENTA_PROTEGIDA'), ('qa1u_x3', 'superusuario', NULL, '22023', 'PARAMETRO'),
      ('ab', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'), ('con espacio', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'), ('admin', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'),
      ('qa1u_x4', 'medico', NULL, '22023', 'PROFESIONAL_INVALIDO'), ('qa1u_x5', 'medico', 'general', '22023', 'PROFESIONAL_INVALIDO'), ('qa1u_x6', 'medico', 'no_existe_qa1u', '22023', 'PROFESIONAL_INVALIDO'),
      ('qa1u_x7', 'secretaria', p1, '22023', 'PARAMETRO'), ('qa1u_sec1', 'secretaria', NULL, '23505', 'ALTA_EN_CURSO'), ('qa1u_nadie', 'secretaria', NULL, '23505', 'CUENTA_AUTH_EXISTE'),
      ('qa1u_sec_ext', 'secretaria', NULL, '23505', 'USUARIO_EXISTE'), ('humberto', 'secretaria', NULL, '22023', 'CHOQUE_LEGACY'), ('matias', 'secretaria', NULL, '22023', 'CHOQUE_LEGACY'),
      ('qa1u_x9', 'medico', pinact, '22023', 'PROFESIONAL_INVALIDO')) v(usuario, rol, prof, estado, hint) LOOP
    CONTINUE WHEN rec.usuario = 'qa1u_x9' AND pinact IS NULL;   -- el catálogo no tiene profesionales inactivos en este entorno
    r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), rec.usuario, rec.rol, rec.prof));
    PERFORM pg_temp.exige(pg_temp.es_err(r, rec.estado, rec.hint), 'B3 reservar ' || rec.usuario || '/' || rec.rol || ' debía fallar con ' || rec.hint || ': ' || r::text);
  END LOOP;
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL,2)', adm, gen_random_uuid(), 'qa1u_x10', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'B3 vigencia fuera de rango');
  -- B4 confirmar: sin cuenta de Auth no; con la cuenta creada DESPUÉS de la reserva sí
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, gen_random_uuid()));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'B4 confirmar sin cuenta de Auth: ' || r::text);
  u := pg_temp.au('sec1', 'qa1u_sec1@cardiolink.local', now(), NULL, s1);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND r #>> '{v,repetida}' = 'false', 'B4 confirmar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active = false AND base_role = 'secretaria' AND professional_id IS NULL AND cardiolink_user_key = 'qa1u_sec1@cardiolink.local' AND created_by = adm FROM public.cardiolink_user_roles WHERE user_id = u), 'B4 la cuenta debe nacer INACTIVA (hasta cambiar la contraseña), con la clave = correo y el alta atribuida al administrador');
  PERFORM pg_temp.exige((SELECT debe_cambiar AND activar_al_confirmar AND expira_en > now() AND emitida_por = adm FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u), 'B4 credencial pendiente');
  PERFORM pg_temp.exige((SELECT estado = 'confirmada' AND user_id = u FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = s1), 'B4 reserva confirmada');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND actor = adm AND origen = 'servicio' AND solicitud_id = s1) = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion IN ('alta_confirmada', 'credencial_emitida')) = 2, 'B4 auditoría del alta (rol_alta del trigger con actor y solicitud, alta_confirmada, credencial_emitida)');
  PERFORM pg_temp.exige(r #>> '{v,emision_id}' = pg_temp.emision(u)::text, 'B4 la confirmación devuelve la emisión que la Edge Function debe citar al confirmar el cambio');
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'B4 una cuenta pendiente de cambio de contraseña NO debe tener acceso (la RLS le ve rol NULL)');
  r := pg_temp.run('authenticated', u, 'public.cardiolink_mi_credencial_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND r #>> '{v,debe_cambiar}' = 'true', 'B4 mi_credencial de la cuenta pendiente: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'B5 confirmar repetido idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, pg_temp.uid('nadie')));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B5 confirmar con OTRA cuenta una reserva ya confirmada');
  -- B5 médico vinculado a un profesional del catálogo; el profesional queda ocupado
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s2, 'qa1u_med1', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B5 reservar médico: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), 'qa1u_med1b', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'ALTA_EN_CURSO'), 'B5 el mismo profesional con una reserva en curso: ' || r::text);
  u := pg_temp.au('med1', 'qa1u_med1@cardiolink.local', now(), NULL, s2);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s2, u));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B5 confirmar médico: ' || r::text);
  PERFORM pg_temp.exige((SELECT professional_id = p1 AND base_role = 'medico' AND NOT active FROM public.cardiolink_user_roles WHERE user_id = u), 'B5 el médico queda vinculado al profesional e inactivo hasta cambiar la contraseña');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), 'qa1u_med1c', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'PROFESIONAL_OCUPADO'), 'B5 profesional ya vinculado: ' || r::text);
  INSERT INTO t_res VALUES ('B1-B5 alta nueva: reserva idempotente y normalizada; rechazos (protegidas, rol, usuario, profesional, secretaría con profesional, alta en curso, cuenta Auth existente, usuario existente, choque con la configuración legacy); confirmación crea el rol INACTIVO + credencial pendiente + auditoría; médico vinculado y profesional ocupado');
END $t$;

DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); adm2 uuid := pg_temp.uid('adm2'); r jsonb; u uuid; s uuid;
BEGIN
  -- B6 la confirmación NUNCA adopta una cuenta que no sea la creada para esta reserva
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec3', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 3');
  u := pg_temp.au('sec3', 'qa1u_sec3@cardiolink.local', now() - interval '1 day', NULL, s);   -- cuenta ANTERIOR a la reserva con ese correo (aun con el vínculo a la solicitud)
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_PREEXISTENTE'), 'B6 no debe adoptar una cuenta anterior a la reserva: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec4', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 4');
  u := pg_temp.au('sec4', 'qa1u_sec4@cardiolink.local', now(), now(), s);   -- ya inició sesión
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_PREEXISTENTE'), 'B6 cuenta que ya inició sesión: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec5', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 5');
  u := pg_temp.au('sec5', 'otro_correo_qa1u@cardiolink.local', now(), NULL, s);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'B6 correo distinto al reservado: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm2, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'B6 otro administrador no confirma la reserva ajena: ' || r::text);
  -- B6b una cuenta con el correo reservado que NO fue creada por esta solicitud (sin vínculo o vinculada a otra) tampoco se adopta
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec8', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6b reservar 8');
  u := pg_temp.au('sec8', 'qa1u_sec8@cardiolink.local');   -- sin app_metadata de la solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_NO_VINCULADA'), 'B6b cuenta sin vínculo a la solicitud: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec11', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6b reservar 11');
  u := pg_temp.au('sec11', 'qa1u_sec11@cardiolink.local', now(), NULL, gen_random_uuid());   -- vinculada a OTRA solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_NO_VINCULADA'), 'B6b cuenta vinculada a otra solicitud: ' || r::text);
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE cardiolink_user_key IN ('qa1u_sec3@cardiolink.local', 'qa1u_sec4@cardiolink.local', 'qa1u_sec5@cardiolink.local', 'qa1u_sec8@cardiolink.local', 'qa1u_sec11@cardiolink.local')), 'B6 no debió crearse ningún rol');
  -- reserva vencida: no se confirma y libera el usuario
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 6');
  UPDATE public.cardiolink_usuarios_altas_v1 SET creada_en = now() - interval '2 hours', vence_en = now() - interval '1 hour' WHERE solicitud_id = s;
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, gen_random_uuid()));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'RESERVA_VENCIDA'), 'B6 reserva vencida: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'RESERVA_VENCIDA'), 'B6 repetir una reserva vencida con la misma solicitud no la revive: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_sec6', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 tras vencer, el usuario queda libre para una reserva nueva: ' || r::text);
  PERFORM pg_temp.exige((SELECT estado FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = s) = 'vencida', 'B6 la reserva vencida debe quedar marcada "vencida" por la reserva siguiente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B6 una solicitud vencida ya cerrada no se reutiliza: ' || r::text);
  -- B7 cancelar: libera usuario y profesional; idempotente; no cancela lo confirmado ni lo ajeno
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B7 reservar');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm2, s)); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'B7 cancelar reserva ajena');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, s)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'cancelada', 'B7 cancelar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, s)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false', 'B7 cancelar repetido idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 una solicitud cancelada no se reutiliza: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B7 tras cancelar el usuario queda libre');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, pg_temp.au('sec7', 'qa1u_sec7@cardiolink.local', now(), NULL, s))); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 confirmar una reserva cancelada');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, (SELECT v::uuid FROM t_ctx WHERE k = 'sol_sec1'))); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 cancelar una reserva confirmada');
  INSERT INTO t_res VALUES ('B6-B7 una cuenta preexistente (anterior a la reserva, con ingresos, con otro correo, sin vínculo con la solicitud o vinculada a otra) NUNCA se adopta en el alta; una solicitud vencida o cancelada no se reutiliza; reserva vencida y cancelada liberan el usuario; cancelación idempotente y acotada al administrador y al estado');
END $t$;

-- ===== C · incorporación EXPLÍCITA de cuentas de Auth preexistentes (p. ej. Humberto) =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u uuid := pg_temp.uid('pre'); s uuid := gen_random_uuid(); r jsonb; x uuid; rec record; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  -- la cuenta huérfana aparece en el listado de cuentas sin rol y es incorporable
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = u AND (c ->> 'incorporable')::boolean AND NOT (c ->> 'en_alta_en_curso')::boolean), 'C0 la cuenta huérfana debe figurar como incorporable: ' || left(r::text, 200));
  -- negativas
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'otro@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CONFIRMACION_NO_COINCIDE'), 'C1 la confirmación del correo debe coincidir: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'admin'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'C1 no se incorporan owner/admin: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, s, u, 'qa1u_pre@cardiolink.local', 'secretaria', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'C1 la secretaría no lleva profesional: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'medico'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PROFESIONAL_INVALIDO'), 'C1 médico sin profesional: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, gen_random_uuid(), 'x@y.z', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'C1 cuenta inexistente');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), pg_temp.uid('sec_ext'), 'qa1u_sec_ext@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'USUARIO_EXISTE'), 'C1 una cuenta que ya tiene rol no se incorpora: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, gen_random_uuid(), pg_temp.uid('nadie'), 'qa1u_nadie@cardiolink.local', 'medico', (SELECT professional_id FROM public.cardiolink_user_roles WHERE user_id = pg_temp.uid('med1'))));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'PROFESIONAL_OCUPADO'), 'C1 profesional ocupado: ' || r::text);
  -- cuentas no incorporables
  FOR rec IN SELECT * FROM (VALUES ('bloq', 'UPDATE auth.users SET banned_until = now() + interval ''1 day'' WHERE id = %L', '55000', 'CUENTA_BLOQUEADA'),
                                   ('sso', 'UPDATE auth.users SET is_sso_user = true WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA'),
                                   ('anon', 'UPDATE auth.users SET is_anonymous = true WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA'),
                                   ('elim', 'UPDATE auth.users SET deleted_at = now() WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA')) v(clave, sql, estado, hint) LOOP
    x := pg_temp.au('c_' || rec.clave, 'qa1u_c_' || rec.clave || '@cardiolink.local', now() - interval '5 days');
    EXECUTE format(rec.sql, x);
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'qa1u_c_' || rec.clave || '@cardiolink.local', 'secretaria'));
    PERFORM pg_temp.exige(pg_temp.es_err(r, rec.estado, rec.hint), 'C2 cuenta ' || rec.clave || ' no incorporable: ' || r::text);
  END LOOP;
  -- una reserva de alta en curso sobre ese correo bloquea la incorporación (y el listado la marca)
  x := pg_temp.au('enc', 'qa1u_enc@cardiolink.local', now() - interval '1 hour');
  INSERT INTO public.cardiolink_usuarios_altas_v1 (solicitud_id, actor, tipo, usuario, email, base_role, vence_en) VALUES (gen_random_uuid(), adm, 'nueva', 'qa1u_enc', 'qa1u_enc@cardiolink.local', 'secretaria', now() + interval '10 minutes');   -- alta en curso
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'qa1u_enc@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'ALTA_EN_CURSO'), 'C3 alta en curso: ' || r::text);
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = x AND (c ->> 'en_alta_en_curso')::boolean AND NOT (c ->> 'incorporable')::boolean), 'C3 el listado debe marcar la cuenta como alta en curso y no incorporable');
  -- choque con la configuración legacy: un usuario con el prefijo "matias" (dueño legacy) no puede ser secretaria
  x := pg_temp.au('legm', 'matias@qa1u.local', now() - interval '5 days');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'matias@qa1u.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CHOQUE_LEGACY'), 'C4 choque con la configuración legacy: ' || r::text);
  -- C5 incorporación correcta (correo reescrito con otras mayúsculas): queda ACTIVA, sin credencial pendiente, con auditoría; idempotente por solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'QA1U_Pre@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND r #>> '{v,repetida}' = 'false', 'C5 incorporar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active AND base_role = 'secretaria' AND cardiolink_user_key = 'qa1u_pre@cardiolink.local' AND created_by = adm FROM public.cardiolink_user_roles WHERE user_id = u)
                        AND NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u), 'C5 cuenta activa y sin credencial pendiente');
  PERFORM pg_temp.exige(pg_temp.ctx('pre') = 'secretaria', 'C5 la cuenta incorporada accede como secretaria');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'cuenta_incorporada' AND actor = adm AND solicitud_id = s) = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND actor = adm AND solicitud_id = s) = 1, 'C5 auditoría de la incorporación');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'C5 idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'medico')); PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'SOLICITUD_DISTINTA'), 'C5 misma solicitud con otros parámetros');
  -- C6 incorporación con cambio obligatorio: queda pendiente (sin acceso) con credencial
  x := pg_temp.au('pre2', NULL, now() - interval '3 days');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL,true,24)', adm, gen_random_uuid(), x, 'qa1u_pre2@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'C6 incorporar con cambio obligatorio: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('pre2') IS NULL AND (SELECT debe_cambiar AND expira_en < now() + interval '25 hours' FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = x), 'C6 pendiente y sin acceso, con vigencia de 24 h');
  -- C7 el caso de Humberto (si el profesional humberto_drago está libre): el alias "drago" coincide con él; sólo se acepta médico + ese profesional
  IF EXISTS (SELECT 1 FROM t_prof WHERE id = 'humberto_drago') THEN
    x := pg_temp.au('hum', 'drago@qa1u.local', now() - interval '60 days', now() - interval '60 days');
    r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
    PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = x AND c #>> '{coincidencias_legacy,0,id}' = 'humberto_drago' AND c #>> '{coincidencias_legacy,0,rol}' = 'medico'), 'C7 el listado debe sugerir al usuario legacy humberto_drago (médico)');
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'drago@qa1u.local', 'secretaria'));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CHOQUE_LEGACY'), 'C7 como secretaria debe chocar con el usuario legacy médico: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, gen_random_uuid(), x, 'drago@qa1u.local', 'medico', 'humberto_drago'));
    PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa', 'C7 médico + humberto_drago debe incorporarse: ' || r::text);
    INSERT INTO t_res VALUES ('C7 caso Humberto (sintético, cuenta con alias legacy): sugerido por el listado, rechazado como secretaria, incorporado como médico de humberto_drago');
  ELSE INSERT INTO t_res VALUES ('C7 omitida: el profesional humberto_drago no está libre en este entorno'); END IF;
  INSERT INTO t_res VALUES ('C0-C6 incorporación explícita: lista las huérfanas; exige reescribir el correo; rechaza owner/admin, con rol, bloqueadas, SSO, anónimas, eliminadas, alta en curso, profesional ocupado y choque legacy; activa por defecto o pendiente con cambio obligatorio; idempotente y auditada');
END $t$;

-- ===== D · cambio de contraseña temporal (server-side), activar/desactivar, restablecer, protección y concurrencia =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); sec uuid := pg_temp.uid('sec1'); med uuid := pg_temp.uid('med1'); r jsonb; rv int; m0 text; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  -- D1 la cuenta pendiente: "activar" es un no-op (sigue pendiente); sólo el servidor, tras cambiar la contraseña, la activa
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false' AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'D1 activar una pendiente no la activa: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'D1 sigue sin acceso');
  -- D2 confirmar el cambio (lo hace la Edge Function tras cambiar la contraseña en Auth)
  r := pg_temp.cambiar(sec);
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'activa', 'D2 confirmar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active FROM public.cardiolink_user_roles WHERE user_id = sec) AND (SELECT NOT debe_cambiar AND cambiada_en IS NOT NULL FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D2 cuenta activa y credencial resuelta');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'credencial_confirmada' AND actor = sec AND origen = 'usuario') = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'activar' AND actor = sec AND origen = 'usuario') = 1, 'D2 auditoría (credencial_confirmada y activar, actor = la propia cuenta, origen usuario)');
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria', 'D2 ahora accede como secretaria');
  r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false' AND r #>> '{v,estado}' = 'activa', 'D2 confirmar es idempotente');
  -- REGLA: las asociaciones son opcionales. Una secretaria sin médicos asociados está activa pero no ve ningún profesional (no se amplían sus permisos)
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria' AND pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = '[]'::jsonb AND (SELECT count(*) FROM public.cardiolink_secretaria_medicos WHERE secretaria_user_id = sec) = 0, 'D2 secretaria activa SIN asociaciones: accede pero no ve profesionales (sin permisos ampliados)');
  r := pg_temp.run('authenticated', sec, 'public.cardiolink_mi_credencial_v1()'); PERFORM pg_temp.exige(r #>> '{v,estado}' = 'activa' AND r #>> '{v,debe_cambiar}' = 'false', 'D2 mi_credencial tras el cambio');
  -- D3 asociaciones reutilizadas (RPC original de p1): exigen rol ACTIVO en ambas cuentas
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_asociar_secretaria_medico_v1(%L,%L,true)', sec, med));
  PERFORM pg_temp.exige(pg_temp.es_err(r, 'P0001') AND r ->> 'msg' LIKE '%rol activo%', 'D3 no se asocia a un médico que todavía no cambió la contraseña (inactivo): ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.cambiar(med)) AND pg_temp.ctx('med1') = 'medico' AND NOT EXISTS (SELECT 1 FROM public.cardiolink_secretaria_medicos WHERE medico_user_id = med), 'D3 confirmar el médico: queda activo y trabaja SIN secretaria asociada');
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_asociar_secretaria_medico_v1(%L,%L,true)', sec, med));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,ok}' = 'true', 'D3 asociar con la RPC original: ' || r::text);
  r := pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r -> 'v' = to_jsonb(ARRAY[p1]), 'D3 la secretaria ve al profesional autorizado: ' || r::text);
  -- D4 desactivar: sin acceso inmediato; las asociaciones se CONSERVAN; idempotente aun con revisión vieja
  m0 := pg_temp.asoc_md5(); rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s,%L)', adm, sec, rv, 'prueba de desactivación'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'desactivada' AND (r #>> '{v,revision}')::int = rv + 1, 'D4 desactivar: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'D4 la cuenta desactivada no tiene acceso');
  PERFORM pg_temp.exige(pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = '[]'::jsonb, 'D4 desactivada: sin profesionales autorizados');
  PERFORM pg_temp.exige(pg_temp.asoc_md5() = m0, 'D4 las asociaciones deben conservarse idénticas al desactivar');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'desactivar' AND actor = adm AND origen = 'servicio' AND motivo = 'prueba de desactivación') = 1, 'D4 auditoría de la desactivación con actor y motivo');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, rv)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false', 'D4 desactivar de nuevo es idempotente (aun con revisión vieja)');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1') - 1)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION') AND pg_temp.ctx('sec1') IS NULL, 'D4 reactivar con revisión vieja debe rechazarse y no activar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,NULL)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION') AND pg_temp.ctx('sec1') IS NULL, 'D4 reactivar sin revisión debe rechazarse: ' || r::text);
  -- D5 reactivar: vuelve el acceso y las asociaciones vigentes
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'activa', 'D5 reactivar: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria' AND pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = to_jsonb(ARRAY[p1]) AND pg_temp.asoc_md5() = m0, 'D5 acceso y asociaciones restaurados');
  -- D6 concurrencia: revisión vieja o ausente en un cambio real => 40001 REVISION
  rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, rv - 1)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D6 revisión vieja: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,NULL)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D6 revisión ausente: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria', 'D6 los rechazos no cambian nada');
  -- D7 cuentas protegidas y objetivos inválidos
  FOREACH m0 IN ARRAY ARRAY['adm2', 'own', 'adm'] LOOP
    r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 desactivar ' || m0 || ': ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 activar ' || m0);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 restablecer ' || m0);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', pg_temp.uid(m0), gen_random_uuid(), gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 confirmar sobre ' || m0);
  END LOOP;
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', adm, gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'NO_ENCONTRADO'), 'D7 cuenta sin rol');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,NULL,1)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'D7 estado nulo');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', pg_temp.uid('nadie'), gen_random_uuid(), gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 confirmar sobre una cuenta sin rol');
  -- D8 restablecimiento administrativo: la cuenta queda SIN acceso hasta que el titular cambie la nueva contraseña
  rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, rv - 1, 'olvidó la contraseña')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D8 restablecer con revisión vieja');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, rv, 'olvidó la contraseña'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'D8 restablecer: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL AND (SELECT debe_cambiar AND activar_al_confirmar FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8 sin acceso hasta el cambio; se reactivará al confirmar');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'credencial_emitida' AND actor = adm AND motivo = 'olvidó la contraseña') = 1, 'D8 auditoría del restablecimiento');
  PERFORM pg_temp.exige(pg_temp.asoc_md5() = pg_temp.asoc_md5() AND (SELECT count(*) FROM public.cardiolink_secretaria_medicos WHERE secretaria_user_id = sec AND activo) = 1, 'D8 las asociaciones siguen vigentes');
  PERFORM pg_temp.exige(pg_temp.es_err(pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,172801)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))), '22023', 'PARAMETRO'), 'D8 enfriamiento fuera de rango');
  -- D8c contra el riesgo de un JWT/sesión anterior al restablecimiento: la confirmación exige la emisión vigente, una sesión nueva y que no quede ninguna sesión anterior viva
  DECLARE e1 uuid := pg_temp.emision(sec); s_old uuid; s_new uuid; s_aj uuid; BEGIN
    SELECT id INTO s_old FROM auth.sessions WHERE user_id = sec LIMIT 1;   -- la sesión del paso D2 (anterior al restablecimiento)
    UPDATE auth.sessions SET created_at = now() - interval '1 hour' WHERE id = s_old;
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_old)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_ANTERIOR') AND pg_temp.ctx('sec1') IS NULL, 'D8c una sesión anterior al restablecimiento NO confirma: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_INVALIDA'), 'D8c sesión inexistente: ' || r::text);
    s_aj := pg_temp.sesion(pg_temp.uid('med1'));
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_aj)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_INVALIDA'), 'D8c sesión de OTRA cuenta: ' || r::text);
    s_new := pg_temp.sesion(sec);   -- sesión nueva, pero la anterior sigue viva (la Edge Function no la revocó)
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESIONES_ANTERIORES') AND pg_temp.ctx('sec1') IS NULL, 'D8c con una sesión anterior viva NO se habilita: ' || r::text);
    UPDATE auth.sessions SET not_after = now() - interval '1 second' WHERE id = s_old;   -- vencida: ya no cuenta como viva
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, gen_random_uuid(), s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_CAMBIO'), 'D8c emisión equivocada: ' || r::text);
    -- restablecimiento doble (carrera entre el cambio del usuario y un nuevo restablecimiento del administrador): la confirmación de la emisión vieja se rechaza
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec), 'segundo restablecimiento')); PERFORM pg_temp.exige(pg_temp.ok(r) AND pg_temp.emision(sec) <> e1, 'D8c el segundo restablecimiento cambia la emisión: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_CAMBIO') AND pg_temp.ctx('sec1') IS NULL, 'D8c confirmar con la emisión VIEJA tras otro restablecimiento: ' || r::text);
    -- enfriamiento opcional: la cuenta no se habilita antes de la hora indicada
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L,72,3600)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec), 'sospecha de compromiso')); PERFORM pg_temp.exige(pg_temp.ok(r), 'D8d restablecer con enfriamiento: ' || r::text);
    r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ENFRIAMIENTO') AND pg_temp.ctx('sec1') IS NULL, 'D8d antes de la hora de habilitación no se activa: ' || r::text);
    UPDATE public.cardiolink_usuarios_credenciales_v1 SET activable_desde = emitida_en WHERE user_id = sec;   -- (simula que pasó la hora)
    r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec1') = 'secretaria', 'D8d cumplido el enfriamiento y con la sesión limpia, se habilita: ' || r::text);
    -- D8e ventana residual CALCULADA a partir de la actividad real de las sesiones que existían al restablecer (vigencia del JWT informada: 8 h = 28800 s)
    DELETE FROM auth.sessions WHERE user_id = sec;
    INSERT INTO auth.sessions (id, user_id, created_at, updated_at, refreshed_at) VALUES (gen_random_uuid(), sec, now() - interval '30 days', now() - interval '20 days', (now() - interval '9 hours') AT TIME ZONE 'UTC');   -- última actividad hace 9 h: ya no puede haber tokens vigentes
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,28800)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde = emitida_en FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sesión inactiva hace 9 h con JWT de 8 h: sin espera: ' || r::text);
    DELETE FROM auth.sessions WHERE user_id = sec;
    INSERT INTO auth.sessions (id, user_id, created_at, updated_at, refreshed_at) VALUES (gen_random_uuid(), sec, now() - interval '30 days', now() - interval '20 days', (now() - interval '2 hours') AT TIME ZONE 'UTC');   -- activa hace 2 h: un token podría vivir hasta 6 h más
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,28800)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde - emitida_en BETWEEN interval '5 hours 59 minutes' AND interval '6 hours 1 minute' FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sesión activa hace 2 h con JWT de 8 h: espera de ~6 h: ' || r::text);
    DELETE FROM auth.sessions WHERE user_id = sec; PERFORM pg_temp.sesion(sec, now());
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,100)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'D8e vigencia de JWT fuera de rango');
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde = emitida_en FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sin informar la vigencia (olvido de contraseña) no hay espera: ' || r::text);
    PERFORM pg_temp.cambiar(sec);   -- deja la cuenta como estaba para el resto de la suite
  END;
  -- D8b una cuenta DESACTIVADA por el administrador no se reactiva sola al restablecer ni al cambiar la contraseña
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, pg_temp.rev('sec1')))), 'D8b desactivar');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, sec, pg_temp.rev('sec1'))); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada', 'D8b restablecer una desactivada la deja desactivada: ' || r::text);
  r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada' AND pg_temp.ctx('sec1') IS NULL, 'D8b cambiar la contraseña no reactiva una cuenta desactivada: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1'))); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec1') = 'secretaria', 'D8b reactivar explícitamente');
  INSERT INTO t_res VALUES ('D1-D8 ciclo de vida: la cuenta nueva/restablecida NO tiene acceso hasta que el servidor confirma el cambio de contraseña; desactivar/reactivar con revisión e idempotencia; asociaciones conservadas (hash idéntico) y restauradas; owner/admin protegidos; una cuenta desactivada no se reactiva sola');
END $t$;

DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u9 uuid; u10 uuid; r jsonb;
BEGIN
  -- D9 pendiente + desactivación del administrador antes del primer ingreso
  u9 := pg_temp.alta('sec9', 'qa1u_sec9', 'secretaria');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u9, pg_temp.rev('sec9')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'desactivada', 'D9 desactivar una pendiente: ' || r::text);
  PERFORM pg_temp.exige((SELECT NOT activar_al_confirmar FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u9) AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u9 AND accion = 'desactivar' AND actor = adm) = 1, 'D9 bandera y auditoría explícita');
  r := pg_temp.cambiar(u9);
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada' AND pg_temp.ctx('sec9') IS NULL, 'D9 al cambiar la contraseña NO se activa (la desactivó el administrador): ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, u9, pg_temp.rev('sec9')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec9') = 'secretaria', 'D9 reactivar: ' || r::text);
  -- D10 pendiente desactivada y luego reactivada => vuelve a pendiente (no salta el cambio obligatorio)
  u10 := pg_temp.alta('sec10', 'qa1u_sec10', 'secretaria');
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u10, pg_temp.rev('sec10')))), 'D10 desactivar pendiente');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, u10, pg_temp.rev('sec10')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND pg_temp.ctx('sec10') IS NULL, 'D10 reactivar una pendiente no salta el cambio obligatorio: ' || r::text);
  -- D11 contraseña temporal vencida: no se confirma; hay que restablecer
  UPDATE public.cardiolink_usuarios_credenciales_v1 SET emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour' WHERE user_id = u10;
  r := pg_temp.cambiar(u10);
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_VENCIDA') AND pg_temp.ctx('sec10') IS NULL, 'D11 credencial vencida: ' || r::text);
  PERFORM pg_temp.exige((SELECT x ->> 'estado' FROM jsonb_array_elements(pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()') #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u10) = 'password_temporal_vencida', 'D11 el listado distingue "contraseña temporal vencida" de "pendiente" y de "desactivada"');
  PERFORM pg_temp.exige(pg_temp.run('authenticated', u10, 'public.cardiolink_mi_credencial_v1()') #>> '{v,estado}' = 'password_temporal_vencida', 'D11 mi_credencial informa password_temporal_vencida');
  r := pg_temp.run('authenticated', u10, 'public.cardiolink_mi_credencial_v1()'); PERFORM pg_temp.exige(r #>> '{v,vencida}' = 'true', 'D11 mi_credencial informa la vencida');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,48)', adm, u10, pg_temp.rev('sec10'))); PERFORM pg_temp.exige(pg_temp.ok(r), 'D11 restablecer: ' || r::text);
  r := pg_temp.cambiar(u10); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec10') = 'secretaria', 'D11 tras restablecer y cambiar, queda activa: ' || r::text);
  -- D12 los cinco estados son inequívocos en el listado (activa / pendiente / contraseña temporal vencida / desactivada / protegida)
  DECLARE u12 uuid; u13 uuid; BEGIN
    u12 := pg_temp.alta('sec12', 'qa1u_sec12', 'secretaria');
    u13 := pg_temp.alta('sec13', 'qa1u_sec13', 'secretaria'); PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u13, pg_temp.rev('sec13')))), 'D12 desactivar sec13');
    r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()');
    PERFORM pg_temp.exige((SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u12) = 'pendiente_cambio_password'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u13) = 'desactivada'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u9) = 'activa'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = adm) = 'protegida'
                          AND (SELECT count(DISTINCT x ->> 'estado') FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid IN (u12, u13, u9, adm, u10)) = 4, 'D12 estados distintos e inequívocos: ' || (SELECT string_agg(DISTINCT x ->> 'estado', ',') FROM jsonb_array_elements(r #> '{v,cuentas}') x));
    -- una desactivada por el administrador, con la contraseña temporal vencida, SIGUE siendo desactivada (no se confunde con la vencida)
    UPDATE public.cardiolink_usuarios_credenciales_v1 SET emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour' WHERE user_id = u13;
    PERFORM pg_temp.exige(pg_temp.run('authenticated', u13, 'public.cardiolink_mi_credencial_v1()') #>> '{v,estado}' = 'desactivada', 'D12 desactivada + temporal vencida sigue siendo desactivada');
  END;
  INSERT INTO t_res VALUES ('D9-D11 pendientes: desactivada por el administrador no se activa sola; reactivarla no salta el cambio obligatorio; contraseña temporal vencida se rechaza y se resuelve restableciendo');
END $t$;

-- ===== E · lecturas (owner/admin autenticado) =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); r jsonb; c jsonb; txt text; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r), 'E1 listar: ' || left(r::text, 200));
  txt := lower(r::text);
  PERFORM pg_temp.exige(txt !~ '(encrypted|hash|token|"password"|"secret"|"contrase)', 'E1 el listado no debe exponer contraseñas, hashes ni tokens');
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('sec1');
  PERFORM pg_temp.exige(c ->> 'usuario' = 'qa1u_sec1' AND c ->> 'rol' = 'secretaria' AND c ->> 'estado' = 'activa' AND (c ->> 'activo')::boolean AND NOT (c ->> 'protegida')::boolean AND (c ->> 'asociaciones')::int = 1
                        AND (c #>> '{credencial,debe_cambiar}')::boolean = false AND (c #>> '{auth,existe}')::boolean AND c ->> 'email' = 'qa1u_sec1@cardiolink.local', 'E1 ficha de la secretaría: ' || c::text);
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('med1');
  PERFORM pg_temp.exige(c ->> 'profesional_id' = p1 AND c ->> 'profesional_nombre' IS NOT NULL AND (c ->> 'asociaciones')::int = 1 AND c ->> 'estado' = 'activa', 'E1 ficha del médico con el nombre del profesional del catálogo: ' || c::text);
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('adm2');
  PERFORM pg_temp.exige(c ->> 'estado' = 'protegida' AND (c ->> 'protegida')::boolean AND c ->> 'rol' = 'admin', 'E1 las cuentas owner/admin figuran como protegidas');
  PERFORM pg_temp.exige(jsonb_array_length(r #> '{v,cuentas}') = (SELECT count(*) FROM public.cardiolink_user_roles), 'E1 el listado incluye TODAS las cuentas con rol (activas e inactivas)');
  -- cuentas sin rol
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND jsonb_array_length(r #> '{v,cuentas}') = (SELECT count(*) FROM auth.users u WHERE NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.user_id = u.id)), 'E2 cuentas sin rol: debe listar exactamente las de Auth sin fila de rol');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid IN (pg_temp.uid('sec1'), pg_temp.uid('pre'), pg_temp.uid('adm'))), 'E2 no deben aparecer cuentas con rol');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('nadie') AND (x ->> 'incorporable')::boolean), 'E2 la cuenta sin rol incorporable debe figurar');
  PERFORM pg_temp.exige(lower(r::text) NOT LIKE '%encrypted%' AND lower(r::text) NOT LIKE '%token%' AND lower(r::text) NOT LIKE '%hash%', 'E2 sin secretos');
  -- profesionales disponibles
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_profesionales_disponibles_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (p1, 'general')), 'E3 no debe ofrecer al profesional ocupado ni a "general": ' || left(r::text, 200));
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (SELECT professional_id FROM public.cardiolink_user_roles WHERE professional_id IS NOT NULL)), 'E3 ninguno ya vinculado');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (SELECT id FROM public.cardiolink_usuarios_catalogo_v1() WHERE NOT activo)), 'E3 ninguno inactivo');
  IF EXISTS (SELECT 1 FROM t_prof WHERE n = 2) THEN
    PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' = (SELECT id FROM t_prof WHERE n = 2)), 'E3 un profesional libre y activo debe ofrecerse');
  END IF;
  -- historial
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuarios_historial_v1(%L, 50)', pg_temp.uid('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND jsonb_array_length(r -> 'v') >= 8, 'E4 historial de la cuenta: ' || left(r::text, 200));
  PERFORM pg_temp.exige((SELECT bool_and((a ->> 'id')::bigint > (b ->> 'id')::bigint) FROM jsonb_array_elements(r -> 'v') WITH ORDINALITY a(a, i) JOIN jsonb_array_elements(r -> 'v') WITH ORDINALITY b(b, j) ON j = i + 1), 'E4 ordenado del más reciente al más antiguo');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'v') x WHERE x ->> 'accion' = 'rol_alta' AND x ->> 'actor_usuario' = 'qa1u_adm' AND x ->> 'origen' = 'servicio'), 'E4 el historial identifica al administrador que hizo el alta');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 3)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') = 3, 'E4 límite');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 0)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') = 1, 'E4 límite mínimo 1');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 100000)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') <= 200, 'E4 límite máximo 200');
  INSERT INTO t_res VALUES ('E1-E4 lecturas: listado completo (activas e inactivas, protegidas marcadas, profesional con nombre, asociaciones, credencial y estado de Auth) sin secretos; cuentas de Auth sin rol; profesionales realmente disponibles; historial ordenado, acotado y con el administrador identificado');
END $t$;

-- ===== F · auditoría de cambios manuales y de pasos de Auth =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u uuid; r jsonb; n0 int; n1 int;
BEGIN
  u := pg_temp.au('man'); PERFORM pg_temp.rol('man', 'secretaria', true);
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND origen = 'sql' AND actor IS NULL) = 1, 'F1 un alta manual por SQL se audita (origen sql, actor NULL)');
  UPDATE public.cardiolink_user_roles SET professional_id = 'qa1u_prof_manual' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET base_role = 'medico' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET cardiolink_user_key = 'qa1u_man_nuevo@cardiolink.local' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET active = false WHERE user_id = u;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND origen = 'sql' AND actor IS NULL AND accion IN ('cambio_profesional', 'cambio_rol', 'cambio_clave', 'desactivar')) = 4, 'F1 cada tipo de cambio manual genera su evento');
  SELECT count(*) INTO n0 FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET active = active WHERE user_id = u;   -- sólo sellos de revisión: no es un cambio de negocio
  SELECT count(*) INTO n1 FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u;
  PERFORM pg_temp.exige(n0 = n1, 'F2 un UPDATE sin cambios de negocio no debe generar evento');
  PERFORM pg_temp.exige((SELECT (despues ->> 'rol') = 'medico' AND (antes ->> 'rol') = 'secretaria' FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'cambio_rol'), 'F2 el evento guarda antes y después');
  DELETE FROM public.cardiolink_user_roles WHERE user_id = u;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_baja' AND origen = 'sql') = 1, 'F2 la baja manual se audita (los eventos sobreviven al borrado de la cuenta)');
  -- pasos de Auth registrados por la Edge Function (sin secretos)
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', '{"paso":"ban","intento":"1"}'));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 evento de Auth: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,false,%L)', adm, pg_temp.uid('sec1'), 'auth_desbloqueo', '{"codigo":"timeout"}')); PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 evento fallido');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec1'), 'auth_password_cambiada')); PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 la propia cuenta registra su cambio de contraseña: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec_ext'), 'auth_password_cambiada')); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'F3 una cuenta no registra eventos ajenos');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec1'), 'auth_bloqueo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'F3 una cuenta no se registra un bloqueo');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', adm, pg_temp.uid('sec1'), 'borrar_todo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 acción no permitida');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', '{"password":"x"}')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 detalle con clave no permitida');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', jsonb_build_object('codigo', repeat('x', 200))::text)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 detalle demasiado largo');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,NULL)', adm, pg_temp.uid('sec1'), 'auth_bloqueo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 resultado nulo');
  INSERT INTO t_res VALUES ('F1-F3 auditoría: los cambios manuales por SQL se registran (origen sql, actor NULL) con antes/después; sin cambios de negocio no hay evento; los pasos de Auth se registran con detalle acotado y sin secretos; una cuenta sólo registra su propio cambio de contraseña');
END $t$;

-- ===== G · el módulo no guarda secretos, no toca Auth ni sesiones y no escribe la configuración legacy =====
DO $t$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM information_schema.columns WHERE table_schema = 'public' AND table_name LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' AND column_name ~* '(pass|hash|token|secret|clave|credential_value|salt)';
  PERFORM pg_temp.exige(n = 0, 'G1 ninguna columna de las tablas del módulo puede guardar contraseñas, hashes, tokens ni secretos (' || n || ')');
  SELECT count(*) INTO n FROM public.cardiolink_usuarios_eventos_v1 e, jsonb_each(coalesce(e.despues, '{}'::jsonb) || coalesce(e.antes, '{}'::jsonb)) kv WHERE kv.key ~* '(password|hash|token|secret|encrypted)';
  PERFORM pg_temp.exige(n = 0, 'G1 ningún evento contiene claves de secretos (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(insert\s+into|update|delete\s+from)\s+(auth\.|"auth"\.)';
  PERFORM pg_temp.exige(n = 0, 'G2 ninguna función del módulo escribe en el esquema auth (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(refresh_tokens|auth\.identities|encrypted_password)';
  PERFORM pg_temp.exige(n = 0, 'G2 ninguna función del módulo toca tokens, identidades ni contraseñas de Auth (' || n || ')');
  -- auth.sessions: SÓLO se LEE (nunca se escribe: ya lo garantiza el chequeo anterior) y sólo en credencial_confirmar_v1
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc ~* 'auth\.sessions' AND p.proname NOT IN ('cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_credencial_emitir_v1');
  PERFORM pg_temp.exige(n = 0, 'G2 sólo credencial_confirmar_v1 y credencial_emitir_v1 leen auth.sessions (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(insert\s+into|update|delete\s+from)\s+public\.cardiolink_(atenciones|secretaria_medicos|secretaria_medicos_eventos_v1|pacientes|hc_)';
  PERFORM pg_temp.exige(n = 0, 'G3 ninguna función del módulo escribe la configuración legacy, las asociaciones ni datos clínicos (' || n || ')');
  PERFORM pg_temp.exige((SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') = (SELECT v FROM t_ctx WHERE k = 'cfg'), 'G3 la configuración legacy debe quedar idéntica tras toda la suite');
  INSERT INTO t_res VALUES ('G1-G3 sin secretos en tablas ni eventos; ninguna función escribe en Auth (ni sesiones, tokens, identidades o contraseñas; las sesiones sólo se LEEN para confirmar el cambio), en asociaciones, en datos clínicos ni en la configuración legacy (hash idéntico tras la suite)');
END $t$;
