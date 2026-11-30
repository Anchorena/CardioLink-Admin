-- CardioLink · Gestión de usuarios y asociaciones V1 · BLOQUE 1 · SQL de aplicación
-- BORRADOR PARA REVISIÓN. NO EJECUTAR en STAGING ni en Production sin autorización explícita. Rollback: pending_review_usuarios_v1_rollback.sql
-- Una sola transacción, sin DML sobre datos existentes. Falla (y revierte todo) si el estado de partida no es exactamente el esperado.
-- Diseño, contrato de la futura Edge Function `admin-users` y decisiones: pending_review_usuarios_v1_DISENO.md y pending_review_usuarios_v1_CONTRATO_EDGE.md.
--
-- QUÉ AGREGA (todo NUEVO; no modifica ninguna tabla, política, función ni dato existente):
--   Tablas (RLS activa, sin acceso de anon/authenticated):
--     cardiolink_usuarios_eventos_v1       auditoría append-only de toda operación sobre cuentas (y de cualquier cambio en cardiolink_user_roles, también por SQL manual).
--     cardiolink_usuarios_credenciales_v1  estado de "debe cambiar la contraseña temporal" (SOLO banderas y fechas; NUNCA contraseñas ni derivados de hashes).
--     cardiolink_usuarios_altas_v1         reservas de alta (idempotencia, concurrencia y no-adopción de cuentas huérfanas).
--   Funciones SECURITY DEFINER (search_path fijo, REVOKE explícito, GRANT explícito):
--     Lectura para owner/admin autenticado (validan auth.uid() en el servidor): listar, cuentas sin rol, profesionales disponibles, historial.
--     Para cualquier autenticado sobre SU cuenta: mi_credencial.
--     SOLO service_role (la futura Edge Function; revalidan al actor `p_actor` en SQL, no confían en quien llama): alta reservar/confirmar/cancelar, incorporar, estado, credencial emitir/confirmar, evento_auth.
--   Trigger AFTER INSERT/UPDATE/DELETE sobre cardiolink_user_roles: registra el cambio en la auditoría (actor = GUC cardiolink.actor de las funciones, o auth.uid(), o NULL = SQL manual).
--
-- QUÉ NO HACE (por diseño):
--   * No crea ni modifica cuentas de Supabase Auth, no toca auth.users ni auth.sessions (el bloqueo/desbloqueo, la contraseña y las sesiones son responsabilidad de la Edge Function vía API de administración).
--   * No almacena contraseñas ni nada derivado de ellas. La contraseña temporal la genera y fija la Edge Function; SQL sólo registra que existe una pendiente de cambio.
--   * No modifica cardiolink_asociar_secretaria_medico_v1 / cardiolink_listar_asociaciones_v1 / las tablas de asociaciones, ni la configuración legacy (__cardiolink_config_v1 sólo se LEE: catálogo y usuarios).
--   * No permite crear, modificar, desactivar ni restablecer cuentas owner/admin.
--   * No adopta cuentas de Auth preexistentes salvo la operación explícita `incorporar` (el administrador elige la cuenta y reescribe su correo para confirmarla).
--
-- CAMBIO OBLIGATORIO DE CONTRASEÑA TEMPORAL (del lado servidor, no sólo un modal): una cuenta nueva o restablecida queda con cardiolink_user_roles.active = false MIENTRAS
-- debe cambiar la contraseña ⇒ toda la RLS existente (que exige rol ACTIVO) le niega todo. Sólo la Edge Function —que cambia la contraseña ella misma en Auth y luego llama a
-- cardiolink_usuario_credencial_confirmar_v1— puede levantar esa condición y activar la cuenta. Un cliente que ignore el modal sigue sin acceso.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

-- ===== Precondiciones =====
DO $$
DECLARE v_n int;
BEGIN
  IF to_regclass('public.cardiolink_user_roles') IS NULL OR to_regclass('public.cardiolink_secretaria_medicos') IS NULL OR to_regclass('public.cardiolink_secretaria_medicos_eventos_v1') IS NULL
     OR to_regclass('public.cardiolink_atenciones') IS NULL OR to_regclass('auth.users') IS NULL THEN
    RAISE EXCEPTION 'Precondición: faltan cardiolink_user_roles / cardiolink_secretaria_medicos(+eventos) / cardiolink_atenciones / auth.users'; END IF;
  SELECT count(*) INTO v_n FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'cardiolink_user_roles'
     AND column_name IN ('user_id', 'cardiolink_user_key', 'base_role', 'active', 'professional_id', 'revision', 'created_by', 'updated_by', 'created_at', 'updated_at');
  IF v_n <> 10 THEN RAISE EXCEPTION 'Precondición: cardiolink_user_roles no tiene las 10 columnas esperadas (tiene %)', v_n; END IF;
  IF to_regprocedure('public.cardiolink_asociar_secretaria_medico_v1(uuid,uuid,boolean)') IS NULL OR to_regprocedure('public.cardiolink_listar_asociaciones_v1()') IS NULL THEN
    RAISE EXCEPTION 'Precondición: falta la PARTE 1 de asociaciones (p1)'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'public' AND tablename = 'cardiolink_user_roles' AND indexdef LIKE 'CREATE UNIQUE INDEX%' AND indexdef LIKE '%(professional_id)%') THEN
    RAISE EXCEPTION 'Precondición: falta el índice único parcial sobre cardiolink_user_roles(professional_id) (existe en STAGING y Production; no figura en la migración del repo)'; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = 'public' AND tablename = 'cardiolink_user_roles' AND indexdef LIKE 'CREATE UNIQUE INDEX%' AND indexdef LIKE '%cardiolink_user_key%') THEN
    RAISE EXCEPTION 'Precondición: falta el índice único sobre cardiolink_user_roles(cardiolink_user_key)'; END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cardiolink_user_roles'::regclass) OR has_table_privilege('authenticated', 'public.cardiolink_user_roles', 'SELECT')
     OR has_table_privilege('anon', 'public.cardiolink_user_roles', 'SELECT') THEN
    RAISE EXCEPTION 'Precondición: cardiolink_user_roles debe tener RLS y ningún privilegio para anon/authenticated (estado inesperado)'; END IF;
  IF EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'cardiolink\_usuarios\_%' ESCAPE '\')
     OR EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')) THEN
    RAISE EXCEPTION 'El Bloque 1 ya está aplicado (o parcialmente): no se repite'; END IF;
END $$;

-- ===== Tablas =====
CREATE TABLE public.cardiolink_usuarios_eventos_v1 (
  id bigint GENERATED ALWAYS AS IDENTITY,
  user_id uuid,
  accion text NOT NULL,
  actor uuid,
  origen text NOT NULL,
  antes jsonb,
  despues jsonb,
  motivo text,
  solicitud_id uuid,
  registrado_en timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cardiolink_usuarios_eventos_v1_pkey PRIMARY KEY (id),
  CONSTRAINT cuev1_accion CHECK (accion IN ('rol_alta', 'rol_baja', 'activar', 'desactivar', 'cambio_rol', 'cambio_profesional', 'cambio_clave', 'alta_reservada', 'alta_cancelada', 'alta_confirmada',
                                             'cuenta_incorporada', 'credencial_emitida', 'credencial_confirmada', 'auth_usuario_creado', 'auth_bloqueo', 'auth_desbloqueo', 'auth_password_emitida',
                                             'auth_password_cambiada', 'auth_compensacion')),
  CONSTRAINT cuev1_origen CHECK (origen IN ('servicio', 'usuario', 'sql')),
  CONSTRAINT cuev1_referencia CHECK (user_id IS NOT NULL OR solicitud_id IS NOT NULL),
  CONSTRAINT cuev1_motivo CHECK (motivo IS NULL OR char_length(motivo) <= 300)
);
CREATE INDEX cuev1_user_idx ON public.cardiolink_usuarios_eventos_v1 (user_id, id DESC);
CREATE INDEX cuev1_solicitud_idx ON public.cardiolink_usuarios_eventos_v1 (solicitud_id) WHERE solicitud_id IS NOT NULL;

