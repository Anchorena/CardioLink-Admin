#!/usr/bin/env python3
# Genera el SQL INCREMENTAL (aplicar, rollback, ensayo reversible) que lleva los conflictos de revisión del Bloque 1 ya aplicado de SQLSTATE 40001 a 55000,
# a partir del SQL maestro corregido (pending_review_usuarios_v1.sql). Uso: python3 pending_review_usuarios_v1_incr_revision_55000_generar.py   (desde docs/propuestas)
# El SQL "anterior" (el que está aplicado en STAGING) se reconstruye invirtiendo SÓLO las líneas de conflicto (ERRCODE 55000 + HINT REVISION|CREDENCIAL_CAMBIO -> 40001);
# su md5 se verifica contra STAGING en la precondición del SQL generado, de modo que si el estado real difiere, el incremental se NIEGA.
import hashlib, re, sys, os
D = os.path.dirname(os.path.abspath(__file__)) + '/'
P = 'pending_review_usuarios_v1'
maestro = open(D + P + '.sql', encoding='utf-8').read()
if "ERRCODE = '40001'" in maestro: sys.exit('El maestro todavía tiene 40001: aplicar primero la corrección al maestro')
INV = re.compile(r"ERRCODE = '55000', HINT = '(REVISION|CREDENCIAL_CAMBIO)'")
anterior = INV.sub(lambda m: "ERRCODE = '40001', HINT = '" + m.group(1) + "'", maestro)
FUNCS = ['cardiolink_usuario_estado_v1', 'cardiolink_usuario_credencial_emitir_v1', 'cardiolink_usuario_credencial_confirmar_v1']

def extraer(sql, nombre):
    i = sql.index('CREATE FUNCTION public.' + nombre + '(')
    j = sql.index('END $f$;', i) + len('END $f$;')
    return sql[i:j]
def prosrc(defn):
    a = defn.index('$f$') + 3; b = defn.rindex('$f$'); return defn[a:b]
md5 = lambda s: hashlib.md5(s.encode('utf-8')).hexdigest()
nuevo = {f: extraer(maestro, f) for f in FUNCS}; viejo = {f: extraer(anterior, f) for f in FUNCS}
h_nuevo = {f: md5(prosrc(nuevo[f])) for f in FUNCS}; h_viejo = {f: md5(prosrc(viejo[f])) for f in FUNCS}
for f in FUNCS:
    if nuevo[f] == viejo[f]: sys.exit('La función ' + f + ' no cambia: revisar')
n_cambios = sum(1 for _ in INV.finditer(maestro))
SIG = {'cardiolink_usuario_estado_v1': 'uuid,uuid,boolean,integer,text', 'cardiolink_usuario_credencial_emitir_v1': 'uuid,uuid,integer,text,integer,integer,integer', 'cardiolink_usuario_credencial_confirmar_v1': 'uuid,uuid,uuid'}
vals = lambda h: ',\n    '.join("('public.%s(%s)', '%s')" % (f, SIG[f], h[f]) for f in FUNCS)
crear = lambda d: d.replace('CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION', 1)

def bloque_acl(tag):
    return ("CREATE TEMP TABLE t_incr_acl_" + tag + " ON COMMIT DROP AS SELECT p.oid::regprocedure::text AS f, p.proacl::text AS acl, p.proconfig::text AS cfg, p.prosecdef AS definer, p.proowner::regrole::text AS owner FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ("
            + ', '.join("'%s'" % f for f in FUNCS) + ");\n")

