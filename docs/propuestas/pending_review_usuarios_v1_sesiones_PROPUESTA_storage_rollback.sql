-- Rollback de la política restrictiva de Storage (PROPUESTA). No toca ninguna otra política ni función.
BEGIN;
DO $$
BEGIN
  IF to_regclass('storage.objects') IS NULL OR NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'storage.objects'::regclass AND polname = 'cardiolink_token_vigente_v1_restrictiva') THEN RAISE EXCEPTION 'Rollback: la política no existe'; END IF;
END $$;
DROP POLICY cardiolink_token_vigente_v1_restrictiva ON storage.objects;
COMMIT;
