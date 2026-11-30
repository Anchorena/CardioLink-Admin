-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · STORAGE · ENSAYO REVERSIBLE (PROPUESTA; ejecutar sólo con autorización, SIEMPRE dentro de BEGIN ... ROLLBACK o tal cual: termina en EXCEPTION)
-- Requiere el componente 1 (base) aplicado. Una sola transacción: crea una cuenta administradora sintética (qa7s_*) con una sesión vieja, mide cuántos objetos de Storage ve el rol authenticated,
-- instala la política restrictiva (la vía SOPORTADA: el rol `postgres` crea políticas sobre storage.objects gracias a supautils.policy_grants), repite la medición, revoca a la cuenta, la retira con su rollback
-- y compara la foto. RESULTADO ESPERADO: error final "ENSAYO_STORAGE_OK: ...". Cualquier "FALLA ..." indica la prueba que no pasó. No modifica nada de forma permanente.
CREATE TEMP TABLE t_foto AS SELECT
  (SELECT count(*) FROM pg_policy WHERE polrelid = 'storage.objects'::regclass) AS pol_n,
  (SELECT md5(coalesce(string_agg(polname || polpermissive::text || polcmd::text || coalesce(pg_get_expr(polqual, polrelid), '') || coalesce(pg_get_expr(polwithcheck, polrelid), ''), '|' ORDER BY polname), '')) FROM pg_policy WHERE polrelid = 'storage.objects'::regclass) AS pol_h,
  (SELECT count(*) FROM storage.objects) AS objetos,
  (SELECT count(*) FROM storage.buckets) AS buckets,
  (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa7s\_%' ESCAPE '\') AS cuentas,
  (SELECT count(*) FROM auth.sessions s WHERE s.user_id NOT IN (SELECT id FROM auth.users WHERE email LIKE 'qa7s\_%' ESCAPE '\')) AS sesiones,
  (SELECT count(*) FROM public.cardiolink_usuarios_revocaciones_v1) AS revocaciones;
CREATE TEMP TABLE t_i(k text PRIMARY KEY, v text);
CREATE FUNCTION pg_temp.exige(p boolean, m text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', m; END IF; END $f$;
-- Objetos de Storage que ve un token (claims simulados) con el rol authenticated; con rol = 'service_role' mide la vía de servicio.
CREATE FUNCTION pg_temp.ve(uid uuid, sid uuid, rol text DEFAULT 'authenticated') RETURNS bigint LANGUAGE plpgsql AS $f$
DECLARE n bigint;
BEGIN
  PERFORM set_config('request.jwt.claims', json_build_object('sub', uid, 'role', rol, 'session_id', sid)::text, true);
  EXECUTE format('SET LOCAL ROLE %I', rol); SELECT count(*) INTO n FROM storage.objects; EXECUTE 'RESET ROLE';
  PERFORM set_config('request.jwt.claims', '', true); RETURN n;
END $f$;
DO $t$
DECLARE a uuid := gen_random_uuid(); sa uuid := gen_random_uuid();
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa7s\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa7s_*: se aborta'; END IF;
  IF to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NULL THEN RAISE EXCEPTION 'Precondición: falta el componente 1 de sesiones'; END IF;
  INSERT INTO auth.users (id, email, created_at, last_sign_in_at) VALUES (a, 'qa7s_adm@cardiolink.local', now(), now());
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active) VALUES (a, 'qa7s_adm@cardiolink.local', 'admin', true);
  INSERT INTO auth.sessions (id, user_id, created_at, updated_at) VALUES (sa, a, now() - interval '1 hour', now());
  INSERT INTO t_i VALUES ('adm', a::text), ('sesion_vieja', sa::text), ('antes', pg_temp.ve(a, sa)::text);
  PERFORM pg_temp.exige((SELECT v::bigint FROM t_i WHERE k = 'antes') > 0, 'S0 la cuenta administradora sintética ve objetos de Storage (si no, la prueba no discrimina)');
END $t$;
CREATE PROCEDURE pg_temp.despues() LANGUAGE plpgsql AS $f$
DECLARE a uuid := (SELECT v FROM t_i WHERE k = 'adm')::uuid; sa uuid := (SELECT v FROM t_i WHERE k = 'sesion_vieja')::uuid; n0 bigint := (SELECT v FROM t_i WHERE k = 'antes')::bigint; d timestamptz; sn uuid := gen_random_uuid(); tot bigint := (SELECT objetos FROM t_foto);
BEGIN
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'storage.objects'::regclass AND polname = 'cardiolink_token_vigente_v1_restrictiva' AND NOT polpermissive AND polcmd = '*' AND polroles = ARRAY['authenticated'::regrole::oid]), 'E1 la política restrictiva quedó creada sólo para authenticated');
  PERFORM pg_temp.exige((SELECT count(*) FROM pg_policy WHERE polrelid = 'storage.objects'::regclass) = (SELECT pol_n FROM t_foto) + 1, 'E2 se agregó exactamente una política y ninguna otra cambió');
  PERFORM pg_temp.exige(pg_temp.ve(a, sa) = n0, 'E3 cuenta SIN revocación: ve los mismos objetos que antes de la política');
  PERFORM pg_temp.exige(pg_temp.ve(a, NULL) = n0, 'E4 cuenta SIN revocación y sin session_id en el token: sin cambios');
  PERFORM public.cardiolink_usuarios_revocar_v1(a, 'desactivacion'); SELECT tokens_desde INTO d FROM public.cardiolink_usuarios_revocaciones_v1 WHERE user_id = a;
  PERFORM pg_temp.exige(pg_temp.ve(a, sa) = 0, 'E5 revocada: la sesión anterior ya no ve ningún objeto');
  PERFORM pg_temp.exige(pg_temp.ve(a, NULL) = 0 AND pg_temp.ve(a, gen_random_uuid()) = 0, 'E6 revocada: sin session_id o con una sesión inexistente (cerrada) tampoco ve nada');
  INSERT INTO auth.sessions (id, user_id, created_at, updated_at) VALUES (sn, a, d + interval '1 second', now());
  PERFORM pg_temp.exige(pg_temp.ve(a, sn) = n0, 'E7 una sesión creada después de la revocación ve los objetos de inmediato');
  PERFORM pg_temp.exige(pg_temp.ve(a, sa, 'service_role') = tot, 'E8 service_role (Edge Functions, portal) no se ve afectado');
END $f$;
-- ===== APLICAR la política (contenido del archivo, sin su BEGIN/COMMIT/lock_timeout) =====
SET LOCAL lock_timeout = '5s';
CREATE POLICY cardiolink_token_vigente_v1_restrictiva ON storage.objects AS RESTRICTIVE FOR ALL TO authenticated
  USING ((SELECT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false))) WITH CHECK ((SELECT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false)));
