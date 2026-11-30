-- CardioLink · Gestión de usuarios V1 · INCREMENTAL (PROPUESTA, NO EJECUTAR sin autorización) · nombre y apellido de las secretarias (opción A del Bloque 4)
-- POR QUÉ: el servidor no guarda hoy el nombre de una secretaria; el listado sólo puede mostrar su usuario. Se agrega UNA fuente de identidad, en el servidor, con validación, auditoría y revisión optimista.
-- QUÉ AGREGA (todo aditivo; NO modifica ninguna función, política ni permiso existente):
--   * cardiolink_user_roles.nombre / apellido (nullable). CHECK: ambos o ninguno, sólo para base_role = 'secretaria' (los médicos siguen obteniendo su nombre del catálogo profesional: una sola fuente
--     de identidad por rol), 1-60 caracteres, sin espacios al borde ni dobles, sin caracteres de control ni < >.
--   * cardiolink_usuario_nombre_v1(p_actor, p_user_id, p_nombre, p_apellido, p_revision_esperada): ESCRITURA, sólo service_role (la llama admin-users v8). Revalida al actor, usa la revisión optimista
--     (el trigger existente de la tabla incrementa `revision`), registra el evento 'cambio_nombre' (sin pisar el trigger de auditoría de roles, que ignora este cambio) y devuelve el estado.
--     p_revision_esperada NULL se acepta SÓLO para la carga inicial (nombre y apellido todavía vacíos): no puede pisar un dato existente.
--   * cardiolink_usuarios_nombres_v1(): LECTURA para owner/admin (misma validación que cardiolink_usuarios_listar_v1). Devuelve {generado_en, nombres:{<user_id>:{nombre,apellido}}}. Se pidió como función
--     aparte para NO reemplazar `cardiolink_usuarios_listar_v1` (rollback trivial, sin riesgo de pisar la función vigente).
--   * 'cambio_nombre' en el CHECK de acciones de la auditoría (ampliación; las filas existentes siguen válidas).
-- NO cambia permisos: el nombre es sólo para mostrar y no interviene en ninguna autorización. Compatible con cuentas antiguas (nombre NULL = se muestra el usuario). Sin datos de multicentro.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL OR to_regprocedure('public.cardiolink_usuarios_actor_ok_v1(uuid)') IS NULL
     OR to_regprocedure('public.cardiolink_usuarios_evento_v1(uuid,text,uuid,text,jsonb,jsonb,text,uuid)') IS NULL OR to_regprocedure('public.cardiolink_usuarios_ctx_v1(uuid,text,uuid,text)') IS NULL THEN
    RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles' AND column_name IN ('nombre', 'apellido'))
     OR to_regprocedure('public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_nombres_v1()') IS NOT NULL THEN
    RAISE EXCEPTION 'El incremental de nombres ya está aplicado: no se repite'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conrelid = 'public.cardiolink_usuarios_eventos_v1'::regclass AND conname = 'cuev1_accion') THEN RAISE EXCEPTION 'Precondición: falta cuev1_accion'; END IF;
END $$;

ALTER TABLE public.cardiolink_user_roles ADD COLUMN nombre text;
ALTER TABLE public.cardiolink_user_roles ADD COLUMN apellido text;
ALTER TABLE public.cardiolink_user_roles ADD CONSTRAINT cardiolink_user_roles_nombre_ck CHECK (
  (nombre IS NULL AND apellido IS NULL)
  OR (nombre IS NOT NULL AND apellido IS NOT NULL AND base_role = 'secretaria'
      AND char_length(nombre) BETWEEN 1 AND 60 AND char_length(apellido) BETWEEN 1 AND 60
      AND nombre = btrim(nombre) AND apellido = btrim(apellido)
      AND nombre !~ '\s\s' AND apellido !~ '\s\s'
      AND nombre !~ '[[:cntrl:]<>]' AND apellido !~ '[[:cntrl:]<>]'));
COMMENT ON COLUMN public.cardiolink_user_roles.nombre IS 'Nombre para MOSTRAR de una secretaria (los médicos usan el catálogo profesional). Nunca se usa para autorizar. Gestión de usuarios V1.';
COMMENT ON COLUMN public.cardiolink_user_roles.apellido IS 'Apellido para MOSTRAR de una secretaria. Nunca se usa para autorizar. Gestión de usuarios V1.';

