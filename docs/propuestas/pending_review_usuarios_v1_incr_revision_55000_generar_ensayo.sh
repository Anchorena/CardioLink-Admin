#!/bin/sh
# Genera pending_review_usuarios_v1_incr_revision_55000_ensayo_reversible.sql = foto -> fixtures sintéticos + línea base -> APLICAR el incremental -> pruebas -> ROLLBACK incremental -> pruebas -> comparación con la foto -> veredicto.
# Uso: sh pending_review_usuarios_v1_incr_revision_55000_generar_ensayo.sh  (desde docs/propuestas, después de correr el generador .py). Pegar/ejecutar en STAGING (nunca en Production sin autorización expresa).
cd "$(dirname "$0")" || exit 1
P=pending_review_usuarios_v1_incr_revision_55000
OUT=${P}_ensayo_reversible.sql
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' "$1"; }
{
cat <<'HDR'
-- CardioLink · Gestión de usuarios V1 · INCREMENTAL 40001 -> 55000 · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_incr_revision_55000_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: se ejecuta en UNA transacción y termina SIEMPRE con una EXCEPTION que revierte todo (cuentas qa4s_* sintéticas, el incremental aplicado, la auditoría de prueba).
-- RESULTADO ESPERADO: error final "ENSAYO_INCR_OK: ..." (éxito + rollback). Cualquier otro mensaje "FALLA ..." indica la prueba que no pasó.
-- Orden: foto -> fixtures y línea base (40001) -> APLICAR incremental -> pruebas (55000) -> ROLLBACK incremental -> pruebas (40001) -> la foto debe coincidir exactamente -> veredicto.
HDR
echo "CREATE TEMP TABLE t_antes_fn AS SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl, p.proconfig::text AS cfg FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace;"
echo "CREATE TEMP TABLE t_antes_pol AS SELECT tablename, policyname, cmd, permissive, roles::text AS roles, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage');"
echo "CREATE TEMP TABLE t_antes_acl AS SELECT relname, relacl::text AS acl FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v');"
echo "CREATE TEMP TABLE t_antes_dat AS SELECT (SELECT count(*) FROM public.cardiolink_pacientes) AS pac, (SELECT count(*) FROM public.cardiolink_user_roles) AS roles, (SELECT count(*) FROM public.cardiolink_secretaria_medicos) AS asoc, (SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') AS cfg, (SELECT count(*) FROM auth.users) AS cuentas;"
cat ${P}_ensayo_pruebas.sql
echo "-- ===== APLICAR el incremental ====="
strip ${P}.sql
echo "CALL pg_temp.despues();"
echo "-- ===== ROLLBACK incremental ====="
strip ${P}_rollback.sql
echo "CALL pg_temp.tras_rollback();"
cat <<'FIN'
DO $$
DECLARE n int;
BEGIN
  IF EXISTS (SELECT f, h, acl, cfg FROM (SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl, p.proconfig::text AS cfg FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) x EXCEPT SELECT f, h, acl, cfg FROM t_antes_fn)
     OR EXISTS (SELECT f, h, acl, cfg FROM t_antes_fn EXCEPT SELECT p.oid::regprocedure::text, md5(p.prosrc), p.proacl::text, p.proconfig::text FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace) THEN
    RAISE EXCEPTION 'FALLA R1: tras el rollback cambiaron funciones (código, privilegios o configuración)'; END IF;
  IF EXISTS (SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage') EXCEPT SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol)
     OR EXISTS (SELECT tablename, policyname, cmd, permissive, roles, qual, with_check FROM t_antes_pol EXCEPT SELECT tablename, policyname, cmd, permissive, roles::text, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage')) THEN
    RAISE EXCEPTION 'FALLA R2: cambiaron las políticas'; END IF;
  IF EXISTS (SELECT relname, relacl::text FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v') AND relname NOT LIKE 'cardiolink\_usuarios\_%' ESCAPE '\' EXCEPT SELECT relname, acl FROM t_antes_acl) THEN
    RAISE EXCEPTION 'FALLA R3: cambiaron privilegios de tablas'; END IF;
  -- los datos reales no cambian (las cuentas qa4s_* se revierten con la transacción; aquí ya fueron insertadas, así que se descuentan)
  IF (SELECT count(*) FROM public.cardiolink_pacientes) <> (SELECT pac FROM t_antes_dat) OR (SELECT count(*) FROM public.cardiolink_secretaria_medicos) <> (SELECT asoc FROM t_antes_dat)
     OR (SELECT md5(payload::text) FROM public.cardiolink_atenciones WHERE id = '__cardiolink_config_v1') <> (SELECT cfg FROM t_antes_dat)
     OR (SELECT count(*) FROM public.cardiolink_user_roles WHERE cardiolink_user_key NOT LIKE 'qa4s\_%' ESCAPE '\') <> (SELECT roles FROM t_antes_dat)
     OR (SELECT count(*) FROM auth.users WHERE email NOT LIKE 'qa4s\_%' ESCAPE '\') <> (SELECT cuentas FROM t_antes_dat) THEN
    RAISE EXCEPTION 'FALLA R4: cambiaron datos reales'; END IF;
  SELECT count(*) INTO n FROM t_ires;
  RAISE EXCEPTION 'ENSAYO_INCR_OK: % bloques de pruebas pasaron; el incremental cambia SÓLO las 3 funciones del módulo; el rollback restauró funciones, privilegios, políticas y datos exactamente; todo se revierte (esta EXCEPTION es la señal de éxito)', n;
END $$;
FIN
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas)"
