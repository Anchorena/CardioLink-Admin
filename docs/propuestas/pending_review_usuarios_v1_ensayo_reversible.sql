-- CardioLink · Gestión de usuarios V1 · Bloque 1 · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: el SQL Editor corre todo en UNA transacción y el script termina SIEMPRE con una EXCEPTION, que revierte todo (el Bloque 1 aplicado, las cuentas y roles sintéticos qa1u_*, la auditoría de prueba).
-- RESULTADO ESPERADO: error final "ENSAYO_USUARIOS_OK: N bloques ..." (señal de éxito + rollback). Cualquier otro mensaje "FALLA ..." indica la prueba que no pasó. Deja la base como estaba.
-- Orden: foto -> aplicar -> pruebas (positivas y negativas, con cuentas sintéticas) -> rollback (con confirmación, porque hay auditoría de prueba) -> la foto debe coincidir exactamente -> veredicto.
-- NO crea cuentas de Auth reales fuera de la transacción, no toca la configuración legacy y no usa cuentas ni roles reales.
CREATE TEMP TABLE t_antes_pol AS SELECT tablename, policyname, cmd, permissive, roles::text AS roles, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage');
CREATE TEMP TABLE t_antes_acl AS SELECT relname, relacl::text AS acl FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v');
CREATE TEMP TABLE t_antes_fn AS SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace;
CREATE TEMP TABLE t_antes_trg AS SELECT tgrelid::regclass::text AS tabla, tgname, tgenabled::text AS en FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace);
-- ===== APLICAR el Bloque 1 =====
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
-- ===== PRUEBAS Gestión de usuarios V1 · Bloque 1 (todo sintético qa1u_*; cada actor se simula con claims + SET LOCAL ROLE; el veredicto final es una EXCEPTION que revierte todo) =====
-- No usa cuentas reales: crea en la transacción cuentas de Auth y roles sintéticos (admin, owner, secretaria, médicos, huérfanas). No escribe la configuración legacy (la compara antes/después).
CREATE TEMP TABLE t_res(nombre text);
CREATE TEMP TABLE t_u(clave text PRIMARY KEY, uid uuid NOT NULL, email text);
CREATE TEMP TABLE t_prof(n int PRIMARY KEY, id text);
CREATE TEMP TABLE t_ctx(k text PRIMARY KEY, v text);

-- ---- ayudantes ----
CREATE FUNCTION pg_temp.uid(p text) RETURNS uuid LANGUAGE sql AS $f$ SELECT uid FROM t_u WHERE clave = p $f$;
CREATE FUNCTION pg_temp.exige(p boolean, p_msg text) RETURNS void LANGUAGE plpgsql AS $f$ BEGIN IF p IS NOT TRUE THEN RAISE EXCEPTION 'FALLA %', p_msg; END IF; END $f$;
-- Ejecuta una expresión escalar como el rol indicado (con claims del uid) y devuelve {ok:true,v:<resultado>} o {ok:false,estado,hint,msg}
CREATE FUNCTION pg_temp.run(p_role text, p_uid uuid, p_expr text) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE v jsonb; st text; hint text; msg text;
BEGIN
  BEGIN
    PERFORM set_config('request.jwt.claims', CASE WHEN p_uid IS NULL THEN '' ELSE json_build_object('sub', p_uid, 'role', p_role)::text END, true);
    EXECUTE format('SET LOCAL ROLE %I', p_role);
    EXECUTE 'SELECT to_jsonb(r) FROM (SELECT ' || p_expr || ' AS r) x' INTO v;
    RESET ROLE;
    PERFORM set_config('request.jwt.claims', '', true);   -- sin claims residuales: lo que sigue corre como SQL manual (auth.uid() NULL)
    RETURN jsonb_build_object('ok', true, 'v', v);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS st = RETURNED_SQLSTATE, hint = PG_EXCEPTION_HINT, msg = MESSAGE_TEXT;
    RETURN jsonb_build_object('ok', false, 'estado', st, 'hint', hint, 'msg', msg);
  END;
END $f$;
CREATE FUNCTION pg_temp.svc(p_expr text) RETURNS jsonb LANGUAGE sql AS $f$ SELECT pg_temp.run('service_role', NULL, p_expr) $f$;
CREATE FUNCTION pg_temp.ok(p jsonb) RETURNS boolean LANGUAGE sql AS $f$ SELECT (p ->> 'ok') = 'true' $f$;
CREATE FUNCTION pg_temp.es_err(p jsonb, p_estado text, p_hint text DEFAULT NULL) RETURNS boolean LANGUAGE sql AS $f$ SELECT (p ->> 'ok') = 'false' AND p ->> 'estado' = p_estado AND (p_hint IS NULL OR p ->> 'hint' = p_hint) $f$;
CREATE FUNCTION pg_temp.au(p_clave text, p_email text DEFAULT NULL, p_creada timestamptz DEFAULT now(), p_ultimo timestamptz DEFAULT NULL, p_solicitud uuid DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE v uuid := gen_random_uuid(); e text := coalesce(p_email, 'qa1u_' || p_clave || '@cardiolink.local');
BEGIN INSERT INTO auth.users (id, email, created_at, last_sign_in_at, raw_app_meta_data) VALUES (v, e, p_creada, p_ultimo, CASE WHEN p_solicitud IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('cardiolink_solicitud', p_solicitud) END);   -- p_solicitud = lo que la Edge Function escribe en app_metadata al crear la cuenta
      INSERT INTO t_u VALUES (p_clave, v, e); RETURN v; END $f$;
-- Sesiones de Auth sintéticas (sólo dentro de esta transacción de pruebas, sobre cuentas sintéticas)
CREATE FUNCTION pg_temp.sesion(p_uid uuid, p_creada timestamptz DEFAULT now()) RETURNS uuid LANGUAGE plpgsql AS $f$ DECLARE v uuid := gen_random_uuid(); BEGIN INSERT INTO auth.sessions (id, user_id, created_at) VALUES (v, p_uid, p_creada); RETURN v; END $f$;
CREATE FUNCTION pg_temp.emision(p_uid uuid) RETURNS uuid LANGUAGE sql AS $f$ SELECT emision_id FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = p_uid $f$;
-- Lo que hace la Edge Function al cambiar la contraseña: revoca las demás sesiones, queda la sesión nueva (creada después del restablecimiento) y confirma con la emisión vigente
CREATE FUNCTION pg_temp.cambiar(p_uid uuid) RETURNS jsonb LANGUAGE plpgsql AS $f$ DECLARE s uuid; BEGIN DELETE FROM auth.sessions WHERE user_id = p_uid; s := pg_temp.sesion(p_uid);
  RETURN pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', p_uid, pg_temp.emision(p_uid), s)); END $f$;
CREATE FUNCTION pg_temp.rol(p_clave text, p_rol text, p_activo boolean, p_prof text DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN INSERT INTO public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active, professional_id) SELECT uid, lower(email), p_rol, p_activo, p_prof FROM t_u WHERE clave = p_clave; END $f$;
CREATE FUNCTION pg_temp.rev(p_clave text) RETURNS int LANGUAGE sql AS $f$ SELECT revision FROM public.cardiolink_user_roles WHERE user_id = pg_temp.uid(p_clave) $f$;
-- Rol efectivo que ve la RLS para esa cuenta (cardiolink_ctx_rol_v1 con sus claims): NULL = sin acceso
CREATE FUNCTION pg_temp.ctx(p_clave text) RETURNS text LANGUAGE sql AS $f$ SELECT pg_temp.run('authenticated', pg_temp.uid(p_clave), 'public.cardiolink_ctx_rol_v1()') #>> '{v}' $f$;
CREATE FUNCTION pg_temp.asoc_md5() RETURNS text LANGUAGE sql AS $f$ SELECT md5(coalesce(string_agg(t::text, '|' ORDER BY t.secretaria_user_id, t.medico_user_id), '')) FROM public.cardiolink_secretaria_medicos t $f$;

-- ---- fixture ----
DO $$
DECLARE i int := 0; r record;
BEGIN
  IF EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE 'qa1u\_%' ESCAPE '\') OR EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE cardiolink_user_key ILIKE 'qa1u\_%' ESCAPE '\') THEN RAISE EXCEPTION 'Ya existen cuentas qa1u_*: se aborta'; END IF;
  PERFORM pg_temp.au('adm');       PERFORM pg_temp.rol('adm', 'admin', true);
  PERFORM pg_temp.au('adm2');      PERFORM pg_temp.rol('adm2', 'admin', true);
  PERFORM pg_temp.au('own');       PERFORM pg_temp.rol('own', 'owner', true);
  PERFORM pg_temp.au('adm_inact'); PERFORM pg_temp.rol('adm_inact', 'admin', false);
  PERFORM pg_temp.au('sec_ext');   PERFORM pg_temp.rol('sec_ext', 'secretaria', true);
  PERFORM pg_temp.au('nadie');                                                                  -- cuenta de Auth SIN rol, creada ahora
  PERFORM pg_temp.au('pre', NULL, now() - interval '30 days', now() - interval '20 days');      -- cuenta de Auth preexistente SIN rol (huérfana)
  -- profesionales libres y activos del catálogo: hasta 2 "genéricos" (n=1,2) y, aparte y al final, humberto_drago (el caso de la futura incorporación de Humberto) si está libre
  FOR r IN SELECT k.id FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.activo AND k.id <> 'general' AND k.id <> 'humberto_drago' AND k.id ~ '^[a-z0-9_.-]{1,64}$'
              AND NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.professional_id = k.id) ORDER BY k.id LIMIT 2 LOOP
    i := i + 1; INSERT INTO t_prof VALUES (i, r.id);
  END LOOP;
  IF EXISTS (SELECT 1 FROM public.cardiolink_usuarios_catalogo_v1() k WHERE k.activo AND k.id = 'humberto_drago' AND NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.professional_id = k.id)) THEN
    i := i + 1; INSERT INTO t_prof VALUES (i, 'humberto_drago');
  END IF;
  IF i < 1 THEN RAISE EXCEPTION 'Faltan profesionales activos y libres en el catálogo para probar'; END IF;
  INSERT INTO t_ctx SELECT 'cfg', md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1';
  IF NOT FOUND THEN RAISE EXCEPTION 'Falta la fila de configuración legacy'; END IF;