CREATE TABLE public.cardiolink_usuarios_credenciales_v1 (
  user_id uuid NOT NULL,
  debe_cambiar boolean NOT NULL,
  activar_al_confirmar boolean NOT NULL DEFAULT true,
  emitida_en timestamptz NOT NULL DEFAULT now(),
  emitida_por uuid NOT NULL,
  expira_en timestamptz NOT NULL,
  cambiada_en timestamptz,
  emision_id uuid NOT NULL DEFAULT gen_random_uuid(),   -- cambia en CADA emisión: la confirmación debe referirse a la emisión que vio el usuario
  activable_desde timestamptz NOT NULL DEFAULT now(),   -- habilitación diferida opcional (enfriamiento) tras un restablecimiento por sospecha de compromiso
  CONSTRAINT cardiolink_usuarios_credenciales_v1_pkey PRIMARY KEY (user_id),
  CONSTRAINT cardiolink_usuarios_credenciales_v1_user_fkey FOREIGN KEY (user_id) REFERENCES public.cardiolink_user_roles (user_id) ON DELETE CASCADE,
  CONSTRAINT cucr1_cambio CHECK (cambiada_en IS NULL OR NOT debe_cambiar),
  CONSTRAINT cucr1_vigencia CHECK (expira_en > emitida_en),
  CONSTRAINT cucr1_enfriamiento CHECK (activable_desde >= emitida_en)
);

CREATE TABLE public.cardiolink_usuarios_altas_v1 (
  solicitud_id uuid NOT NULL,
  actor uuid NOT NULL,
  tipo text NOT NULL,
  usuario text NOT NULL,
  email text NOT NULL,
  base_role text NOT NULL,
  professional_id text,
  estado text NOT NULL DEFAULT 'reservada',
  user_id uuid,
  creada_en timestamptz NOT NULL DEFAULT now(),
  vence_en timestamptz NOT NULL,
  resuelta_en timestamptz,
  CONSTRAINT cardiolink_usuarios_altas_v1_pkey PRIMARY KEY (solicitud_id),
  CONSTRAINT cual1_tipo CHECK (tipo IN ('nueva', 'incorporacion')),
  CONSTRAINT cual1_rol CHECK (base_role IN ('medico', 'secretaria')),
  CONSTRAINT cual1_estado CHECK (estado IN ('reservada', 'confirmada', 'cancelada', 'vencida')),
  CONSTRAINT cual1_vigencia CHECK (vence_en > creada_en),
  CONSTRAINT cual1_confirmada CHECK (estado <> 'confirmada' OR user_id IS NOT NULL)
);
CREATE UNIQUE INDEX cual1_email_reservada_uq ON public.cardiolink_usuarios_altas_v1 (lower(email)) WHERE estado = 'reservada';
CREATE UNIQUE INDEX cual1_prof_reservada_uq ON public.cardiolink_usuarios_altas_v1 (professional_id) WHERE estado = 'reservada' AND professional_id IS NOT NULL;

ALTER TABLE public.cardiolink_usuarios_eventos_v1 ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cardiolink_usuarios_credenciales_v1 ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cardiolink_usuarios_altas_v1 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cardiolink_usuarios_eventos_v1, public.cardiolink_usuarios_credenciales_v1, public.cardiolink_usuarios_altas_v1 FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.cardiolink_usuarios_eventos_v1, public.cardiolink_usuarios_credenciales_v1, public.cardiolink_usuarios_altas_v1 TO service_role;   -- sólo lectura: toda escritura pasa por las funciones (dueño); ni siquiera service_role inserta ni actualiza directo
COMMENT ON TABLE public.cardiolink_usuarios_eventos_v1 IS 'Gestión de usuarios V1: auditoría append-only (sin contraseñas, hashes ni tokens). actor NULL + origen sql = cambio manual sin identificar.';
COMMENT ON TABLE public.cardiolink_usuarios_credenciales_v1 IS 'Gestión de usuarios V1: sólo banderas/fechas de cambio obligatorio de contraseña temporal. NO guarda contraseñas ni derivados.';
COMMENT ON TABLE public.cardiolink_usuarios_altas_v1 IS 'Gestión de usuarios V1: reservas de alta/incorporación (idempotencia por solicitud_id; una cuenta de Auth preexistente nunca se adopta sin la operación explícita).';

-- Append-only: ni siquiera service_role/postgres pueden modificar ni borrar eventos (TRUNCATE incluido). El rollback elimina la tabla entera, con confirmación explícita.
CREATE FUNCTION public.cardiolink_usuarios_eventos_inmutable_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  RAISE EXCEPTION 'cardiolink_usuarios_eventos_v1 es append-only (% no permitido)', tg_op USING ERRCODE = '55000';
END $f$;
CREATE TRIGGER cuev1_no_modificar BEFORE UPDATE OR DELETE ON public.cardiolink_usuarios_eventos_v1 FOR EACH ROW EXECUTE FUNCTION public.cardiolink_usuarios_eventos_inmutable_v1();
CREATE TRIGGER cuev1_no_truncar BEFORE TRUNCATE ON public.cardiolink_usuarios_eventos_v1 FOR EACH STATEMENT EXECUTE FUNCTION public.cardiolink_usuarios_eventos_inmutable_v1();