-- La auditoría admite el nuevo tipo de evento (ampliación del CHECK; las filas existentes siguen cumpliéndolo).
ALTER TABLE public.cardiolink_usuarios_eventos_v1 DROP CONSTRAINT cuev1_accion;
ALTER TABLE public.cardiolink_usuarios_eventos_v1 ADD CONSTRAINT cuev1_accion CHECK (accion IN ('rol_alta', 'rol_baja', 'activar', 'desactivar', 'cambio_rol', 'cambio_profesional', 'cambio_clave', 'alta_reservada', 'alta_cancelada', 'alta_confirmada',
  'cuenta_incorporada', 'credencial_emitida', 'credencial_confirmada', 'auth_usuario_creado', 'auth_bloqueo', 'auth_desbloqueo', 'auth_password_emitida', 'auth_password_cambiada', 'auth_compensacion', 'cambio_nombre'));

CREATE FUNCTION public.cardiolink_usuario_nombre_v1(p_actor uuid, p_user_id uuid, p_nombre text, p_apellido text, p_revision_esperada integer DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; v_nom text; v_ape text;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  v_nom := nullif(btrim(regexp_replace(coalesce(p_nombre, ''), '\s+', ' ', 'g')), ''); v_ape := nullif(btrim(regexp_replace(coalesce(p_apellido, ''), '\s+', ' ', 'g')), '');
  IF (v_nom IS NULL) <> (v_ape IS NULL) THEN RAISE EXCEPTION 'Nombre y apellido van juntos' USING ERRCODE = '22023', HINT = 'NOMBRE_INVALIDO'; END IF;
  IF v_nom IS NOT NULL AND (char_length(v_nom) > 60 OR char_length(v_ape) > 60 OR v_nom ~ '[[:cntrl:]<>]' OR v_ape ~ '[[:cntrl:]<>]') THEN RAISE EXCEPTION 'El nombre no es válido' USING ERRCODE = '22023', HINT = 'NOMBRE_INVALIDO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role <> 'secretaria' THEN RAISE EXCEPTION 'El nombre se guarda sólo para secretarías' USING ERRCODE = '22023', HINT = 'ROL_NO_APLICA'; END IF;
  IF r.nombre IS NOT DISTINCT FROM v_nom AND r.apellido IS NOT DISTINCT FROM v_ape THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'revision', r.revision, 'nombre', r.nombre, 'apellido', r.apellido); END IF;
  -- Revisión optimista. NULL sólo para la carga inicial: no puede pisar un nombre ya cargado.
  IF p_revision_esperada IS NULL THEN
    IF r.nombre IS NOT NULL OR r.apellido IS NOT NULL THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
  ELSIF r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
  UPDATE public.cardiolink_user_roles SET nombre = v_nom, apellido = v_ape, updated_by = p_actor WHERE user_id = p_user_id;   -- el trigger de la tabla incrementa `revision`; el de auditoría de roles no registra este cambio
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'cambio_nombre', p_actor, 'servicio',
    jsonb_build_object('nombre', r.nombre, 'apellido', r.apellido, 'revision', r.revision), jsonb_build_object('nombre', v_nom, 'apellido', v_ape, 'revision', r.revision + 1), NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'revision', r.revision, 'nombre', r.nombre, 'apellido', r.apellido);
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_nombre_v1(uuid, uuid, text, text, integer) TO service_role;

CREATE FUNCTION public.cardiolink_usuarios_nombres_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  RETURN jsonb_build_object('generado_en', now(), 'nombres', coalesce((SELECT jsonb_object_agg(r.user_id::text, jsonb_build_object('nombre', r.nombre, 'apellido', r.apellido)) FROM public.cardiolink_user_roles r WHERE r.nombre IS NOT NULL), '{}'::jsonb));
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_nombres_v1() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_nombres_v1() TO authenticated;   -- la función valida owner/admin con auth.uid(); mismo criterio que cardiolink_usuarios_listar_v1

DO $$
BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_nombre_v1(uuid,uuid,text,text,integer)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de nombre_v1'; END IF;
  IF has_function_privilege('anon', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE') OR NOT has_function_privilege('authenticated', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE')
     OR has_function_privilege('service_role', 'public.cardiolink_usuarios_nombres_v1()', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de nombres_v1'; END IF;
  IF has_table_privilege('authenticated', 'public.cardiolink_user_roles', 'SELECT') OR has_table_privilege('anon', 'public.cardiolink_user_roles', 'SELECT') THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles sigue sin acceso directo para clientes'; END IF;
END $$;
COMMIT;
