-- CardioLink · Gestión de usuarios V1 · INCREMENTAL · ROLLBACK de la corrección 40001 -> 55000 (SQL GENERADO: no editar a mano).
-- Restaura el código EXACTO del Bloque 1 original en las 3 funciones. Se NIEGA si las funciones no están en la versión corregida. No toca datos, privilegios ni otras funciones.
-- ATENCIÓN: restaura el comportamiento que degrada la API ante conflictos de revisión; usarlo sólo si la corrección causara otro problema.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '9513a5df40a9a59011a96f4c4b97b4e5'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'e03d4f00dd265e5d9b89c0567d520a55'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '6de0fd6df244eee2e93ffca5e8f3ead1')) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Rollback abortado: % no está en la versión corregida', r.f; END IF;
  END LOOP;
END $$;
CREATE TEMP TABLE t_incr_acl_r ON COMMIT DROP AS SELECT p.oid::regprocedure::text AS f, p.proacl::text AS acl, p.proconfig::text AS cfg, p.prosecdef AS definer, p.proowner::regrole::text AS owner FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ('cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1');


-- cardiolink_usuario_estado_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_estado_v1(p_actor uuid, p_user_id uuid, p_activo boolean, p_revision_esperada integer, p_motivo text DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_estado text; v_cambio boolean := false;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL OR p_activo IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se modifica desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  IF p_activo THEN
    IF v_tiene_c AND c.debe_cambiar THEN
      IF c.activar_al_confirmar THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision); END IF;
      IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = true WHERE user_id = p_user_id;   -- sigue inactiva hasta que cambie la contraseña
      PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'activar', p_actor, 'servicio', jsonb_build_object('estado', 'desactivada'), jsonb_build_object('estado', 'pendiente_cambio_password'), p_motivo, NULL);
      RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision);
    END IF;
    IF r.active THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'activa', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_actor WHERE user_id = p_user_id;
    v_cambio := true;
  ELSE
    IF NOT r.active AND (NOT v_tiene_c OR NOT c.debe_cambiar OR NOT c.activar_al_confirmar) THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'desactivada', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
    IF v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar THEN
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = false WHERE user_id = p_user_id;
      IF NOT r.active THEN PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'desactivar', p_actor, 'servicio', jsonb_build_object('estado', 'pendiente_cambio_password'), jsonb_build_object('estado', 'desactivada'), p_motivo, NULL); END IF;
    END IF;
    v_cambio := true;
  END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id; v_tiene_c := FOUND;
  v_estado := public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN v_tiene_c THEN c.debe_cambiar END, CASE WHEN v_tiene_c THEN c.activar_al_confirmar END, CASE WHEN v_tiene_c THEN c.expira_en END);
  RETURN jsonb_build_object('ok', true, 'cambio', v_cambio, 'estado', v_estado, 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_emitir_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_emitir_v1(p_actor uuid, p_user_id uuid, p_revision_esperada integer, p_motivo text DEFAULT NULL, p_vence_horas integer DEFAULT 72, p_enfriamiento_seg integer DEFAULT 0, p_jwt_exp_seg integer DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_tiene_c boolean; v_activar boolean; v_exp timestamptz; v_act timestamptz; v_ult timestamptz;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF p_jwt_exp_seg IS NOT NULL AND p_jwt_exp_seg NOT BETWEEN 300 AND 172800 THEN RAISE EXCEPTION 'Vigencia del JWT fuera de rango (300-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_vence_horas, 72) NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Vigencia de la contraseña temporal fuera de rango (1-168 horas)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_enfriamiento_seg, 0) NOT BETWEEN 0 AND 172800 THEN RAISE EXCEPTION 'Enfriamiento fuera de rango (0-172800 segundos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'La cuenta no tiene rol' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF r.base_role IN ('owner', 'admin') OR p_user_id = p_actor THEN RAISE EXCEPTION 'Cuenta protegida: no se restablece desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '40001', HINT = 'REVISION'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE; v_tiene_c := FOUND;
  v_activar := r.active OR (v_tiene_c AND c.debe_cambiar AND c.activar_al_confirmar);   -- una cuenta desactivada por el administrador NO se reactiva sola al cambiar la contraseña
  v_exp := now() + make_interval(hours => coalesce(p_vence_horas, 72));
  -- Habilitación diferida: (a) enfriamiento fijo opcional; (b) ventana residual CALCULADA: si se informa la vigencia del JWT, la cuenta no se habilita hasta que ningún token emitido a las sesiones que existían al restablecer pueda seguir vigente (última actividad de la sesión + vigencia). Sin sesiones o con actividad antigua, la espera es 0.
  v_act := now() + make_interval(secs => coalesce(p_enfriamiento_seg, 0));
  IF p_jwt_exp_seg IS NOT NULL THEN
    SELECT max(greatest(s.created_at, s.updated_at, s.refreshed_at AT TIME ZONE 'UTC')) INTO v_ult FROM auth.sessions s WHERE s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
    IF v_ult IS NOT NULL THEN v_act := greatest(v_act, v_ult + make_interval(secs => p_jwt_exp_seg)); END IF;
  END IF;
  v_act := greatest(v_act, now());
  PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, coalesce(nullif(btrim(p_motivo), ''), 'restablecimiento de contraseña'));
  IF r.active THEN UPDATE public.cardiolink_user_roles SET active = false, updated_by = p_actor WHERE user_id = p_user_id; END IF;
  IF v_tiene_c THEN UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = true, activar_al_confirmar = v_activar, emitida_en = now(), emitida_por = p_actor, expira_en = v_exp, cambiada_en = NULL,
                      emision_id = gen_random_uuid(), activable_desde = v_act WHERE user_id = p_user_id;
  ELSE INSERT INTO public.cardiolink_usuarios_credenciales_v1 (user_id, debe_cambiar, activar_al_confirmar, emitida_por, expira_en, activable_desde) VALUES (p_user_id, true, v_activar, p_actor, v_exp, v_act); END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_emitida', p_actor, 'servicio', NULL, jsonb_build_object('expira_en', v_exp, 'activar_al_confirmar', v_activar, 'enfriamiento_seg', coalesce(p_enfriamiento_seg, 0), 'espera_hasta', v_act), p_motivo, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT revision INTO r.revision FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, v_activar, v_exp), 'expira_en', v_exp, 'activable_desde', v_act, 'emision_id', (SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id), 'revision', r.revision);
END $f$;

-- cardiolink_usuario_credencial_confirmar_v1
CREATE OR REPLACE FUNCTION public.cardiolink_usuario_credencial_confirmar_v1(p_user_id uuid, p_emision uuid, p_session_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE; v_activada boolean := false; v_sc timestamptz;
BEGIN
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR r.base_role IN ('owner', 'admin') THEN RAISE EXCEPTION 'La cuenta no está gestionada por este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND OR NOT c.debe_cambiar THEN
    RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, CASE WHEN FOUND THEN c.debe_cambiar END, CASE WHEN FOUND THEN c.activar_al_confirmar END, CASE WHEN FOUND THEN c.expira_en END));
  END IF;
  IF p_emision IS NULL OR p_session_id IS NULL THEN RAISE EXCEPTION 'Faltan la emisión y la sesión que confirman el cambio' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  -- (1) la confirmación debe referirse a la emisión que el usuario vio: si el administrador restableció de nuevo mientras tanto, la contraseña actual en Auth NO es la que cambió el usuario
  IF p_emision <> c.emision_id THEN RAISE EXCEPTION 'La contraseña temporal fue restablecida mientras tanto: ingresá con la nueva' USING ERRCODE = '40001', HINT = 'CREDENCIAL_CAMBIO'; END IF;
  IF c.expira_en < now() THEN RAISE EXCEPTION 'La contraseña temporal venció: el administrador debe restablecerla' USING ERRCODE = '55000', HINT = 'CREDENCIAL_VENCIDA'; END IF;
  IF now() < c.activable_desde THEN RAISE EXCEPTION 'La cuenta se habilitará recién el %', c.activable_desde USING ERRCODE = '55000', HINT = 'ENFRIAMIENTO'; END IF;
  -- (2) la sesión que confirma debe haberse creado DESPUÉS del restablecimiento (un JWT/sesión anterior no puede confirmar) y (3) no debe quedar ninguna otra sesión viva de la cuenta (la Edge Function las revoca con la API soportada antes de confirmar)
  SELECT s.created_at INTO v_sc FROM auth.sessions s WHERE s.id = p_session_id AND s.user_id = p_user_id AND (s.not_after IS NULL OR s.not_after > now());
  IF NOT FOUND OR v_sc IS NULL THEN RAISE EXCEPTION 'La sesión que confirma no existe o venció' USING ERRCODE = '55000', HINT = 'SESION_INVALIDA'; END IF;
  IF v_sc < c.emitida_en THEN RAISE EXCEPTION 'La sesión es anterior al restablecimiento: ingresá de nuevo con la contraseña temporal' USING ERRCODE = '55000', HINT = 'SESION_ANTERIOR'; END IF;
  IF EXISTS (SELECT 1 FROM auth.sessions o WHERE o.user_id = p_user_id AND o.id <> p_session_id AND (o.not_after IS NULL OR o.not_after > now())) THEN
    RAISE EXCEPTION 'Quedan sesiones anteriores vivas: hay que revocarlas antes de habilitar la cuenta' USING ERRCODE = '55000', HINT = 'SESIONES_ANTERIORES'; END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(p_user_id, 'usuario', NULL, 'cambio de contraseña temporal');
  UPDATE public.cardiolink_usuarios_credenciales_v1 SET debe_cambiar = false, cambiada_en = now() WHERE user_id = p_user_id;
  IF c.activar_al_confirmar AND NOT r.active THEN UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_user_id WHERE user_id = p_user_id; v_activada := true; END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_confirmada', p_user_id, 'usuario', NULL, jsonb_build_object('activada', v_activada), NULL, NULL);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = p_user_id;
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, false, c.activar_al_confirmar, c.expira_en), 'revision', r.revision);
END $f$;

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    ('public.cardiolink_usuario_estado_v1(uuid,uuid,boolean,integer,text)', '8075a43d9e5e3e4f01c65a0c9c722779'),
    ('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)', 'bb856313711f8c3f29e80b3fae6c9789'),
    ('public.cardiolink_usuario_credencial_confirmar_v1(uuid,uuid,uuid)', '645301350679204c778e01aa88d72723')) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Postcondición: % no quedó como el original', r.f; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM t_incr_acl_r a JOIN pg_proc p ON p.oid::regprocedure::text = a.f
              WHERE p.proacl::text IS DISTINCT FROM a.acl OR p.proconfig::text IS DISTINCT FROM a.cfg OR p.prosecdef IS DISTINCT FROM a.definer OR p.proowner::regrole::text IS DISTINCT FROM a.owner) THEN
    RAISE EXCEPTION 'Postcondición: cambiaron privilegios, configuración o propietario'; END IF;
END $$;
COMMIT;