-- ===== Helpers internos (sin acceso de clientes) =====
CREATE FUNCTION public.cardiolink_usuarios_actor_ok_v1(p_actor uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
 SELECT p_actor IS NOT NULL AND EXISTS (SELECT 1 FROM public.cardiolink_user_roles r WHERE r.user_id = p_actor AND r.active IS TRUE AND r.base_role IN ('owner', 'admin'))
$f$;

CREATE FUNCTION public.cardiolink_usuarios_login_v1(p_usuario text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path = pg_catalog, public
AS $f$
 SELECT CASE WHEN lower(btrim(coalesce(p_usuario, ''))) ~ '^[a-z0-9][a-z0-9._-]{2,31}$' THEN lower(btrim(p_usuario)) END
$f$;

-- Cinco estados mutuamente excluyentes: protegida (owner/admin) · activa · pendiente_cambio_password (sin acceso, vigente) · password_temporal_vencida (sin acceso, hay que restablecer) · desactivada (por el administrador; si tiene credencial pendiente se ve en credencial.*)
CREATE FUNCTION public.cardiolink_usuarios_estado_calc_v1(p_rol text, p_activo boolean, p_debe_cambiar boolean, p_activar_al_confirmar boolean, p_expira_en timestamptz) RETURNS text LANGUAGE sql STABLE SET search_path = pg_catalog, public
AS $f$
 SELECT CASE WHEN p_rol IN ('owner', 'admin') THEN 'protegida'
             WHEN p_activo IS TRUE THEN 'activa'
             WHEN coalesce(p_debe_cambiar, false) AND coalesce(p_activar_al_confirmar, false) AND p_expira_en < now() THEN 'password_temporal_vencida'
             WHEN coalesce(p_debe_cambiar, false) AND coalesce(p_activar_al_confirmar, false) THEN 'pendiente_cambio_password'
             ELSE 'desactivada' END
$f$;

-- Catálogo de profesionales (LECTURA de la configuración legacy; nunca se escribe)
CREATE FUNCTION public.cardiolink_usuarios_catalogo_v1() RETURNS TABLE (id text, nombre text, activo boolean) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
 SELECT p ->> 'id', p ->> 'nombre', coalesce(p ->> 'activo', 'true') <> 'false'
   FROM public.cardiolink_atenciones a,
        jsonb_array_elements(CASE WHEN jsonb_typeof(a.payload #> '{config,profesionales}') = 'array' THEN a.payload #> '{config,profesionales}' ELSE '[]'::jsonb END) p
  WHERE a.id = '__cardiolink_config_v1' AND jsonb_typeof(p) = 'object' AND nullif(btrim(p ->> 'id'), '') IS NOT NULL
$f$;

-- Coincidencias con los usuarios legacy de la configuración (por usuario, id o alias). Sólo informativo y para evitar choques de identidad.
CREATE FUNCTION public.cardiolink_usuarios_legacy_coincidencias_v1(p_login text) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
 SELECT coalesce(jsonb_agg(jsonb_build_object('id', u ->> 'id', 'rol', u ->> 'rol', 'profesionalId', nullif(u ->> 'profesionalId', ''))), '[]'::jsonb)
   FROM public.cardiolink_atenciones a,
        jsonb_array_elements(CASE WHEN jsonb_typeof(a.payload #> '{config,usuarios}') = 'array' THEN a.payload #> '{config,usuarios}' ELSE '[]'::jsonb END) u
  WHERE a.id = '__cardiolink_config_v1' AND jsonb_typeof(u) = 'object' AND p_login IS NOT NULL AND p_login <> ''
    AND (lower(coalesce(u ->> 'usuario', '')) = p_login OR lower(coalesce(u ->> 'id', '')) = p_login
         OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(CASE WHEN jsonb_typeof(u -> 'aliases') = 'array' THEN u -> 'aliases' ELSE '[]'::jsonb END) al WHERE lower(al) = p_login))
$f$;

-- NULL si no hay choque; si no, el motivo. Un login que ya figura en la configuración legacy sólo se acepta con el MISMO rol y el MISMO profesional.
CREATE FUNCTION public.cardiolink_usuarios_legacy_choque_v1(p_login text, p_rol text, p_prof text) RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE r jsonb;
BEGIN
  FOR r IN SELECT x FROM jsonb_array_elements(public.cardiolink_usuarios_legacy_coincidencias_v1(p_login)) x LOOP
    IF r ->> 'rol' IS DISTINCT FROM p_rol THEN RETURN format('El usuario "%s" ya existe en la configuración con otro rol (%s)', p_login, coalesce(r ->> 'rol', '-')); END IF;
    IF p_rol = 'medico' AND coalesce(r ->> 'profesionalId', '') <> coalesce(p_prof, '') THEN RETURN format('El usuario "%s" ya está asociado en la configuración a otro profesional', p_login); END IF;
    IF p_rol = 'secretaria' AND coalesce(r ->> 'profesionalId', '') <> '' THEN RETURN format('El usuario "%s" figura en la configuración vinculado a un profesional', p_login); END IF;
  END LOOP;
  RETURN NULL;
END $f$;

-- Contexto de auditoría para el trigger de cardiolink_user_roles (local a la transacción)
CREATE FUNCTION public.cardiolink_usuarios_ctx_v1(p_actor uuid, p_origen text, p_solicitud uuid, p_motivo text) RETURNS void LANGUAGE plpgsql SET search_path = pg_catalog, public
AS $f$
BEGIN
  PERFORM set_config('cardiolink.actor', coalesce(p_actor::text, ''), true);
  PERFORM set_config('cardiolink.origen', coalesce(p_origen, ''), true);
  PERFORM set_config('cardiolink.solicitud', coalesce(p_solicitud::text, ''), true);
  PERFORM set_config('cardiolink.motivo', coalesce(left(btrim(p_motivo), 300), ''), true);
END $f$;

CREATE FUNCTION public.cardiolink_usuarios_evento_v1(p_user_id uuid, p_accion text, p_actor uuid, p_origen text, p_antes jsonb, p_despues jsonb, p_motivo text, p_solicitud uuid) RETURNS void
 LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
 INSERT INTO public.cardiolink_usuarios_eventos_v1 (user_id, accion, actor, origen, antes, despues, motivo, solicitud_id)
 VALUES (p_user_id, p_accion, p_actor, p_origen, p_antes, p_despues, nullif(left(btrim(coalesce(p_motivo, '')), 300), ''), p_solicitud)
$f$;

-- ===== Auditoría de TODO cambio en cardiolink_user_roles =====
CREATE FUNCTION public.cardiolink_usuarios_auditar_roles_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_actor uuid := nullif(current_setting('cardiolink.actor', true), '')::uuid; v_origen text; v_acc text; v_antes jsonb; v_desp jsonb; v_user uuid;
        v_sol uuid := nullif(current_setting('cardiolink.solicitud', true), '')::uuid; v_mot text := nullif(current_setting('cardiolink.motivo', true), '');
BEGIN
  IF v_actor IS NOT NULL THEN v_origen := coalesce(nullif(current_setting('cardiolink.origen', true), ''), 'servicio');
  ELSIF auth.uid() IS NOT NULL THEN v_actor := auth.uid(); v_origen := 'usuario';
  ELSE v_origen := 'sql'; END IF;
  IF tg_op = 'INSERT' THEN v_acc := 'rol_alta'; v_user := new.user_id;
  ELSIF tg_op = 'DELETE' THEN v_acc := 'rol_baja'; v_user := old.user_id;
  ELSE
    v_user := new.user_id;
    IF new.active IS DISTINCT FROM old.active THEN v_acc := CASE WHEN new.active THEN 'activar' ELSE 'desactivar' END;
    ELSIF new.base_role IS DISTINCT FROM old.base_role THEN v_acc := 'cambio_rol';
    ELSIF new.professional_id IS DISTINCT FROM old.professional_id THEN v_acc := 'cambio_profesional';
    ELSIF new.cardiolink_user_key IS DISTINCT FROM old.cardiolink_user_key THEN v_acc := 'cambio_clave';
    ELSE RETURN new; END IF;   -- sólo sellos de revisión/fecha: no es un cambio de negocio
  END IF;
  IF tg_op <> 'INSERT' THEN v_antes := jsonb_build_object('rol', old.base_role, 'activo', old.active, 'profesional_id', old.professional_id, 'usuario', split_part(coalesce(old.cardiolink_user_key, ''), '@', 1), 'revision', old.revision); END IF;
  IF tg_op <> 'DELETE' THEN v_desp := jsonb_build_object('rol', new.base_role, 'activo', new.active, 'profesional_id', new.professional_id, 'usuario', split_part(coalesce(new.cardiolink_user_key, ''), '@', 1), 'revision', new.revision); END IF;
  INSERT INTO public.cardiolink_usuarios_eventos_v1 (user_id, accion, actor, origen, antes, despues, motivo, solicitud_id) VALUES (v_user, v_acc, v_actor, v_origen, v_antes, v_desp, v_mot, v_sol);
  RETURN CASE WHEN tg_op = 'DELETE' THEN old ELSE new END;
END $f$;
CREATE TRIGGER cardiolink_usuarios_auditar_roles_v1 AFTER INSERT OR UPDATE OR DELETE ON public.cardiolink_user_roles FOR EACH ROW EXECUTE FUNCTION public.cardiolink_usuarios_auditar_roles_v1();

-- ===== Funciones de LECTURA (owner/admin autenticado: validan auth.uid() en el servidor) =====
CREATE FUNCTION public.cardiolink_usuarios_listar_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v jsonb;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  SELECT jsonb_build_object('generado_en', now(), 'cuentas', coalesce(jsonb_agg(jsonb_build_object(
      'user_id', r.user_id,
      'usuario', split_part(coalesce(r.cardiolink_user_key, au.email, ''), '@', 1),
      'email', au.email,
      'rol', r.base_role,
      'activo', r.active,
      'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, c.debe_cambiar, c.activar_al_confirmar, c.expira_en),
      'protegida', r.base_role IN ('owner', 'admin'),
      'profesional_id', r.professional_id,
      'profesional_nombre', (SELECT k.nombre FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.id = r.professional_id LIMIT 1),
      'revision', r.revision,
      'creado_en', r.created_at,
      'actualizado_en', r.updated_at,
      'credencial', CASE WHEN c.user_id IS NULL THEN NULL ELSE jsonb_build_object('debe_cambiar', c.debe_cambiar, 'activar_al_confirmar', c.activar_al_confirmar, 'expira_en', c.expira_en, 'vencida', c.debe_cambiar AND c.expira_en < now(), 'activable_desde', c.activable_desde, 'cambiada_en', c.cambiada_en) END,
      'auth', jsonb_build_object('existe', au.id IS NOT NULL, 'confirmada', au.email_confirmed_at IS NOT NULL, 'ultimo_ingreso', au.last_sign_in_at, 'bloqueada', coalesce(au.banned_until > now(), false)),
      'asociaciones', CASE r.base_role
          WHEN 'secretaria' THEN (SELECT count(*) FROM public.cardiolink_secretaria_medicos m JOIN public.cardiolink_user_roles x ON x.user_id = m.medico_user_id AND x.active WHERE m.secretaria_user_id = r.user_id AND m.activo)
          WHEN 'medico' THEN (SELECT count(*) FROM public.cardiolink_secretaria_medicos m JOIN public.cardiolink_user_roles x ON x.user_id = m.secretaria_user_id AND x.active WHERE m.medico_user_id = r.user_id AND m.activo)
          ELSE NULL END
    ) ORDER BY r.base_role, r.cardiolink_user_key), '[]'::jsonb)) INTO v
    FROM public.cardiolink_user_roles r
    LEFT JOIN auth.users au ON au.id = r.user_id
    LEFT JOIN public.cardiolink_usuarios_credenciales_v1 c ON c.user_id = r.user_id;
  RETURN v;
END $f$;

CREATE FUNCTION public.cardiolink_usuarios_cuentas_sin_rol_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v jsonb;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver cuentas de acceso' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  SELECT jsonb_build_object('generado_en', now(), 'cuentas', coalesce(jsonb_agg(jsonb_build_object(
      'user_id', u.id, 'email', u.email, 'creada_en', u.created_at, 'ultimo_ingreso', u.last_sign_in_at,
      'confirmada', u.email_confirmed_at IS NOT NULL, 'bloqueada', coalesce(u.banned_until > now(), false),
      'proveedor', u.raw_app_meta_data ->> 'provider', 'es_sso', coalesce(u.is_sso_user, false), 'es_anonima', coalesce(u.is_anonymous, false), 'eliminada', u.deleted_at IS NOT NULL,
      'en_alta_en_curso', EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 a WHERE a.estado = 'reservada' AND lower(a.email) = lower(u.email)),
      'incorporable', u.email IS NOT NULL AND u.deleted_at IS NULL AND NOT coalesce(u.is_sso_user, false) AND NOT coalesce(u.is_anonymous, false) AND NOT coalesce(u.banned_until > now(), false)
                      AND NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 a WHERE a.estado = 'reservada' AND lower(a.email) = lower(u.email)),
      'coincidencias_legacy', public.cardiolink_usuarios_legacy_coincidencias_v1(lower(split_part(coalesce(u.email, ''), '@', 1)))
    ) ORDER BY u.created_at), '[]'::jsonb)) INTO v
    FROM auth.users u WHERE NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles r WHERE r.user_id = u.id);
  RETURN v;
