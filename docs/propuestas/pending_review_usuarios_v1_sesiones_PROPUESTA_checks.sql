-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · CHECKS de SOLO LECTURA (antes y después de cada componente). Devuelve UNA fila jsonb.
-- ANTES de aplicar: base=false, gancho=false, storage=false. DESPUÉS del componente 1: base=true. Tras activar el gancho: gancho=true. Tras la política: storage=true.
-- 'revocaciones' = cuentas con fecha de control; 'sesiones_auth' y 'cuentas_auth' sirven de línea base para comparar que nada de Auth cambió. No modifica nada.
SELECT jsonb_build_object(
  'base', to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NOT NULL AND to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NOT NULL AND to_regprocedure('public.cardiolink_usuarios_guard_token_v1()') IS NOT NULL,
  'tabla_rls', coalesce((SELECT relrowsecurity FROM pg_class WHERE oid = to_regclass('public.cardiolink_usuarios_revocaciones_v1')), false),
  'disparadores', (SELECT count(*) FROM pg_trigger WHERE NOT tgisinternal AND tgname IN ('cucr1_revocar_alta', 'cucr1_revocar_emision', 'cardiolink_usuarios_revocar_desactivar')),
  'privilegios_ok', coalesce((SELECT bool_and(CASE p.proname WHEN 'cardiolink_usuarios_token_vigente_v1' THEN has_function_privilege('authenticated', p.oid, 'EXECUTE') AND has_function_privilege('service_role', p.oid, 'EXECUTE')
                                                              WHEN 'cardiolink_usuarios_guard_token_v1' THEN has_function_privilege('authenticated', p.oid, 'EXECUTE')
                                                              ELSE NOT has_function_privilege('authenticated', p.oid, 'EXECUTE') AND NOT has_function_privilege('anon', p.oid, 'EXECUTE') END AND NOT has_function_privilege('public', p.oid, 'EXECUTE'))
                              FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuarios_revocar_v1', 'cardiolink_usuarios_trg_revocar_v1', 'cardiolink_usuarios_guard_token_v1', 'cardiolink_usuarios_token_vigente_v1')), false),
  'gancho', coalesce((SELECT string_agg(c, ',') FROM pg_db_role_setting s JOIN pg_roles r ON r.oid = s.setrole, unnest(s.setconfig) c WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%'), 'inactivo'),
  'storage', to_regclass('storage.objects') IS NOT NULL AND EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = to_regclass('storage.objects') AND polname = 'cardiolink_token_vigente_v1_restrictiva'),
  'storage_permisivas', CASE WHEN to_regclass('storage.objects') IS NULL THEN NULL ELSE (SELECT count(*) FROM pg_policy WHERE polrelid = to_regclass('storage.objects') AND polpermissive) END,
  'revocaciones', CASE WHEN to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NULL THEN NULL ELSE ((xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public.cardiolink_usuarios_revocaciones_v1', false, true, '')))[1])::text::int END,
  'funciones_centrales_hash', (SELECT md5(coalesce(string_agg(p.oid::regprocedure::text || md5(p.prosrc), '|' ORDER BY p.oid::regprocedure::text), '')) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname NOT LIKE 'cardiolink\_usuario\_%' ESCAPE '\' AND p.proname NOT LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' AND p.proname <> 'cardiolink_mi_credencial_v1'),
  'politicas_public_hash', (SELECT md5(coalesce(string_agg(concat_ws('~', tablename, policyname, cmd, qual, with_check), '|' ORDER BY tablename, policyname), '')) FROM pg_policies WHERE schemaname = 'public'),
  'cuentas_auth', (SELECT count(*) FROM auth.users),
  'sesiones_auth', (SELECT count(*) FROM auth.sessions)
) AS checks_sesiones;