END $$;

-- ===== A · privilegios y autorización =====
DO $t$
DECLARE f record; r jsonb; adm uuid := pg_temp.uid('adm'); tabla text; ex text;
BEGIN
  FOR f IN SELECT p.oid, p.proname FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
           AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    PERFORM pg_temp.exige(NOT has_function_privilege('anon', f.oid, 'EXECUTE') AND NOT has_function_privilege('public', f.oid, 'EXECUTE'), 'A1 anon/PUBLIC puede ejecutar ' || f.proname);
    PERFORM pg_temp.exige(has_function_privilege('authenticated', f.oid, 'EXECUTE') = (f.proname IN ('cardiolink_usuarios_listar_v1', 'cardiolink_usuarios_cuentas_sin_rol_v1', 'cardiolink_usuarios_profesionales_disponibles_v1', 'cardiolink_usuarios_historial_v1', 'cardiolink_mi_credencial_v1')),
                          'A1 privilegio de authenticated inesperado en ' || f.proname);
    PERFORM pg_temp.exige(has_function_privilege('service_role', f.oid, 'EXECUTE') = (f.proname IN ('cardiolink_usuario_alta_reservar_v1', 'cardiolink_usuario_alta_confirmar_v1', 'cardiolink_usuario_alta_cancelar_v1', 'cardiolink_usuario_incorporar_v1', 'cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_evento_auth_v1', 'cardiolink_usuario_alta_intentar_v1', 'cardiolink_usuario_alta_intento_vigente_v1')), 'A1 privilegio de service_role inesperado en ' || f.proname || ' (sólo las 8 de escritura; los helpers no son ejecutables por nadie)');
  END LOOP;
  FOREACH tabla IN ARRAY ARRAY['cardiolink_usuarios_eventos_v1', 'cardiolink_usuarios_credenciales_v1', 'cardiolink_usuarios_altas_v1'] LOOP
    r := pg_temp.run('authenticated', adm, format('(SELECT count(*) FROM public.%I)', tabla));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A2 authenticated lee ' || tabla || ' ' || r::text);
    r := pg_temp.run('anon', NULL, format('(SELECT count(*) FROM public.%I)', tabla));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501'), 'A2 anon lee ' || tabla);
    PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('(SELECT count(*) FROM public.%I)', tabla))), 'A2 service_role no lee ' || tabla);
  END LOOP;
  FOREACH tabla IN ARRAY ARRAY['cardiolink_usuarios_eventos_v1', 'cardiolink_usuarios_credenciales_v1', 'cardiolink_usuarios_altas_v1'] LOOP
    PERFORM pg_temp.exige(NOT has_table_privilege('service_role', 'public.' || tabla, 'INSERT') AND NOT has_table_privilege('service_role', 'public.' || tabla, 'UPDATE') AND NOT has_table_privilege('service_role', 'public.' || tabla, 'DELETE')
                          AND NOT has_table_privilege('service_role', 'public.' || tabla, 'TRUNCATE'), 'A3 service_role puede escribir ' || tabla || ' directamente (sólo debe leer)');
    FOREACH ex IN ARRAY ARRAY['INSERT INTO public.' || tabla || ' DEFAULT VALUES', 'UPDATE public.' || tabla || ' SET ' || CASE tabla WHEN 'cardiolink_usuarios_eventos_v1' THEN 'motivo' WHEN 'cardiolink_usuarios_credenciales_v1' THEN 'debe_cambiar' ELSE 'estado' END || ' = NULL', 'DELETE FROM public.' || tabla] LOOP
      EXECUTE 'SET LOCAL ROLE service_role';
      BEGIN EXECUTE ex; RESET ROLE; RAISE EXCEPTION 'FALLA A3 service_role ejecutó directo: %', ex;
      EXCEPTION WHEN insufficient_privilege THEN RESET ROLE; END;
    END LOOP;
  END LOOP;
  BEGIN UPDATE public.cardiolink_usuarios_eventos_v1 SET motivo = 'x' WHERE id = (SELECT min(id) FROM public.cardiolink_usuarios_eventos_v1); RAISE EXCEPTION 'FALLA A3 se pudo UPDATE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  BEGIN DELETE FROM public.cardiolink_usuarios_eventos_v1; RAISE EXCEPTION 'FALLA A3 se pudo DELETE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  BEGIN TRUNCATE public.cardiolink_usuarios_eventos_v1; RAISE EXCEPTION 'FALLA A3 se pudo TRUNCATE la auditoría';
  EXCEPTION WHEN SQLSTATE '55000' THEN NULL; END;
  INSERT INTO t_res VALUES ('A1-A3 privilegios mínimos: anon/PUBLIC nada; authenticated sólo las 5 funciones de lectura; service_role sólo las 10 de escritura/control (los helpers no los ejecuta nadie) y sólo LEE las tablas; auditoría inmutable (UPDATE/DELETE/TRUNCATE rechazados incluso como postgres)');
END $t$;

DO $t$
DECLARE r jsonb; c text; adm uuid := pg_temp.uid('adm'); k text; ex text;
BEGIN
  -- lecturas: sólo owner/admin ACTIVO (sin sesión, secretaria, cuenta sin rol y admin inactivo reciben 42501 ACTOR_NO_AUTORIZADO)
  FOREACH ex IN ARRAY ARRAY['public.cardiolink_usuarios_listar_v1()', 'public.cardiolink_usuarios_cuentas_sin_rol_v1()', 'public.cardiolink_usuarios_profesionales_disponibles_v1()', 'public.cardiolink_usuarios_historial_v1(NULL, 10)'] LOOP
    FOREACH k IN ARRAY ARRAY['sec_ext', 'nadie', 'adm_inact'] LOOP
      r := pg_temp.run('authenticated', pg_temp.uid(k), ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A4 ' || ex || ' para ' || k || ': ' || r::text);
    END LOOP;
    r := pg_temp.run('authenticated', NULL, ex);
    PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A4 sin sesión ' || ex);
    PERFORM pg_temp.exige(pg_temp.ok(pg_temp.run('authenticated', adm, ex)) AND pg_temp.ok(pg_temp.run('authenticated', pg_temp.uid('own'), ex)), 'A4 owner/admin activos deben poder: ' || ex);
  END LOOP;
  -- un cliente (authenticated) nunca ejecuta las funciones de escritura, ni siquiera siendo admin
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_cli', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 un admin autenticado ejecutó una función de servicio: ' || r::text);
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', adm, pg_temp.uid('sec_ext')));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 estado ejecutado por un cliente');
  FOREACH ex IN ARRAY ARRAY['public.cardiolink_usuarios_actor_ok_v1(NULL)', 'public.cardiolink_usuarios_ctx_v1(NULL,NULL,NULL,NULL)', 'public.cardiolink_usuarios_catalogo_v1()', 'public.cardiolink_usuarios_estado_calc_v1(''secretaria'',true,false,false,NULL)'] LOOP
    FOREACH k IN ARRAY ARRAY['authenticated', 'service_role'] LOOP
      r := pg_temp.run(k, adm, ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5b helper ' || ex || ' ejecutable por ' || k || ': ' || r::text);
    END LOOP;
  END LOOP;
  r := pg_temp.run('anon', NULL, 'public.cardiolink_usuarios_listar_v1()');
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501') AND r ->> 'msg' LIKE 'permission denied%', 'A5 anon ejecutó listar');
  -- las funciones de servicio revalidan al actor en SQL: ningún actor que no sea owner/admin ACTIVO sirve (secretaria, sin rol, admin inactivo, NULL)
  FOREACH k IN ARRAY ARRAY['sec_ext', 'nadie', 'adm_inact', 'NULL'] LOOP
    c := CASE WHEN k = 'NULL' THEN 'NULL' ELSE quote_literal(pg_temp.uid(k)) END;
    FOREACH ex IN ARRAY ARRAY[
      format('public.cardiolink_usuario_alta_reservar_v1(%s,%L,%L,%L,NULL)', c, gen_random_uuid(), 'qa1u_x', 'secretaria'),
      format('public.cardiolink_usuario_alta_confirmar_v1(%s,%L,%L)', c, gen_random_uuid(), gen_random_uuid()),
      format('public.cardiolink_usuario_alta_cancelar_v1(%s,%L)', c, gen_random_uuid()),
      format('public.cardiolink_usuario_incorporar_v1(%s,%L,%L,%L,%L,NULL)', c, gen_random_uuid(), pg_temp.uid('pre'), 'qa1u_pre@cardiolink.local', 'secretaria'),
      format('public.cardiolink_usuario_estado_v1(%s,%L,false,1)', c, pg_temp.uid('sec_ext')),
      format('public.cardiolink_usuario_credencial_emitir_v1(%s,%L,1)', c, pg_temp.uid('sec_ext')),
      format('public.cardiolink_usuario_evento_auth_v1(%s,%L,%L,true)', c, pg_temp.uid('sec_ext'), 'auth_bloqueo')] LOOP
      r := pg_temp.svc(ex);
      PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'A6 actor ' || k || ' aceptado en ' || left(ex, 60) || ': ' || r::text);
    END LOOP;
  END LOOP;
  INSERT INTO t_res VALUES ('A4-A6 autorización en el servidor: las lecturas exigen owner/admin ACTIVO (secretaria, sin rol, admin inactivo y sin sesión rechazados); las escrituras no son ejecutables por clientes ni los helpers por nadie, y revalidan al actor (secretaria, sin rol, admin inactivo, NULL rechazados)');
