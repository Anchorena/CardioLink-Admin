-- CardioLink · Bloque 0B · PARTE B (ALTERNATIVA ESTRICTA) · cierre total del acceso de clientes a las cinco tablas heredadas (atenciones, medicos, obras_sociales, pacientes, prestaciones)
-- PROPUESTA, NO EJECUTAR sin autorización. EXCLUYENTE con pending_review_padron_acceso_rol_v1_b_legacy.sql (la variante "rol activo"): elegir UNA.
-- QUÉ HACE: en cada tabla heredada que exista (sólo Production) quita la política abierta "Usuarios logueados pueden usar <tabla>" y REVOCA todos los privilegios de `anon` y `authenticated`. La RLS queda ACTIVADA (sin política = denegación por defecto).
--   `service_role` y el propietario conservan acceso (las Edge Functions y el panel de administración no se ven afectados). NO borra tablas, filas, índices ni claves foráneas.
-- PRECONDICIONES (aborta sin cambios si alguna falla): cada tabla existente tiene RLS activa, exactamente 1 política (la abierta esperada) y está VACÍA (0 filas); `authenticated`/`anon` tienen hoy todos los privilegios.
-- POR QUÉ ES LA RECOMENDADA: las tablas están vacías, sin triggers/vistas/funciones y ningún archivo del repo las consulta; con "rol activo" el personal activo seguiría pudiendo escribir en tablas que nadie usa. Cerrar todo el acceso elimina esa superficie sin costo funcional.
-- IMPACTO: ninguno para la aplicación (no las usa). Un cliente antiguo desconocido que las consultara recibiría "permission denied" en lugar de filas vacías.
-- ROLLBACK EXACTO: pending_review_padron_acceso_rol_v1_b_legacy_cierre_total_rollback.sql (devuelve privilegios y política originales).
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
DO $$
DECLARE
  v_map text[][] := ARRAY[['atenciones', 'Usuarios logueados pueden usar atenciones'], ['medicos', 'Usuarios logueados pueden usar medicos'], ['obras_sociales', 'Usuarios logueados pueden usar obras sociales'],
                          ['pacientes', 'Usuarios logueados pueden usar pacientes'], ['prestaciones', 'Usuarios logueados pueden usar prestaciones']];
  v_auth oid := (SELECT oid FROM pg_roles WHERE rolname = 'authenticated');
  v_oid oid; v_t text; v_old text; i int; n int := 0; v_filas bigint;
BEGIN
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_old := v_map[i][2]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    n := n + 1;
    IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid = v_oid) THEN RAISE EXCEPTION 'Precondición: RLS apagada en %', v_t; END IF;
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) = 0 AND NOT has_table_privilege('authenticated', v_oid, 'SELECT') THEN RAISE EXCEPTION 'El cierre total ya está aplicado (%): no se repite', v_t; END IF;
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 1 THEN RAISE EXCEPTION 'Precondición: % debe tener exactamente 1 política', v_t; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = v_oid AND polname = v_old AND polpermissive AND polcmd = '*' AND polroles = ARRAY[v_auth]::oid[] AND pg_get_expr(polqual, polrelid) = 'true' AND pg_get_expr(polwithcheck, polrelid) = 'true') THEN
      RAISE EXCEPTION 'Precondición: la política de % no es la esperada (%): el estado difiere', v_t, v_old; END IF;
    EXECUTE format('SELECT count(*) FROM public.%I', v_t) INTO v_filas;
    IF v_filas <> 0 THEN RAISE EXCEPTION 'Precondición: % ya no está vacía (% filas): no se cierra el acceso', v_t, v_filas; END IF;
  END LOOP;
  IF n = 0 THEN RAISE NOTICE 'PARTE B: no existe ninguna tabla heredada en esta base; no se hace nada.'; RETURN; END IF;
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_old := v_map[i][2]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('DROP POLICY %I ON public.%I', v_old, v_t);
    EXECUTE format('REVOKE ALL ON TABLE public.%I FROM anon, authenticated', v_t);
  END LOOP;
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 0 OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid = v_oid)
       OR has_table_privilege('anon', v_oid, 'SELECT') OR has_table_privilege('anon', v_oid, 'INSERT') OR has_table_privilege('authenticated', v_oid, 'SELECT') OR has_table_privilege('authenticated', v_oid, 'INSERT')
       OR has_table_privilege('authenticated', v_oid, 'UPDATE') OR has_table_privilege('authenticated', v_oid, 'DELETE') OR NOT has_table_privilege('service_role', v_oid, 'SELECT') THEN
      RAISE EXCEPTION 'Postcondición: % no quedó cerrada para clientes (RLS activa, sin políticas, sin privilegios de anon/authenticated, service_role intacto)', v_t; END IF;
  END LOOP;
END $$;
COMMIT;
