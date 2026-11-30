-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · STORAGE (PROPUESTA, NO EJECUTAR sin autorización expresa)
-- Requiere pending_review_usuarios_v1_sesiones_PROPUESTA.sql aplicado. Hace que Storage rechace los tokens revocados SIN modificar ninguna función ni política existente.
--
-- Por qué una política RESTRICTIVA: el gancho db-pre-request lo ejecuta PostgREST y Storage NO pasa por PostgREST (verificado en STAGING: un token de sesión cerrada leyó un documento con
-- GET /storage/v1/object/authenticated/...). Storage evalúa las políticas de storage.objects con los claims del token. Una política RESTRICTIVA se combina con TODAS las permisivas existentes
-- con AND: el acceso exige las políticas actuales Y que el token sea vigente. Es aditiva (no toca las 8 políticas actuales de patient-documents y billing-copies ni sus funciones) y se retira con un DROP POLICY.
-- Para tokens sin revocación el costo es una búsqueda por clave primaria por evaluación.
-- NO cubre las URLs firmadas ya emitidas (son capacidades con vencimiento propio: ver pending_review_usuarios_v1_SESIONES_INFORME.md §URLs firmadas).
--
-- Si el proyecto alojado no permitiera crear políticas sobre storage.objects, esta propuesta se reemplaza por agregar `AND public.cardiolink_usuarios_token_vigente_v1()` a las 4 funciones que usan las políticas
-- de Storage (cardiolink_has_clinical_documents_access, cardiolink_ctx_rol_v1, cardiolink_can_delete_clinical_document, cardiolink_copia_facturacion_puede_eliminar_v1): modificación de funciones centrales, aparte.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NULL THEN RAISE EXCEPTION 'Precondición: falta pending_review_usuarios_v1_sesiones_PROPUESTA.sql'; END IF;
  IF to_regclass('storage.objects') IS NULL THEN RAISE EXCEPTION 'Precondición: no existe storage.objects'; END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'storage.objects'::regclass) THEN RAISE EXCEPTION 'Precondición: storage.objects debe tener RLS'; END IF;
  IF EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'storage.objects'::regclass AND polname = 'cardiolink_token_vigente_v1_restrictiva') THEN RAISE EXCEPTION 'La política ya existe: no se repite'; END IF;
END $$;
CREATE POLICY cardiolink_token_vigente_v1_restrictiva ON storage.objects AS RESTRICTIVE FOR ALL TO authenticated
  USING ((SELECT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false))) WITH CHECK ((SELECT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false)));
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'storage.objects'::regclass AND polname = 'cardiolink_token_vigente_v1_restrictiva' AND NOT polpermissive AND polcmd = '*') THEN
    RAISE EXCEPTION 'Postcondición: la política restrictiva no quedó como se esperaba'; END IF;
END $$;
COMMIT;
