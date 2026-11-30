#!/bin/sh
# Genera pending_review_usuarios_v1_ensayo_reversible.sql = foto -> APLICAR el Bloque 1 -> pruebas -> ROLLBACK -> comparación con la foto -> veredicto.
# Uso: sh pending_review_usuarios_v1_generar_ensayo.sh   (desde docs/propuestas). Pegar el resultado en el SQL Editor de STAGING (nunca en Production sin autorización expresa).
cd "$(dirname "$0")" || exit 1
P=pending_review_usuarios_v1
OUT=${P}_ensayo_reversible.sql
strip() { sed -e '/^BEGIN;$/d' -e '/^COMMIT;$/d' "$1"; }
{
cat <<'HDR'
-- CardioLink · Gestión de usuarios V1 · Bloque 1 · ENSAYO REVERSIBLE. GENERADO por pending_review_usuarios_v1_generar_ensayo.sh: no editar a mano.
-- Sin BEGIN/COMMIT: el SQL Editor corre todo en UNA transacción y el script termina SIEMPRE con una EXCEPTION, que revierte todo (el Bloque 1 aplicado, las cuentas y roles sintéticos qa1u_*, la auditoría de prueba).
-- RESULTADO ESPERADO: error final "ENSAYO_USUARIOS_OK: N bloques ..." (señal de éxito + rollback). Cualquier otro mensaje "FALLA ..." indica la prueba que no pasó. Deja la base como estaba.
-- Orden: foto -> aplicar -> pruebas (positivas y negativas, con cuentas sintéticas) -> rollback (con confirmación, porque hay auditoría de prueba) -> la foto debe coincidir exactamente -> veredicto.
-- NO crea cuentas de Auth reales fuera de la transacción, no toca la configuración legacy y no usa cuentas ni roles reales.
HDR
echo "CREATE TEMP TABLE t_antes_pol AS SELECT tablename, policyname, cmd, permissive, roles::text AS roles, qual, with_check FROM pg_policies WHERE schemaname IN ('public','storage');"
echo "CREATE TEMP TABLE t_antes_acl AS SELECT relname, relacl::text AS acl FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r','p','v');"
echo "CREATE TEMP TABLE t_antes_fn AS SELECT p.oid::regprocedure::text AS f, md5(p.prosrc) AS h, p.proacl::text AS acl FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace;"
echo "CREATE TEMP TABLE t_antes_trg AS SELECT tgrelid::regclass::text AS tabla, tgname, tgenabled::text AS en FROM pg_trigger WHERE NOT tgisinternal AND tgrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace);"
echo "-- ===== APLICAR el Bloque 1 ====="
strip ${P}.sql
cat ${P}_ensayo_pruebas.sql
echo "-- ===== ROLLBACK (con confirmación: hay auditoría de prueba) ====="
echo "SET LOCAL cardiolink.rollback_confirmado = 'si';"
strip ${P}_rollback.sql
cat <<'FIN'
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
FIN
} > "$OUT"
echo "generado: $OUT ($(wc -l < "$OUT") líneas)"
