-- CardioLink · Gestión de usuarios V1 · INCREMENTAL concesión atómica del intento · CHECKS de SOLO LECTURA (antes y después). Devuelve UNA fila jsonb.
-- ANTES (esperado): estado='sin_concesion', todo lo demás false/0. DESPUÉS (esperado): estado='con_concesion', columnas=2, funciones=2, privilegios_ok=true, tabla_sin_escritura_directa=true, funciones_modulo=+2 respecto de antes.
-- 'parcial' = hay sólo una parte (no aplicar ni retirar: revisar a mano). No modifica nada.
SELECT jsonb_build_object(
  'bloque1_aplicado', to_regclass('public.cardiolink_usuarios_altas_v1') IS NOT NULL,
  'estado', CASE
      WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name IN ('intento_en', 'intento_id')) = 2
       AND to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NOT NULL AND to_regprocedure('public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)') IS NOT NULL THEN 'con_concesion'
      WHEN (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name IN ('intento_en', 'intento_id')) = 0
       AND to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NULL AND to_regprocedure('public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)') IS NULL THEN 'sin_concesion'
      ELSE 'parcial' END,
  'columnas', (SELECT count(*) FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name IN ('intento_en', 'intento_id')),
  'funciones', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN ('cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1')),
  'privilegios_ok', (SELECT coalesce(bool_and(has_function_privilege('service_role', p.oid, 'EXECUTE') AND NOT has_function_privilege('authenticated', p.oid, 'EXECUTE') AND NOT has_function_privilege('anon', p.oid, 'EXECUTE') AND NOT has_function_privilege('public', p.oid, 'EXECUTE') AND p.prosecdef AND p.proconfig::text LIKE '%search_path=pg_catalog, public%'), false)
                       FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1')),
  'tabla_sin_escritura_directa', NOT (has_table_privilege('service_role', 'public.cardiolink_usuarios_altas_v1', 'UPDATE') OR has_table_privilege('service_role', 'public.cardiolink_usuarios_altas_v1', 'INSERT') OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_altas_v1', 'SELECT')),
  'funciones_modulo', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')),
  'altas_total', (SELECT count(*) FROM public.cardiolink_usuarios_altas_v1),
  'altas_reservadas', (SELECT count(*) FROM public.cardiolink_usuarios_altas_v1 WHERE estado = 'reservada')
) AS checks_incr_alta_intento;
