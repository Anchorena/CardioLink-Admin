# Gestión de usuarios V1 · Bloque 2B · Orden de aplicación, plan de activación y QA real (PROPUESTA; nada ejecutado)

Cada paso con efecto en STAGING requiere autorización expresa. Nunca Production. Cuentas sintéticas `qa*`; Humberto, `jwt_expiry` (3600 s), `app.js`, interfaz y multicentro no se tocan.

## 1. Orden de aplicación y despliegue (dos vías independientes)
### Vía A · Mitigación de reservas (admin-users v4 + concesión atómica)
La mitigación tiene dos modos. El código v4 funciona con ambos estados del SQL; **sólo el interruptor `ADMIN_USERS_USAR_LEASE=si` exige que el SQL ya esté aplicado**.
| # | Paso | Reversible por |
|---|---|---|
| A0 | Checks de sólo lectura: `…_incr_alta_intento_checks.sql` → `estado='sin_concesion'`; contar reservas en estado `reservada` | — |
| A1 | Ensayo reversible `…_incr_alta_intento_ensayo_reversible.sql` → error final `ENSAYO_CONCESION_OK` y checks idénticos | automático (EXCEPTION) |
| A2 | Aplicar `…_incr_alta_intento.sql` (2 columnas nullable + 2 funciones, sólo service_role). Checks → `con_concesion`, `funciones_modulo` +2 | `…_incr_alta_intento_rollback.sql` (antes: interruptor en `no`) |
| A3 | Desplegar SÓLO `admin-users` v4 con el interruptor en `no` (por defecto). Comprobar `/health` y una operación de lectura | redeploy de v3 |
| A4 | Activar `ADMIN_USERS_USAR_LEASE=si` (secreto de la función) | quitar el secreto |
| A5 | QA dirigido de la mitigación (sección 2), sin repetir la QA 2A | — |
Si se prefiere no aplicar SQL todavía: A3 solamente (modo ventana por edad). Riesgo residual documentado: dos recuperaciones simultáneas posteriores a la ventana pueden proceder las dos y la última contraseña prevalece; el SQL de A2 lo cierra. **Retiro**: primero apagar el interruptor (A4 inverso), después el rollback SQL; en el orden inverso la recuperación de altas fallaría por falta de la función.

### Vía B · Seguridad de sesiones (componentes con autorización individual)
| # | Componente | Efecto | Rollback |
|---|---|---|---|
| B0 | Pre-checks y línea base (sección 3) + medición S0 de desfase de reloj | ninguno | — |
| B1 | Ensayo `…_sesiones_PROPUESTA_ensayo_reversible.sql` → `ENSAYO_SESIONES_OK` | ninguno | automático |
| B2 | Componente 1 (tabla, disparadores, funciones). **No cambia ninguna decisión de acceso**: sin gancho ni política no se consulta | ninguno visible | `…_rollback.sql` |
| B3 | Gancho `db-pre-request` (`…_activar.sql`): protege PostgREST y RPC | rechaza tokens de cuentas revocadas | `…_gancho_rollback.sql` (instantáneo) |
| B4 | Política restrictiva de Storage (`…_storage.sql`) | protege Storage | `…_storage_rollback.sql` |
| B5 | QA real completa (sección 4) | — | — |
Orden obligatorio: B2 → B3 → B4. Retiro en orden inverso: B4 → B3 → B2 (el rollback de B2 se niega si B3 o B4 siguen activos).

## 2. QA dirigido de la mitigación (A5)
1. Auth normal: alta, repetición (200 sin contraseña), contraseña vigente, una sola cuenta.
2. Alta con Auth lento (demora real simulada con una reserva envejecida a mano): 504 `AUTH_TIEMPO_AGOTADO` sin contraseña, reserva intacta.
3. Recuperación tras la ventana (reserva envejecida a 3 min): una sola cuenta, contraseña informada vigente.
4. Dos recuperaciones simultáneas: exactamente un 201 y un 409 `ALTA_EN_CURSO`; sin cuentas duplicadas.
5. Reintento después de un alta exitosa: 200 `sin_password`; la contraseña original sigue vigente.
6. Sin sobrescritura: tras una recuperación completa, una segunda solicitud no cambia la contraseña.
7. Verificar que ninguna respuesta ni log contiene contraseñas; limpieza por cuenta sintética (user_roles primero).
8. Vigilancia del pool (`pg_stat_activity`) durante todo el bloque; abortar si crece más de 3 conexiones sobre la línea base.

