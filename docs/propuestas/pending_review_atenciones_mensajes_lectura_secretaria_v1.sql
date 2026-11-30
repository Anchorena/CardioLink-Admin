-- CardioLink · Seguridad · H3-B · AISLAMIENTO DE LECTURA de mensajes internos para el rol secretaría · PROPUESTA, NO EJECUTAR sin autorización
-- COMPLEMENTA a pending_review_atenciones_mensajes_secretaria_v1.sql (guarda de ESCRITURA). Son independientes: la guarda cierra la escritura; esta propuesta cierra la LECTURA.
-- POR QUÉ: la política SELECT de cardiolink_atenciones deja leer a la secretaría toda fila que no sea 'config', incluidos los mensajes dirigidos a otras personas (Production: 54 mensajes, 48 dirigidos a una persona).
-- DISEÑO MÍNIMO (sólo aditivo; NO reemplaza ninguna política ni función existente; no hay que rediseñar la mensajería):
--   * UNA política RESTRICTIVA de SELECT (se combina con AND con las existentes). Para filas que no son mensajes, y para owner/admin/médico, no cambia nada. Para la secretaría, un mensaje es visible sólo si:
--       (a) es general: destino 'todos' o 'rol:secretaria';  (b) está dirigido a SU login (destino 'usuario:<login>');  (c) lo creó ella (creadoUid = auth.uid());
--       (d) es un mensaje antiguo SIN creadoUid cuyo remitente declarado (deUsuario) es su login.
--   * Identidad confirmada por el SERVIDOR: el login propio sale de cardiolink_user_roles.cardiolink_user_key de auth.uid() (cuenta ACTIVA), normalizado igual que el cliente (cardiolink_login_cliente_v1).
--     Ningún dato enviado por el cliente decide quién es la persona. deUsuario sólo se usa para los mensajes antiguos sin creadoUid (la guarda de escritura impide crear nuevos con remitente ajeno).
--   * El rol 'medico' conserva su regla propia (cardiolink_mensaje_visible_medico_v1); owner/admin ven todo, como hoy.
-- LÍMITE CONOCIDO (honesto): una secretaría cuyo alias heredado (config.usuarios) sea DISTINTO del login de su cuenta deja de ver los mensajes dirigidos individualmente a ese alias; los generales y los suyos se conservan.
--   Verificado en Production (sólo conteos): la única secretaría activa tiene el mismo login en su cuenta y en la configuración heredada.
-- Reversible: DROP POLICY + DROP FUNCTION (pending_review_atenciones_mensajes_lectura_secretaria_v1_rollback.sql).
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_atenciones') IS NULL OR to_regprocedure('public.cardiolink_ctx_rol_v1()') IS NULL OR to_regprocedure('public.cardiolink_login_cliente_v1(text)') IS NULL THEN RAISE EXCEPTION 'Precondición: faltan cardiolink_atenciones / cardiolink_ctx_rol_v1 / cardiolink_login_cliente_v1'; END IF;
  IF to_regprocedure('public.cardiolink_login_propio_v1()') IS NOT NULL OR to_regprocedure('public.cardiolink_mensaje_visible_secretaria_v1(jsonb,text,text,uuid)') IS NOT NULL
     OR EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'public.cardiolink_atenciones'::regclass AND polname = 'cardiolink_atenciones_mensajes_lectura_v1') THEN RAISE EXCEPTION 'El aislamiento de lectura de mensajes ya está aplicado: no se repite'; END IF;
END $$;

-- Login de la cuenta autenticada, confirmado por el servidor (cuenta activa). NULL si no hay sesión o la cuenta no tiene rol activo.
CREATE FUNCTION public.cardiolink_login_propio_v1() RETURNS text
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
 SELECT nullif(public.cardiolink_login_cliente_v1(r.cardiolink_user_key), '')
 FROM public.cardiolink_user_roles r WHERE auth.uid() IS NOT NULL AND r.user_id = auth.uid() AND r.active IS TRUE
$f$;
REVOKE ALL ON FUNCTION public.cardiolink_login_propio_v1() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_login_propio_v1() TO authenticated, service_role;

-- Predicado PURO (inlinable): true para todo lo que no sea un mensaje; owner/admin/médico: true (su regla ya está en las políticas existentes); secretaría: sólo lo que le corresponde; cualquier otro rol: false.
CREATE FUNCTION public.cardiolink_mensaje_visible_secretaria_v1(p_payload jsonb, p_rol text, p_login text, p_uid uuid) RETURNS boolean
 LANGUAGE sql IMMUTABLE PARALLEL SAFE
AS $f$
 SELECT CASE
   WHEN p_payload ->> 'tipoRegistro' IS DISTINCT FROM 'mensaje' THEN true
   WHEN p_rol IN ('owner', 'admin', 'medico') THEN true
   WHEN p_rol = 'secretaria' THEN coalesce(
        coalesce(p_payload ->> 'destino', 'todos') IN ('todos', 'rol:secretaria')
        OR (p_login IS NOT NULL AND p_payload ->> 'destino' LIKE 'usuario:%' AND pg_catalog.substr(p_payload ->> 'destino', 9) = p_login)
        OR (p_uid IS NOT NULL AND p_payload ->> 'creadoUid' = p_uid::text)
        OR (p_login IS NOT NULL AND p_payload ->> 'creadoUid' IS NULL AND public.cardiolink_login_cliente_v1(p_payload ->> 'deUsuario') = p_login), false)
   ELSE false END
$f$;
REVOKE ALL ON FUNCTION public.cardiolink_mensaje_visible_secretaria_v1(jsonb, text, text, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_mensaje_visible_secretaria_v1(jsonb, text, text, uuid) TO authenticated, service_role;

CREATE POLICY cardiolink_atenciones_mensajes_lectura_v1 ON public.cardiolink_atenciones AS RESTRICTIVE FOR SELECT TO authenticated
  USING (public.cardiolink_mensaje_visible_secretaria_v1(payload, (SELECT public.cardiolink_ctx_rol_v1()), (SELECT public.cardiolink_login_propio_v1()), (SELECT auth.uid())));

DO $$ BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_login_propio_v1()', 'EXECUTE') OR has_function_privilege('anon', 'public.cardiolink_mensaje_visible_secretaria_v1(jsonb,text,text,uuid)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: anon no debe ejecutar estas funciones'; END IF;
END $$;
COMMIT;
