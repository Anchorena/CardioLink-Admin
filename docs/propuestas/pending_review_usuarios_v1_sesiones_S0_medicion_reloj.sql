-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · MEDICIÓN S0 DEL DESFASE DE RELOJ (PREPARADA, NO EJECUTADA). Sólo lectura de auth.sessions; escribe únicamente una tabla TEMPORAL de la propia conexión.
-- USO (STAGING, con autorización): 1) ejecutar este archivo con `supabase db query --linked --project-ref <STAGING> -f` (dura ~75 s: sondea auth.sessions cada 20 ms);
--   2) mientras corre, la fase S0 de tests/qa-usuarios-v1/admin-users-real-staging.mjs inicia sesión 20 veces (una cada ~3 s) con la cuenta sintética qa6s_s0.
-- QUÉ MIDE: para cada sesión nueva, diff = (reloj de la base al VER la fila) − (created_at que escribió Auth). diff = desfase (base − Auth) + duración del pedido de ingreso + retraso del sondeo (≤ ~20 ms).
--   Como la duración del ingreso es positiva, diff_min es una cota SUPERIOR del desfase; un diff_min negativo significa que el reloj de Auth ADELANTA al de la base.
-- CRITERIO: el margen de 2 s es suficiente si diff_min > −1000 ms (Auth no adelanta más de 1 s) y diff_max < 5000 ms (la sesión se ve poco después de crearse). Si no, se sube el margen antes de aplicar el componente 1.
-- Sólo considera cuentas qa6s_*; no toca ninguna fila existente.
SET statement_timeout = '120s';
CREATE TEMP TABLE s0_m (session_id uuid PRIMARY KEY, creada timestamptz, vista timestamptz);
-- Sesiones que YA existen al comenzar (p. ej. las del alta de la cuenta sintética) se excluyen: sólo se miden las creadas mientras corre la medición.
CREATE TEMP TABLE s0_base AS SELECT s.id FROM auth.sessions s JOIN auth.users u ON u.id = s.user_id WHERE u.email LIKE 'qa6s\_%' ESCAPE '\';
DO $$
DECLARE t_fin timestamptz := clock_timestamp() + interval '75 seconds'; r record;
BEGIN
  WHILE clock_timestamp() < t_fin LOOP
    FOR r IN SELECT s.id, s.created_at FROM auth.sessions s JOIN auth.users u ON u.id = s.user_id
             WHERE u.email LIKE 'qa6s\_%' ESCAPE '\' AND NOT EXISTS (SELECT 1 FROM s0_m m WHERE m.session_id = s.id) AND NOT EXISTS (SELECT 1 FROM s0_base b WHERE b.id = s.id) LOOP
      INSERT INTO s0_m VALUES (r.id, r.created_at, clock_timestamp());
    END LOOP;
    PERFORM pg_sleep(0.02);
  END LOOP;
END $$;
SELECT jsonb_build_object('muestras', count(*),
  'diff_min_ms', min(round(extract(epoch FROM (vista - creada)) * 1000)), 'diff_p50_ms', percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (vista - creada)) * 1000)::int,
  'diff_p95_ms', percentile_cont(0.95) WITHIN GROUP (ORDER BY extract(epoch FROM (vista - creada)) * 1000)::int, 'diff_max_ms', max(round(extract(epoch FROM (vista - creada)) * 1000)),
  'margen_actual_ms', 2000, 'veredicto', CASE WHEN count(*) < 15 THEN 'MUESTRAS_INSUFICIENTES' WHEN min(extract(epoch FROM (vista - creada)) * 1000) > -1000 AND max(extract(epoch FROM (vista - creada)) * 1000) < 5000 THEN 'MARGEN_SUFICIENTE' ELSE 'REVISAR_MARGEN' END) AS s0_reloj FROM s0_m;