## 3. Pre-checks de sesiones (sólo lectura)
`…_sesiones_PROPUESTA_checks.sql` (una fila) antes y después de cada componente: `base`, `tabla_rls`, `disparadores`, `privilegios_ok`, `gancho`, `storage`, `storage_permisivas`, `revocaciones`, hashes de funciones centrales y políticas públicas, `cuentas_auth`, `sesiones_auth`.
Además, **B0 verifica que se puede ejecutar el componente 3**: `select tableowner from pg_tables where schemaname='storage' and tablename='objects'` y si el rol de la consola puede `CREATE POLICY` (pertenencia al propietario). Si no puede, la política se aplica con el rol propietario o se descarta esta vía antes de autorizar B4 (ver bloqueos).

### S0 · Medición de desfase de reloj (antes de fijar el margen de 2 s)
Con una cuenta sintética, 20 ingresos espaciados 3 s: para cada uno registrar `sesion.created_at` (SQL), el `now()` de la base justo antes y justo después de la llamada, y el `iat` del token. Resultados: `delta = created_at − now_base`. Criterio: máximo |delta| < 1 s y created_at ≤ now_base_después. Si el máximo supera 1 s se aumenta el margen (la función `revocar_v1` es un solo literal) antes de continuar. También medir el tiempo entre `signOut`/restablecimiento y la desaparición de la fila de la sesión.

## 4. QA real de sesiones (tras B2+B3+B4, cuentas sintéticas)
Cada caso en PostgREST (tabla padrón), RPC (`cardiolink_ctx_rol_v1`), Storage (listar, leer, escribir, borrar, crear URL firmada) y Edge Function (`admin-users` lectura):
| Caso | Esperado |
|---|---|
| T1 token de sesión ACTIVA de cuenta sin revocación | todo permitido (sin cambios) |
| T2 desactivar con sesiones abiertas | tokens anteriores: 401 `TOKEN_REVOCADO` en PostgREST/RPC; Storage 0 filas/denegado; Edge 403 |
| T3 sesión cerrada (logout) de cuenta ya revocada | rechazado aunque la cuenta esté activa otra vez |
| T4 restablecer contraseña | tokens anteriores rechazados; nuevo ingreso con la temporal permitido sin esperar |
| T5 reactivar | tokens anteriores siguen rechazados; ingreso nuevo funciona de inmediato |
| T6 renovar el token de una sesión anterior (`refresh`) | sigue rechazado (la sesión conserva su creación) |
| T7 cuenta desactivada intenta reactivarse con token viejo o cambiar su contraseña | rechazado (401/403); sólo un administrador reactiva |
| T8 cuenta nueva (primer ingreso) y cuenta incorporada sin cambio forzado | primera sesión vale; sin fila de revocación |
| T9 service_role, anon y portal público (consulta de turnos/documentos por Edge Functions) | sin cambios |
| T10 rendimiento: 50 llamadas PostgREST antes/después del gancho, p50/p95; pool con `pg_stat_activity` | p95 < +30 ms, ningún error, pool ≤ línea base + 3 |
| T11 rollback del gancho y de Storage | efecto inmediato; checks vuelven al estado previo |
Criterios de aborto: cualquier 401 en una cuenta sin revocación, cualquier error 5xx nuevo, p95 sobre el límite, fila inesperada en la tabla, checks de funciones/políticas distintos de la línea base. Ante un aborto: B4 → B3 rollback y reportar.

## 5. Impacto sobre módulos existentes
| Módulo | Impacto |
|---|---|
| Login/sesión de la app | Ninguno en el flujo normal. Cuentas revocadas: el token anterior da 401 y la app vuelve a la pantalla de ingreso (sin cambios de interfaz) |
| Pacientes, HC, Caja, Finanzas, permisos | Ninguno: sólo se agrega un control previo para el rol `authenticated` que devuelve "vigente" sin fila de revocación |
| Storage (documentos, copias de facturación) | Política restrictiva con AND: conserva las restricciones existentes; sólo agrega la vigencia del token |
| Portal público y Edge Functions con service_role | Ninguno |
| Edge Functions con JWT de usuario | Ninguno (ya validan con `getUser`) |
| Sincronización | Ninguno; un 401 por token revocado es un fallo de autenticación como cualquier otro |
| PWA / caché | Ninguno |
| Parte B de 0B (Production) | Independiente |
| `jwt_expiry` | Sin cambios |

