-- CardioLink · Gestión de usuarios V1 · INCREMENTAL nombres de secretarias · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_incr_nombres_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT propios: se envuelve en BEGIN ... ROLLBACK. Termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa5n_* sintéticas, el incremental aplicado y su rollback).
-- RESULTADO ESPERADO: error final "ENSAYO_NOMBRES_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No ejecutar sin autorización.
CREATE TEMP TABLE t_foto AS SELECT
 (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) AS fn,
 (SELECT md5(coalesce(string_agg(tablename || policyname || cmd || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')) AS acl,
 (SELECT md5(string_agg(table_name || ':' || column_name || ':' || data_type, '|' ORDER BY table_name, ordinal_position)) FROM information_schema.columns WHERE table_schema = 'public' AND table_name LIKE 'cardiolink\_%' ESCAPE '\') AS cols,
 (SELECT md5(coalesce(string_agg(conrelid::regclass::text || conname || pg_get_constraintdef(oid), '|' ORDER BY conrelid::regclass::text, conname), '')) FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND conname <> 'cuev1_accion') AS cons,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)) AS trg,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5n\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5n\_%' ESCAPE '\') AS cuentas,
 (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1) AS eventos,
 (SELECT count(*) FROM public.cardiolink_pacientes) AS pac,
 (SELECT count(*) FROM public.cardiolink_atenciones) AS aten;
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- Ejecuta una expresión como el rol dado (con o sin identidad JWT) y devuelve {ok, v} o {ok:false, st, hint}
CREATE FUNCTION pg_temp.como(rol text, p text, uid uuid DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE st text; h text; v text;
BEGIN
  BEGIN
    IF uid IS NOT NULL THEN PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); END IF;
    EXECUTE 'SET LOCAL ROLE ' || rol; EXECUTE 'SELECT (' || p || ')::text' INTO v; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN jsonb_build_object('ok', true, 'v', v::jsonb);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE, h = PG_EXCEPTION_HINT; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN jsonb_build_object('ok', false, 'st', st, 'hint', h);
  END;
END $f$;
CREATE FUNCTION pg_temp.nom(a uuid, u uuid, n text, ap text, r integer) RETURNS jsonb LANGUAGE sql AS $f$ SELECT pg_temp.como('service_role', format('public.cardiolink_usuario_nombre_v1(%L,%L,%L,%L,%s)', a, u, n, ap, coalesce(r::text, 'NULL'))) $f$;
DO $t$
DECLARE a uuid := gen_random_uuid(); s1 uuid := gen_random_uuid(); s2 uuid := gen_random_uuid(); m uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa5n\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa5n_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at) VALUES (a, 'qa5n_adm@cardiolink.local', now()), (s1, 'qa5n_sec1@cardiolink.local', now()), (s2, 'qa5n_sec2@cardiolink.local', now()), (m, 'qa5n_med@cardiolink.local', now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (a, 'qa5n_adm@cardiolink.local', 'admin', true), (s1, 'qa5n_sec1@cardiolink.local', 'secretaria', true), (s2, 'qa5n_sec2@cardiolink.local', 'secretaria', true), (m, 'qa5n_med@cardiolink.local', 'medico', true);
  INSERT INTO t_i VALUES ('adm', a::text), ('sec1', s1::text), ('sec2', s2::text), ('med', m::text);
END $t$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE a uuid := (SELECT v FROM t_i WHERE k = 'adm')::uuid; s1 uuid := (SELECT v FROM t_i WHERE k = 'sec1')::uuid; s2 uuid := (SELECT v FROM t_i WHERE k = 'sec2')::uuid; m uuid := (SELECT v FROM t_i WHERE k = 'med')::uuid;
        r jsonb; rev int; e int; l jsonb;
BEGIN
  SELECT revision INTO rev FROM public.cardiolink_user_roles WHERE user_id = s1;
  r := pg_temp.nom(a, s1, '  Ana   María ', ' Pérez ', rev); PERFORM pg_temp.exige((r->>'ok')::boolean AND (r->'v'->>'cambio')::boolean AND r->'v'->>'nombre' = 'Ana María' AND r->'v'->>'apellido' = 'Pérez' AND (r->'v'->>'revision')::int = rev + 1, 'N1 completar nombre de cuenta existente (normaliza y sube la revisión): ' || r::text);
  SELECT count(*) INTO e FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = s1 AND accion = 'cambio_nombre' AND actor = a AND origen = 'servicio'; PERFORM pg_temp.exige(e = 1, 'N2 un evento cambio_nombre auditado con el actor');
  r := pg_temp.nom(a, s1, 'Ana María', 'Pérez', rev + 1); PERFORM pg_temp.exige((r->>'ok')::boolean AND NOT (r->'v'->>'cambio')::boolean AND (r->'v'->>'revision')::int = rev + 1, 'N3 idempotente');
  SELECT count(*) INTO e FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = s1 AND accion = 'cambio_nombre'; PERFORM pg_temp.exige(e = 1, 'N3b sin evento nuevo');
  r := pg_temp.nom(a, s1, 'Otra', 'Persona', rev); PERFORM pg_temp.exige(NOT (r->>'ok')::boolean AND r->>'st' = '55000' AND r->>'hint' = 'REVISION', 'N4 revisión vieja: 55000/REVISION ' || r::text);
  r := pg_temp.nom(a, s2, 'Lucía', 'Gómez', NULL); PERFORM pg_temp.exige((r->>'ok')::boolean, 'N5 carga inicial sin revisión sobre una cuenta sin nombre');
  r := pg_temp.nom(a, s2, 'Pisada', 'Pisada', NULL); PERFORM pg_temp.exige(NOT (r->>'ok')::boolean AND r->>'hint' = 'REVISION', 'N6 la carga inicial no pisa un nombre ya cargado');
  r := pg_temp.nom(a, m, 'Ana', 'Pérez', NULL); PERFORM pg_temp.exige(NOT (r->>'ok')::boolean AND r->>'hint' = 'ROL_NO_APLICA', 'N7 médico: ROL_NO_APLICA');
  r := pg_temp.nom(a, a, 'Ana', 'Pérez', NULL); PERFORM pg_temp.exige(NOT (r->>'ok')::boolean AND r->>'hint' = 'ROL_NO_APLICA', 'N7b administrador: ROL_NO_APLICA');
  SELECT revision INTO rev FROM public.cardiolink_user_roles WHERE user_id = s1;
  PERFORM pg_temp.exige(NOT (pg_temp.nom(a, s1, 'Ana', '', rev)->>'ok')::boolean AND NOT (pg_temp.nom(a, s1, repeat('x', 61), 'P', rev)->>'ok')::boolean AND NOT (pg_temp.nom(a, s1, '<b>', 'P', rev)->>'ok')::boolean AND NOT (pg_temp.nom(a, s1, 'An' || chr(7) || 'a', 'P', rev)->>'ok')::boolean AND pg_temp.nom(a, s1, 'Ana', '', rev)->>'hint' = 'NOMBRE_INVALIDO', 'N8 validaciones: sólo nombre, 61 caracteres, < >, control');
  PERFORM pg_temp.exige(pg_temp.nom(s1, s2, 'Zeta', 'Zeta', rev)->>'hint' = 'ACTOR_NO_AUTORIZADO' AND pg_temp.nom(m, s2, 'Zeta', 'Zeta', rev)->>'hint' = 'ACTOR_NO_AUTORIZADO' AND pg_temp.nom(NULL, s2, 'Zeta', 'Zeta', rev)->>'hint' = 'ACTOR_NO_AUTORIZADO', 'N9 el actor se revalida: secretaria, médico y NULL no pueden');
  PERFORM pg_temp.exige((pg_temp.como('authenticated', format('public.cardiolink_usuario_nombre_v1(%L,%L,%L,%L,NULL)', a, s2, 'Z', 'Z'))->>'st') = '42501' AND (pg_temp.como('anon', format('public.cardiolink_usuario_nombre_v1(%L,%L,%L,%L,NULL)', a, s2, 'Z', 'Z'))->>'st') = '42501', 'N10 authenticated y anon no ejecutan la escritura');
  l := pg_temp.como('authenticated', 'public.cardiolink_usuarios_nombres_v1()', a); PERFORM pg_temp.exige((l->>'ok')::boolean AND l->'v'->'nombres'->(s1::text)->>'nombre' = 'Ana María' AND l->'v'->'nombres'->(s2::text)->>'apellido' = 'Gómez' AND (SELECT count(*) FROM jsonb_object_keys(l->'v'->'nombres')) = 2, 'N11 el administrador lee los nombres (sólo filas con nombre): ' || l::text);
  PERFORM pg_temp.exige(NOT (pg_temp.como('authenticated', 'public.cardiolink_usuarios_nombres_v1()', s1)->>'ok')::boolean AND NOT (pg_temp.como('authenticated', 'public.cardiolink_usuarios_nombres_v1()', m)->>'ok')::boolean AND (pg_temp.como('anon', 'public.cardiolink_usuarios_nombres_v1()')->>'st') = '42501', 'N12 la lectura es sólo owner/admin (secretaria, médico y anon no)');
  PERFORM pg_temp.exige((pg_temp.como('service_role', 'public.cardiolink_usuarios_nombres_v1()')->>'st') = '42501', 'N12b service_role no ejecuta la lectura');
  l := pg_temp.como('authenticated', 'public.cardiolink_usuarios_listar_v1()', a); PERFORM pg_temp.exige((l->>'ok')::boolean AND NOT ((l->'v'->'cuentas'->0) ? 'nombre'), 'N13 listar_v1 no cambió (no trae nombres)');
  BEGIN UPDATE public.cardiolink_user_roles SET nombre = 'A', apellido = 'B' WHERE user_id = m; PERFORM pg_temp.exige(false, 'N14 el CHECK debía impedir nombre en un médico'); EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN UPDATE public.cardiolink_user_roles SET base_role = 'medico' WHERE user_id = s1; PERFORM pg_temp.exige(false, 'N14b el CHECK debía impedir cambiar el rol de una secretaria con nombre'); EXCEPTION WHEN check_violation THEN NULL; END;
  SELECT revision INTO rev FROM public.cardiolink_user_roles WHERE user_id = s1;
  r := pg_temp.como('service_role', format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s,%L)', a, s1, rev, 'ensayo')); PERFORM pg_temp.exige((r->>'ok')::boolean AND (SELECT nombre FROM public.cardiolink_user_roles WHERE user_id = s1) = 'Ana María', 'N15 desactivar una secretaria con nombre conserva el nombre: ' || r::text);
  PERFORM pg_temp.exige(NOT has_table_privilege('authenticated', 'public.cardiolink_user_roles', 'SELECT') AND NOT has_table_privilege('anon', 'public.cardiolink_user_roles', 'SELECT'), 'N16 la tabla de roles sigue sin acceso directo para clientes');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_user_roles WHERE nombre IS NOT NULL AND cardiolink_user_key NOT LIKE 'qa5n\_%' ESCAPE '\') = 0, 'N17 ninguna cuenta real recibió nombre');
  BEGIN INSERT INTO public.cardiolink_usuarios_eventos_v1 (user_id, accion, origen) VALUES (s1, 'accion_inventada', 'sql'); PERFORM pg_temp.exige(false, 'N18 la auditoría debía rechazar acciones desconocidas'); EXCEPTION WHEN check_violation THEN NULL; END;
END $f$;
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $f$
DECLARE f t_foto%ROWTYPE;
BEGIN
  SELECT * INTO f FROM t_foto;
  PERFORM pg_temp.exige(to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NULL AND to_regprocedure('public.cardiolink_usuarios_nombres_v1()') IS NULL, 'R0 las funciones se retiraron');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido')), 'R1 las columnas se retiraron');
  PERFORM pg_temp.exige((SELECT fn FROM t_foto) = (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace), 'R2 funciones idénticas a las de antes (código, privilegios, configuración)');
  PERFORM pg_temp.exige((SELECT cols FROM t_foto) = (SELECT md5(string_agg(table_name || ':' || column_name || ':' || data_type, '|' ORDER BY table_name, ordinal_position)) FROM information_schema.columns WHERE table_schema = 'public' AND table_name LIKE 'cardiolink\_%' ESCAPE '\'), 'R3 columnas idénticas');
  PERFORM pg_temp.exige((SELECT cons FROM t_foto) = (SELECT md5(coalesce(string_agg(conrelid::regclass::text || conname || pg_get_constraintdef(oid), '|' ORDER BY conrelid::regclass::text, conname), '')) FROM pg_constraint WHERE connamespace = 'public'::regnamespace AND conname <> 'cuev1_accion'), 'R4 restricciones idénticas (salvo cuev1_accion, que conserva cambio_nombre a propósito)');
  PERFORM pg_temp.exige((SELECT acl FROM t_foto) = (SELECT md5(coalesce(string_agg(relname || coalesce(relacl::text,''), '|' ORDER BY relname), '')) FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')), 'R5 privilegios de tablas idénticos');
  PERFORM pg_temp.exige((SELECT trg FROM t_foto) = (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)), 'R6 triggers idénticos');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE accion = 'cambio_nombre') = 2, 'R7 la auditoría conserva los eventos cambio_nombre tras el rollback (append-only)');
END $f$;
-- ===== APLICAR el incremental REAL =====
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL (PROPUESTA, NO EJECUTAR sin autorización) · nombre y apellido de las secretarias (opción A del Bloque 4)
-- POR QUÉ: el servidor no guarda hoy el nombre de una secretaria; el listado sólo puede mostrar su usuario. Se agrega UNA fuente de identidad, en el servidor, con validación, auditoría y revisión optimista.
-- QUÉ AGREGA (todo aditivo; NO modifica ninguna función, política ni permiso existente):
--   * cardiolink_user_roles.nombre / apellido (nullable). CHECK: ambos o ninguno, sólo para base_role = 'secretaria' (los médicos siguen obteniendo su nombre del catálogo profesional: una sola fuente
--     de identidad por rol), 1-60 caracteres, sin espacios al borde ni dobles, sin caracteres de control ni < >.
--   * cardiolink_usuario_nombre_v1(p_actor, p_user_id, p_nombre, p_apellido, p_revision_esperada): ESCRITURA, sólo service_role (la llama admin-users v8). Revalida al actor, usa la revisión optimista
--     (el trigger existente de la tabla incrementa `revision`), registra el evento 'cambio_nombre' (sin pisar el trigger de auditoría de roles, que ignora este cambio) y devuelve el estado.
--     p_revision_esperada NULL se acepta SÓLO para la carga inicial (nombre y apellido todavía vacíos): no puede pisar un dato existente.
--   * cardiolink_usuarios_nombres_v1(): LECTURA para owner/admin (misma validación que cardiolink_usuarios_listar_v1). Devuelve {generado_en, nombres:{<user_id>:{nombre,apellido}}}. Se pidió como función
--     aparte para NO reemplazar `cardiolink_usuarios_listar_v1` (rollback trivial, sin riesgo de pisar la función vigente).
--   * 'cambio_nombre' en el CHECK de acciones de la auditoría (ampliación; las filas existentes siguen válidas).
-- NO cambia permisos: el nombre es sólo para mostrar y no interviene en ninguna autorización. Compatible con cuentas antiguas (nombre NULL = se muestra el usuario). Sin datos de multicentro.
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL OR to_regprocedure('public.cardiolink_usuarios_actor_ok_v1(uuid)') IS NULL
     OR to_regprocedure('public.cardiolink_usuarios_evento_v1(uuid,text,uuid,text,jsonb,jsonb,text,uuid)') IS NULL OR to_regprocedure('public.cardiolink_usuarios_ctx_v1(uuid,text,uuid,text)') IS NULL THEN
    RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido'))
     OR to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_nombres_v1()') IS NOT NULL THEN
    RAISE EXCEPTION 'El incremental de nombres ya está aplicado: no se repite'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_usuarios_eventos_v1'::regclass AND conname = 'cuev1_accion') THEN RAISE EXCEPTION 'Precondición: falta cuev1_accion'; END IF;
END $$;

ALTER TABLE public.cardiolink_user_roles ADD COLUMN nombre text;
ALTER TABLE public.cardiolink_user_roles ADD COLUMN apellido text;
ALTER TABLE public.cardiolink_user_roles ADD CONSTRAINT cardiolink_user_roles_nombre_ck CHECK (
  (nombre IS NULL AND apellido IS NULL)
  OR (nombre IS NOT NULL AND apellido IS NOT NULL AND base_role = 'secretaria'
      AND char_length(nombre) BETWEEN 1 AND 60 AND char_length(apellido) BETWEEN 1 AND 60
      AND nombre = btrim(nombre) AND apellido = btrim(apellido)
      AND nombre !~ '\s\s' AND apellido !~ '\s\s'
      AND nombre !~ '[[:cntrl:]<>]' AND apellido !~ '[[:cntrl:]<>]'));
COMMENT ON COLUMN public.cardiolink_user_roles.nombre IS 'Nombre para MOSTRAR de una secretaria (los médicos usan el catálogo profesional). Nunca se usa para autorizar. Gestión de usuarios V1.';
COMMENT ON COLUMN public.cardiolink_user_roles.apellido IS 'Apellido para MOSTRAR de una secretaria. Nunca se usa para autorizar. Gestión de usuarios V1.';

-- La auditoría admite el nuevo tipo de evento (ampliación del CHECK; las filas existentes siguen cumpliéndolo).
ALTER TABLE public.cardiolink_usuarios_eventos_v1 DROP CONSTRAINT cuev1_accion;
ALTER TABLE public.cardiolink_usuarios_eventos_v1 ADD CONSTRAINT cuev1_accion CHECK (accion IN ('rol_alta', 'rol_baja', 'activar', 'desactivar', 'cambio_rol', 'cambio_profesional', 'cambio_clave', 'alta_reservada', 'alta_cancelada', 'alta_confirmada',
  'cuenta_incorporada', 'credencial_emitida', 'credencial_confirmada', 'auth_usuario_creado', 'auth_bloqueo', 'auth_desbloqueo', 'auth_password_emitida', 'auth_password_cambiada', 'auth_compensacion', 'cambio_nombre'));

CREATE FUNCTION public.cardiolink_usuario_nombre_v1(p_actor uuid, p_user_id uuid, p_nombre text, p_apellido text, p_revision_esperada integer DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; v_nom text; v_ape text;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  v_nom := nullif(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), ''); v_ape := nullif(btrim(regexp_replace(coalesce(p_apellido, ''), '\s+', ' ', 'g')), '');
  IF (v_nom IS NULL) <> (v_ape IS NULL) THEN RAISE EXCEPTION 'Nombre y apellido van juntos' USING ERRCODE = '22023', HINT = 'NOMBRE_INVALIDO'; END IF;
  IF v_nom IS NOT NULL AND (char_length(v_nom) > 60 OR char_length(v_ape) > 60 OR v_nom ~ '[[:cntrl:]<>]' OR v_ape ~ '[[:cntrl:]<>]') THEN RAISE EXCEPTION 'El nombre no es válido' USING ERRCODE = '22023', HINT = 'NOMBRE_INVALIDO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role <> 'secretaria' THEN RAISE EXCEPTION 'El nombre se guarda sólo para secretarías' USING ERRCODE = '22023', HINT = 'ROL_NO_APLICA'; END IF;
  IF r.nombre IS NOT DISTINCT FROM v_nom AND r.apellido IS NOT DISTINCT FROM v_ape THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'revision', r.revision, 'nombre', r.nombre, 'apellido', r.apellido); END IF;
  -- Revisión optimista. NULL sólo para la carga inicial: no puede pisar un nombre ya cargado.
  IF p_revision_esperada IS NULL THEN
    IF r.nombre IS NOT NULL OR r.apellido IS NOT NULL THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
  ELSIF r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
  UPDATE public.cardiolink_user_roles SET nombre = v_nom, apellido = v_ape, updated_by = p_actor WHERE user_id = p_user_id;   -- el trigger de la tabla incrementa `revision`; el de auditoría de roles no registra este cambio
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'cambio_nombre', p_actor, 'servicio',
    jsonb_build_object('nombre', r.nombre, 'apellido', r.apellido, 'revision', r.revision), jsonb_build_object('nombre', v_nom, 'apellido', v_ape, 'revision', r.revision + 1), NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'revision', r.revision, 'nombre', r.nombre, 'apellido', r.apellido);
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer) TO service_role;

CREATE FUNCTION public.cardiolink_usuarios_nombres_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  RETURN jsonb_build_object('generado_en', now(), 'nombres', coalesce((SELECT jsonb_object_agg(r.user_id::text, jsonb_build_object('nombre', r.nombre, 'apellido', r.apellido)) FROM public.cardiolink_user_roles r WHERE r.nombre IS NOT NULL), '{}'::jsonb));
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_nombres_v1() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_nombres_v1() TO authenticated;   -- la función valida owner/admin con auth.uid(); mismo criterio que cardiolink_usuarios_listar_v1

DO $$
BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de nombre_v1'; END IF;
  IF has_function_privilege('anon', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE') OR NOT has_function_privilege('authenticated', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de nombres_v1'; END IF;
  IF has_table_privilege('authenticated', 'public.cardiolink_user_roles', 'SELECT') OR has_table_privilege('anon', 'public.cardiolink_user_roles', 'SELECT') THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles sigue sin acceso directo para clientes'; END IF;
END $$;
CALL pg_temp.despues();
-- ===== ROLLBACK REAL =====
-- Rollback del incremental de nombres (PROPUESTA). Elimina las 2 funciones, el CHECK y las columnas `nombre` y `apellido` de cardiolink_user_roles. No toca roles, permisos ni asociaciones.
-- Pierde los nombres cargados (sólo datos para mostrar; el historial de 'cambio_nombre' queda en la auditoría append-only, que NO se modifica).
-- 'cambio_nombre' permanece permitido en el CHECK de la auditoría a propósito: restaurar el CHECK original fallaría si ya existen eventos de ese tipo (la tabla es append-only). Es inocuo.
-- Antes de aplicarlo hay que volver a admin-users v7 (si no, "editar_nombre" y los nombres en el alta fallarían por falta de la función).
SET LOCAL lock_timeout = '5s';
DO $$ BEGIN IF to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NULL THEN RAISE EXCEPTION 'Rollback: el incremental de nombres no está aplicado'; END IF; END $$;
DROP FUNCTION public.cardiolink_usuarios_nombres_v1();
DROP FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer);
ALTER TABLE public.cardiolink_user_roles DROP CONSTRAINT cardiolink_user_roles_nombre_ck;
ALTER TABLE public.cardiolink_user_roles DROP COLUMN apellido;
ALTER TABLE public.cardiolink_user_roles DROP COLUMN nombre;
CALL pg_temp.tras_rollback();
-- ===== verificación de que el entorno no cambió (cuentas reales, pacientes, atenciones) =====
DO $f$
DECLARE f t_foto%ROWTYPE;
BEGIN
  SELECT * INTO f FROM t_foto;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5n\_%' ESCAPE '\') = f.roles AND (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5n\_%' ESCAPE '\') = f.cuentas AND (SELECT count(*) FROM public.cardiolink_pacientes) = f.pac AND (SELECT count(*) FROM public.cardiolink_atenciones) = f.aten, 'Z1 cuentas reales, pacientes y atenciones sin cambios');
  RAISE EXCEPTION 'ENSAYO_NOMBRES_OK: 18 bloques funcionales + 8 de rollback exacto; todo se revierte';
END $f$;