CALL pg_temp.despues();
-- ===== ROLLBACK de la política =====
DROP POLICY cardiolink_token_vigente_v1_restrictiva ON storage.objects;
DO $$
DECLARE a uuid := (SELECT v FROM t_i WHERE k = 'adm')::uuid; sa uuid := (SELECT v FROM t_i WHERE k = 'sesion_vieja')::uuid; f record; n record;
BEGIN
  PERFORM pg_temp.exige(pg_temp.ve(a, sa) = (SELECT v::bigint FROM t_i WHERE k = 'antes'), 'R0 sin la política, la sesión anterior de la cuenta revocada vuelve a ver los objetos (el control de Storage ya no existe)');
  SELECT * INTO f FROM t_foto;
  SELECT (SELECT count(*) FROM pg_policy WHERE polrelid = 'storage.objects'::regclass) AS pol_n,
         (SELECT md5(coalesce(string_agg(polname || polpermissive::text || polcmd::text || coalesce(pg_get_expr(polqual, polrelid), '') || coalesce(pg_get_expr(polwithcheck, polrelid), ''), '|' ORDER BY polname), '')) FROM pg_policy WHERE polrelid = 'storage.objects'::regclass) AS pol_h,
         (SELECT count(*) FROM storage.objects) AS objetos, (SELECT count(*) FROM storage.buckets) AS buckets,
         (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa7s\_%' ESCAPE '\') AS cuentas,
         (SELECT count(*) FROM auth.sessions s WHERE s.user_id NOT IN (SELECT id FROM auth.users WHERE email LIKE 'qa7s\_%' ESCAPE '\')) AS sesiones,
         (SELECT count(*) FROM public.cardiolink_usuarios_revocaciones_v1 WHERE user_id <> a) AS revocaciones INTO n;
  IF n IS DISTINCT FROM f THEN RAISE EXCEPTION 'FALLA R1: tras el rollback el estado no coincide con la foto inicial: % vs %', n, f; END IF;
  RAISE EXCEPTION 'ENSAYO_STORAGE_OK: 8 pruebas pasaron con la política restrictiva (creada por el rol postgres, vía supautils.policy_grants); su rollback dejó las políticas, objetos, cuentas y sesiones exactamente como antes; esta excepción revierte además la cuenta y las sesiones de prueba';
END $$;