## 6. Bloqueos reales
1. **Storage — RESUELTO (investigado y ensayado en STAGING, sin aplicar)**: `storage.objects` pertenece a `supabase_storage_admin` y `postgres` no es miembro de ese rol, pero la plataforma (extensión `supautils`, parámetro `supautils.policy_grants`) autoriza expresamente a `postgres` a crear/modificar/borrar POLÍTICAS sobre `storage.objects`. Es la vía soportada que ya usan las 8 políticas `cardiolink_*` existentes: están definidas en SQL del propio repositorio (`supabase/migrations/20261007100000…`, `…110000…`, `…130000…` y `pending_review_documentos_seguridad_4c1.sql`, que hace `DROP POLICY`/`CREATE POLICY … ON storage.objects`). No hace falta cambiar propietarios, privilegios de `postgres`, roles internos ni funciones centrales. Procedimiento exacto en §7.2. `anon` conserva privilegios SELECT/INSERT sobre la tabla (los gobierna RLS; fuera de alcance).
2. **Desfase de reloj** desconocido hasta S0.
3. **URL firmadas ya emitidas** (120 s, 300 s, 24 h del portal) no son revocables.
4. **Logout voluntario de una cuenta nunca revocada**: el token sigue válido hasta 1 h porque no es un evento del módulo (comportamiento JWT habitual; documentado).
5. La concesión atómica y la sesión necesitan autorización individual; no hay bloqueo técnico pendiente en el código local.

## 7. Resultados en STAGING (2026-11-26) · fases 1 a 4 del Bloque 2B
Estado final: componente base APLICADO; gancho db-pre-request ACTIVO; política de Storage NO aplicada (sólo ensayada y revertida). Nada en Production.

### 7.1 Fases 1-3
| Paso | Resultado |
|---|---|
| S0 (20 ingresos sintéticos, sondeo cada 20 ms de `auth.sessions`) | 20/20 muestras; `vista − created_at` mín 7 ms, p50 14, p95 24, máx 34 ms → `MARGEN_SUFICIENTE`. El reloj de Auth no adelanta ni atrasa a la base de forma apreciable (el desfase es < ~35 ms, incluido el retardo del sondeo). |
| Margen elegido | **+2 s sin cambios** (`tokens_desde = segundo entero actual + 2 s`, es decir 1 a 2 s por delante de "ahora"). Cubre ≥ 28 veces el desfase medido. Una sesión nueva creada en esa franja de 1-2 s se rechaza hasta el próximo ingreso (nunca horas): en la prueba H3 un ingreso 690 ms después de la respuesta del restablecimiento ya fue aceptado y uno a los 3,5 s también. |
| Ensayo reversible del componente base | `ENSAYO_SESIONES_OK` (11 pruebas + rollback + foto idéntica en 24 claves). También se comprobó que `ALTER ROLE authenticator SET pgrst.db_pre_request` está permitido (dentro de una transacción revertida). |
| Aplicación del componente base | 4 funciones nuevas (SECURITY DEFINER, `search_path` fijo, ACL mínimas), 1 tabla (RLS, sin acceso para clientes), 3 disparadores. Las 121 funciones previas, las 60 políticas, los datos y Auth: idénticos. Hash de las funciones centrales y de las políticas públicas sin cambios. |
| Falla cerrada real (transacción revertida sobre las funciones aplicadas) | A: sin revocación, anon y service_role → permitido. B: sesión anterior, sin `session_id`, sesión de otra cuenta → denegado (PT401). C: sin claims, claims no JSON o no objeto, `sub` inválido o ausente, y control inaccesible (tabla renombrada) → denegado para `authenticated`; service_role sigue. |
| Gancho (activación) | 10:50:50 con rollback preparado. Pool sin cambios (0 activas, 0 bloqueadas). |
| H1 (cuenta legítima, anon, portal, dueño) | Todo igual que la línea base (200/200; anon 401/401; portal 403). Rendimiento (50 pedidos REST + 50 RPC): REST p95 217 → 234 ms (+17), RPC p95 209 → 205 ms; 0 errores. Criterio < +30 ms: cumplido. |
| H2 desactivar → reactivar (cuenta con 2 sesiones) | Desactivada: ambos tokens 401 `PT401/TOKEN_REVOCADO` en PostgREST y RPC. Reactivada: los tokens anteriores siguen rechazados. `refresh` de la sesión anterior: 200 en Auth pero el token renovado 401/401 (se compara la creación de la sesión). Ingreso nuevo: 200/200 de inmediato. |
| H3 restablecer contraseña | Token de la sesión cerrada ANTES del reset y el de la sesión activa AL reset: 401/401. Ingreso con la temporal 3,5 s después: 200/200; cambio obligatorio → cuenta activa; sesión nueva 200/200; tokens anteriores siguen 401. |
| Error interno del control por HTTP (tabla de revocaciones renombrada ~4 s) | Con el gancho activo, `authenticated` (dueño y cuenta legítima) → 401 `TOKEN_REVOCADO`; anon y portal sin cambios; al restaurar el nombre, 200 de inmediato. Es el costo asumido de la falla cerrada. |
| Rollback del gancho (probado) | Retirado 10:52:48 → un token revocado volvió a acceder (efecto inmediato, comprobado) → reactivado 10:53:06 → 401 de nuevo. |
| Limpieza | 6 cuentas sintéticas (qa6s_, qa7h_) eliminadas con sus reservas/roles/revocaciones (cascada). Auditoría conservada (385 → 437 eventos, sólo altas). Foto final = foto posterior a la aplicación. Pool: 0 activas, 0 bloqueadas, 2 conexiones de `authenticator` (línea base 1). |

