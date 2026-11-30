-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · COMPONENTE 1 (BASE) · VERSIÓN DEFINITIVA PROPUESTA (NO EJECUTAR sin autorización expresa)
-- Impide que un token (JWT) emitido ANTES de un restablecimiento de contraseña o de una desactivación recupere acceso cuando la cuenta vuelve a estar activa, incluso si su sesión ya se cerró
-- o si la sesión anterior se renueva. NO modifica cardiolink_ctx_rol_v1 ni ninguna función, política o tabla existente.
--
-- REGLA (token_vigente_v1): para una cuenta con revocación, un token sirve SÓLO si su sesión (claim session_id) EXISTE en auth.sessions, es de esa cuenta, no venció, y NACIÓ en o después de `tokens_desde`.
--   * Se compara la fecha de CREACIÓN DE LA SESIÓN, no el `iat` del token: la renovación de una sesión anterior genera un token nuevo (iat nuevo) pero la misma sesión, así que NO evita el control.
--   * Una sesión cerrada (fila borrada) o inexistente: token rechazado. Un ingreso nuevo (sesión nueva) pasa de inmediato: la persona legítima vuelve a trabajar sin esperar.
--   * Cuentas SIN revocación: no hacen ninguna otra consulta (una búsqueda por clave primaria en una tabla pequeña).
--   * FALLA CERRADA para el rol de usuarios (authenticated). Tres situaciones distintas:
--       A. Cuenta legítima SIN revocación (o anon/service_role, que este control no gobierna): permitido, sin otra consulta.
--       B. Token revocado o sesión inválida (cerrada, inexistente, vencida, de otra cuenta, anterior a la revocación, sin session_id): DENEGADO.
--       C. Error interno, NULL inesperado, claims ilegibles o ausentes con rol authenticated, sub inválido, o imposibilidad de consultar la revocación: DENEGADO (nunca habilita acceso).
--     Costo asumido: si el propio control falla, los usuarios autenticados reciben 401 hasta retirar el gancho (rollback instantáneo); es preferible a exponer datos clínicos.
-- RELOJ: tokens_desde = segundo entero actual + 2 s (margen para diferencias de reloj entre Auth y la base: una sesión anterior creada hasta ~2 s después de la revocación según el reloj de Auth igual se rechaza).
--   Una sesión nueva creada dentro de ese margen se rechaza hasta el próximo ingreso (nunca horas). El QA 2B mide la diferencia real de reloj (bloque S0 del plan).
-- La cuenta NUEVA (nunca ingresó) NO se revoca: su primera sesión debe valer. Sí se revoca la incorporación con cambio forzado de una cuenta que ya había ingresado.
-- Componentes independientes (cada uno con su rollback): (1) este archivo; (2) gancho de PostgREST (_activar / _gancho_rollback); (3) política de Storage (_storage / _storage_rollback).
BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF to_regclass('public.cardiolink_usuarios_credenciales_v1') IS NULL OR to_regprocedure('public.cardiolink_usuario_credencial_emitir_v1(uuid,uuid,integer,text,integer,integer,integer)') IS NULL THEN
    RAISE EXCEPTION 'Precondición: falta el Bloque 1 de Gestión de usuarios'; END IF;
  IF to_regclass('auth.sessions') IS NULL THEN RAISE EXCEPTION 'Precondición: falta auth.sessions'; END IF;
  IF to_regclass('public.cardiolink_usuarios_revocaciones_v1') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_guard_token_v1()') IS NOT NULL OR to_regprocedure('public.cardiolink_usuarios_token_vigente_v1()') IS NOT NULL THEN
    RAISE EXCEPTION 'La propuesta de sesiones ya está aplicada (o parcialmente): no se repite'; END IF;
END $$;

-- Fecha desde la cual las SESIONES de cada cuenta valen. Sólo se escribe desde funciones del módulo; los clientes no tienen acceso.
CREATE TABLE public.cardiolink_usuarios_revocaciones_v1 (
  user_id uuid NOT NULL,
  tokens_desde timestamptz NOT NULL,
  motivo text NOT NULL,
  actualizado_en timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT cardiolink_usuarios_revocaciones_v1_pkey PRIMARY KEY (user_id),
  CONSTRAINT cardiolink_usuarios_revocaciones_v1_user_fkey FOREIGN KEY (user_id) REFERENCES auth.users (id) ON DELETE CASCADE,
  CONSTRAINT cure1_motivo CHECK (motivo IN ('restablecimiento', 'desactivacion'))
);
ALTER TABLE public.cardiolink_usuarios_revocaciones_v1 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.cardiolink_usuarios_revocaciones_v1 FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.cardiolink_usuarios_revocaciones_v1 TO service_role;

