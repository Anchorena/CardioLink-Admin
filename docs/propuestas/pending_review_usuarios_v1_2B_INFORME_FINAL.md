# Gestión de usuarios V1 · Bloque 2B · INFORME FINAL (STAGING `yslhwdlzdknhskawqrtv`, 2026-11-26)
Rama `feat/gestion-usuarios-v1`, sin commit/push/merge. Production, Humberto, `jwt_expiry`, `app.js`, interfaz, otras Edge Functions, las funciones centrales y multicentro: SIN tocar. Parte B de 0B: no aplicada. Bloque 3 (interfaz): no iniciado.

## 1. Estado definitivo en STAGING
| Componente | Estado |
|---|---|
| Concesión atómica (Bloque 2A) | aplicada; `ADMIN_USERS_USAR_LEASE=si` |
| Seguridad de sesiones · componente 1 (base: tabla de revocaciones, 3 disparadores, 4 funciones) | aplicado |
| Componente 2 (gancho `db-pre-request` de PostgREST) | activo, falla cerrada, rollback probado |
| Componente 3 (política RESTRICTIVA `cardiolink_token_vigente_v1_restrictiva` en `storage.objects`) | aplicado 11:08:51 (9 políticas; las 8 previas con el mismo hash) |
| `admin-users` | **v7** (core.mjs sha256 `a8753901…`, index.ts `4d66ca1b…`, función `a65ee1b5…`); las otras 7 Edge Functions sin cambio de versión ni hash |
| SQL adicional de la fase 6 | NINGUNO (la corrección vive sólo en `core.mjs`) |

## 2. Resultados PASS/FAIL
| # | Prueba | Resultado |
|---|---|---|
| 1 | S0: desfase de reloj Auth–base (20 ingresos) | PASS · 7–34 ms; margen +2 s mantenido |
| 2 | Ensayo reversible base de sesiones | PASS · `ENSAYO_SESIONES_OK` |
| 3 | Aplicación base + integridad | PASS · sólo +4 funciones/+1 tabla/+3 disparadores |
| 4 | Falla cerrada A/B/C (SQL real y HTTP) | PASS |
| 5 | Gancho PostgREST: H1–H3, refresh, restablecer, rollback | PASS · REST p95 +17 ms |
| 6 | Ensayo reversible Storage | PASS · 8/8 |
| 7 | Storage API: cuentas sin revocación idénticas a la línea base (médico, secretaria sin asociación, anon, dueño) | PASS |
| 8 | Storage API: desactivada / reactivada / refresh / reset / sesión nueva / URL nueva | PASS (el hueco previo se cerró) |
| 9 | Storage API: `session_id` presente en los claims evaluados | PASS (verificado en vivo) |
| 10 | Storage API: modificar, eliminar según permisos, billing-copies, portal | PASS (idénticos antes y después) |
| 11 | Storage con `service_role` por HTTP | NO PROBADO por HTTP (ver §4); por SQL PASS |
| 12 | Revocación final: QA local (RF 1–9, 79/79 total) y 3 mutaciones nuevas (27/27 total) | PASS |
| 13 | Revocación final en STAGING real (RF1 con ingresos concurrentes con la contraseña anterior; RF2 reactivar con contraseña nueva) | PASS |
| 14 | Limpieza e integridad final | PASS (§3) |

## 3. Integridad y pool
Foto de 24 claves igual a la previa a Storage salvo `politicas_n 60→61` y `politicas_md5` (la política nueva). Objetos de Storage: 52 documentos y 1 copia de facturación, 0 residuos `qa8s/`. 9 cuentas sintéticas de esta tanda (qa8s_*, qa9f_*) y las anteriores (qa6s_*, qa7h_*) eliminadas con roles, reservas y revocaciones; sin residuos. Auditoría conservada (437 → 569 eventos, sólo altas). Pool: 0 activas, 0 bloqueadas, 0 transacciones abiertas, 2 conexiones de `authenticator` (línea base 1).

## 4. Qué NO se probó o queda como límite
1. **URLs firmadas ya emitidas** (120 s, 300 s, 24 h del portal): siguen valiendo hasta vencer tras revocar la sesión (medido: 206). No son revocables; las nuevas sí se deniegan.
2. **Caché de borde de Supabase**: la MISMA lectura (misma URL y mismo token) ya atendida antes de la revocación puede repetirse (observado ≥ 20 min); cualquier otra URL, objeto, listado, firma, subida o eliminación se deniega. Es contenido que ese cliente ya había recibido.
3. **`service_role` contra Storage por HTTP**: no se probó (no se usa ni se obtiene la clave; el intento de usar la CLI de Storage fue denegado por el entorno). Cubierto por el ensayo SQL (E8) y por el hecho de que las Edge Functions no cambiaron.
4. **Fallos de Auth reales** (timeout, caída de la revocación final): no se pueden provocar en Auth real; se cubren con Auth simulado y SQL real (RF 3–6).
5. **`incorporar_cuenta` con cambio forzado**: no usa la revocación final (el SQL de incorporación no devuelve la revisión); queda cubierta por `active=false` y por la confirmación, que cierra las otras sesiones.
6. Cada restablecimiento deja ahora DOS eventos `credencial_emitida` (el del administrador y la "revocación final").

## 5. Pendientes antes de Production
RS14 (operaciones Auth tardías: evaluar impacto en credenciales y sesiones); Parte B de seguridad de tablas legacy; diferencias STAGING↔Production (funciones, políticas de Storage, buckets, extensiones, `supautils.policy_grants`, versión de Storage API); vigencia real de JWT en Production (STAGING 3600 s); URLs firmadas previamente emitidas; validación del flujo completo de cambio obligatorio de contraseña en Production; decisión sobre `incorporar_cuenta`.