END $f$;

CREATE FUNCTION public.cardiolink_usuarios_profesionales_disponibles_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver profesionales' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  RETURN jsonb_build_object('generado_en', now(), 'profesionales', coalesce((
    SELECT jsonb_agg(jsonb_build_object('id', k.id, 'nombre', k.nombre) ORDER BY k.nombre, k.id)
      FROM public.cardiolink_usuarios_catalogo_v1() k
     WHERE k.activo AND k.id <> 'general' AND k.id ~ '^[a-z0-9_.-]{1,64}$'
       AND NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles r WHERE r.professional_id = k.id)
       AND NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 a WHERE a.estado = 'reservada' AND a.professional_id = k.id)), '[]'::jsonb));
END $f$;

CREATE FUNCTION public.cardiolink_usuarios_historial_v1(p_user_id uuid DEFAULT NULL, p_limite integer DEFAULT 100) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(auth.uid()) THEN RAISE EXCEPTION 'Sin permiso para ver el historial' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  RETURN coalesce((SELECT jsonb_agg(x ORDER BY (x ->> 'id')::bigint DESC) FROM (
    SELECT jsonb_build_object('id', e.id, 'user_id', e.user_id, 'accion', e.accion, 'actor', e.actor,
             'actor_usuario', (SELECT split_part(coalesce(a.cardiolink_user_key, ''), '@', 1) FROM public.cardiolink_user_roles a WHERE a.user_id = e.actor),
             'origen', e.origen, 'antes', e.antes, 'despues', e.despues, 'motivo', e.motivo, 'solicitud_id', e.solicitud_id, 'registrado_en', e.registrado_en) AS x
      FROM public.cardiolink_usuarios_eventos_v1 e WHERE p_user_id IS NULL OR e.user_id = p_user_id
     ORDER BY e.id DESC LIMIT least(greatest(coalesce(p_limite, 100), 1), 200)) t), '[]'::jsonb);
END $f$;

-- Cualquier cuenta autenticada consulta SÓLO la suya (la usa la interfaz para mostrar "debés cambiar tu contraseña"; no concede nada).
CREATE FUNCTION public.cardiolink_mi_credencial_v1() RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_uid uuid := auth.uid(); r public.cardiolink_user_roles%ROWTYPE; c public.cardiolink_usuarios_credenciales_v1%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Sin sesión' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  SELECT * INTO r FROM public.cardiolink_user_roles WHERE user_id = v_uid;
  IF NOT FOUND THEN RETURN jsonb_build_object('estado', 'sin_rol', 'debe_cambiar', false, 'expira_en', NULL, 'vencida', false); END IF;
  SELECT * INTO c FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = v_uid;
  RETURN jsonb_build_object('estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, r.active, c.debe_cambiar, c.activar_al_confirmar, c.expira_en),
                            'debe_cambiar', coalesce(c.debe_cambiar, false), 'expira_en', c.expira_en, 'vencida', coalesce(c.debe_cambiar AND c.expira_en < now(), false), 'activable_desde', c.activable_desde);
END $f$;