-- Revoca: las sesiones anteriores a "ahora + margen" dejan de valer. Nunca retrocede (greatest).
CREATE FUNCTION public.cardiolink_usuarios_revocar_v1(p_user_id uuid, p_motivo text) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
  INSERT INTO public.cardiolink_usuarios_revocaciones_v1 (user_id, tokens_desde, motivo)
  VALUES (p_user_id, date_trunc('second', now()) + interval '2 seconds', p_motivo)
  ON CONFLICT (user_id) DO UPDATE SET tokens_desde = greatest(public.cardiolink_usuarios_revocaciones_v1.tokens_desde, excluded.tokens_desde), motivo = excluded.motivo, actualizado_en = now()
$f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_revocar_v1(uuid, text) FROM PUBLIC, anon, authenticated, service_role;

-- Disparadores: todo restablecimiento (nueva emisión; o credencial nueva de una cuenta que YA había ingresado) y toda desactivación (por la función del módulo o por SQL manual) revocan.
CREATE FUNCTION public.cardiolink_usuarios_trg_revocar_v1() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF tg_table_name = 'cardiolink_user_roles' THEN PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'desactivacion');
  ELSIF tg_op = 'INSERT' THEN
    IF EXISTS (SELECT 1 FROM auth.users u WHERE u.id = new.user_id AND u.last_sign_in_at IS NOT NULL) THEN PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'restablecimiento'); END IF;   -- alta nueva: sin ingresos previos, nada que revocar
  ELSE PERFORM public.cardiolink_usuarios_revocar_v1(new.user_id, 'restablecimiento'); END IF;
  RETURN new;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_trg_revocar_v1() FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER cucr1_revocar_alta AFTER INSERT ON public.cardiolink_usuarios_credenciales_v1 FOR EACH ROW EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();
CREATE TRIGGER cucr1_revocar_emision AFTER UPDATE OF emision_id ON public.cardiolink_usuarios_credenciales_v1 FOR EACH ROW WHEN (old.emision_id IS DISTINCT FROM new.emision_id) EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();
CREATE TRIGGER cardiolink_usuarios_revocar_desactivar AFTER UPDATE OF active ON public.cardiolink_user_roles FOR EACH ROW WHEN (old.active IS TRUE AND new.active IS NOT TRUE) EXECUTE FUNCTION public.cardiolink_usuarios_trg_revocar_v1();

-- Lógica ÚNICA de validez (la usan el gancho de PostgREST y la política restrictiva de Storage).
CREATE FUNCTION public.cardiolink_usuarios_token_vigente_v1() RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
DECLARE v_rol_sesion text := current_setting('role', true); v_json text; v_claims jsonb; v_rol text; v_uid uuid; v_sid uuid; v_desde timestamptz; v_sc timestamptz;
BEGIN
  BEGIN
    v_json := nullif(current_setting('request.jwt.claims', true), '');
    IF v_json IS NOT NULL THEN
      BEGIN v_claims := v_json::jsonb; EXCEPTION WHEN OTHERS THEN v_claims := NULL; END;
    END IF;
    IF v_claims IS NULL OR jsonb_typeof(v_claims) <> 'object' THEN
      RETURN v_rol_sesion IS DISTINCT FROM 'authenticated';                       -- sin claims utilizables: sólo se permite a quien NO es un usuario final (conexiones internas); un authenticated sin claims se deniega
    END IF;
    v_rol := v_claims ->> 'role';
    IF v_rol IS DISTINCT FROM 'authenticated' AND v_rol_sesion IS DISTINCT FROM 'authenticated' THEN RETURN true; END IF;   -- anon / service_role: fuera del alcance de este control
    BEGIN v_uid := (v_claims ->> 'sub')::uuid; EXCEPTION WHEN OTHERS THEN RETURN false; END;
    IF v_uid IS NULL THEN RETURN false; END IF;
    SELECT r.tokens_desde INTO v_desde FROM public.cardiolink_usuarios_revocaciones_v1 r WHERE r.user_id = v_uid;
    IF NOT FOUND THEN RETURN true; END IF;                                        -- A. cuenta sin revocaciones: comportamiento normal
    IF v_desde IS NULL THEN RETURN false; END IF;
    BEGIN v_sid := nullif(v_claims ->> 'session_id', '')::uuid; EXCEPTION WHEN OTHERS THEN RETURN false; END;
    IF v_sid IS NULL THEN RETURN false; END IF;
    SELECT s.created_at INTO v_sc FROM auth.sessions s WHERE s.id = v_sid AND s.user_id = v_uid AND (s.not_after IS NULL OR s.not_after > now());
    IF NOT FOUND OR v_sc IS NULL THEN RETURN false; END IF;
    RETURN coalesce(v_sc >= v_desde, false);
  EXCEPTION WHEN OTHERS THEN
    RETURN v_rol_sesion IS DISTINCT FROM 'authenticated';                         -- C. error interno: se deniega a los usuarios finales
  END;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_token_vigente_v1() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_token_vigente_v1() TO anon, authenticated, service_role;

