#!/bin/sh
# Genera pending_review_usuarios_v1_incr_nombres_ensayo_reversible.sql a partir del incremental y su rollback REALES (para que el ensayo pruebe exactamente lo que se aplicaría).
# Uso: sh docs/propuestas/pending_review_usuarios_v1_incr_nombres_generar_ensayo.sh   (desde la raíz del repo). No ejecuta nada contra ninguna base.
D=docs/propuestas
OUT=$D/pending_review_usuarios_v1_incr_nombres_ensayo_reversible.sql
INC=$D/pending_review_usuarios_v1_incr_nombres.sql
RB=$D/pending_review_usuarios_v1_incr_nombres_rollback.sql
sinTx() { grep -v '^BEGIN;$' "$1" | grep -v '^COMMIT;$'; }
{
cat <<'EOF'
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
EOF
sinTx "$INC"
cat <<'EOF'
CALL pg_temp.despues();
-- ===== ROLLBACK REAL =====
EOF
sinTx "$RB"
cat <<'EOF'
CALL pg_temp.tras_rollback();
-- ===== verificación de que el entorno no cambió (cuentas reales, pacientes, atenciones) =====
DO $f$
DECLARE f t_foto%ROWTYPE;
BEGIN
  SELECT * INTO f FROM t_foto;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5n\_%' ESCAPE '\') = f.roles AND (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa5n\_%' ESCAPE '\') = f.cuentas AND (SELECT count(*) FROM public.cardiolink_pacientes) = f.pac AND (SELECT count(*) FROM public.cardiolink_atenciones) = f.aten, 'Z1 cuentas reales, pacientes y atenciones sin cambios');
  RAISE EXCEPTION 'ENSAYO_NOMBRES_OK: 18 bloques funcionales + 8 de rollback exacto; todo se revierte';
END $f$;
EOF
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas, md5 $(md5 -q "$OUT"))"