-- ===== Funciones de ESCRITURA (SÓLO service_role; revalidan al actor) =====
-- Reserva de alta (paso 1 de 2). La Edge Function crea DESPUÉS la cuenta de Auth y llama a alta_confirmar. Idempotente por p_solicitud.
CREATE FUNCTION public.cardiolink_usuario_alta_reservar_v1(p_actor uuid, p_solicitud uuid, p_usuario text, p_rol text, p_professional_id text DEFAULT NULL, p_vigencia_min integer DEFAULT 30) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_login text; v_email text; v_prof text := nullif(btrim(p_professional_id), ''); v_prev public.cardiolink_usuarios_altas_v1%ROWTYPE; v_choque text;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL THEN RAISE EXCEPTION 'Falta el identificador de la solicitud' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  v_login := public.cardiolink_usuarios_login_v1(p_usuario);
  SELECT * INTO v_prev FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF FOUND THEN
    IF v_prev.actor <> p_actor OR v_prev.tipo <> 'nueva' OR v_prev.base_role IS DISTINCT FROM p_rol OR lower(v_prev.usuario) IS DISTINCT FROM v_login OR v_prev.professional_id IS DISTINCT FROM v_prof THEN
      RAISE EXCEPTION 'La solicitud ya existe con otros parámetros' USING ERRCODE = '23505', HINT = 'SOLICITUD_DISTINTA'; END IF;
    IF v_prev.estado IN ('cancelada', 'vencida') THEN RAISE EXCEPTION 'La solicitud está cerrada (%): usá una solicitud nueva', v_prev.estado USING ERRCODE = '55000', HINT = 'ESTADO'; END IF;
    IF v_prev.estado = 'reservada' AND v_prev.vence_en < now() THEN RAISE EXCEPTION 'La reserva venció: usá una solicitud nueva' USING ERRCODE = '55000', HINT = 'RESERVA_VENCIDA'; END IF;
    RETURN jsonb_build_object('ok', true, 'repetida', true, 'estado', v_prev.estado, 'email', v_prev.email, 'vence_en', v_prev.vence_en);
  END IF;
  IF p_rol IN ('owner', 'admin') THEN RAISE EXCEPTION 'Las cuentas owner/admin no se crean desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  IF p_rol IS NULL OR p_rol NOT IN ('medico', 'secretaria') THEN RAISE EXCEPTION 'Rol inválido (médico o secretaria)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF v_login IS NULL OR v_login = ANY (ARRAY['admin', 'administrador', 'owner', 'root', 'system', 'sistema', 'postgres', 'supabase', 'anon', 'authenticated', 'service_role']) THEN
    RAISE EXCEPTION 'Usuario inválido o reservado (3-32 caracteres: minúsculas, números, punto, guion y guion bajo)' USING ERRCODE = '22023', HINT = 'USUARIO_INVALIDO'; END IF;
  IF coalesce(p_vigencia_min, 30) NOT BETWEEN 5 AND 120 THEN RAISE EXCEPTION 'Vigencia de la reserva fuera de rango (5-120 minutos)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF p_rol = 'medico' THEN
    IF v_prof IS NULL OR v_prof !~ '^[a-z0-9_.-]{1,64}$' OR v_prof = 'general' THEN RAISE EXCEPTION 'El médico debe vincularse a un profesional válido del catálogo' USING ERRCODE = '22023', HINT = 'PROFESIONAL_INVALIDO'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.id = v_prof AND k.activo) THEN
      RAISE EXCEPTION 'El profesional no existe o no está activo en el catálogo' USING ERRCODE = '22023', HINT = 'PROFESIONAL_INVALIDO'; END IF;
  ELSIF v_prof IS NOT NULL THEN RAISE EXCEPTION 'La secretaría no se vincula a un profesional' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  v_email := v_login || '@cardiolink.local';
  PERFORM pg_advisory_xact_lock(hashtextextended('cardiolink_usuarios_v1:' || v_email, 0));
  UPDATE public.cardiolink_usuarios_altas_v1 SET estado = 'vencida', resuelta_en = now() WHERE estado = 'reservada' AND vence_en < now();
  IF EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE lower(btrim(cardiolink_user_key)) = v_email) THEN RAISE EXCEPTION 'El usuario ya existe' USING ERRCODE = '23505', HINT = 'USUARIO_EXISTE'; END IF;
  IF EXISTS (SELECT 1 FROM auth.users WHERE lower(email) = v_email) THEN RAISE EXCEPTION 'La cuenta de acceso ya existe en Auth: usá la incorporación explícita' USING ERRCODE = '23505', HINT = 'CUENTA_AUTH_EXISTE'; END IF;
  IF v_prof IS NOT NULL AND EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE professional_id = v_prof) THEN RAISE EXCEPTION 'El profesional ya está vinculado a otra cuenta' USING ERRCODE = '23505', HINT = 'PROFESIONAL_OCUPADO'; END IF;
  IF EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 WHERE estado = 'reservada' AND (lower(email) = v_email OR (v_prof IS NOT NULL AND professional_id = v_prof))) THEN
    RAISE EXCEPTION 'Hay otra alta en curso para ese usuario o profesional' USING ERRCODE = '23505', HINT = 'ALTA_EN_CURSO'; END IF;
  v_choque := public.cardiolink_usuarios_legacy_choque_v1(v_login, p_rol, v_prof);
  IF v_choque IS NOT NULL THEN RAISE EXCEPTION '%', v_choque USING ERRCODE = '22023', HINT = 'CHOQUE_LEGACY'; END IF;
  INSERT INTO public.cardiolink_usuarios_altas_v1 (solicitud_id, actor, tipo, usuario, email, base_role, professional_id, vence_en)
  VALUES (p_solicitud, p_actor, 'nueva', v_login, v_email, p_rol, v_prof, now() + make_interval(mins => coalesce(p_vigencia_min, 30)));
  PERFORM public.cardiolink_usuarios_evento_v1(NULL, 'alta_reservada', p_actor, 'servicio', NULL, jsonb_build_object('usuario', v_login, 'rol', p_rol, 'profesional_id', v_prof), NULL, p_solicitud);
  RETURN jsonb_build_object('ok', true, 'repetida', false, 'estado', 'reservada', 'email', v_email, 'vence_en', (SELECT vence_en FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud));
END $f$;

