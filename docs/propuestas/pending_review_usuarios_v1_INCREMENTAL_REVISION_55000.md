# Corrección incremental · conflictos de revisión: SQLSTATE 40001 → 55000 (Bloque 2A)

Estado: **APLICADA en STAGING (2026-11-25) con ensayo reversible previo y verificación de que sólo cambiaron los 5 RAISE de las 3 funciones; NO aplicada en Production** (el maestro ya la incluye, así que la publicación en Production nace corregida; no requiere el incremental). Resultado completo: `pending_review_usuarios_v1_EDGE_QA_STAGING_INFORME.md` §9.

## Problema (observado en STAGING, QA real del Bloque 2)
Las funciones del módulo usaban `ERRCODE = '40001'` (serialization_failure) para los conflictos de revisión (`REVISION`, 4 lugares) y del cambio obligatorio (`CREDENCIAL_CAMBIO`, 1 lugar). Con 40001 la plataforma REINTENTA el pedido sin freno: una revisión desactualizada tardó 63–127 s, la Edge Function devolvió 500 en vez de 409, y los reintentos siguieron en PostgREST durante más de 20 minutos (hasta 11 conexiones del pool ocupadas en un bucle de transacciones), lo que demoró incluso lecturas no relacionadas. Los demás errores del módulo (23505, 22023, 42501, 55000) respondieron en 1–2 s.

## Cambio (exclusivamente)
5 líneas `RAISE EXCEPTION` en 3 funciones: `ERRCODE '40001'` → `'55000'`, con el MISMO `HINT` (`REVISION` / `CREDENCIAL_CAMBIO`) y el mismo mensaje. El conflicto sigue siendo inequívoco por su HINT.
- `cardiolink_usuario_estado_v1` (3 raises de REVISION: activar/desactivar/estado) · `cardiolink_usuario_credencial_emitir_v1` (1) · `cardiolink_usuario_credencial_confirmar_v1` (1, `CREDENCIAL_CAMBIO`).
- No cambia tablas, datos, privilegios, propietario, `search_path`, `SECURITY DEFINER` ni ninguna otra función. No reaplica el Bloque 1.

## Archivos
| Archivo | Qué es |
|---|---|
| `pending_review_usuarios_v1.sql` (maestro) | Ya incluye la corrección: la futura publicación en Production nace corregida. |
| `pending_review_usuarios_v1_incr_revision_55000.sql` | SQL incremental para STAGING (3 `CREATE OR REPLACE FUNCTION`; precondición por md5 del código: se NIEGA si las funciones no son EXACTAMENTE las del Bloque 1 aplicado o si ya está corregido; postcondiciones: md5 nuevo, privilegios/propietario/configuración idénticos, 0 funciones con 40001). |
| `…_incr_revision_55000_rollback.sql` | Rollback incremental: restaura el código EXACTO original; se NIEGA si no está en la versión corregida. |
| `…_incr_revision_55000_checks.sql` | Checks de solo lectura (antes: `anterior_40001`; después: `corregido_55000`, `funciones_con_40001 = 0`; `otro` = no aplicar). El checks del Bloque 1 suma `revision_sqlstate`. |
| `…_incr_revision_55000_ensayo_reversible.sql` | Ensayo `BEGIN…ROLLBACK`: foto → fixtures sintéticos `qa4s_*` + línea base (40001) → aplica → pruebas (55000) → rollback → pruebas (40001) → compara funciones/privilegios/políticas/datos → `ENSAYO_INCR_OK`. |
| `…_incr_revision_55000_generar.py` / `…_generar_ensayo.sh` | Generadores (reproducibles) a partir del maestro. |
| `pending_review_usuarios_v1_SQLSTATE_REVISION_PROPUESTA.diff` | El diff aplicado al maestro y a sus pruebas. |
La precondición usa los md5 del código aplicado en STAGING; se verificó (sólo lectura) que coinciden exactamente con el "anterior" reconstruido: `estado_v1 8075a43d…`, `credencial_emitir_v1 bb856313…`, `credencial_confirmar_v1 64530135…`.

## Mapeo HTTP de admin-users (local, sin redesplegar)
- El conflicto de revisión se identifica SÓLO por su HINT (`REVISION` → 409, `CREDENCIAL_CAMBIO` → 409), con el SQLSTATE nuevo (55000) o el anterior (40001). Se quitó el atajo por SQLSTATE: un 55000/40001 SIN HINT conocido ya NO es un 409; cae en `ERROR_INTERNO` (500).
- Los demás HINT de la clase 55000 conservan su propio código: `ESTADO` 409, `RESERVA_VENCIDA` 410, `CREDENCIAL_VENCIDA` 410, `SESION_ANTERIOR`/`SESIONES_ANTERIORES`/`ENFRIAMIENTO` 409. Probado (puras y con SQL real).
- Nuevo tope de 20 s por llamada SQL (`index.ts`): si la base se demora, la función responde 504 `TIEMPO_AGOTADO` en vez de colgarse. Es una red de seguridad, no reemplaza la corrección del SQLSTATE.

## Pruebas locales
`incremental-qa.html` 11/11 (checks, ensayo reversible, 2 mutaciones, aplicación real con equivalencia exacta con el maestro corregido, re-aplicación rechazada, rollback exacto y re-aplicable, rollback fuera de lugar rechazado, función modificada a mano rechazada, sin Bloque 1 rechazado) · maestro: `ensayo-qa` 20/20, `sql-qa` 14/14 · `admin-users-qa` 45/45 · mutaciones 15/15.

## Procedimiento propuesto (con autorización)
1. Checks previos (`…_incr_…_checks.sql` y los del Bloque 1): estado `anterior_40001`. 2. Foto por hash. 3. Ensayo reversible → `ENSAYO_INCR_OK`. 4. Aplicar el incremental. 5. Checks posteriores: `corregido_55000`. 6. Repetir con `admin-users` (redespliegue autorizado aparte) las pruebas de revisión desactualizada y UNA carrera, midiendo tiempos (< 3 s, HTTP 409) y vigilando `pg_stat_activity` (sin bucles). 7. Confirmar integridad.
