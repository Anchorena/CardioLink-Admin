-- CardioLink · Seguridad · H3 (parte de MENSAJES internos) · PROPUESTA, NO EJECUTAR sin autorización · guarda de ESCRITURA de mensajes para el rol secretaría
-- DIAGNÓSTICO (STAGING y Production idénticos: mismas 5 políticas y mismas 5 funciones, verificado por md5): cardiolink_atencion_permitida_v2() devuelve true para la secretaría en TODA fila que no sea tipoRegistro='config'.
--   * Atenciones (turnos, cobros, observaciones): es el diseño documentado (BUSINESS_RULES: una secretaría no asociada "conserva Agenda, Sala de espera, Carga y la edición asistencial y administrativa de las atenciones"). NO se toca.
--   * Mensajes internos (tipoRegistro='mensaje'): la secretaría puede LEER, INSERTAR, MODIFICAR y BORRAR cualquier mensaje, también los dirigidos a otros usuarios, y puede falsificar remitente/creadoUid. El rol médico sí tiene aislamiento
--     (cardiolink_mensaje_visible_medico_v1 / _crea_medico_v1 y UPDATE/DELETE bloqueados). Esta propuesta cierra la ESCRITURA sin romper el circuito legítimo de la secretaría; el aislamiento de LECTURA queda aparte (requiere decidir el login de la secretaría).
-- QUÉ HACE (aditivo, sin tocar políticas ni funciones existentes): un trigger BEFORE INSERT/UPDATE/DELETE que sólo actúa cuando el rol activo es 'secretaria' Y la fila es (o pretende ser) un mensaje:
--   * INSERT: creadoUid debe ser la propia cuenta (auth.uid()) y el destino debe ser válido (como exige la RLS para médicos). No se puede crear un mensaje a nombre de otra persona.
--   * UPDATE: sólo puede cambiar `leidoPor` (marcar como leído, que es lo que hace la app) y sólo AGREGANDO elementos; el resto del contenido debe quedar idéntico; no puede convertir una atención en mensaje ni al revés.
--   * DELETE: sólo mensajes propios (creadoUid = auth.uid()).
--   Para los demás roles (owner/admin/médico) y para filas que no son mensajes: sin efecto (RETURN NEW/OLD).
-- NO CAMBIA la lectura. Impacto funcional esperado: ninguno para el uso normal (enviar, leer y marcar como leído).
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_atenciones') IS NULL OR to_regprocedure('public.cardiolink_ctx_rol_v1()') IS NULL THEN RAISE EXCEPTION 'Precondición: falta cardiolink_atenciones o cardiolink_ctx_rol_v1'; END IF;
  IF to_regprocedure('public.cardiolink_atenciones_guard_mensajes_secretaria_v1()') IS NOT NULL THEN RAISE EXCEPTION 'La guarda de mensajes ya está aplicada: no se repite'; END IF;
  IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid = 'public.cardiolink_atenciones'::regclass AND tgname = 'cardiolink_atenciones_guard_mensajes_secretaria_v1') THEN RAISE EXCEPTION 'El trigger ya existe'; END IF;
END $$;

CREATE FUNCTION public.cardiolink_atenciones_guard_mensajes_secretaria_v1() RETURNS trigger
 LANGUAGE plpgsql SET search_path = pg_catalog, public
AS $f$
DECLARE v_viejo jsonb; v_nuevo jsonb; v_uid text := auth.uid()::text;
BEGIN
  IF tg_op <> 'INSERT' THEN v_viejo := old.payload; END IF;
  IF tg_op <> 'DELETE' THEN v_nuevo := new.payload; END IF;
  -- Sólo importa si alguna de las dos caras es un mensaje; el resto de las filas y de los roles no se toca.
  IF coalesce(v_viejo ->> 'tipoRegistro', '') <> 'mensaje' AND coalesce(v_nuevo ->> 'tipoRegistro', '') <> 'mensaje' THEN RETURN CASE WHEN tg_op = 'DELETE' THEN old ELSE new END; END IF;
  IF public.cardiolink_ctx_rol_v1() IS DISTINCT FROM 'secretaria' THEN RETURN CASE WHEN tg_op = 'DELETE' THEN old ELSE new END; END IF;
  IF v_uid IS NULL OR v_uid = '' THEN RAISE EXCEPTION 'Mensaje rechazado: sesión sin identidad' USING ERRCODE = '42501'; END IF;
  IF tg_op = 'INSERT' THEN
    IF v_nuevo ->> 'tipoRegistro' <> 'mensaje' OR v_nuevo ->> 'creadoUid' IS DISTINCT FROM v_uid
       OR coalesce(v_nuevo ->> 'destino', 'todos') !~ '^(todos|rol:secretaria|rol:medico|usuario:[a-z0-9_.-]+)$' THEN
      RAISE EXCEPTION 'Mensaje rechazado: el remitente debe ser la propia cuenta y el destino válido' USING ERRCODE = '42501'; END IF;
    RETURN new;
  ELSIF tg_op = 'UPDATE' THEN
    IF coalesce(v_viejo ->> 'tipoRegistro', '') <> 'mensaje' OR coalesce(v_nuevo ->> 'tipoRegistro', '') <> 'mensaje' THEN
      RAISE EXCEPTION 'Mensaje rechazado: no se puede convertir una atención en mensaje ni al revés' USING ERRCODE = '42501'; END IF;
    IF (v_nuevo - 'leidoPor') IS DISTINCT FROM (v_viejo - 'leidoPor') THEN
      RAISE EXCEPTION 'Mensaje rechazado: sólo se puede marcar como leído' USING ERRCODE = '42501'; END IF;
    IF jsonb_typeof(coalesce(v_viejo -> 'leidoPor', '[]'::jsonb)) = 'array' AND NOT (coalesce(v_nuevo -> 'leidoPor', '[]'::jsonb) @> coalesce(v_viejo -> 'leidoPor', '[]'::jsonb)) THEN
      RAISE EXCEPTION 'Mensaje rechazado: las lecturas sólo se agregan' USING ERRCODE = '42501'; END IF;
    RETURN new;
  ELSE
    IF v_viejo ->> 'creadoUid' IS DISTINCT FROM v_uid THEN RAISE EXCEPTION 'Mensaje rechazado: sólo se pueden borrar los propios' USING ERRCODE = '42501'; END IF;
    RETURN old;
  END IF;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_atenciones_guard_mensajes_secretaria_v1() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER cardiolink_atenciones_guard_mensajes_secretaria_v1 BEFORE INSERT OR UPDATE OR DELETE ON public.cardiolink_atenciones FOR EACH ROW EXECUTE FUNCTION public.cardiolink_atenciones_guard_mensajes_secretaria_v1();
DO $$ BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_atenciones_guard_mensajes_secretaria_v1()', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_atenciones_guard_mensajes_secretaria_v1()', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: la función del trigger no debe ser ejecutable por clientes'; END IF;
END $$;
COMMIT;