END $t$;

-- ayudante: alta completa (reservar + crear cuenta de Auth sintética + confirmar). Devuelve el uid. Deja la cuenta PENDIENTE de cambio de contraseña.
CREATE FUNCTION pg_temp.alta(p_clave text, p_usuario text, p_rol text, p_prof text DEFAULT NULL) RETURNS uuid LANGUAGE plpgsql AS $f$
DECLARE s uuid := gen_random_uuid(); r jsonb; u uuid; adm uuid := pg_temp.uid('adm');
BEGIN
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s, p_usuario, p_rol, p_prof));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'alta(' || p_clave || ') reservar: ' || r::text);
  u := pg_temp.au(p_clave, p_usuario || '@cardiolink.local', now(), NULL, s);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'alta(' || p_clave || ') confirmar: ' || r::text);
  RETURN u;
END $f$;

-- ===== B · alta nueva: reserva (idempotente, sin adoptar huérfanas) y confirmación =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); s1 uuid := gen_random_uuid(); s2 uuid := gen_random_uuid(); r jsonb; u uuid; rec record;
        p1 text := (SELECT id FROM t_prof WHERE n = 1); pinact text := (SELECT id FROM public.cardiolink_usuarios_catalogo_v1() WHERE NOT activo LIMIT 1);
BEGIN
  INSERT INTO t_ctx VALUES ('sol_sec1', s1::text), ('sol_med1', s2::text);
  -- B1 reservar (normaliza mayúsculas y espacios), B2 idempotencia
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s1, ' QA1U_Sec1 ', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,email}' = 'qa1u_sec1@cardiolink.local' AND r #>> '{v,estado}' = 'reservada' AND r #>> '{v,repetida}' = 'false', 'B1 reservar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s1, 'qa1u_sec1', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'B2 la misma solicitud debe ser idempotente: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s1, 'qa1u_sec1', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'SOLICITUD_DISTINTA'), 'B2 misma solicitud con otros parámetros: ' || r::text);
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE solicitud_id = s1 AND accion = 'alta_reservada') = 1, 'B2 la reserva debe auditarse una sola vez');
  -- B3 negativas de la reserva (cada una con su solicitud nueva)
  FOR rec IN SELECT * FROM (VALUES
      ('qa1u_x1', 'owner', NULL, '42501', 'CUENTA_PROTEGIDA'), ('qa1u_x2', 'admin', NULL, '42501', 'CUENTA_PROTEGIDA'), ('qa1u_x3', 'superusuario', NULL, '22023', 'PARAMETRO'),
      ('ab', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'), ('con espacio', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'), ('admin', 'secretaria', NULL, '22023', 'USUARIO_INVALIDO'),
      ('qa1u_x4', 'medico', NULL, '22023', 'PROFESIONAL_INVALIDO'), ('qa1u_x5', 'medico', 'general', '22023', 'PROFESIONAL_INVALIDO'), ('qa1u_x6', 'medico', 'no_existe_qa1u', '22023', 'PROFESIONAL_INVALIDO'),
      ('qa1u_x7', 'secretaria', p1, '22023', 'PARAMETRO'), ('qa1u_sec1', 'secretaria', NULL, '23505', 'ALTA_EN_CURSO'), ('qa1u_nadie', 'secretaria', NULL, '23505', 'CUENTA_AUTH_EXISTE'),
      ('qa1u_sec_ext', 'secretaria', NULL, '23505', 'USUARIO_EXISTE'), ('humberto', 'secretaria', NULL, '22023', 'CHOQUE_LEGACY'), ('matias', 'secretaria', NULL, '22023', 'CHOQUE_LEGACY'),
      ('qa1u_x9', 'medico', pinact, '22023', 'PROFESIONAL_INVALIDO')) v(usuario, rol, prof, estado, hint) LOOP
    CONTINUE WHEN rec.usuario = 'qa1u_x9' AND pinact IS NULL;   -- el catálogo no tiene profesionales inactivos en este entorno
    r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), rec.usuario, rec.rol, rec.prof));
    PERFORM pg_temp.exige(pg_temp.es_err(r, rec.estado, rec.hint), 'B3 reservar ' || rec.usuario || '/' || rec.rol || ' debía fallar con ' || rec.hint || ': ' || r::text);
  END LOOP;
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL,2)', adm, gen_random_uuid(), 'qa1u_x10', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'B3 vigencia fuera de rango');
  -- B4 confirmar: sin cuenta de Auth no; con la cuenta creada DESPUÉS de la reserva sí
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, gen_random_uuid()));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'B4 confirmar sin cuenta de Auth: ' || r::text);
  u := pg_temp.au('sec1', 'qa1u_sec1@cardiolink.local', now(), NULL, s1);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND r #>> '{v,repetida}' = 'false', 'B4 confirmar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active = false AND base_role = 'secretaria' AND professional_id IS NULL AND cardiolink_user_key = 'qa1u_sec1@cardiolink.local' AND created_by = adm FROM public.cardiolink_user_roles WHERE user_id = u), 'B4 la cuenta debe nacer INACTIVA (hasta cambiar la contraseña), con la clave = correo y el alta atribuida al administrador');
  PERFORM pg_temp.exige((SELECT debe_cambiar AND activar_al_confirmar AND expira_en > now() AND emitida_por = adm FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u), 'B4 credencial pendiente');
  PERFORM pg_temp.exige((SELECT estado = 'confirmada' AND user_id = u FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = s1), 'B4 reserva confirmada');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND actor = adm AND origen = 'servicio' AND solicitud_id = s1) = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion IN ('alta_confirmada', 'credencial_emitida')) = 2, 'B4 auditoría del alta (rol_alta del trigger con actor y solicitud, alta_confirmada, credencial_emitida)');
  PERFORM pg_temp.exige(r #>> '{v,emision_id}' = pg_temp.emision(u)::text, 'B4 la confirmación devuelve la emisión que la Edge Function debe citar al confirmar el cambio');
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'B4 una cuenta pendiente de cambio de contraseña NO debe tener acceso (la RLS le ve rol NULL)');
  r := pg_temp.run('authenticated', u, 'public.cardiolink_mi_credencial_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND r #>> '{v,debe_cambiar}' = 'true', 'B4 mi_credencial de la cuenta pendiente: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, u));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'B5 confirmar repetido idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s1, pg_temp.uid('nadie')));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B5 confirmar con OTRA cuenta una reserva ya confirmada');
  -- B5 médico vinculado a un profesional del catálogo; el profesional queda ocupado
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, s2, 'qa1u_med1', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B5 reservar médico: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), 'qa1u_med1b', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'ALTA_EN_CURSO'), 'B5 el mismo profesional con una reserva en curso: ' || r::text);
  u := pg_temp.au('med1', 'qa1u_med1@cardiolink.local', now(), NULL, s2);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s2, u));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B5 confirmar médico: ' || r::text);
  PERFORM pg_temp.exige((SELECT professional_id = p1 AND base_role = 'medico' AND NOT active FROM public.cardiolink_user_roles WHERE user_id = u), 'B5 el médico queda vinculado al profesional e inactivo hasta cambiar la contraseña');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,%L)', adm, gen_random_uuid(), 'qa1u_med1c', 'medico', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'PROFESIONAL_OCUPADO'), 'B5 profesional ya vinculado: ' || r::text);
  INSERT INTO t_res VALUES ('B1-B5 alta nueva: reserva idempotente y normalizada; rechazos (protegidas, rol, usuario, profesional, secretaría con profesional, alta en curso, cuenta Auth existente, usuario existente, choque con la configuración legacy); confirmación crea el rol INACTIVO + credencial pendiente + auditoría; médico vinculado y profesional ocupado');
END $t$;

DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); adm2 uuid := pg_temp.uid('adm2'); r jsonb; u uuid; s uuid;
BEGIN
  -- B6 la confirmación NUNCA adopta una cuenta que no sea la creada para esta reserva
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec3', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 3');
  u := pg_temp.au('sec3', 'qa1u_sec3@cardiolink.local', now() - interval '1 day', NULL, s);   -- cuenta ANTERIOR a la reserva con ese correo (aun con el vínculo a la solicitud)
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_PREEXISTENTE'), 'B6 no debe adoptar una cuenta anterior a la reserva: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec4', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 4');
  u := pg_temp.au('sec4', 'qa1u_sec4@cardiolink.local', now(), now(), s);   -- ya inició sesión
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_PREEXISTENTE'), 'B6 cuenta que ya inició sesión: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec5', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 5');
  u := pg_temp.au('sec5', 'otro_correo_qa1u@cardiolink.local', now(), NULL, s);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'B6 correo distinto al reservado: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm2, s, u));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'B6 otro administrador no confirma la reserva ajena: ' || r::text);
  -- B6b una cuenta con el correo reservado que NO fue creada por esta solicitud (sin vínculo o vinculada a otra) tampoco se adopta
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec8', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6b reservar 8');
  u := pg_temp.au('sec8', 'qa1u_sec8@cardiolink.local');   -- sin app_metadata de la solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_NO_VINCULADA'), 'B6b cuenta sin vínculo a la solicitud: ' || r::text);
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec11', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6b reservar 11');
  u := pg_temp.au('sec11', 'qa1u_sec11@cardiolink.local', now(), NULL, gen_random_uuid());   -- vinculada a OTRA solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, u)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_NO_VINCULADA'), 'B6b cuenta vinculada a otra solicitud: ' || r::text);
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles WHERE cardiolink_user_key IN ('qa1u_sec3@cardiolink.local', 'qa1u_sec4@cardiolink.local', 'qa1u_sec5@cardiolink.local', 'qa1u_sec8@cardiolink.local', 'qa1u_sec11@cardiolink.local')), 'B6 no debió crearse ningún rol');
  -- reserva vencida: no se confirma y libera el usuario
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 reservar 6');
  UPDATE public.cardiolink_usuarios_altas_v1 SET creada_en = now() - interval '2 hours', vence_en = now() - interval '1 hour' WHERE solicitud_id = s;
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, gen_random_uuid()));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'RESERVA_VENCIDA'), 'B6 reserva vencida: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'RESERVA_VENCIDA'), 'B6 repetir una reserva vencida con la misma solicitud no la revive: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_sec6', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'B6 tras vencer, el usuario queda libre para una reserva nueva: ' || r::text);
  PERFORM pg_temp.exige((SELECT estado FROM public.cardiolink_usuarios_altas_v1 WHERE solicitud_id = s) = 'vencida', 'B6 la reserva vencida debe quedar marcada "vencida" por la reserva siguiente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec6', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B6 una solicitud vencida ya cerrada no se reutiliza: ' || r::text);
  -- B7 cancelar: libera usuario y profesional; idempotente; no cancela lo confirmado ni lo ajeno
  s := gen_random_uuid(); r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B7 reservar');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm2, s)); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'B7 cancelar reserva ajena');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, s)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'cancelada', 'B7 cancelar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, s)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false', 'B7 cancelar repetido idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, s, 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 una solicitud cancelada no se reutiliza: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_reservar_v1(%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), 'qa1u_sec7', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r), 'B7 tras cancelar el usuario queda libre');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_confirmar_v1(%L,%L,%L)', adm, s, pg_temp.au('sec7', 'qa1u_sec7@cardiolink.local', now(), NULL, s))); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 confirmar una reserva cancelada');
  r := pg_temp.svc(format('public.cardiolink_usuario_alta_cancelar_v1(%L,%L)', adm, (SELECT v::uuid FROM t_ctx WHERE k = 'sol_sec1'))); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ESTADO'), 'B7 cancelar una reserva confirmada');
  INSERT INTO t_res VALUES ('B6-B7 una cuenta preexistente (anterior a la reserva, con ingresos, con otro correo, sin vínculo con la solicitud o vinculada a otra) NUNCA se adopta en el alta; una solicitud vencida o cancelada no se reutiliza; reserva vencida y cancelada liberan el usuario; cancelación idempotente y acotada al administrador y al estado');
END $t$;

-- ===== C · incorporación EXPLÍCITA de cuentas de Auth preexistentes (p. ej. Humberto) =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u uuid := pg_temp.uid('pre'); s uuid := gen_random_uuid(); r jsonb; x uuid; rec record; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  -- la cuenta huérfana aparece en el listado de cuentas sin rol y es incorporable
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = u AND (c ->> 'incorporable')::boolean AND NOT (c ->> 'en_alta_en_curso')::boolean), 'C0 la cuenta huérfana debe figurar como incorporable: ' || left(r::text, 200));
  -- negativas
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'otro@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CONFIRMACION_NO_COINCIDE'), 'C1 la confirmación del correo debe coincidir: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'admin'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'C1 no se incorporan owner/admin: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, s, u, 'qa1u_pre@cardiolink.local', 'secretaria', p1));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'C1 la secretaría no lleva profesional: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'medico'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PROFESIONAL_INVALIDO'), 'C1 médico sin profesional: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, gen_random_uuid(), 'x@y.z', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CUENTA_AUTH_INVALIDA'), 'C1 cuenta inexistente');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), pg_temp.uid('sec_ext'), 'qa1u_sec_ext@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'USUARIO_EXISTE'), 'C1 una cuenta que ya tiene rol no se incorpora: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, gen_random_uuid(), pg_temp.uid('nadie'), 'qa1u_nadie@cardiolink.local', 'medico', (SELECT professional_id FROM public.cardiolink_user_roles WHERE user_id = pg_temp.uid('med1'))));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'PROFESIONAL_OCUPADO'), 'C1 profesional ocupado: ' || r::text);
  -- cuentas no incorporables
  FOR rec IN SELECT * FROM (VALUES ('bloq', 'UPDATE auth.users SET banned_until = now() + interval ''1 day'' WHERE id = %L', '55000', 'CUENTA_BLOQUEADA'),
                                   ('sso', 'UPDATE auth.users SET is_sso_user = true WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA'),
                                   ('anon', 'UPDATE auth.users SET is_anonymous = true WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA'),
                                   ('elim', 'UPDATE auth.users SET deleted_at = now() WHERE id = %L', '22023', 'CUENTA_AUTH_INVALIDA')) v(clave, sql, estado, hint) LOOP
    x := pg_temp.au('c_' || rec.clave, 'qa1u_c_' || rec.clave || '@cardiolink.local', now() - interval '5 days');
    EXECUTE format(rec.sql, x);
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'qa1u_c_' || rec.clave || '@cardiolink.local', 'secretaria'));
    PERFORM pg_temp.exige(pg_temp.es_err(r, rec.estado, rec.hint), 'C2 cuenta ' || rec.clave || ' no incorporable: ' || r::text);
  END LOOP;
  -- una reserva de alta en curso sobre ese correo bloquea la incorporación (y el listado la marca)
  x := pg_temp.au('enc', 'qa1u_enc@cardiolink.local', now() - interval '1 hour');
  INSERT INTO public.cardiolink_usuarios_altas_v1 (solicitud_id, actor, tipo, usuario, email, base_role, vence_en) VALUES (gen_random_uuid(), adm, 'nueva', 'qa1u_enc', 'qa1u_enc@cardiolink.local', 'secretaria', now() + interval '10 minutes');   -- alta en curso
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'qa1u_enc@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'ALTA_EN_CURSO'), 'C3 alta en curso: ' || r::text);
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = x AND (c ->> 'en_alta_en_curso')::boolean AND NOT (c ->> 'incorporable')::boolean), 'C3 el listado debe marcar la cuenta como alta en curso y no incorporable');
  -- choque con la configuración legacy: un usuario con el prefijo "matias" (dueño legacy) no puede ser secretaria
  x := pg_temp.au('legm', 'matias@qa1u.local', now() - interval '5 days');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'matias@qa1u.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CHOQUE_LEGACY'), 'C4 choque con la configuración legacy: ' || r::text);
  -- C5 incorporación correcta (correo reescrito con otras mayúsculas): queda ACTIVA, sin credencial pendiente, con auditoría; idempotente por solicitud
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'QA1U_Pre@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND r #>> '{v,repetida}' = 'false', 'C5 incorporar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active AND base_role = 'secretaria' AND cardiolink_user_key = 'qa1u_pre@cardiolink.local' AND created_by = adm FROM public.cardiolink_user_roles WHERE user_id = u)
                        AND NOT EXISTS (SELECT 1 FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u), 'C5 cuenta activa y sin credencial pendiente');
  PERFORM pg_temp.exige(pg_temp.ctx('pre') = 'secretaria', 'C5 la cuenta incorporada accede como secretaria');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'cuenta_incorporada' AND actor = adm AND solicitud_id = s) = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND actor = adm AND solicitud_id = s) = 1, 'C5 auditoría de la incorporación');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'secretaria')); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,repetida}' = 'true', 'C5 idempotente');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, s, u, 'qa1u_pre@cardiolink.local', 'medico')); PERFORM pg_temp.exige(pg_temp.es_err(r, '23505', 'SOLICITUD_DISTINTA'), 'C5 misma solicitud con otros parámetros');
  -- C6 incorporación con cambio obligatorio: queda pendiente (sin acceso) con credencial
  x := pg_temp.au('pre2', NULL, now() - interval '3 days');
  r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL,true,24)', adm, gen_random_uuid(), x, 'qa1u_pre2@cardiolink.local', 'secretaria'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'C6 incorporar con cambio obligatorio: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('pre2') IS NULL AND (SELECT debe_cambiar AND expira_en < now() + interval '25 hours' FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = x), 'C6 pendiente y sin acceso, con vigencia de 24 h');
  -- C7 el caso de Humberto (si el profesional humberto_drago está libre): el alias "drago" coincide con él; sólo se acepta médico + ese profesional
  IF EXISTS (SELECT 1 FROM t_prof WHERE id = 'humberto_drago') THEN
    x := pg_temp.au('hum', 'drago@qa1u.local', now() - interval '60 days', now() - interval '60 days');
    r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
    PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') c WHERE (c ->> 'user_id')::uuid = x AND c #>> '{coincidencias_legacy,0,id}' = 'humberto_drago' AND c #>> '{coincidencias_legacy,0,rol}' = 'medico'), 'C7 el listado debe sugerir al usuario legacy humberto_drago (médico)');
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,NULL)', adm, gen_random_uuid(), x, 'drago@qa1u.local', 'secretaria'));
    PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'CHOQUE_LEGACY'), 'C7 como secretaria debe chocar con el usuario legacy médico: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_incorporar_v1(%L,%L,%L,%L,%L,%L)', adm, gen_random_uuid(), x, 'drago@qa1u.local', 'medico', 'humberto_drago'));
    PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa', 'C7 médico + humberto_drago debe incorporarse: ' || r::text);
    INSERT INTO t_res VALUES ('C7 caso Humberto (sintético, cuenta con alias legacy): sugerido por el listado, rechazado como secretaria, incorporado como médico de humberto_drago');
  ELSE INSERT INTO t_res VALUES ('C7 omitida: el profesional humberto_drago no está libre en este entorno'); END IF;
  INSERT INTO t_res VALUES ('C0-C6 incorporación explícita: lista las huérfanas; exige reescribir el correo; rechaza owner/admin, con rol, bloqueadas, SSO, anónimas, eliminadas, alta en curso, profesional ocupado y choque legacy; activa por defecto o pendiente con cambio obligatorio; idempotente y auditada');
