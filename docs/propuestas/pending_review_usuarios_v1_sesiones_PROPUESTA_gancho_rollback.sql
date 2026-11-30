-- Rollback del COMPONENTE 2 (gancho db-pre-request de PostgREST) de la seguridad de sesiones (PROPUESTA). INDEPENDIENTE: no toca la tabla, las funciones ni Storage; no borra datos.
-- Es reversible al instante: PostgREST deja de ejecutar la función de control en el próximo `reload config`.
BEGIN;
ALTER ROLE authenticator RESET pgrst.db_pre_request;
NOTIFY pgrst, 'reload config';
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_db_role_setting s JOIN pg_roles r ON r.oid = s.setrole, unnest(s.setconfig) c WHERE r.rolname = 'authenticator' AND c LIKE 'pgrst.db_pre_request=%') THEN
    RAISE EXCEPTION 'Rollback: el gancho sigue configurado'; END IF;
END $$;
COMMIT;
