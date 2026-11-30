-- Rollback exacto del cierre a anon de las 3 funciones (PROPUESTA): devuelve EXECUTE a PUBLIC y anon (el ACL original de Production: =X, postgres, anon, authenticated, service_role). No toca nada más.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE
  v_f text[] := ARRAY['public.cardiolink_es_admin_u_owner()', 'public.cardiolink_es_propio_profesional(text)', 'public.cardiolink_has_communications_access()'];
  v_s text; v_n int := 0; v_oid oid;
BEGIN
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    IF has_function_privilege('anon', v_oid, 'EXECUTE') THEN RAISE EXCEPTION 'Rollback: el cierre a anon no está aplicado en % (estado inesperado)', v_s; END IF;
    v_n := v_n + 1;
  END LOOP;
  IF v_n = 0 THEN RAISE NOTICE 'No existe ninguna de las 3 funciones en esta base; no se hace nada.'; RETURN; END IF;
  FOREACH v_s IN ARRAY v_f LOOP
    v_oid := to_regprocedure(v_s); CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO PUBLIC, anon, authenticated, service_role', v_s);
  END LOOP;
END $$;
COMMIT;
