-- CardioLink · Gestión de usuarios V1 · INCREMENTAL 40001 -> 55000 · CHECKS de SOLO LECTURA (antes y después). GENERADO: no editar a mano. Devuelve UNA fila jsonb.
-- ANTES (esperado): estado='anterior_40001'. DESPUÉS (esperado): estado='corregido_55000', funciones_con_40001=0. 'otro' = las funciones difieren de ambas versiones conocidas (no aplicar).
SELECT jsonb_build_object(
  'bloque1_aplicado', to_regclass('public.cardiolink_usuarios_eventos_v1') IS NOT NULL,
  'estado', (SELECT CASE WHEN count(*) <> 3 THEN NULL
      WHEN bool_and(md5(p.prosrc) = CASE p.proname WHEN 'cardiolink_usuario_estado_v1' THEN '8075a43d9e5e3e4f01c65a0c9c722779' WHEN 'cardiolink_usuario_credencial_emitir_v1' THEN 'bb856313711f8c3f29e80b3fae6c9789' WHEN 'cardiolink_usuario_credencial_confirmar_v1' THEN '645301350679204c778e01aa88d72723' END) THEN 'anterior_40001'
      WHEN bool_and(md5(p.prosrc) = CASE p.proname WHEN 'cardiolink_usuario_estado_v1' THEN '9513a5df40a9a59011a96f4c4b97b4e5' WHEN 'cardiolink_usuario_credencial_emitir_v1' THEN 'e03d4f00dd265e5d9b89c0567d520a55' WHEN 'cardiolink_usuario_credencial_confirmar_v1' THEN '6de0fd6df244eee2e93ffca5e8f3ead1' END) THEN 'corregido_55000' ELSE 'otro' END
      FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1')),
  'funciones_con_40001', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\') AND prosrc LIKE '%ERRCODE = ''40001''%'),
  'funciones_modulo', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')),
  'grants_service_role_8', (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND has_function_privilege('service_role', p.oid, 'EXECUTE') AND p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\')
) AS checks_incr_revision_55000;
