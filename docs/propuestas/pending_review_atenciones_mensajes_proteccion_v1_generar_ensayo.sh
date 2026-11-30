#!/bin/sh
# Genera pending_review_atenciones_mensajes_proteccion_v1_ensayo_reversible.sql: ensayo COMBINADO (guarda de ESCRITURA + aislamiento de LECTURA de mensajes para secretaría) a partir de los SQL REALES y sus rollbacks. No ejecuta nada.
# Uso (desde la raíz del repo): sh docs/propuestas/pending_review_atenciones_mensajes_proteccion_v1_generar_ensayo.sh
D=docs/propuestas
OUT=$D/pending_review_atenciones_mensajes_proteccion_v1_ensayo_reversible.sql
sinTx() { grep -v '^BEGIN;$' "$1" | grep -v '^COMMIT;$'; }
{
cat <<'EOF'
-- CardioLink · H3-B · protección de mensajes (escritura + lectura) · ENSAYO REVERSIBLE COMBINADO. GENERADO por pending_review_atenciones_mensajes_proteccion_v1_generar_ensayo.sh: no editar a mano.
-- Se envuelve en BEGIN ... ROLLBACK y termina SIEMPRE con una EXCEPTION. Datos sintéticos (qa5m_*). RESULTADO ESPERADO: error final "ENSAYO_PROTECCION_OK: ...".
CREATE TEMP TABLE t_foto AS SELECT
 (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) AS fn,
 (SELECT md5(coalesce(string_agg(tablename || policyname || cmd || permissive || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)) AS trg,
 (SELECT count(*) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') AS aten,
 (SELECT md5(coalesce(string_agg(id || payload::text, '|' ORDER BY id), '')) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') AS aten_md5,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5m\_%' ESCAPE '\') AS roles,
 (SELECT count(*) FROM public.cardiolink_atenciones WHERE payload->>'tipoRegistro' = 'mensaje' AND id NOT LIKE 'qa5m\_%' ESCAPE '\' AND coalesce(payload->>'destino','todos') IN ('todos','rol:secretaria')) AS reales_generales,
 (SELECT count(*) FROM public.cardiolink_atenciones WHERE payload->>'tipoRegistro' = 'mensaje' AND id NOT LIKE 'qa5m\_%' ESCAPE '\') AS reales_mensajes;
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
CREATE FUNCTION pg_temp.intenta(uid uuid, s text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE st text;
BEGIN
  BEGIN
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); EXECUTE 'SET LOCAL ROLE authenticated'; EXECUTE s; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN NULL;
  EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN st;
  END;
END $f$;
-- ids de los mensajes sintéticos visibles para `uid` (ordenados, separados por coma)
CREATE FUNCTION pg_temp.ve(uid uuid, filtro text DEFAULT $q$id LIKE 'qa5m\_%' ESCAPE '\'$q$) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE r text;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); EXECUTE 'SET LOCAL ROLE authenticated';
  EXECUTE format($q$SELECT coalesce(string_agg(id, ',' ORDER BY id COLLATE "C"), '') FROM public.cardiolink_atenciones WHERE payload->>'tipoRegistro' = 'mensaje' AND %s$q$, filtro) INTO r;
  EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN r;
END $f$;
CREATE FUNCTION pg_temp.cuenta(uid uuid, filtro text) RETURNS integer LANGUAGE plpgsql AS $f$
DECLARE n integer;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); EXECUTE 'SET LOCAL ROLE authenticated';
  EXECUTE format('SELECT count(*)::int FROM public.cardiolink_atenciones WHERE %s', filtro) INTO n; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN n;
END $f$;
DO $t$
DECLARE o uuid := gen_random_uuid(); s1 uuid := gen_random_uuid(); s2 uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa5m\_%' ESCAPE '\') OR EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id LIKE 'qa5m\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen datos qa5m_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at) VALUES (o, 'qa5m_own@cardiolink.local', now()), (s1, 'qa5m_sec1@cardiolink.local', now()), (s2, 'qa5m_sec2@cardiolink.local', now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (o, 'qa5m_own@cardiolink.local', 'owner', true), (s1, 'qa5m_sec1@cardiolink.local', 'secretaria', true), (s2, 'qa5m_sec2@cardiolink.local', 'secretaria', true);
  INSERT INTO t_i VALUES ('own', o::text), ('sec1', s1::text), ('sec2', s2::text);
  INSERT INTO public.cardiolink_atenciones (id, payload) VALUES
    ('qa5m_turno', jsonb_build_object('paciente', 'QA', 'estado', 'Pendiente', 'fecha', '2026-12-01')),
    ('qa5m_m_todos', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'todos', 'texto', 'g', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_rol_sec', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'rol:secretaria', 'texto', 'g', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_rol_med', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'rol:medico', 'texto', 'g', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_a_sec1', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'usuario:qa5m_sec1', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_a_sec2', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'usuario:qa5m_sec2', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_priv', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'usuario:qa5m_otro', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_de_sec1', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', s1, 'deUsuario', 'qa5m_sec1', 'destino', 'usuario:qa5m_otro', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_legacy_de_sec1', jsonb_build_object('tipoRegistro', 'mensaje', 'deUsuario', 'QA5M_Sec1', 'destino', 'usuario:qa5m_otro', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_legacy_de_otro', jsonb_build_object('tipoRegistro', 'mensaje', 'deUsuario', 'qa5m_otro', 'destino', 'usuario:qa5m_otro', 'texto', 'p', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_falso', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_sec1', 'destino', 'usuario:qa5m_otro', 'texto', 'p', 'leidoPor', '[]'::jsonb));
END $t$;
CREATE PROCEDURE pg_temp.antes() LANGUAGE plpgsql AS $f$
DECLARE s1 uuid := (SELECT v FROM t_i WHERE k = 'sec1')::uuid;
BEGIN
  PERFORM pg_temp.exige(pg_temp.ve(s1) = 'qa5m_m_a_sec1,qa5m_m_a_sec2,qa5m_m_de_sec1,qa5m_m_falso,qa5m_m_legacy_de_otro,qa5m_m_legacy_de_sec1,qa5m_m_priv,qa5m_m_rol_med,qa5m_m_rol_sec,qa5m_m_todos', 'D0 DIAGNÓSTICO (antes): la secretaria lee los 10 mensajes sintéticos, también los privados de otras personas: ' || pg_temp.ve(s1));
END $f$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE o uuid := (SELECT v FROM t_i WHERE k = 'own')::uuid; s1 uuid := (SELECT v FROM t_i WHERE k = 'sec1')::uuid; s2 uuid := (SELECT v FROM t_i WHERE k = 'sec2')::uuid; x text; f t_foto%ROWTYPE; v text;
BEGIN
  SELECT * INTO f FROM t_foto;
  v := pg_temp.ve(s1); PERFORM pg_temp.exige(v = 'qa5m_m_a_sec1,qa5m_m_de_sec1,qa5m_m_legacy_de_sec1,qa5m_m_rol_sec,qa5m_m_todos', 'L1 la secretaria 1 ve sólo lo suyo y lo general (generales, dirigido a su login, creados por ella, antiguo con su remitente normalizado): ' || v);
  v := pg_temp.ve(s2); PERFORM pg_temp.exige(v = 'qa5m_m_a_sec2,qa5m_m_rol_sec,qa5m_m_todos', 'L2 la secretaria 2 ve sólo lo suyo y lo general: ' || v);
  PERFORM pg_temp.exige(position('qa5m_m_falso' IN pg_temp.ve(s1)) = 0 AND position('qa5m_m_priv' IN pg_temp.ve(s1)) = 0 AND position('qa5m_m_rol_med' IN pg_temp.ve(s1)) = 0 AND position('qa5m_m_legacy_de_otro' IN pg_temp.ve(s1)) = 0, 'L3 no ve: remitente falso (deUsuario propio pero creadoUid ajeno), privados ajenos, dirigidos al rol médico ni antiguos de otro remitente');
  PERFORM pg_temp.exige(array_length(string_to_array(pg_temp.ve(o), ','), 1) = 10, 'L4 el dueño sigue viendo los 10 mensajes sintéticos');
  PERFORM pg_temp.exige(pg_temp.ve(s1, $q$id NOT LIKE 'qa5m\_%' ESCAPE '\'$q$) <> '' OR f.reales_generales = 0, 'L5 (informativo) mensajes reales visibles');
  PERFORM pg_temp.exige(pg_temp.cuenta(s1, $q$payload->>'tipoRegistro' = 'mensaje' AND id NOT LIKE 'qa5m\_%' ESCAPE '\'$q$) <= f.reales_mensajes AND pg_temp.cuenta(s1, $q$payload->>'tipoRegistro' = 'mensaje' AND id NOT LIKE 'qa5m\_%' ESCAPE '\'$q$) >= f.reales_generales, 'L6 de los mensajes REALES de STAGING, la secretaria sintética ve los generales (' || f.reales_generales || ') y no más de los que existen (' || f.reales_mensajes || ')');
  PERFORM pg_temp.exige(pg_temp.cuenta(s1, $q$payload->>'tipoRegistro' IS DISTINCT FROM 'mensaje' AND id <> '__cardiolink_config_v1'$q$) = pg_temp.cuenta(o, $q$payload->>'tipoRegistro' IS DISTINCT FROM 'mensaje' AND id <> '__cardiolink_config_v1'$q$), 'L7 la secretaria sigue viendo TODAS las atenciones (agenda) igual que el dueño: el diseño H3-A no cambia');
  PERFORM pg_temp.exige(pg_temp.cuenta(s1, $q$id = '__cardiolink_config_v1'$q$) = 0, 'L8 la configuración sigue oculta');
  x := pg_temp.intenta(s1, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"x"') WHERE id = 'qa5m_m_priv'$q$); PERFORM pg_temp.exige((SELECT payload->>'texto' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_priv') = 'p', 'L9 UPDATE de un mensaje que no ve: no cambia nada ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_priv'$q$); PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_priv'), 'L10 DELETE de un mensaje que no ve: no borra nada ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, format($q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_n1', '{"tipoRegistro":"mensaje","creadoUid":"%s","deUsuario":"qa5m_sec1","destino":"rol:medico","texto":"hola","leidoPor":[]}')$q$, s1)); PERFORM pg_temp.exige(x IS NULL AND position('qa5m_n1' IN pg_temp.ve(s1)) > 0, 'W1 LEGÍTIMO: enviar un mensaje propio y verlo ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{leidoPor}', '["qa5m_sec1"]') WHERE id = 'qa5m_m_todos'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->'leidoPor' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_todos') = '["qa5m_sec1"]'::jsonb, 'W2 LEGÍTIMO: marcar como leído un mensaje general ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{leidoPor}', '["qa5m_sec1"]') WHERE id = 'qa5m_m_a_sec1'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->'leidoPor' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_a_sec1') = '["qa5m_sec1"]'::jsonb, 'W3 LEGÍTIMO: marcar como leído un mensaje dirigido a ella ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_n1'$q$); PERFORM pg_temp.exige(x IS NULL AND NOT EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_n1'), 'W4 LEGÍTIMO: borrar un mensaje propio ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s1, format($q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_falso2', '{"tipoRegistro":"mensaje","creadoUid":"%s","deUsuario":"qa5m_own","destino":"todos","texto":"falso"}')$q$, o)); PERFORM pg_temp.exige(x = '42501', 'W5 INDEBIDO: suplantar remitente => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s1, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"cambiado"') WHERE id = 'qa5m_m_todos'$q$); PERFORM pg_temp.exige(x = '42501', 'W6 INDEBIDO: modificar el contenido de un mensaje general ajeno => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s1, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_todos'$q$); PERFORM pg_temp.exige(x = '42501' AND EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_todos'), 'W7 INDEBIDO: borrar un mensaje general ajeno => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s1, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{estado}', '"Atendido"') WHERE id = 'qa5m_turno'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->>'estado' FROM public.cardiolink_atenciones WHERE id = 'qa5m_turno') = 'Atendido', 'A1 LEGÍTIMO: la secretaria sigue editando atenciones (agenda) ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(o, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"editado por el dueño"') WHERE id = 'qa5m_m_a_sec2'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->>'texto' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_a_sec2') = 'editado por el dueño', 'O1 NO CAMBIA: el dueño conserva modificar mensajes ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(o, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_a_sec2'$q$); PERFORM pg_temp.exige(x IS NULL AND NOT EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_a_sec2'), 'O2 NO CAMBIA: el dueño conserva borrar mensajes ' || coalesce(x, 'ok'));
  UPDATE public.cardiolink_user_roles SET active = false WHERE user_id = s2; PERFORM pg_temp.exige(pg_temp.ve(s2) = '', 'D1 desactivar a la secretaria corta la lectura de inmediato (la identidad sale del servidor)'); UPDATE public.cardiolink_user_roles SET active = true WHERE user_id = s2;
  PERFORM pg_temp.exige(NOT has_function_privilege('anon', 'public.cardiolink_login_propio_v1()', 'EXECUTE') AND NOT has_function_privilege('anon', 'public.cardiolink_mensaje_visible_secretaria_v1(jsonb,text,text,uuid)', 'EXECUTE') AND NOT has_function_privilege('anon', 'public.cardiolink_atenciones_guard_mensajes_secretaria_v1()', 'EXECUTE') AND NOT has_function_privilege('authenticated', 'public.cardiolink_atenciones_guard_mensajes_secretaria_v1()', 'EXECUTE'), 'P1 privilegios: anon no ejecuta nada de lo nuevo y la función del trigger no es ejecutable por clientes');
  PERFORM pg_temp.exige((SELECT count(*) FROM pg_policy WHERE polrelid = 'public.cardiolink_atenciones'::regclass) = (SELECT count(*) FROM pg_policy WHERE polrelid = 'public.cardiolink_atenciones'::regclass AND polname <> 'cardiolink_atenciones_mensajes_lectura_v1') + 1, 'P2 se agregó UNA política y ninguna existente se reemplazó');
END $f$;
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $f$
DECLARE s1 uuid := (SELECT v FROM t_i WHERE k = 'sec1')::uuid;
BEGIN
  PERFORM pg_temp.exige(to_regprocedure('public.cardiolink_atenciones_guard_mensajes_secretaria_v1()') IS NULL AND to_regprocedure('public.cardiolink_login_propio_v1()') IS NULL AND to_regprocedure('public.cardiolink_mensaje_visible_secretaria_v1(jsonb,text,text,uuid)') IS NULL AND NOT EXISTS (SELECT 1 FROM pg_policy WHERE polname = 'cardiolink_atenciones_mensajes_lectura_v1') AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'cardiolink_atenciones_guard_mensajes_secretaria_v1'), 'R0 política, trigger y 3 funciones retirados');
  PERFORM pg_temp.exige((SELECT fn FROM t_foto) = (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace), 'R1 funciones idénticas a las de antes');
  PERFORM pg_temp.exige((SELECT trg FROM t_foto) = (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)), 'R2 triggers idénticos');
  PERFORM pg_temp.exige((SELECT pol FROM t_foto) = (SELECT md5(coalesce(string_agg(tablename || policyname || cmd || permissive || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')), 'R3 políticas idénticas a las de antes');
  PERFORM pg_temp.exige(array_length(string_to_array(pg_temp.ve(s1), ','), 1) >= 9, 'R4 tras el rollback la secretaria vuelve al comportamiento anterior (ve de nuevo los mensajes ajenos)');
END $f$;
-- ===== D0 diagnóstico (estado actual de STAGING) =====
CALL pg_temp.antes();
-- ===== APLICAR guarda de ESCRITURA + aislamiento de LECTURA (SQL REALES) =====
EOF
sinTx $D/pending_review_atenciones_mensajes_secretaria_v1.sql
sinTx $D/pending_review_atenciones_mensajes_lectura_secretaria_v1.sql
cat <<'EOF'
CALL pg_temp.despues();
-- ===== ROLLBACK REAL (lectura y luego escritura) =====
EOF
sinTx $D/pending_review_atenciones_mensajes_lectura_secretaria_v1_rollback.sql
sinTx $D/pending_review_atenciones_mensajes_secretaria_v1_rollback.sql
cat <<'EOF'
CALL pg_temp.tras_rollback();
DO $f$
DECLARE f t_foto%ROWTYPE;
BEGIN
  SELECT * INTO f FROM t_foto;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5m\_%' ESCAPE '\') = f.roles, 'Z1 cuentas reales sin cambios');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') = f.aten AND (SELECT md5(coalesce(string_agg(id || payload::text, '|' ORDER BY id), '')) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') = f.aten_md5, 'Z2 las atenciones y los mensajes REALES no cambiaron (conteo y huella)');
  RAISE EXCEPTION 'ENSAYO_PROTECCION_OK: diagnóstico + 25 verificaciones con ambas protecciones + rollback exacto; todo se revierte';
END $f$;
EOF
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas, md5 $(md5 -q "$OUT"))"
