-- CardioLink · Gestión de usuarios V1 · INCREMENTAL nombres · CHECKS de SOLO LECTURA (antes y después). Devuelve UNA fila jsonb.
-- ANTES (esperado): estado='sin_nombres', columnas=0, funciones=0. DESPUÉS (esperado): estado='con_nombres', columnas=2, funciones=2, check_nombre=true, accion_auditoria=true, privilegios_ok=true,
-- roles_con_nombre_no_secretaria=0, funciones_modulo=+2 respecto de antes. 'parcial' = sólo una parte (no aplicar ni retirar: revisar a mano). No modifica nada.
SELECT jsonb_build_object(
  'bloque1_aplicado', to_regclass('public.cardiolink_usuarios_eventos_v1') IS NOT NULL,
  'estado', CASE
      WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido')) = 2
       AND to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NOT NULL AND to_regprocedure('public.cardiolink_usuarios_nombres_v1()') IS NOT NULL
       AND EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_user_roles'::regclass AND conname = 'cardiolink_user_roles_nombre_ck') THEN 'con_nombres'
      WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido')) = 0
       AND to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NULL AND to_regprocedure('public.cardiolink_usuarios_nombres_v1()') IS NULL
       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_user_roles'::regclass AND conname = 'cardiolink_user_roles_nombre_ck') THEN 'sin_nombres'
      ELSE 'parcial' END,
  'columnas', (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido')),
  'funciones', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN ('cardiolink_usuario_nombre_v1', 'cardiolink_usuarios_nombres_v1')),
  'check_nombre', EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_user_roles'::regclass AND conname = 'cardiolink_user_roles_nombre_ck'),
  'accion_auditoria', EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_usuarios_eventos_v1'::regclass AND conname = 'cuev1_accion' AND pg_get_constraintdef(oid) LIKE '%cambio_nombre%'),
  'privilegios_ok', (SELECT coalesce(bool_and(p.prosecdef AND p.proconfig::text LIKE '%search_path=pg_catalog, public%' AND NOT has_function_privilege('anon', p.oid, 'EXECUTE') AND NOT has_function_privilege('public', p.oid, 'EXECUTE')
                       AND CASE p.proname WHEN 'cardiolink_usuario_nombre_v1' THEN has_function_privilege('service_role', p.oid, 'EXECUTE') AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE')
                                          ELSE has_function_privilege('authenticated', p.oid, 'EXECUTE') AND NOT has_function_privilege('service_role', p.oid, 'EXECUTE') END), false)
                       FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_nombre_v1', 'cardiolink_usuarios_nombres_v1')),
  'roles_sin_acceso_directo', NOT (has_table_privilege('authenticated', 'public.cardiolink_user_roles', 'SELECT') OR has_table_privilege('anon', 'public.cardiolink_user_roles', 'SELECT')),
  'roles_con_nombre', CASE WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name = 'nombre') = 1 THEN (SELECT (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public.cardiolink_user_roles WHERE nombre IS NOT NULL', false, true, '')))[1]::text::int) END,
  'roles_con_nombre_no_secretaria', CASE WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name = 'nombre') = 1 THEN (SELECT (xpath('/row/c/text()', query_to_xml('SELECT count(*) AS c FROM public.cardiolink_user_roles WHERE nombre IS NOT NULL AND base_role <> ''secretaria''', false, true, '')))[1]::text::int) END,
  'funciones_modulo', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')),
  'secretarias', (SELECT count(*) FROM public.cardiolink_user_roles WHERE base_role = 'secretaria'),
  'roles_total', (SELECT count(*) FROM public.cardiolink_user_roles)
) AS checks_incr_nombres;