-- Confirmación (paso 2 de 2): la cuenta de Auth debe haberse creado DESPUÉS de la reserva, con el correo reservado, sin ingresos previos y sin rol. Nunca adopta una cuenta preexistente.
CREATE FUNCTION public.cardiolink_usuario_alta_confirmar_v1(p_actor uuid, p_solicitud uuid, p_user_id uuid, p_vence_horas integer DEFAULT 72) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE; au record; v_exp timestamptz;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_user_id IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_vence_horas, 72) NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Vigencia de la contraseña temporal fuera de rango (1-168 horas)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF NOT FOUND OR v.tipo <> 'nueva' THEN RAISE EXCEPTION 'No existe una reserva de alta con ese identificador' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF v.actor <> p_actor THEN RAISE EXCEPTION 'La reserva pertenece a otro administrador' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('cardiolink_usuarios_v1:' || v.email, 0));   -- mismo bloqueo que reservar/incorporar
  IF v.estado = 'confirmada' THEN
    IF v.user_id = p_user_id THEN RETURN jsonb_build_object('ok', true, 'repetida', true, 'user_id', v.user_id, 'estado', 'pendiente_cambio_password'); END IF;
    RAISE EXCEPTION 'La reserva ya fue confirmada con otra cuenta' USING ERRCODE = '55000', HINT = 'ESTADO';
  END IF;
  IF v.estado <> 'reservada' THEN RAISE EXCEPTION 'La reserva no está vigente (%)', v.estado USING ERRCODE = '55000', HINT = 'ESTADO'; END IF;
  -- (el estado 'vencida' lo fija la siguiente reserva; acá sólo se rechaza: un UPDATE junto a un RAISE se revertiría)
  IF v.vence_en < now() THEN RAISE EXCEPTION 'La reserva venció: reservá de nuevo' USING ERRCODE = '55000', HINT = 'RESERVA_VENCIDA'; END IF;
  SELECT id, email, created_at, last_sign_in_at, deleted_at, raw_app_meta_data INTO au FROM auth.users WHERE id = p_user_id;
  IF NOT FOUND OR au.deleted_at IS NOT NULL THEN RAISE EXCEPTION 'La cuenta de Auth no existe' USING ERRCODE = '22023', HINT = 'CUENTA_AUTH_INVALIDA'; END IF;
  IF lower(au.email) IS DISTINCT FROM lower(v.email) THEN RAISE EXCEPTION 'El correo de la cuenta no coincide con la reserva' USING ERRCODE = '22023', HINT = 'CUENTA_AUTH_INVALIDA'; END IF;
  IF au.raw_app_meta_data ->> 'cardiolink_solicitud' IS DISTINCT FROM p_solicitud::text THEN RAISE EXCEPTION 'La cuenta de Auth no fue creada por esta solicitud' USING ERRCODE = '22023', HINT = 'CUENTA_NO_VINCULADA'; END IF;
  IF au.created_at < v.creada_en THEN RAISE EXCEPTION 'La cuenta de Auth es anterior a la reserva: una cuenta preexistente sólo puede incorporarse con la operación explícita' USING ERRCODE = '22023', HINT = 'CUENTA_PREEXISTENTE'; END IF;
  IF au.last_sign_in_at IS NOT NULL THEN RAISE EXCEPTION 'La cuenta ya inició sesión: no es una cuenta nueva' USING ERRCODE = '22023', HINT = 'CUENTA_PREEXISTENTE'; END IF;
  IF EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE user_id = p_user_id) THEN RAISE EXCEPTION 'La cuenta ya tiene rol' USING ERRCODE = '23505', HINT = 'USUARIO_EXISTE'; END IF;
  v_exp := now() + make_interval(hours => coalesce(p_vence_horas, 72));
  PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', p_solicitud, 'alta de cuenta');
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active, professional_id, created_by, updated_by)
  VALUES (p_user_id, lower(v.email), v.base_role, false, v.professional_id, p_actor, p_actor);   -- active=false hasta que cambie la contraseña temporal
  INSERT INTO public.cardiolink_usuarios_credenciales_v1 (user_id, debe_cambiar, activar_al_confirmar, emitida_por, expira_en) VALUES (p_user_id, true, true, p_actor, v_exp);
  UPDATE public.cardiolink_usuarios_altas_v1 SET estado = 'confirmada', user_id = p_user_id, resuelta_en = now() WHERE solicitud_id = p_solicitud;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'alta_confirmada', p_actor, 'servicio', NULL, jsonb_build_object('usuario', v.usuario, 'rol', v.base_role), NULL, p_solicitud);
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_emitida', p_actor, 'servicio', NULL, jsonb_build_object('expira_en', v_exp), 'contraseña temporal inicial', p_solicitud);
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  RETURN jsonb_build_object('ok', true, 'repetida', false, 'user_id', p_user_id, 'estado', 'pendiente_cambio_password', 'expira_en', v_exp, 'emision_id', (SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id));
END $f$;