-- Función de control para db-pre-request (componente 2): HTTP 401 TOKEN_REVOCADO (SQLSTATE PT401) cuando el token no es vigente.
CREATE FUNCTION public.cardiolink_usuarios_guard_token_v1() RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $f$
BEGIN
  IF NOT coalesce(public.cardiolink_usuarios_token_vigente_v1(), false) THEN RAISE EXCEPTION 'La sesión fue revocada: ingresá de nuevo' USING ERRCODE = 'PT401', HINT = 'TOKEN_REVOCADO'; END IF;
END $f$;
REVOKE ALL ON FUNCTION public.cardiolink_usuarios_guard_token_v1() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.cardiolink_usuarios_guard_token_v1() TO anon, authenticated, service_role;

-- Postcondiciones
DO $$
DECLARE f text;
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = 'public.cardiolink_usuarios_revocaciones_v1'::regclass) OR has_table_privilege('authenticated', 'public.cardiolink_usuarios_revocaciones_v1', 'SELECT')
     OR has_table_privilege('anon', 'public.cardiolink_usuarios_revocaciones_v1', 'SELECT') OR has_table_privilege('service_role', 'public.cardiolink_usuarios_revocaciones_v1', 'INSERT') THEN
    RAISE EXCEPTION 'Postcondición: privilegios de la tabla de revocaciones'; END IF;
  FOREACH f IN ARRAY ARRAY['public.cardiolink_usuarios_revocar_v1(uuid,text)', 'public.cardiolink_usuarios_trg_revocar_v1()'] LOOP
    IF has_function_privilege('anon', f, 'EXECUTE') OR has_function_privilege('authenticated', f, 'EXECUTE') OR has_function_privilege('service_role', f, 'EXECUTE') OR has_function_privilege('public', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'Postcondición: % no debe ser ejecutable por la API', f; END IF;
  END LOOP;
  FOREACH f IN ARRAY ARRAY['public.cardiolink_usuarios_token_vigente_v1()', 'public.cardiolink_usuarios_guard_token_v1()'] LOOP
    IF NOT has_function_privilege('anon', f, 'EXECUTE') OR NOT has_function_privilege('authenticated', f, 'EXECUTE') OR NOT has_function_privilege('service_role', f, 'EXECUTE') OR has_function_privilege('public', f, 'EXECUTE') THEN
      RAISE EXCEPTION 'Postcondición: % debe ejecutarlo anon/authenticated/service_role y no PUBLIC', f; END IF;
  END LOOP;
  IF (SELECT count(*) FROM pg_trigger WHERE tgrelid = 'public.cardiolink_user_roles'::regclass AND NOT tgisinternal) <> 3 THEN RAISE EXCEPTION 'Postcondición: cardiolink_user_roles debe tener 3 triggers'; END IF;
  IF (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND proname IN ('cardiolink_usuarios_revocar_v1', 'cardiolink_usuarios_trg_revocar_v1', 'cardiolink_usuarios_token_vigente_v1', 'cardiolink_usuarios_guard_token_v1') AND prosecdef AND proconfig::text LIKE '%search_path=pg_catalog, public%') <> 4 THEN
    RAISE EXCEPTION 'Postcondición: las 4 funciones deben ser SECURITY DEFINER con search_path fijo'; END IF;
END $$;
COMMIT;