END $t$;

-- ===== D · cambio de contraseña temporal (server-side), activar/desactivar, restablecer, protección y concurrencia =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); sec uuid := pg_temp.uid('sec1'); med uuid := pg_temp.uid('med1'); r jsonb; rv int; m0 text; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  -- D1 la cuenta pendiente: "activar" es un no-op (sigue pendiente); sólo el servidor, tras cambiar la contraseña, la activa
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false' AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'D1 activar una pendiente no la activa: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'D1 sigue sin acceso');
  -- D2 confirmar el cambio (lo hace la Edge Function tras cambiar la contraseña en Auth)
  r := pg_temp.cambiar(sec);
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'activa', 'D2 confirmar: ' || r::text);
  PERFORM pg_temp.exige((SELECT active FROM public.cardiolink_user_roles WHERE user_id = sec) AND (SELECT NOT debe_cambiar AND cambiada_en IS NOT NULL FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D2 cuenta activa y credencial resuelta');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'credencial_confirmada' AND actor = sec AND origen = 'usuario') = 1
                        AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'activar' AND actor = sec AND origen = 'usuario') = 1, 'D2 auditoría (credencial_confirmada y activar, actor = la propia cuenta, origen usuario)');
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria', 'D2 ahora accede como secretaria');
  r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false' AND r #>> '{v,estado}' = 'activa', 'D2 confirmar es idempotente');
  -- REGLA: las asociaciones son opcionales. Una secretaria sin médicos asociados está activa pero no ve ningún profesional (no se amplían sus permisos)
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria' AND pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = '[]'::jsonb AND (SELECT count(*) FROM public.cardiolink_secretaria_medicos WHERE secretaria_user_id = sec) = 0, 'D2 secretaria activa SIN asociaciones: accede pero no ve profesionales (sin permisos ampliados)');
  r := pg_temp.run('authenticated', sec, 'public.cardiolink_mi_credencial_v1()'); PERFORM pg_temp.exige(r #>> '{v,estado}' = 'activa' AND r #>> '{v,debe_cambiar}' = 'false', 'D2 mi_credencial tras el cambio');
  -- D3 asociaciones reutilizadas (RPC original de p1): exigen rol ACTIVO en ambas cuentas
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_asociar_secretaria_medico_v1(%L,%L,true)', sec, med));
  PERFORM pg_temp.exige(pg_temp.es_err(r, 'P0001') AND r ->> 'msg' LIKE '%rol activo%', 'D3 no se asocia a un médico que todavía no cambió la contraseña (inactivo): ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.cambiar(med)) AND pg_temp.ctx('med1') = 'medico' AND NOT EXISTS (SELECT 1 FROM public.cardiolink_secretaria_medicos WHERE medico_user_id = med), 'D3 confirmar el médico: queda activo y trabaja SIN secretaria asociada');
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_asociar_secretaria_medico_v1(%L,%L,true)', sec, med));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,ok}' = 'true', 'D3 asociar con la RPC original: ' || r::text);
  r := pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r -> 'v' = to_jsonb(ARRAY[p1]), 'D3 la secretaria ve al profesional autorizado: ' || r::text);
  -- D4 desactivar: sin acceso inmediato; las asociaciones se CONSERVAN; idempotente aun con revisión vieja
  m0 := pg_temp.asoc_md5(); rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s,%L)', adm, sec, rv, 'prueba de desactivación'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'desactivada' AND (r #>> '{v,revision}')::int = rv + 1, 'D4 desactivar: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL, 'D4 la cuenta desactivada no tiene acceso');
  PERFORM pg_temp.exige(pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = '[]'::jsonb, 'D4 desactivada: sin profesionales autorizados');
  PERFORM pg_temp.exige(pg_temp.asoc_md5() = m0, 'D4 las asociaciones deben conservarse idénticas al desactivar');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'desactivar' AND actor = adm AND origen = 'servicio' AND motivo = 'prueba de desactivación') = 1, 'D4 auditoría de la desactivación con actor y motivo');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, rv)); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'false', 'D4 desactivar de nuevo es idempotente (aun con revisión vieja)');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1') - 1)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION') AND pg_temp.ctx('sec1') IS NULL, 'D4 reactivar con revisión vieja debe rechazarse y no activar: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,NULL)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION') AND pg_temp.ctx('sec1') IS NULL, 'D4 reactivar sin revisión debe rechazarse: ' || r::text);
  -- D5 reactivar: vuelve el acceso y las asociaciones vigentes
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'activa', 'D5 reactivar: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria' AND pg_temp.run('authenticated', sec, 'public.cardiolink_profesionales_autorizados_secretaria_v1()') -> 'v' = to_jsonb(ARRAY[p1]) AND pg_temp.asoc_md5() = m0, 'D5 acceso y asociaciones restaurados');
  -- D6 concurrencia: revisión vieja o ausente en un cambio real => 40001 REVISION
  rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, rv - 1)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D6 revisión vieja: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,NULL)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D6 revisión ausente: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') = 'secretaria', 'D6 los rechazos no cambian nada');
  -- D7 cuentas protegidas y objetivos inválidos
  FOREACH m0 IN ARRAY ARRAY['adm2', 'own', 'adm'] LOOP
    r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 desactivar ' || m0 || ': ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 activar ' || m0);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, pg_temp.uid(m0), pg_temp.rev(m0))); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 restablecer ' || m0);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', pg_temp.uid(m0), gen_random_uuid(), gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 confirmar sobre ' || m0);
  END LOOP;
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,1)', adm, gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'NO_ENCONTRADO'), 'D7 cuenta sin rol');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,NULL,1)', adm, sec)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'D7 estado nulo');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', pg_temp.uid('nadie'), gen_random_uuid(), gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'CUENTA_PROTEGIDA'), 'D7 confirmar sobre una cuenta sin rol');
  -- D8 restablecimiento administrativo: la cuenta queda SIN acceso hasta que el titular cambie la nueva contraseña
  rv := pg_temp.rev('sec1');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, rv - 1, 'olvidó la contraseña')); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'REVISION'), 'D8 restablecer con revisión vieja');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, rv, 'olvidó la contraseña'));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'pendiente_cambio_password', 'D8 restablecer: ' || r::text);
  PERFORM pg_temp.exige(pg_temp.ctx('sec1') IS NULL AND (SELECT debe_cambiar AND activar_al_confirmar FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8 sin acceso hasta el cambio; se reactivará al confirmar');
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = sec AND accion = 'credencial_emitida' AND actor = adm AND motivo = 'olvidó la contraseña') = 1, 'D8 auditoría del restablecimiento');
  PERFORM pg_temp.exige(pg_temp.asoc_md5() = pg_temp.asoc_md5() AND (SELECT count(*) FROM public.cardiolink_secretaria_medicos WHERE secretaria_user_id = sec AND activo) = 1, 'D8 las asociaciones siguen vigentes');
  PERFORM pg_temp.exige(pg_temp.es_err(pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,172801)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))), '22023', 'PARAMETRO'), 'D8 enfriamiento fuera de rango');
  -- D8c contra el riesgo de un JWT/sesión anterior al restablecimiento: la confirmación exige la emisión vigente, una sesión nueva y que no quede ninguna sesión anterior viva
  DECLARE e1 uuid := pg_temp.emision(sec); s_old uuid; s_new uuid; s_aj uuid; BEGIN
    SELECT id INTO s_old FROM auth.sessions WHERE user_id = sec LIMIT 1;   -- la sesión del paso D2 (anterior al restablecimiento)
    UPDATE auth.sessions SET created_at = now() - interval '1 hour' WHERE id = s_old;
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_old)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_ANTERIOR') AND pg_temp.ctx('sec1') IS NULL, 'D8c una sesión anterior al restablecimiento NO confirma: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, gen_random_uuid())); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_INVALIDA'), 'D8c sesión inexistente: ' || r::text);
    s_aj := pg_temp.sesion(pg_temp.uid('med1'));
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_aj)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESION_INVALIDA'), 'D8c sesión de OTRA cuenta: ' || r::text);
    s_new := pg_temp.sesion(sec);   -- sesión nueva, pero la anterior sigue viva (la Edge Function no la revocó)
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'SESIONES_ANTERIORES') AND pg_temp.ctx('sec1') IS NULL, 'D8c con una sesión anterior viva NO se habilita: ' || r::text);
    UPDATE auth.sessions SET not_after = now() - interval '1 second' WHERE id = s_old;   -- vencida: ya no cuenta como viva
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, gen_random_uuid(), s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_CAMBIO'), 'D8c emisión equivocada: ' || r::text);
    -- restablecimiento doble (carrera entre el cambio del usuario y un nuevo restablecimiento del administrador): la confirmación de la emisión vieja se rechaza
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec), 'segundo restablecimiento')); PERFORM pg_temp.exige(pg_temp.ok(r) AND pg_temp.emision(sec) <> e1, 'D8c el segundo restablecimiento cambia la emisión: ' || r::text);
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_confirmar_v1(%L,%L,%L)', sec, e1, s_new)); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_CAMBIO') AND pg_temp.ctx('sec1') IS NULL, 'D8c confirmar con la emisión VIEJA tras otro restablecimiento: ' || r::text);
    -- enfriamiento opcional: la cuenta no se habilita antes de la hora indicada
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,%L,72,3600)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec), 'sospecha de compromiso')); PERFORM pg_temp.exige(pg_temp.ok(r), 'D8d restablecer con enfriamiento: ' || r::text);
    r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'ENFRIAMIENTO') AND pg_temp.ctx('sec1') IS NULL, 'D8d antes de la hora de habilitación no se activa: ' || r::text);
    UPDATE public.cardiolink_usuarios_credenciales_v1 SET activable_desde = emitida_en WHERE user_id = sec;   -- (simula que pasó la hora)
    r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec1') = 'secretaria', 'D8d cumplido el enfriamiento y con la sesión limpia, se habilita: ' || r::text);
    -- D8e ventana residual CALCULADA a partir de la actividad real de las sesiones que existían al restablecer (vigencia del JWT informada: 8 h = 28800 s)
    DELETE FROM auth.sessions WHERE user_id = sec;
    INSERT INTO auth.sessions (id, user_id, created_at, updated_at, refreshed_at) VALUES (gen_random_uuid(), sec, now() - interval '30 days', now() - interval '20 days', (now() - interval '9 hours') AT TIME ZONE 'UTC');   -- última actividad hace 9 h: ya no puede haber tokens vigentes
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,28800)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde = emitida_en FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sesión inactiva hace 9 h con JWT de 8 h: sin espera: ' || r::text);
    DELETE FROM auth.sessions WHERE user_id = sec;
    INSERT INTO auth.sessions (id, user_id, created_at, updated_at, refreshed_at) VALUES (gen_random_uuid(), sec, now() - interval '30 days', now() - interval '20 days', (now() - interval '2 hours') AT TIME ZONE 'UTC');   -- activa hace 2 h: un token podría vivir hasta 6 h más
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,28800)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde - emitida_en BETWEEN interval '5 hours 59 minutes' AND interval '6 hours 1 minute' FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sesión activa hace 2 h con JWT de 8 h: espera de ~6 h: ' || r::text);
    DELETE FROM auth.sessions WHERE user_id = sec; PERFORM pg_temp.sesion(sec, now());
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,72,0,100)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'D8e vigencia de JWT fuera de rango');
    r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, sec, (SELECT revision FROM public.cardiolink_user_roles WHERE user_id = sec))); PERFORM pg_temp.exige(pg_temp.ok(r) AND (SELECT activable_desde = emitida_en FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = sec), 'D8e sin informar la vigencia (olvido de contraseña) no hay espera: ' || r::text);
    PERFORM pg_temp.cambiar(sec);   -- deja la cuenta como estaba para el resto de la suite
  END;
  -- D8b una cuenta DESACTIVADA por el administrador no se reactiva sola al restablecer ni al cambiar la contraseña
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, sec, pg_temp.rev('sec1')))), 'D8b desactivar');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s)', adm, sec, pg_temp.rev('sec1'))); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada', 'D8b restablecer una desactivada la deja desactivada: ' || r::text);
  r := pg_temp.cambiar(sec); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada' AND pg_temp.ctx('sec1') IS NULL, 'D8b cambiar la contraseña no reactiva una cuenta desactivada: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, sec, pg_temp.rev('sec1'))); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec1') = 'secretaria', 'D8b reactivar explícitamente');
  INSERT INTO t_res VALUES ('D1-D8 ciclo de vida: la cuenta nueva/restablecida NO tiene acceso hasta que el servidor confirma el cambio de contraseña; desactivar/reactivar con revisión e idempotencia; asociaciones conservadas (hash idéntico) y restauradas; owner/admin protegidos; una cuenta desactivada no se reactiva sola');