-- Cancelación: la Edge Function la usa si no pudo crear la cuenta de Auth (libera el usuario y el profesional).
CREATE FUNCTION public.cardiolink_usuario_alta_cancelar_v1(p_actor uuid, p_solicitud uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v public.cardiolink_usuarios_altas_v1%ROWTYPE;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  SELECT * INTO v FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No existe una reserva con ese identificador' USING ERRCODE = '22023', HINT = 'NO_ENCONTRADO'; END IF;
  IF v.actor <> p_actor THEN RAISE EXCEPTION 'La reserva pertenece a otro administrador' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF v.estado = 'confirmada' THEN RAISE EXCEPTION 'La reserva ya fue confirmada: no se puede cancelar' USING ERRCODE = '55000', HINT = 'ESTADO'; END IF;
  IF v.estado IN ('cancelada', 'vencida') THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', v.estado); END IF;
  UPDATE public.cardiolink_usuarios_altas_v1 SET estado = 'cancelada', resuelta_en = now() WHERE solicitud_id = p_solicitud;
  PERFORM public.cardiolink_usuarios_evento_v1(NULL, 'alta_cancelada', p_actor, 'servicio', NULL, jsonb_build_object('usuario', v.usuario), NULL, p_solicitud);
  RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', 'cancelada');
END $f$;

-- Incorporación EXPLÍCITA de una cuenta de Auth preexistente sin rol (p. ej. Humberto). El administrador elige la cuenta y reescribe su correo para confirmarla.
CREATE FUNCTION public.cardiolink_usuario_incorporar_v1(p_actor uuid, p_solicitud uuid, p_user_id uuid, p_email_confirmado text, p_rol text, p_professional_id text DEFAULT NULL,
                                                         p_forzar_cambio boolean DEFAULT false, p_vence_horas integer DEFAULT 72) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_prof text := nullif(btrim(p_professional_id), ''); v_prev public.cardiolink_usuarios_altas_v1%ROWTYPE; au record; v_login text; v_email text; v_choque text; v_exp timestamptz; v_activo boolean;
BEGIN
  IF NOT public.cardiolink_usuarios_actor_ok_v1(p_actor) THEN RAISE EXCEPTION 'Sin permiso para gestionar usuarios' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_solicitud IS NULL OR p_user_id IS NULL OR p_forzar_cambio IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF coalesce(p_vence_horas, 72) NOT BETWEEN 1 AND 168 THEN RAISE EXCEPTION 'Vigencia de la contraseña temporal fuera de rango (1-168 horas)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT * INTO v_prev FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = p_solicitud FOR UPDATE;
  IF FOUND THEN
    IF v_prev.actor <> p_actor OR v_prev.tipo <> 'incorporacion' OR v_prev.user_id IS DISTINCT FROM p_user_id OR v_prev.base_role IS DISTINCT FROM p_rol OR v_prev.professional_id IS DISTINCT FROM v_prof THEN
      RAISE EXCEPTION 'La solicitud ya existe con otros parámetros' USING ERRCODE = '23505', HINT = 'SOLICITUD_DISTINTA'; END IF;
    RETURN jsonb_build_object('ok', true, 'repetida', true, 'user_id', v_prev.user_id);
  END IF;
  IF p_rol IN ('owner', 'admin') THEN RAISE EXCEPTION 'Las cuentas owner/admin no se incorporan desde este módulo' USING ERRCODE = '42501', HINT = 'CUENTA_PROTEGIDA'; END IF;
  IF p_rol IS NULL OR p_rol NOT IN ('medico', 'secretaria') THEN RAISE EXCEPTION 'Rol inválido (médico o secretaria)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  SELECT id, email, deleted_at, banned_until, is_sso_user, is_anonymous INTO au FROM auth.users WHERE id = p_user_id;
  IF NOT FOUND OR au.deleted_at IS NOT NULL OR au.email IS NULL THEN RAISE EXCEPTION 'La cuenta de Auth no existe' USING ERRCODE = '22023', HINT = 'CUENTA_AUTH_INVALIDA'; END IF;
  IF lower(btrim(coalesce(p_email_confirmado, ''))) <> lower(au.email) THEN RAISE EXCEPTION 'La confirmación del correo no coincide con la cuenta elegida' USING ERRCODE = '22023', HINT = 'CONFIRMACION_NO_COINCIDE'; END IF;
  IF coalesce(au.is_sso_user, false) OR coalesce(au.is_anonymous, false) THEN RAISE EXCEPTION 'Sólo se incorporan cuentas de correo y contraseña' USING ERRCODE = '22023', HINT = 'CUENTA_AUTH_INVALIDA'; END IF;
  IF au.banned_until IS NOT NULL AND au.banned_until > now() THEN RAISE EXCEPTION 'La cuenta está bloqueada en Auth: desbloquearla primero' USING ERRCODE = '55000', HINT = 'CUENTA_BLOQUEADA'; END IF;
  v_email := lower(au.email); v_login := lower(split_part(au.email, '@', 1));
  PERFORM pg_advisory_xact_lock(hashtextextended('cardiolink_usuarios_v1:' || v_email, 0));
  IF EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE user_id = p_user_id OR lower(btrim(cardiolink_user_key)) = v_email) THEN RAISE EXCEPTION 'La cuenta ya tiene rol' USING ERRCODE = '23505', HINT = 'USUARIO_EXISTE'; END IF;
  IF EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 WHERE estado = 'reservada' AND lower(email) = v_email) THEN RAISE EXCEPTION 'Hay un alta en curso para ese correo' USING ERRCODE = '23505', HINT = 'ALTA_EN_CURSO'; END IF;
  IF p_rol = 'medico' THEN
    IF v_prof IS NULL OR v_prof !~ '^[a-z0-9_.-]{1,64}$' OR v_prof = 'general' OR NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.id = v_prof AND k.activo) THEN
      RAISE EXCEPTION 'El médico debe vincularse a un profesional activo del catálogo' USING ERRCODE = '22023', HINT = 'PROFESIONAL_INVALIDO'; END IF;
    IF EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE professional_id = v_prof) OR EXISTS (SELECT 1 FROM public.cardiolink_usuarios_altas_v1 WHERE estado = 'reservada' AND professional_id = v_prof) THEN
      RAISE EXCEPTION 'El profesional ya está vinculado a otra cuenta' USING ERRCODE = '23505', HINT = 'PROFESIONAL_OCUPADO'; END IF;
  ELSIF v_prof IS NOT NULL THEN RAISE EXCEPTION 'La secretaría no se vincula a un profesional' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  v_choque := public.cardiolink_usuarios_legacy_choque_v1(v_login, p_rol, v_prof);
  IF v_choque IS NOT NULL THEN RAISE EXCEPTION '%', v_choque USING ERRCODE = '22023', HINT = 'CHOQUE_LEGACY'; END IF;
  v_activo := NOT p_forzar_cambio;
  v_exp := now() + make_interval(hours => coalesce(p_vence_horas, 72));
  PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', p_solicitud, 'incorporación explícita de cuenta preexistente');
  INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active, professional_id, created_by, updated_by) VALUES (p_user_id, v_email, p_rol, v_activo, v_prof, p_actor, p_actor);
  IF p_forzar_cambio THEN INSERT INTO public.cardiolink_usuarios_credenciales_v1 (user_id, debe_cambiar, activar_al_confirmar, emitida_por, expira_en) VALUES (p_user_id, true, true, p_actor, v_exp); END IF;
  INSERT INTO public.cardiolink_usuarios_altas_v1 (solicitud_id, actor, tipo, usuario, email, base_role, professional_id, estado, user_id, vence_en, resuelta_en)
  VALUES (p_solicitud, p_actor, 'incorporacion', v_login, v_email, p_rol, v_prof, 'confirmada', p_user_id, now() + interval '1 minute', now());
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'cuenta_incorporada', p_actor, 'servicio', NULL, jsonb_build_object('usuario', v_login, 'rol', p_rol, 'profesional_id', v_prof, 'forzar_cambio', p_forzar_cambio), NULL, p_solicitud);
  IF p_forzar_cambio THEN PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'credencial_emitida', p_actor, 'servicio', NULL, jsonb_build_object('expira_en', v_exp), 'incorporación con cambio obligatorio', p_solicitud); END IF;
  PERFORM public.cardiolink_usuarios_ctx_v1(NULL, NULL, NULL, NULL);
  RETURN jsonb_build_object('ok', true, 'repetida', false, 'user_id', p_user_id, 'estado', public.cardiolink_usuarios_estado_calc_v1(p_rol, v_activo, p_forzar_cambio, true, v_exp), 'expira_en', CASE WHEN p_forzar_cambio THEN v_exp END, 'emision_id', CASE WHEN p_forzar_cambio THEN (SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_user_id) END);
END $f$;

-- Activar / desactivar. Idempotente por ESTADO OBJETIVO; control de concurrencia por revisión. Las asociaciones NO se tocan (activas e inactivas se conservan).
CREATE FUNCTION public.cardiolink_usuario_estado_v1(p_actor uuid, p_user_id uuid, p_activo boolean, p_revision_esperada integer, p_motivo text DEFAULT NULL) RETURNS jsonb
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
      IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
      UPDATE public.cardiolink_usuarios_credenciales_v1 SET activar_al_confirmar = true WHERE user_id = p_user_id;   -- sigue inactiva hasta que cambie la contraseña
      PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, 'activar', p_actor, 'servicio', jsonb_build_object('estado', 'desactivada'), jsonb_build_object('estado', 'pendiente_cambio_password'), p_motivo, NULL);
      RETURN jsonb_build_object('ok', true, 'cambio', true, 'estado', public.cardiolink_usuarios_estado_calc_v1(r.base_role, false, true, true, c.expira_en), 'revision', r.revision);
    END IF;
    IF r.active THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'activa', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
    PERFORM public.cardiolink_usuarios_ctx_v1(p_actor, 'servicio', NULL, p_motivo);
    UPDATE public.cardiolink_user_roles SET active = true, updated_by = p_actor WHERE user_id = p_user_id;
    v_cambio := true;
  ELSE
    IF NOT r.active AND (NOT v_tiene_c OR NOT c.debe_cambiar OR NOT c.activar_al_confirmar) THEN RETURN jsonb_build_object('ok', true, 'cambio', false, 'estado', 'desactivada', 'revision', r.revision); END IF;
    IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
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

-- Restablecimiento administrativo: la cuenta queda SIN acceso (active=false) hasta que su titular cambie la nueva contraseña temporal. Orden en la Edge Function: SQL primero, Auth después.
CREATE FUNCTION public.cardiolink_usuario_credencial_emitir_v1(p_actor uuid, p_user_id uuid, p_revision_esperada integer, p_motivo text DEFAULT NULL, p_vence_horas integer DEFAULT 72, p_enfriamiento_seg integer DEFAULT 0, p_jwt_exp_seg integer DEFAULT NULL) RETURNS jsonb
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
  IF p_revision_esperada IS NULL OR r.revision <> p_revision_esperada THEN RAISE EXCEPTION 'La cuenta cambió: recargá y reintentá' USING ERRCODE = '55000', HINT = 'REVISION'; END IF;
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

