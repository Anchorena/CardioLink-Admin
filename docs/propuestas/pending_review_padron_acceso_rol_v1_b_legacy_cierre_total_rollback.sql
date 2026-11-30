-- CardioLink · Bloque 0B · ROLLBACK EXACTO del cierre total de las tablas heredadas (PROPUESTA). Devuelve a `anon` y `authenticated` todos los privilegios de tabla y re-crea la política abierta original. No toca datos.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
DO $$
DECLARE
  v_map text[][] := ARRAY[['atenciones', 'Usuarios logueados pueden usar atenciones'], ['medicos', 'Usuarios logueados pueden usar medicos'], ['obras_sociales', 'Usuarios logueados pueden usar obras sociales'],
                          ['pacientes', 'Usuarios logueados pueden usar pacientes'], ['prestaciones', 'Usuarios logueados pueden usar prestaciones']];
  v_auth oid := (SELECT oid FROM pg_roles WHERE rolname = 'authenticated');
  v_oid oid; v_t text; v_old text; i int; n int := 0;
BEGIN
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 0 OR has_table_privilege('authenticated', v_oid, 'SELECT') THEN RAISE EXCEPTION 'Rollback: el cierre total no está aplicado en % (estado inesperado)', v_t; END IF;
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE NOTICE 'PARTE B: no existe ninguna tabla heredada en esta base; no se hace nada.'; RETURN; END IF;
  FOR i IN 1 .. array_length(v_map, 1) LOOP
    v_t := v_map[i][1]; v_old := v_map[i][2]; v_oid := to_regclass(format('public.%I', v_t));
    CONTINUE WHEN v_oid IS NULL;
    EXECUTE format('GRANT ALL ON TABLE public.%I TO anon, authenticated', v_t);
    EXECUTE format('CREATE POLICY %I ON public.%I AS PERMISSIVE FOR ALL TO authenticated USING (true) WITH CHECK (true)', v_old, v_t);
    IF (SELECT count(*) FROM pg_policy WHERE polrelid = v_oid) <> 1 OR NOT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = v_oid AND polname = v_old AND polpermissive AND polcmd = '*' AND polroles = ARRAY[v_auth]::oid[] AND pg_get_expr(polqual, polrelid) = 'true' AND pg_get_expr(polwithcheck, polrelid) = 'true') THEN
      RAISE EXCEPTION 'Postcondición: no se restauró la política original de %', v_t; END IF;
  END LOOP;
END $$;
COMMIT;