# ------------------------------------------------------------------ APLICAR
aplicar = f"""-- CardioLink · Gestión de usuarios V1 · INCREMENTAL · conflictos de revisión: SQLSTATE 40001 -> 55000 (SQL GENERADO por {P}_incr_revision_55000_generar.py: no editar a mano)
-- POR QUÉ: con 40001 (serialization_failure) la plataforma reintenta el pedido durante ~15 minutos, responde 500 tras ~2 minutos y satura el pool de PostgREST
-- (observado en el QA real de STAGING). Con 55000 el error llega de inmediato; el conflicto sigue inequívoco por su HINT ('REVISION' / 'CREDENCIAL_CAMBIO').
-- QUÉ CAMBIA: exclusivamente {n_cambios} líneas RAISE EXCEPTION de 3 funciones del módulo (estado_v1, credencial_emitir_v1, credencial_confirmar_v1): ERRCODE 40001 -> 55000, mismo HINT y mismo mensaje.
-- QUÉ NO CAMBIA: tablas, datos, privilegios, propietario, search_path, SECURITY DEFINER, el resto de las funciones, ni nada existente fuera del módulo. NO reaplica el Bloque 1.
-- Una sola transacción. Se NIEGA si las 3 funciones no son exactamente las del Bloque 1 aplicado (md5 del código) o si ya está corregido. Rollback: {P}_incr_revision_55000_rollback.sql
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE r record; v_md5 text;
BEGIN
  IF to_regclass('public.cardiolink_usuarios_eventos_v1') IS NULL THEN RAISE EXCEPTION 'Precondición: el Bloque 1 no está aplicado'; END IF;
  FOR r IN SELECT * FROM (VALUES
    {vals(h_viejo)}) v(f, h_esperado) LOOP
    SELECT md5(p.prosrc) INTO v_md5 FROM pg_proc p WHERE p.oid = to_regprocedure(r.f);
    IF v_md5 IS NULL THEN RAISE EXCEPTION 'Precondición: falta %', r.f; END IF;
    IF v_md5 = (SELECT h FROM (VALUES
    {vals(h_nuevo)}) n(f2, h) WHERE f2 = r.f) THEN RAISE EXCEPTION 'La corrección ya está aplicada en %: no se repite', r.f; END IF;
    IF v_md5 <> r.h_esperado THEN RAISE EXCEPTION 'Precondición: % no es la versión esperada del Bloque 1 (md5 %, esperado %): el estado difiere, no se modifica nada', r.f, v_md5, r.h_esperado; END IF;
  END LOOP;
END $$;
{bloque_acl('a')}
"""
for f in FUNCS: aplicar += '\n-- ' + f + '\n' + crear(nuevo[f]) + '\n'
aplicar += f"""
DO $$
DECLARE r record; n int;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    {vals(h_nuevo)}) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Postcondición: % no quedó con el código esperado', r.f; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM t_incr_acl_a a JOIN pg_proc p ON p.oid::regprocedure::text = a.f
              WHERE p.proacl::text IS DISTINCT FROM a.acl OR p.proconfig::text IS DISTINCT FROM a.cfg OR p.prosecdef IS DISTINCT FROM a.definer OR p.proowner::regrole::text IS DISTINCT FROM a.owner)
     OR (SELECT count(*) FROM t_incr_acl_a) <> {len(FUNCS)} THEN RAISE EXCEPTION 'Postcondición: cambiaron privilegios, configuración o propietario de las funciones'; END IF;
  SELECT count(*) INTO n FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\\_usuario\\_%' ESCAPE '\\' OR proname LIKE 'cardiolink\\_usuarios\\_%' ESCAPE '\\') AND prosrc LIKE '%ERRCODE = ''40001''%';
  IF n <> 0 THEN RAISE EXCEPTION 'Postcondición: quedan % funciones del módulo con ERRCODE 40001', n; END IF;
END $$;
COMMIT;
"""
open(D + P + '_incr_revision_55000.sql', 'w', encoding='utf-8').write(aplicar)