-- Confirmación del cambio de contraseña. La llama SÓLO la Edge Function, DESPUÉS de haber cambiado ella misma la contraseña en Auth para el usuario del JWT verificado.
-- Idempotente. Si la bandera venció, hay que restablecer. Activa la cuenta únicamente si correspondía (no si el administrador la desactivó mientras tanto).
CREATE FUNCTION public.cardiolink_usuario_credencial_confirmar_v1(p_user_id uuid, p_emision uuid, p_session_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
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
  IF p_emision <> c.emision_id THEN RAISE EXCEPTION 'La contraseña temporal fue restablecida mientras tanto: ingresá con la nueva' USING ERRCODE = '55000', HINT = 'CREDENCIAL_CAMBIO'; END IF;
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

-- Registro de los pasos que ocurren en Auth (fuera de SQL): sin secretos, claves de detalle acotadas.
CREATE FUNCTION public.cardiolink_usuario_evento_auth_v1(p_actor uuid, p_user_id uuid, p_accion text, p_ok boolean, p_detalle jsonb DEFAULT NULL) RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE k text; v text;
BEGIN
  IF p_accion IS NULL OR p_accion NOT IN ('auth_usuario_creado', 'auth_bloqueo', 'auth_desbloqueo', 'auth_password_emitida', 'auth_password_cambiada', 'auth_compensacion') THEN
    RAISE EXCEPTION 'Acción de Auth no permitida' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF p_user_id IS NULL OR p_ok IS NULL THEN RAISE EXCEPTION 'Faltan parámetros' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
  IF NOT (public.cardiolink_usuarios_actor_ok_v1(p_actor) OR (p_accion = 'auth_password_cambiada' AND p_actor = p_user_id)) THEN RAISE EXCEPTION 'Sin permiso para registrar el evento' USING ERRCODE = '42501', HINT = 'ACTOR_NO_AUTORIZADO'; END IF;
  IF p_detalle IS NOT NULL THEN
    IF jsonb_typeof(p_detalle) <> 'object' THEN RAISE EXCEPTION 'Detalle inválido' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
    FOR k, v IN SELECT key, value FROM jsonb_each_text(p_detalle) LOOP
      IF k NOT IN ('codigo', 'paso', 'intento') OR char_length(v) > 80 THEN RAISE EXCEPTION 'Detalle no permitido (sólo codigo, paso e intento, hasta 80 caracteres)' USING ERRCODE = '22023', HINT = 'PARAMETRO'; END IF;
    END LOOP;
  END IF;
  PERFORM public.cardiolink_usuarios_evento_v1(p_user_id, p_accion, p_actor, CASE WHEN p_actor = p_user_id THEN 'usuario' ELSE 'servicio' END, NULL, jsonb_build_object('ok', p_ok) || coalesce(p_detalle, '{}'::jsonb), NULL, NULL);
  RETURN jsonb_build_object('ok', true);
END $f$;

-- ===== Concesión atómica del intento de recuperación de un alta (Bloque 2B-1; ver también pending_review_usuarios_v1_incr_alta_intento.sql, el incremental equivalente para STAGING) =====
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

-- ===== Privilegios de funciones: REVOKE explícito a todos y GRANT explícito a cada clase =====
DO $$
DECLARE f record;
BEGIN
  FOR f IN SELECT format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)) AS sig, p.proname FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
            AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role', f.sig);
    IF f.proname IN ('cardiolink_usuario_alta_reservar_v1', 'cardiolink_usuario_alta_confirmar_v1', 'cardiolink_usuario_alta_cancelar_v1', 'cardiolink_usuario_incorporar_v1', 'cardiolink_usuario_estado_v1',
                     'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_evento_auth_v1', 'cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1') THEN
      EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f.sig);   -- sólo las 10 de escritura/control (la Edge Function); los helpers los usan las funciones como dueño
    END IF;
  END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_listar_v1() TO authenticated;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_cuentas_sin_rol_v1() TO authenticated;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_profesionales_disponibles_v1() TO authenticated;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_historial_v1(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.cardiolink_mi_credencial_v1() TO authenticated;

-- ===== Postcondiciones =====
DO $$
DECLARE f record; v_n int;
BEGIN
  IF (SELECT count(*) FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' AND rowsecurity) <> 3 THEN RAISE EXCEPTION 'Postcondición: las 3 tablas deben tener RLS'; END IF;
  IF has_table_privilege('anon', 'public.cardiolink_usuarios_eventos_v1', 'SELECT') OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_eventos_v1', 'SELECT')
     OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_credenciales_v1', 'SELECT') OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_altas_v1', 'SELECT')
     OR EXISTS (SELECT 1 FROM pg_tables t, unnest(ARRAY['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) pr WHERE t.schemaname = 'public' AND t.tablename LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' AND has_table_privilege('service_role', ('public.' || t.tablename)::regclass, pr)) THEN
    RAISE EXCEPTION 'Postcondición: privilegios de tablas (anon/authenticated nada; service_role sólo SELECT: toda escritura pasa por las funciones)'; END IF;
  SELECT count(*) INTO v_n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') AND p.prorettype <> 'trigger'::regtype;
  IF v_n <> 23 THEN RAISE EXCEPTION 'Postcondición: se esperaban 23 funciones no-trigger (8 internas, 5 de lectura, 10 de escritura/control; hay %)', v_n; END IF;
  FOR f IN SELECT p.oid, p.proname, p.prosecdef, p.proconfig FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
            AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    IF coalesce(f.proconfig::text, '') NOT LIKE '%search_path=pg_catalog, public%' THEN RAISE EXCEPTION 'Postcondición: % sin search_path fijo', f.proname; END IF;
    IF has_function_privilege('anon', f.oid, 'EXECUTE') OR has_function_privilege('public', f.oid, 'EXECUTE') THEN RAISE EXCEPTION 'Postcondición: % ejecutable por anon/PUBLIC', f.proname; END IF;
    IF has_function_privilege('service_role', f.oid, 'EXECUTE') <> (f.proname IN ('cardiolink_usuario_alta_reservar_v1', 'cardiolink_usuario_alta_confirmar_v1', 'cardiolink_usuario_alta_cancelar_v1', 'cardiolink_usuario_incorporar_v1', 'cardiolink_usuario_estado_v1',
                                                                                    'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_evento_auth_v1', 'cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1')) THEN
      RAISE EXCEPTION 'Postcondición: privilegio de service_role inesperado en %', f.proname; END IF;
    IF has_function_privilege('authenticated', f.oid, 'EXECUTE') AND f.proname NOT IN ('cardiolink_usuarios_listar_v1', 'cardiolink_usuarios_cuentas_sin_rol_v1', 'cardiolink_usuarios_profesionales_disponibles_v1', 'cardiolink_usuarios_historial_v1', 'cardiolink_mi_credencial_v1') THEN
      RAISE EXCEPTION 'Postcondición: % no debe ser ejecutable por authenticated', f.proname; END IF;
    IF f.proname NOT IN ('cardiolink_usuarios_login_v1', 'cardiolink_usuarios_estado_calc_v1', 'cardiolink_usuarios_ctx_v1') AND NOT f.prosecdef THEN RAISE EXCEPTION 'Postcondición: % debe ser SECURITY DEFINER', f.proname; END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_user_roles'::regclass AND NOT tgisinternal) <> 2 THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles debe tener 2 triggers (sellado + auditoría)'; END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_usuarios_eventos_v1'::regclass AND NOT tgisinternal) <> 2 THEN RAISE EXCEPTION 'Postcondición: eventos debe tener 2 triggers de inmutabilidad'; END IF;
END $$;
COMMIT;
