-- CardioLink · ACL de funciones accesibles por anon (Production) · PROPUESTA, NO EJECUTAR sin autorización
-- ESTADO VERIFICADO (solo lectura, 2026-11-27): en PRODUCTION tres funciones tienen EXECUTE para PUBLIC y anon; en STAGING solo para authenticated/service_role/postgres:
--   cardiolink_es_admin_u_owner()                      · cardiolink_es_propio_profesional(text)                · cardiolink_has_communications_access()
-- Las tres son SECURITY DEFINER, booleanas, con search_path fijo, y solo consultan la fila de cardiolink_user_roles de auth.uid(): para anon (auth.uid() NULL) devuelven false. No exponen datos de nadie.
-- Dependencias legítimas: solo políticas TO authenticated (notification_preferences, comunicaciones_config, prestacion_templates), la app (RPC con sesión) y Edge Functions con el JWT de la persona. El portal público NO las usa (no hay llamadas desde anon).
-- QUÉ HACE (mínimo, solo estas 3 funciones): REVOKE EXECUTE FROM PUBLIC y anon; deja authenticated, service_role y el propietario (el mismo ACL que STAGING). No toca ninguna otra función.
-- Rollback exacto: pending_review_acl_funciones_anon_v1_rollback.sql.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE
  v_f text[] := ARRAY['public.cardiolink_es_admin_u_owner()', 'public.cardiolink_es_propio_profesional(text)', 'public.cardiolink_has_communications_access()'];
  v_s text; v_n int := 0; v_ya int := 0; v_oid oid;
BEGIN
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    v_n := v_n + 1;
    IF NOT (SELECT prosecdef FROM pg_proc WHERE oid = v_oid) THEN RAISE EXCEPTION 'Precondición: % no es SECURITY DEFINER como se esperaba', v_s; END IF;
    IF NOT has_function_privilege('authenticated', v_oid, 'EXECUTE') OR NOT has_function_privilege('service_role', v_oid, 'EXECUTE') THEN RAISE EXCEPTION 'Precondición: authenticated y service_role deben poder ejecutar %', v_s; END IF;
    IF NOT has_function_privilege('anon', v_oid, 'EXECUTE') THEN v_ya := v_ya + 1; END IF;
  END LOOP;
  IF v_n = 0 THEN RAISE NOTICE 'No existe ninguna de las 3 funciones en esta base; no se hace nada.'; RETURN; END IF;
  IF v_ya = v_n THEN RAISE EXCEPTION 'El cierre a anon ya está aplicado: no se repite'; END IF;
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', v_s);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated, service_role', v_s);
    IF has_function_privilege('anon', v_oid, 'EXECUTE') OR NOT has_function_privilege('authenticated', v_oid, 'EXECUTE') OR NOT has_function_privilege('service_role', v_oid, 'EXECUTE')
       OR EXISTS (SELECT 1 FROM pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) g WHERE p.oid = v_oid AND g.grantee = 0 AND g.privilege_type = 'EXECUTE') THEN
      RAISE EXCEPTION 'Postcondición: % no quedó cerrada a anon/PUBLIC con authenticated y service_role intactos', v_s; END IF;
  END LOOP;
END $$;
COMMIT;
