#!/bin/sh
# Genera pending_review_atenciones_mensajes_secretaria_v1_ensayo_reversible.sql a partir de la guarda y su rollback REALES. No ejecuta nada contra ninguna base.
# Uso (desde la raíz del repo): sh docs/propuestas/pending_review_atenciones_mensajes_secretaria_v1_generar_ensayo.sh
D=docs/propuestas
OUT=$D/pending_review_atenciones_mensajes_secretaria_v1_ensayo_reversible.sql
INC=$D/pending_review_atenciones_mensajes_secretaria_v1.sql
RB=$D/pending_review_atenciones_mensajes_secretaria_v1_rollback.sql
sinTx() { grep -v '^BEGIN;$' "$1" | grep -v '^COMMIT;$'; }
{
cat <<'EOF'
-- CardioLink · H3-B · guarda de ESCRITURA de mensajes para secretaría · ENSAYO REVERSIBLE. GENERADO por pending_review_atenciones_mensajes_secretaria_v1_generar_ensayo.sh: no editar a mano.
-- Se envuelve en BEGIN ... ROLLBACK y termina SIEMPRE con una EXCEPTION. Usa filas y cuentas sintéticas (qa5m_*) que se revierten. RESULTADO ESPERADO: error final "ENSAYO_MENSAJES_OK: ...".
CREATE TEMP TABLE t_foto AS SELECT
 (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) AS fn,
 (SELECT md5(coalesce(string_agg(tablename || policyname || cmd || permissive || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')) AS pol,
 (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)) AS trg,
 (SELECT count(*) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') AS aten,
 (SELECT md5(coalesce(string_agg(id || payload::text, '|' ORDER BY id), '')) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') AS aten_md5,
 (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5m\_%' ESCAPE '\') AS roles;
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- Ejecuta una sentencia DML como `authenticated` con identidad JWT; devuelve NULL si funcionó o el SQLSTATE si falló (la sentencia que afecta 0 filas funciona)
CREATE FUNCTION pg_temp.intenta(uid uuid, s text) RETURNS text LANGUAGE plpgsql AS $f$
DECLARE st text;
BEGIN
  BEGIN
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); EXECUTE 'SET LOCAL ROLE authenticated'; EXECUTE s; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN NULL;
  EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN st;
  END;
END $f$;
CREATE FUNCTION pg_temp.cuantos(uid uuid, s text) RETURNS integer LANGUAGE plpgsql AS $f$
DECLARE n integer;
BEGIN
  PERFORM set_config('request.jwt.claims', jsonb_build_object('sub', uid)::text, true); EXECUTE 'SET LOCAL ROLE authenticated'; EXECUTE s INTO n; EXECUTE 'RESET ROLE'; PERFORM set_config('request.jwt.claims', '', true); RETURN n;
END $f$;
DO $t$
DECLARE o uuid := gen_random_uuid(); s uuid := gen_random_uuid(); s2 uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa5m\_%' ESCAPE '\') OR EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id LIKE 'qa5m\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen datos qa5m_*: se aborta'; END IF;
  INSERT INTO auth.users (id, email, created_at) VALUES (o, 'qa5m_own@cardiolink.local', now()), (s, 'qa5m_sec@cardiolink.local', now()), (s2, 'qa5m_sec2@cardiolink.local', now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (o, 'qa5m_own@cardiolink.local', 'owner', true), (s, 'qa5m_sec@cardiolink.local', 'secretaria', true), (s2, 'qa5m_sec2@cardiolink.local', 'secretaria', true);
  INSERT INTO t_i VALUES ('own', o::text), ('sec', s::text), ('sec2', s2::text);
  INSERT INTO public.cardiolink_atenciones (id, payload) VALUES
    ('qa5m_turno', jsonb_build_object('paciente', 'QA', 'estado', 'Pendiente', 'fecha', '2026-12-01')),
    ('qa5m_m_dueno_a_otro', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'usuario:qa5m_otro', 'texto', 'privado', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_todos', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', o, 'deUsuario', 'qa5m_own', 'destino', 'todos', 'texto', 'general', 'leidoPor', '[]'::jsonb)),
    ('qa5m_m_sec2', jsonb_build_object('tipoRegistro', 'mensaje', 'creadoUid', s2, 'deUsuario', 'qa5m_sec2', 'destino', 'rol:medico', 'texto', 'de otra', 'leidoPor', '[]'::jsonb));
END $t$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE o uuid := (SELECT v FROM t_i WHERE k = 'own')::uuid; s uuid := (SELECT v FROM t_i WHERE k = 'sec')::uuid; s2 uuid := (SELECT v FROM t_i WHERE k = 'sec2')::uuid; x text;
BEGIN
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{estado}', '"Atendido"') WHERE id = 'qa5m_turno'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->>'estado' FROM public.cardiolink_atenciones WHERE id = 'qa5m_turno') = 'Atendido', 'M1 LEGÍTIMO: la secretaria sigue editando atenciones (agenda) [' || coalesce(x, 'sin error') || '/' || coalesce((SELECT payload->>'estado' FROM public.cardiolink_atenciones WHERE id = 'qa5m_turno'), 'sin fila') || '/' || coalesce((SELECT public.cardiolink_ctx_rol_v1()), 'sinrol') || ']');
  PERFORM pg_temp.exige(pg_temp.intenta(s, format($q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_n1', '{"tipoRegistro":"mensaje","creadoUid":"%s","deUsuario":"qa5m_sec","destino":"rol:medico","texto":"hola","leidoPor":[]}')$q$, s)) IS NULL, 'M2 LEGÍTIMO: enviar un mensaje propio');
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{leidoPor}', '["qa5m_sec"]') WHERE id = 'qa5m_m_todos'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->'leidoPor' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_todos') = '["qa5m_sec"]'::jsonb, 'M3 LEGÍTIMO: marcar como leído un mensaje general ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_n1'$q$); PERFORM pg_temp.exige(x IS NULL AND NOT EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_n1'), 'M4 LEGÍTIMO: borrar un mensaje propio ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(s, format($q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_falso', '{"tipoRegistro":"mensaje","creadoUid":"%s","deUsuario":"qa5m_own","destino":"todos","texto":"falso"}')$q$, o)); PERFORM pg_temp.exige(x = '42501' AND NOT EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_falso'), 'M5 INDEBIDO: suplantar el remitente (creadoUid de otra persona) => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_sin', '{"tipoRegistro":"mensaje","deUsuario":"qa5m_own","destino":"todos","texto":"x"}')$q$); PERFORM pg_temp.exige(x = '42501', 'M6 INDEBIDO: mensaje sin creadoUid => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, format($q$INSERT INTO public.cardiolink_atenciones (id, payload) VALUES ('qa5m_dest', '{"tipoRegistro":"mensaje","creadoUid":"%s","destino":"cualquiera","texto":"x"}')$q$, s)); PERFORM pg_temp.exige(x = '42501', 'M7 INDEBIDO: destino inválido => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"cambiado"') WHERE id = 'qa5m_m_dueno_a_otro'$q$); PERFORM pg_temp.exige(x = '42501' AND (SELECT payload->>'texto' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_dueno_a_otro') = 'privado', 'M8 INDEBIDO: modificar el contenido de un mensaje ajeno => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{creadoUid}', to_jsonb((SELECT v FROM t_i WHERE k = 'sec'))) WHERE id = 'qa5m_m_dueno_a_otro'$q$); PERFORM pg_temp.exige(x = '42501', 'M9 INDEBIDO: quedarse con la autoría de un mensaje ajeno => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{leidoPor}', '[]') WHERE id = 'qa5m_m_todos'$q$); PERFORM pg_temp.exige(x = '42501', 'M10 INDEBIDO: quitar lecturas de otros => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{tipoRegistro}', '"mensaje"') WHERE id = 'qa5m_turno'$q$); PERFORM pg_temp.exige(x = '42501', 'M11 INDEBIDO: convertir una atención en mensaje => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(s, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_sec2'$q$); PERFORM pg_temp.exige(x = '42501' AND EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_sec2'), 'M12 INDEBIDO: borrar un mensaje ajeno => 42501 ' || coalesce(x, 'sin error'));
  x := pg_temp.intenta(o, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"editado por el dueño"') WHERE id = 'qa5m_m_sec2'$q$); PERFORM pg_temp.exige(x IS NULL AND (SELECT payload->>'texto' FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_sec2') = 'editado por el dueño', 'M13a NO CAMBIA: el dueño conserva modificar mensajes ' || coalesce(x, 'ok'));
  x := pg_temp.intenta(o, $q$DELETE FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_sec2'$q$); PERFORM pg_temp.exige(x IS NULL AND NOT EXISTS (SELECT 1 FROM public.cardiolink_atenciones WHERE id = 'qa5m_m_sec2'), 'M13b NO CAMBIA: el dueño conserva borrar mensajes ' || coalesce(x, 'ok'));
  PERFORM pg_temp.exige(pg_temp.cuantos(s, $q$SELECT count(*)::int FROM public.cardiolink_atenciones WHERE id LIKE 'qa5m\_%' ESCAPE '\' AND payload->>'tipoRegistro' = 'mensaje'$q$) >= 2, 'M14 la LECTURA no cambia con esta guarda (se mantiene el comportamiento actual)');
  PERFORM pg_temp.exige(pg_temp.cuantos(s, $q$SELECT count(*)::int FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1'$q$) = 0, 'M15 la configuración sigue oculta para la secretaria');
END $f$;
CREATE PROCEDURE pg_temp.tras_rollback() LANGUAGE plpgsql AS $f$
DECLARE s uuid := (SELECT v FROM t_i WHERE k = 'sec')::uuid;
BEGIN
  PERFORM pg_temp.exige(to_regprocedure('public.cardiolink_atenciones_guard_mensajes_secretaria_v1()') IS NULL AND NOT EXISTS (SELECT 1 FROM pg_trigger WHERE tgname = 'cardiolink_atenciones_guard_mensajes_secretaria_v1'), 'R0 trigger y función retirados');
  PERFORM pg_temp.exige((SELECT fn FROM t_foto) = (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc) || coalesce(p.proacl::text,'') || coalesce(p.proconfig::text,''), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace), 'R1 funciones idénticas a las de antes');
  PERFORM pg_temp.exige((SELECT trg FROM t_foto) = (SELECT md5(coalesce(string_agg(tgrelid::regclass::text || tgname || tgenabled::text, '|' ORDER BY tgrelid::regclass::text, tgname), '')) FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)), 'R2 triggers idénticos');
  PERFORM pg_temp.exige((SELECT pol FROM t_foto) = (SELECT md5(coalesce(string_agg(tablename || policyname || cmd || permissive || coalesce(qual,'') || coalesce(with_check,''), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname IN ('public','storage')), 'R3 políticas idénticas (la guarda no tocó ninguna)');
  PERFORM pg_temp.exige(pg_temp.intenta(s, $q$UPDATE public.cardiolink_atenciones SET payload = jsonb_set(payload, '{texto}', '"ya se puede de nuevo"') WHERE id = 'qa5m_m_todos'$q$) IS NULL, 'R4 tras el rollback vuelve el comportamiento anterior');
END $f$;
-- ===== APLICAR la guarda REAL =====
EOF
sinTx "$INC"
cat <<'EOF'
CALL pg_temp.despues();
-- ===== ROLLBACK REAL =====
EOF
sinTx "$RB"
cat <<'EOF'
CALL pg_temp.tras_rollback();
DO $f$
DECLARE f t_foto%ROWTYPE;
BEGIN
  SELECT * INTO f FROM t_foto;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa5m\_%' ESCAPE '\') = f.roles, 'Z1 cuentas reales sin cambios');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') = f.aten AND (SELECT md5(coalesce(string_agg(id || payload::text, '|' ORDER BY id), '')) FROM public.cardiolink_atenciones WHERE id NOT LIKE 'qa5m\_%' ESCAPE '\') = f.aten_md5, 'Z2 las atenciones y mensajes reales no cambiaron (conteo y huella)');
  RAISE EXCEPTION 'ENSAYO_MENSAJES_OK: 15 bloques funcionales + 5 de rollback exacto; todo se revierte';
END $f$;
EOF
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas, md5 $(md5 -q "$OUT"))"