END $t$;

DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u9 uuid; u10 uuid; r jsonb;
BEGIN
  -- D9 pendiente + desactivación del administrador antes del primer ingreso
  u9 := pg_temp.alta('sec9', 'qa1u_sec9', 'secretaria');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u9, pg_temp.rev('sec9')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'desactivada', 'D9 desactivar una pendiente: ' || r::text);
  PERFORM pg_temp.exige((SELECT NOT activar_al_confirmar FROM public.cardiolink_usuarios_credenciales_v1 WHERE user_id = u9) AND (SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u9 AND accion = 'desactivar' AND actor = adm) = 1, 'D9 bandera y auditoría explícita');
  r := pg_temp.cambiar(u9);
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'desactivada' AND pg_temp.ctx('sec9') IS NULL, 'D9 al cambiar la contraseña NO se activa (la desactivó el administrador): ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, u9, pg_temp.rev('sec9')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec9') = 'secretaria', 'D9 reactivar: ' || r::text);
  -- D10 pendiente desactivada y luego reactivada => vuelve a pendiente (no salta el cambio obligatorio)
  u10 := pg_temp.alta('sec10', 'qa1u_sec10', 'secretaria');
  PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u10, pg_temp.rev('sec10')))), 'D10 desactivar pendiente');
  r := pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,true,%s)', adm, u10, pg_temp.rev('sec10')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,cambio}' = 'true' AND r #>> '{v,estado}' = 'pendiente_cambio_password' AND pg_temp.ctx('sec10') IS NULL, 'D10 reactivar una pendiente no salta el cambio obligatorio: ' || r::text);
  -- D11 contraseña temporal vencida: no se confirma; hay que restablecer
  UPDATE public.cardiolink_usuarios_credenciales_v1 SET emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour' WHERE user_id = u10;
  r := pg_temp.cambiar(u10);
  PERFORM pg_temp.exige(pg_temp.es_err(r, '55000', 'CREDENCIAL_VENCIDA') AND pg_temp.ctx('sec10') IS NULL, 'D11 credencial vencida: ' || r::text);
  PERFORM pg_temp.exige((SELECT x ->> 'estado' FROM jsonb_array_elements(pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()') #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u10) = 'password_temporal_vencida', 'D11 el listado distingue "contraseña temporal vencida" de "pendiente" y de "desactivada"');
  PERFORM pg_temp.exige(pg_temp.run('authenticated', u10, 'public.cardiolink_mi_credencial_v1()') #>> '{v,estado}' = 'password_temporal_vencida', 'D11 mi_credencial informa password_temporal_vencida');
  r := pg_temp.run('authenticated', u10, 'public.cardiolink_mi_credencial_v1()'); PERFORM pg_temp.exige(r #>> '{v,vencida}' = 'true', 'D11 mi_credencial informa la vencida');
  r := pg_temp.svc(format('public.cardiolink_usuario_credencial_emitir_v1(%L,%L,%s,NULL,48)', adm, u10, pg_temp.rev('sec10'))); PERFORM pg_temp.exige(pg_temp.ok(r), 'D11 restablecer: ' || r::text);
  r := pg_temp.cambiar(u10); PERFORM pg_temp.exige(pg_temp.ok(r) AND r #>> '{v,estado}' = 'activa' AND pg_temp.ctx('sec10') = 'secretaria', 'D11 tras restablecer y cambiar, queda activa: ' || r::text);
  -- D12 los cinco estados son inequívocos en el listado (activa / pendiente / contraseña temporal vencida / desactivada / protegida)
  DECLARE u12 uuid; u13 uuid; BEGIN
    u12 := pg_temp.alta('sec12', 'qa1u_sec12', 'secretaria');
    u13 := pg_temp.alta('sec13', 'qa1u_sec13', 'secretaria'); PERFORM pg_temp.exige(pg_temp.ok(pg_temp.svc(format('public.cardiolink_usuario_estado_v1(%L,%L,false,%s)', adm, u13, pg_temp.rev('sec13')))), 'D12 desactivar sec13');
    r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()');
    PERFORM pg_temp.exige((SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u12) = 'pendiente_cambio_password'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u13) = 'desactivada'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = u9) = 'activa'
                          AND (SELECT x ->> 'estado' FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = adm) = 'protegida'
                          AND (SELECT count(DISTINCT x ->> 'estado') FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid IN (u12, u13, u9, adm, u10)) = 4, 'D12 estados distintos e inequívocos: ' || (SELECT string_agg(DISTINCT x ->> 'estado', ',') FROM jsonb_array_elements(r #> '{v,cuentas}') x));
    -- una desactivada por el administrador, con la contraseña temporal vencida, SIGUE siendo desactivada (no se confunde con la vencida)
    UPDATE public.cardiolink_usuarios_credenciales_v1 SET emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour' WHERE user_id = u13;
    PERFORM pg_temp.exige(pg_temp.run('authenticated', u13, 'public.cardiolink_mi_credencial_v1()') #>> '{v,estado}' = 'desactivada', 'D12 desactivada + temporal vencida sigue siendo desactivada');
  END;
  INSERT INTO t_res VALUES ('D9-D11 pendientes: desactivada por el administrador no se activa sola; reactivarla no salta el cambio obligatorio; contraseña temporal vencida se rechaza y se resuelve restableciendo');
END $t$;

-- ===== E · lecturas (owner/admin autenticado) =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); r jsonb; c jsonb; txt text; p1 text := (SELECT id FROM t_prof WHERE n = 1);
BEGIN
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_listar_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r), 'E1 listar: ' || left(r::text, 200));
  txt := lower(r::text);
  PERFORM pg_temp.exige(txt !~ '(encrypted|hash|token|"password"|"secret"|"contrase)', 'E1 el listado no debe exponer contraseñas, hashes ni tokens');
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('sec1');
  PERFORM pg_temp.exige(c ->> 'usuario' = 'qa1u_sec1' AND c ->> 'rol' = 'secretaria' AND c ->> 'estado' = 'activa' AND (c ->> 'activo')::boolean AND NOT (c ->> 'protegida')::boolean AND (c ->> 'asociaciones')::int = 1
                        AND (c #>> '{credencial,debe_cambiar}')::boolean = false AND (c #>> '{auth,existe}')::boolean AND c ->> 'email' = 'qa1u_sec1@cardiolink.local', 'E1 ficha de la secretaría: ' || c::text);
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('med1');
  PERFORM pg_temp.exige(c ->> 'profesional_id' = p1 AND c ->> 'profesional_nombre' IS NOT NULL AND (c ->> 'asociaciones')::int = 1 AND c ->> 'estado' = 'activa', 'E1 ficha del médico con el nombre del profesional del catálogo: ' || c::text);
  SELECT x INTO c FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('adm2');
  PERFORM pg_temp.exige(c ->> 'estado' = 'protegida' AND (c ->> 'protegida')::boolean AND c ->> 'rol' = 'admin', 'E1 las cuentas owner/admin figuran como protegidas');
  PERFORM pg_temp.exige(jsonb_array_length(r #> '{v,cuentas}') = (SELECT count(*) FROM public.cardiolink_user_roles), 'E1 el listado incluye TODAS las cuentas con rol (activas e inactivas)');
  -- cuentas sin rol
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_cuentas_sin_rol_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND jsonb_array_length(r #> '{v,cuentas}') = (SELECT count(*) FROM auth.users u WHERE NOT EXISTS (SELECT 1 FROM public.cardiolink_user_roles x WHERE x.user_id = u.id)), 'E2 cuentas sin rol: debe listar exactamente las de Auth sin fila de rol');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid IN (pg_temp.uid('sec1'), pg_temp.uid('pre'), pg_temp.uid('adm'))), 'E2 no deben aparecer cuentas con rol');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,cuentas}') x WHERE (x ->> 'user_id')::uuid = pg_temp.uid('nadie') AND (x ->> 'incorporable')::boolean), 'E2 la cuenta sin rol incorporable debe figurar');
  PERFORM pg_temp.exige(lower(r::text) NOT LIKE '%encrypted%' AND lower(r::text) NOT LIKE '%token%' AND lower(r::text) NOT LIKE '%hash%', 'E2 sin secretos');
  -- profesionales disponibles
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_profesionales_disponibles_v1()');
  PERFORM pg_temp.exige(pg_temp.ok(r) AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (p1, 'general')), 'E3 no debe ofrecer al profesional ocupado ni a "general": ' || left(r::text, 200));
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (SELECT professional_id FROM public.cardiolink_user_roles WHERE professional_id IS NOT NULL)), 'E3 ninguno ya vinculado');
  PERFORM pg_temp.exige(NOT EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' IN (SELECT id FROM public.cardiolink_usuarios_catalogo_v1() WHERE NOT activo)), 'E3 ninguno inactivo');
  IF EXISTS (SELECT 1 FROM t_prof WHERE n = 2) THEN
    PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r #> '{v,profesionales}') x WHERE x ->> 'id' = (SELECT id FROM t_prof WHERE n = 2)), 'E3 un profesional libre y activo debe ofrecerse');
  END IF;
  -- historial
  r := pg_temp.run('authenticated', adm, format('public.cardiolink_usuarios_historial_v1(%L, 50)', pg_temp.uid('sec1')));
  PERFORM pg_temp.exige(pg_temp.ok(r) AND jsonb_array_length(r -> 'v') >= 8, 'E4 historial de la cuenta: ' || left(r::text, 200));
  PERFORM pg_temp.exige((SELECT bool_and((a ->> 'id')::bigint > (b ->> 'id')::bigint) FROM jsonb_array_elements(r -> 'v') WITH ORDINALITY a(a, i) JOIN jsonb_array_elements(r -> 'v') WITH ORDINALITY b(b, j) ON j = i + 1), 'E4 ordenado del más reciente al más antiguo');
  PERFORM pg_temp.exige(EXISTS (SELECT 1 FROM jsonb_array_elements(r -> 'v') x WHERE x ->> 'accion' = 'rol_alta' AND x ->> 'actor_usuario' = 'qa1u_adm' AND x ->> 'origen' = 'servicio'), 'E4 el historial identifica al administrador que hizo el alta');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 3)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') = 3, 'E4 límite');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 0)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') = 1, 'E4 límite mínimo 1');
  r := pg_temp.run('authenticated', adm, 'public.cardiolink_usuarios_historial_v1(NULL, 100000)'); PERFORM pg_temp.exige(jsonb_array_length(r -> 'v') <= 200, 'E4 límite máximo 200');
  INSERT INTO t_res VALUES ('E1-E4 lecturas: listado completo (activas e inactivas, protegidas marcadas, profesional con nombre, asociaciones, credencial y estado de Auth) sin secretos; cuentas de Auth sin rol; profesionales realmente disponibles; historial ordenado, acotado y con el administrador identificado');
END $t$;

-- ===== F · auditoría de cambios manuales y de pasos de Auth =====
DO $t$
DECLARE adm uuid := pg_temp.uid('adm'); u uuid; r jsonb; n0 int; n1 int;
BEGIN
  u := pg_temp.au('man'); PERFORM pg_temp.rol('man', 'secretaria', true);
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_alta' AND origen = 'sql' AND actor IS NULL) = 1, 'F1 un alta manual por SQL se audita (origen sql, actor NULL)');
  UPDATE public.cardiolink_user_roles SET professional_id = 'qa1u_prof_manual' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET base_role = 'medico' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET cardiolink_user_key = 'qa1u_man_nuevo@cardiolink.local' WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET active = false WHERE user_id = u;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND origen = 'sql' AND actor IS NULL AND accion IN ('cambio_profesional', 'cambio_rol', 'cambio_clave', 'desactivar')) = 4, 'F1 cada tipo de cambio manual genera su evento');
  SELECT count(*) INTO n0 FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u;
  UPDATE public.cardiolink_user_roles SET active = active WHERE user_id = u;   -- sólo sellos de revisión: no es un cambio de negocio
  SELECT count(*) INTO n1 FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u;
  PERFORM pg_temp.exige(n0 = n1, 'F2 un UPDATE sin cambios de negocio no debe generar evento');
  PERFORM pg_temp.exige((SELECT (despues ->> 'rol') = 'medico' AND (antes ->> 'rol') = 'secretaria' FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'cambio_rol'), 'F2 el evento guarda antes y después');
  DELETE FROM public.cardiolink_user_roles WHERE user_id = u;
  PERFORM pg_temp.exige((SELECT count(*) FROM public.cardiolink_usuarios_eventos_v1 WHERE user_id = u AND accion = 'rol_baja' AND origen = 'sql') = 1, 'F2 la baja manual se audita (los eventos sobreviven al borrado de la cuenta)');
  -- pasos de Auth registrados por la Edge Function (sin secretos)
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', '{"paso":"ban","intento":"1"}'));
  PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 evento de Auth: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,false,%L)', adm, pg_temp.uid('sec1'), 'auth_desbloqueo', '{"codigo":"timeout"}')); PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 evento fallido');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec1'), 'auth_password_cambiada')); PERFORM pg_temp.exige(pg_temp.ok(r), 'F3 la propia cuenta registra su cambio de contraseña: ' || r::text);
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec_ext'), 'auth_password_cambiada')); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'F3 una cuenta no registra eventos ajenos');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', pg_temp.uid('sec1'), pg_temp.uid('sec1'), 'auth_bloqueo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '42501', 'ACTOR_NO_AUTORIZADO'), 'F3 una cuenta no se registra un bloqueo');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true)', adm, pg_temp.uid('sec1'), 'borrar_todo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 acción no permitida');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', '{"password":"x"}')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 detalle con clave no permitida');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,true,%L)', adm, pg_temp.uid('sec1'), 'auth_bloqueo', jsonb_build_object('codigo', repeat('x', 200))::text)); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 detalle demasiado largo');
  r := pg_temp.svc(format('public.cardiolink_usuario_evento_auth_v1(%L,%L,%L,NULL)', adm, pg_temp.uid('sec1'), 'auth_bloqueo')); PERFORM pg_temp.exige(pg_temp.es_err(r, '22023', 'PARAMETRO'), 'F3 resultado nulo');
  INSERT INTO t_res VALUES ('F1-F3 auditoría: los cambios manuales por SQL se registran (origen sql, actor NULL) con antes/después; sin cambios de negocio no hay evento; los pasos de Auth se registran con detalle acotado y sin secretos; una cuenta sólo registra su propio cambio de contraseña');