Hallazgo de orden (no es un defecto nuevo): el restablecimiento emite la credencial (la base registra la revocación) y DESPUÉS actualiza la contraseña en Auth. Un ingreso con la contraseña ANTERIOR entre ambos pasos queda rechazado sólo si ocurre dentro de ~1-2 s de la revocación; si la actualización en Auth tardara más (tope de 15 s) una sesión así podría valer. Mejora opcional y pequeña (otra autorización, toca `core.mjs`): repetir `revocar` justo después de actualizar la contraseña en Auth. Hoy se acepta y se documenta.

### 7.2 Storage — procedimiento exacto (SIN APLICAR; espera autorización específica)
Vía soportada: SQL ejecutado como `postgres` (consola SQL / `supabase db query`), amparado por `supautils.policy_grants`. No cambia propietarios, ni privilegios de `postgres`, ni roles internos, ni funciones centrales.
1. Pre-checks de sólo lectura: `…_sesiones_PROPUESTA_checks.sql` (`base=true`, `storage=false`) y la foto de políticas de `storage.objects` (8 políticas, hash `88fd6b56…`).
2. Ensayo: `…_sesiones_PROPUESTA_storage_ensayo_reversible.sql` (envuelto en `BEGIN; … ROLLBACK;`). **Ya ejecutado en STAGING**: `ENSAYO_STORAGE_OK` (8 pruebas: la política queda creada sólo para `authenticated`; agrega exactamente 1 política; cuenta sin revocación ve los mismos objetos con y sin `session_id`; cuenta revocada con la sesión anterior, con sesión inexistente o sin `session_id` ve 0 objetos; una sesión creada después de la revocación ve todo de inmediato; `service_role` sin cambios; el rollback deja políticas, objetos, cuentas y sesiones idénticos). Las políticas quedaron en 8 con el mismo hash.
3. Aplicar: `…_sesiones_PROPUESTA_storage.sql` (una política RESTRICTIVE `FOR ALL TO authenticated`, aditiva: se combina con AND con las 8 existentes). Rollback inmediato: `…_storage_rollback.sql` (un `DROP POLICY`).
4. QA real posterior (cuentas sintéticas con documento de prueba; NO documentos reales): token vigente lista/lee/escribe; token revocado → 0 objetos / denegado; sesión cerrada tras revocación → denegado; URL firmada emitida antes de la revocación sigue valiendo hasta vencer (límite documentado); portal y Edge Functions con service_role sin cambios; rendimiento de la lista. A verificar en vivo: que la Storage API entrega `session_id` en los claims con que evalúa las políticas (el ensayo SQL lo simula).
Si el paso 4 falla: `…_storage_rollback.sql`. No se requiere modificar funciones centrales; el diff alternativo (agregar `AND token_vigente_v1()` a 4 funciones) queda descartado salvo que esta vía fallara en vivo.

### 7.3 Riesgo residual de Auth (RS14, sin cambios)
El hallazgo RS14 sigue documentado en `…_EDGE_OPERACIONES.md` §10. Aceptado provisionalmente sólo para STAGING; antes de Production hay que evaluar el efecto de operaciones Auth tardías sobre credenciales y sesiones, incluido el orden del restablecimiento descrito en §7.1.

