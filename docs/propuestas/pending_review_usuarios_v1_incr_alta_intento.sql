-- CardioLink · Gestión de usuarios V1 · INCREMENTAL (PROPUESTA, NO EJECUTAR sin autorización) · concesión atómica del intento de recuperación de un alta
-- POR QUÉ: la recuperación de una reserva vieja necesita que DOS recuperaciones simultáneas (o una recuperación y un intento anterior que Auth completa tarde) no cambien la contraseña de la misma cuenta
-- a la vez. Con sólo la ventana por edad de la reserva, dos recuperaciones que llegan después de la ventana pasan las dos. El control mínimo es una CONCESIÓN atómica en SQL: sólo un intento por ventana.
-- QUÉ AGREGA (sólo en el módulo, sin tocar nada existente fuera de él): columnas altas.intento_en e intento_id (nullables) + funciones cardiolink_usuario_alta_intentar_v1 (concede y devuelve un intento_id propio)
-- y cardiolink_usuario_alta_intento_vigente_v1 (la ejecución verifica que su concesión sigue siendo la vigente antes de tocar Auth y antes de confirmar). Ambas sólo para service_role. NO modifica ninguna función existente.
-- Se activa en admin-users con la opción de configuración `usarLease` (ADMIN_USERS_USAR_LEASE=si); sin el SQL, admin-users usa la ventana por edad.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_altas_v1') IS NULL THEN RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_usuarios_altas_v1' AND column_name = 'intento_en')
     OR to_regprocedure('public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)') IS NOT NULL OR to_regprocedure('public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)') IS NOT NULL THEN RAISE EXCEPTION 'La concesión de intentos ya está aplicada: no se repite'; END IF;
END $$;
ALTER TABLE public.cardiolink_usuarios_altas_v1 ADD COLUMN intento_en timestamptz;   -- último intento de recuperación concedido (NULL = ninguno; se usa creada_en)
ALTER TABLE public.cardiolink_usuarios_altas_v1 ADD COLUMN intento_id uuid;      -- identificador de ese intento: sólo su titular puede seguir; otro intento posterior lo reemplaza

-- Concede el intento si pasó la ventana desde el último intento (o desde la creación de la reserva); si no, informa cuánto falta. Atómico: la fila se bloquea.
CREATE FUNCTION public.cardiolink_usuario_alta_intentar_v1(p_actor uuid, p_solicitud uuid, p_ventana_seg integer) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE; v_ref timestamptz; v_edad numeric; v_id uuid;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_ventana_seg IS NULL OR p_ventana_seg NOT BETWEEN 10 AND 3600 THEN RAISE EXCEPTION 'Parámetros inválidos' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La solicitud no existe' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF v.actor <> p_actor THEN RAISE EXCEPTION 'La reserva pertenece a otro administrador' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF v.estado <> 'reservada' THEN RAISE EXCEPTION 'La reserva ya no está vigente (%)', v.estado USING ERRCODE = '55000', HINT = 'ESTADO'; END IF;
  IF v.vence_en < now() THEN RAISE EXCEPTION 'La reserva venció: usá una solicitud nueva' USING ERRCODE = '55000', HINT = 'RESERVA_VENCIDA'; END IF;
  v_ref := coalesce(v.intento_en, v.creada_en); v_edad := extract(epoch FROM now() - v_ref);
  IF v_edad < p_ventana_seg THEN RETURN jsonb_build_object('ok', true, 'puede', false, 'espera_s', ceil(p_ventana_seg - v_edad)); END IF;
  v_id := gen_random_uuid();
  UPDATE public.cardiolink_usuarios_altas_v1 SET intento_en = now(), intento_id = v_id WHERE solicitud_id = p_solicitud;
  RETURN jsonb_build_object('ok', true, 'puede', true, 'espera_s', 0, 'intento_id', v_id);
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_alta_intentar_v1(uuid, uuid, integer) TO service_role;
-- Verifica que `p_intento` sigue siendo el intento concedido vigente de una reserva vigente. Sólo lee (sin bloquear); no modifica ni libera nada: una concesión no se "libera", se REEMPLAZA por la siguiente cuando pasa la ventana.
CREATE FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(p_actor uuid, p_solicitud uuid, p_intento uuid) RETURNS jsonb
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_intento IS NULL THEN RAISE EXCEPTION 'Parámetros inválidos' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud;
  IF NOT FOUND OR v.actor <> p_actor THEN RETURN jsonb_build_object('ok', true, 'vigente', false, 'estado', null); END IF;
  RETURN jsonb_build_object('ok', true, 'estado', v.estado, 'vigente', (v.estado = 'reservada' AND v.vence_en >= now() AND v.intento_id IS NOT DISTINCT FROM p_intento));
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuario_alta_intento_vigente_v1(uuid, uuid, uuid) TO service_role;
DO $$
BEGIN
  IF has_function_privilege('anon', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_alta_intento_vigente_v1(uuid,uuid,uuid)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de intento_vigente_v1'; END IF;
  IF has_function_privilege('anon', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE') OR has_function_privilege('authenticated', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE')
     OR NOT has_function_privilege('service_role', 'public.cardiolink_usuario_alta_intentar_v1(uuid,uuid,integer)', 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: privilegios de alta_intentar_v1'; END IF;
  IF has_table_privilege('service_role', 'public.cardiolink_usuarios_altas_v1', 'UPDATE') OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_altas_v1', 'SELECT') THEN RAISE EXCEPTION 'Postcondición: la tabla de altas sigue sin escritura directa'; END IF;
END $$;
COMMIT;