END $t$;

-- ===== G · el módulo no guarda secretos, no toca Auth ni sesiones y no escribe la configuración legacy =====
DO $t$
DECLARE n int;
BEGIN
  SELECT count(*) INTO n FROM information_schema.columns WHERE table_schema = 'public' AND table_name LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' AND column_name ~* '(pass|hash|token|secret|clave|credential_value|salt)';
  PERFORM pg_temp.exige(n = 0, 'G1 ninguna columna de las tablas del módulo puede guardar contraseñas, hashes, tokens ni secretos (' || n || ')');
  SELECT count(*) INTO n FROM public.cardiolink_usuarios_eventos_v1 e, jsonb_each(coalesce(e.despues, '{}'::jsonb) || coalesce(e.antes, '{}'::jsonb)) kv WHERE kv.key ~* '(password|hash|token|secret|encrypted)';
  PERFORM pg_temp.exige(n = 0, 'G1 ningún evento contiene claves de secretos (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(insert\s+into|update|delete\s+from)\s+(auth\.|"auth"\.)';
  PERFORM pg_temp.exige(n = 0, 'G2 ninguna función del módulo escribe en el esquema auth (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(refresh_tokens|auth\.identities|encrypted_password)';
  PERFORM pg_temp.exige(n = 0, 'G2 ninguna función del módulo toca tokens, identidades ni contraseñas de Auth (' || n || ')');
  -- auth.sessions: SÓLO se LEE (nunca se escribe: ya lo garantiza el chequeo anterior) y sólo en credencial_confirmar_v1
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.prosrc ~* 'auth\.sessions' AND p.proname NOT IN ('cardiolink_usuario_credencial_confirmar_v1', 'cardiolink_usuario_credencial_emitir_v1');
  PERFORM pg_temp.exige(n = 0, 'G2 sólo credencial_confirmar_v1 y credencial_emitir_v1 leen auth.sessions (' || n || ')');
  SELECT count(*) INTO n FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1')
         AND p.prosrc ~* '(insert\s+into|update|delete\s+from)\s+public\.cardiolink_(atenciones|secretaria_medicos|secretaria_medicos_eventos_v1|pacientes|hc_)';
  PERFORM pg_temp.exige(n = 0, 'G3 ninguna función del módulo escribe la configuración legacy, las asociaciones ni datos clínicos (' || n || ')');
  PERFORM pg_temp.exige((SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') = (SELECT v FROM t_ctx WHERE k = 'cfg'), 'G3 la configuración legacy debe quedar idéntica tras toda la suite');
  INSERT INTO t_res VALUES ('G1-G3 sin secretos en tablas ni eventos; ninguna función escribe en Auth (ni sesiones, tokens, identidades o contraseñas; las sesiones sólo se LEEN para confirmar el cambio), en asociaciones, en datos clínicos ni en la configuración legacy (hash idéntico tras la suite)');
END $t$;
-- ===== ROLLBACK (con confirmación: hay auditoría de prueba) =====
SET LOCAL cardiolink.rollback_confirmado = 'si';
-- CardioLink · Gestión de usuarios V1 · Bloque 1 · ROLLBACK
-- Elimina TODO lo que agregó pending_review_usuarios_v1.sql (trigger de auditoría, funciones y las 3 tablas). No toca cardiolink_user_roles (salvo quitar el trigger de auditoría), las asociaciones, la configuración legacy ni Auth.
-- ATENCIÓN: borra la auditoría (cardiolink_usuarios_eventos_v1) y las banderas de contraseña temporal. Por eso se NIEGA si hay datos, salvo confirmación explícita:
--     SET LOCAL cardiolink.rollback_confirmado = 'si';   (inmediatamente después de BEGIN; en la misma transacción)
-- Cuentas creadas por el módulo que sigan "pendientes de cambio de contraseña" quedarían con active=false y sin forma de activarse desde la aplicación: revisarlas ANTES (checks) y resolverlas (activar por SQL o dejar que cambien la contraseña).
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';
DO $$
DECLARE v_pend int := 0; v_ev int := 0; v_alt int := 0; v_cred int := 0;
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL OR to_regclass('public.cardiolink_usuarios_credenciales_v1') IS NULL OR to_regclass('public.cardiolink_usuarios_altas_v1') IS NULL THEN
    RAISE EXCEPTION 'El Bloque 1 no está aplicado (o lo está parcialmente): nada que revertir con este script'; END IF;
  IF coalesce(current_setting('cardiolink.rollback_confirmado', true), '') <> 'si' THEN
    SELECT count(*) INTO v_ev FROM public.cardiolink_usuarios_eventos_v1;
    SELECT count(*) INTO v_cred FROM public.cardiolink_usuarios_credenciales_v1;
    SELECT count(*) INTO v_alt FROM public.cardiolink_usuarios_altas_v1;
    SELECT count(*) INTO v_pend FROM public.cardiolink_usuarios_credenciales_v1 WHERE debe_cambiar;
    IF v_ev + v_cred + v_alt > 0 THEN
      RAISE EXCEPTION 'Rollback abortado: hay % eventos de auditoría, % credenciales (% pendientes de cambio de contraseña) y % altas. Para eliminarlos: SET LOCAL cardiolink.rollback_confirmado = ''si'' tras el BEGIN.', v_ev, v_cred, v_pend, v_alt; END IF;
  END IF;
END $$;

DROP TRIGGER cardiolink_usuarios_auditar_roles_v1 ON public.cardiolink_user_roles;
DROP TABLE public.cardiolink_usuarios_credenciales_v1;
DROP TABLE public.cardiolink_usuarios_altas_v1;
DROP TABLE public.cardiolink_usuarios_eventos_v1;
DO $$
DECLARE f text;
BEGIN
  FOR f IN SELECT format('public.%I(%s)', p.proname, pg_get_function_identity_arguments(p.oid)) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace
            AND (p.proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR p.proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR p.proname = 'cardiolink_mi_credencial_v1') LOOP
    EXECUTE format('DROP FUNCTION %s', f);
  END LOOP;
END $$;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_tables WHERE schemaname = 'public' AND tablename LIKE 'cardiolink\_usuarios\_%' ESCAPE '\')
     OR EXISTS (SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\_usuario\_%' ESCAPE '\' OR proname LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' OR proname = 'cardiolink_mi_credencial_v1')) THEN
    RAISE EXCEPTION 'Postcondición: quedaron objetos del Bloque 1'; END IF;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_user_roles'::regclass AND NOT tgisinternal) <> 1 THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles debe volver a tener sólo su trigger de sellado'; END IF;
END $$;
DO $$
DECLARE n int;
BEGIN
  IF EXISTS (SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage')
             EXCEPT SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol)
     OR EXISTS (SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol
             EXCEPT SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage')) THEN
    RAISE EXCEPTION 'FALLA R1: tras el rollback las políticas NO coinciden con la foto inicial'; END IF;
  IF EXISTS (SELECT relname, relacl::text FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') EXCEPT SELECT relname, acl FROM t_antes_acl)
     OR EXISTS (SELECT relname, acl FROM t_antes_acl EXCEPT SELECT relname, relacl::text FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v')) THEN
    RAISE EXCEPTION 'FALLA R2: tras el rollback cambiaron privilegios o tablas'; END IF;
  IF EXISTS (SELECT p.oid::regprocedure::text, md5(p.prosrc), p.proacl::text FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace EXCEPT SELECT f, h, acl FROM t_antes_fn)
     OR EXISTS (SELECT f, h, acl FROM t_antes_fn EXCEPT SELECT p.oid::regprocedure::text, md5(p.prosrc), p.proacl::text FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) THEN
    RAISE EXCEPTION 'FALLA R3: tras el rollback cambiaron funciones (código o privilegios)'; END IF;
  IF EXISTS (SELECT tgrelid::regclass::text, tgname, tgenabled::text FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace) EXCEPT SELECT tabla, tgname, en FROM t_antes_trg)
     OR EXISTS (SELECT tabla, tgname, en FROM t_antes_trg EXCEPT SELECT tgrelid::regclass::text, tgname, tgenabled::text FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)) THEN
    RAISE EXCEPTION 'FALLA R4: tras el rollback cambiaron los triggers'; END IF;
  SELECT count(*) INTO n FROM t_res;
  RAISE EXCEPTION 'ENSAYO_USUARIOS_OK: % bloques de pruebas pasaron, el rollback restauró políticas, privilegios, funciones y triggers exactamente y todo se revierte (esta EXCEPTION es la señal de éxito)', n;
END $$;