# ------------------------------------------------------------------ ROLLBACK
rb = f"""-- CardioLink · Gestión de usuarios V1 · INCREMENTAL · ROLLBACK de la corrección 40001 -> 55000 (SQL GENERADO: no editar a mano).
-- Restaura el código EXACTO del Bloque 1 original en las 3 funciones. Se NIEGA si las funciones no están en la versión corregida. No toca datos, privilegios ni otras funciones.
-- ATENCIÓN: restaura el comportamiento que degrada la API ante conflictos de revisión; usarlo sólo si la corrección causara otro problema.
BEGIN;
SET LOCAL lock_timeout = '5s';
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    {vals(h_nuevo)}) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Rollback abortado: % no está en la versión corregida', r.f; END IF;
  END LOOP;
END $$;
{bloque_acl('r')}
"""
for f in FUNCS: rb += '\n-- ' + f + '\n' + crear(viejo[f]) + '\n'
rb += f"""
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT * FROM (VALUES
    {vals(h_viejo)}) v(f, h) LOOP
    IF (SELECT md5(p.prosrc) FROM pg_proc p WHERE p.oid = to_regprocedure(r.f)) IS DISTINCT FROM r.h THEN RAISE EXCEPTION 'Postcondición: % no quedó como el original', r.f; END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM t_incr_acl_r a JOIN pg_proc p ON p.oid::regprocedure::text = a.f
              WHERE p.proacl::text IS DISTINCT FROM a.acl OR p.proconfig::text IS DISTINCT FROM a.cfg OR p.prosecdef IS DISTINCT FROM a.definer OR p.proowner::regrole::text IS DISTINCT FROM a.owner) THEN
    RAISE EXCEPTION 'Postcondición: cambiaron privilegios, configuración o propietario'; END IF;
END $$;
COMMIT;
"""
open(D + P + '_incr_revision_55000_rollback.sql', 'w', encoding='utf-8').write(rb)

# ------------------------------------------------------------------ CHECKS (sólo lectura)
chk = f"""-- CardioLink · Gestión de usuarios V1 · INCREMENTAL 40001 -> 55000 · CHECKS de SOLO LECTURA (antes y después). GENERADO: no editar a mano. Devuelve UNA fila jsonb.
-- ANTES (esperado): estado='anterior_40001'. DESPUÉS (esperado): estado='corregido_55000', funciones_con_40001=0. 'otro' = las funciones difieren de ambas versiones conocidas (no aplicar).
SELECT jsonb_build_object(
  'bloque1_aplicado', to_regclass('public.cardiolink_usuarios_eventos_v1') IS NOT NULL,
  'estado', (SELECT CASE WHEN count(*) <> {len(FUNCS)} THEN NULL
      WHEN bool_and(md5(p.prosrc) = CASE p.proname {' '.join("WHEN '%s' THEN '%s'" % (f, h_viejo[f]) for f in FUNCS)} END) THEN 'anterior_40001'
      WHEN bool_and(md5(p.prosrc) = CASE p.proname {' '.join("WHEN '%s' THEN '%s'" % (f, h_nuevo[f]) for f in FUNCS)} END) THEN 'corregido_55000' ELSE 'otro' END
      FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN ({', '.join("'%s'" % f for f in FUNCS)})),
  'funciones_con_40001', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\\_usuario\\_%' ESCAPE '\\' OR proname LIKE 'cardiolink\\_usuarios\\_%' ESCAPE '\\') AND prosrc LIKE '%ERRCODE = ''40001''%'),
  'funciones_modulo', (SELECT count(*) FROM pg_proc WHERE pronamespace = 'public'::regnamespace AND (proname LIKE 'cardiolink\\_usuario\\_%' ESCAPE '\\' OR proname LIKE 'cardiolink\\_usuarios\\_%' ESCAPE '\\' OR proname = 'cardiolink_mi_credencial_v1')),
  'grants_service_role_8', (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND has_function_privilege('service_role', p.oid, 'EXECUTE') AND p.proname LIKE 'cardiolink\\_usuario\\_%' ESCAPE '\\')
) AS checks_incr_revision_55000;
"""
open(D + P + '_incr_revision_55000_checks.sql', 'w', encoding='utf-8').write(chk)
open(D + P + '_incr_revision_55000_hashes.json', 'w', encoding='utf-8').write('{"anterior": %s, "corregido": %s}\n' % (str(h_viejo).replace("'", '"'), str(h_nuevo).replace("'", '"')))
print('generado: aplicar, rollback, checks, hashes | cambios de línea:', n_cambios)
print('md5 anterior :', h_viejo); print('md5 corregido:', h_nuevo)