## 8. Fase 5 · Storage en STAGING (2026-11-26): política restrictiva APLICADA y QA real por Storage API
Aplicada a las 11:08:51 con el procedimiento de §7.2 (SQL como `postgres`, vía `supautils.policy_grants`). Antes: 8 políticas; después: 9 (las 8 con el MISMO hash, propietario `supabase_storage_admin` sin cambios, RLS activo). Funciones centrales, políticas públicas, datos y Auth: idénticos; pool sin cambios. Rollback inmediato: `…_storage_rollback.sql`.
**QA real (cuentas qa8s_* y objetos PDF sintéticos; ningún objeto real leído):**
| Prueba | Resultado |
|---|---|
| Línea base previa: médico ve y lee lo suyo; secretaria sin asociación NO ve lo del médico; anon nada; dueño ve todo; modificar (PUT) denegado para todos (no hay política UPDATE); billing-copies lista 200 vacía | registrada ANTES de aplicar |
| Hueco previo (sin política): token de una cuenta desactivada y reactivada vuelve a listar, leer y firmar | CONFIRMADO antes (lista n=1, leer ok, firmar ok) |
| Cuentas SIN revocación (médico, secretaria sin asociación, anon, dueño; token anterior y sesión nueva) | resultados IDÉNTICOS a la línea base: la política no amplía ni reduce permisos |
| Eliminación según permisos (médico borra lo suyo; secretaria no puede) | idéntica antes y después |
| Desactivada: token anterior | lista 0, leer/firmar/modificar denegados |
| Reactivada: tokens anteriores (2 sesiones) | lista 0, leer, firmar, SUBIR (400) y ELIMINAR (el objeto sigue) denegados: **el hueco se cerró** |
| Renovar la sesión anterior (refresh) | token nuevo sin acceso (la sesión conserva su creación) |
| Ingreso nuevo tras reactivar | lista, lee y firma de inmediato; el token trae `session_id` |
| Restablecer contraseña (sesión cerrada antes y sesión activa al reset), con la cuenta ya activa | ambos tokens sin acceso; sesión nueva con acceso de inmediato |
| URL firmada NUEVA con token revocado | 400 (denegada) |
| Portal y funciones públicas (document-verify, portal-gateway) | mismos estados que antes (403 / 400) |
| `session_id` en los claims | VERIFICADO en vivo: sólo la evaluación con `session_id` explica que una cuenta ACTIVA con sesión anterior sea denegada |
| `service_role` | por SQL (ensayo E8: ve todo) y por las Edge Functions sin cambios; NO se probó Storage con la clave de servicio por HTTP (no se usa ni se obtiene en este QA) |
**Documentados aparte (no son fallos de la política):**
1. **URLs firmadas previamente emitidas** (120 s, 300 s, 24 h del portal): siguen valiendo hasta vencer aunque la sesión se revoque (medido: GET 206 tras la revocación). Las NUEVAS se deniegan.
2. **Lectura idéntica ya realizada**: la MISMA petición (misma URL y mismo token) que ya había sido atendida antes de la revocación puede repetirse porque la responde la caché de borde de Supabase sin llegar a evaluar la política; cualquier otra URL, recurso o variación (parámetro distinto, otro objeto, listar, firmar, subir, eliminar) se deniega. Es contenido que ese cliente ya había recibido. Medición de la duración: ver §9 (sondeo con el mismo token).

## 9. Fase 6 · revocación final del restablecimiento (2026-11-26)
Corrección sólo en `core.mjs` (sección 11 de `…_EDGE_OPERACIONES.md`); QA local RF 1-9 (suite 79/79) y 27/27 mutaciones; `admin-users` v7 redesplegada (única función cambiada). QA real en STAGING: RF1 (restablecer con ingresos concurrentes con la contraseña anterior: 2 lograron entrar, todos rechazados tras el reset; la anterior ya no ingresa; cambio obligatorio → activa; previas siguen rechazadas) y RF2 (reactivar con contraseña nueva) PASS; auditoría: 3 emisiones por cuenta (alta, restablecimiento, revocación final) y `tokens_desde` posterior a la emisión. Duración observada de la caché de borde con el mismo token: ≥ 20 min (sondeo cada 2 min; el token vencía a los 60 min).
Informe final del bloque: `pending_review_usuarios_v1_2B_INFORME_FINAL.md`.
