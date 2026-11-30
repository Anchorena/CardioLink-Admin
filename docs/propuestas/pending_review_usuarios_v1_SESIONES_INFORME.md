# Gestión de usuarios V1 · Seguridad de sesiones · Propuesta DEFINITIVA para el Bloque 2B (requiere autorización; NADA aplicado)

Estado: PROPUESTA con evidencia real de STAGING y QA local 23/23 (PostgreSQL real vía PGlite, incluye 8 mutaciones). No se aplicó SQL de sesiones, no se activó el gancho, no se tocó Storage, no se modificó `ctx_rol_v1` ni ninguna de las 29 funciones centrales o políticas existentes, no se tocó `jwt_expiry` (STAGING: 3600 s) y el módulo nunca escribe `auth.sessions`.

## 1. Evidencia (QA real en STAGING, cuentas sintéticas)
Escenario: cuenta activa → sesiones cerradas (logout, logout global o restablecimiento) → cuenta activa de nuevo → tokens anteriores, aún no vencidos (hasta 3600 s).
| Vía | Token de sesión cerrada | Veredicto |
|---|---|---|
| PostgREST (tablas, p. ej. padrón) | ACCEDE (200, filas) | RIESGO |
| RPC (`cardiolink_ctx_rol_v1`, `profesionales_autorizados_secretaria_v1`) | ACCEDE | RIESGO |
| Storage autenticado (listar y leer) | ACCEDE (200/206) | RIESGO |
| Auth `GET /user` (y por lo tanto las Edge Functions que validan con `auth.getUser`) | 403 `session_not_found` | protegido |
| Realtime | no se usa en el módulo | sin impacto propio |
Causa: PostgREST y Storage validan sólo la firma y el vencimiento del JWT; no consultan `auth.sessions`.

## 2. Diseño definitivo (6 requisitos)
Regla única: un token vale si **su sesión existe, es de esa cuenta, no venció y fue CREADA en o después de `tokens_desde`**. Se compara la **creación de la sesión**, no el `iat` del token: una sesión anterior que renueva su token obtiene `iat` nuevo (hasta 1 h adelante) pero conserva su `created_at`, así que la renovación no evita el control. Un ingreso legítimo posterior crea una sesión nueva y trabaja de inmediato, sin esperar horas.

1. **Tabla protegida** `cardiolink_usuarios_revocaciones_v1(user_id, tokens_desde, motivo, actualizado_en)`: RLS activado, sin acceso para anon/authenticated, `service_role` sólo SELECT, escritura únicamente por funciones SECURITY DEFINER del módulo. Sin FK a `auth.sessions`; FK a `auth.users` con `ON DELETE CASCADE`.
2. **Registro de revocación**: disparadores sobre (a) nueva emisión de credencial (restablecimiento), (b) credencial insertada para una cuenta que **ya había ingresado** (incorporación con cambio forzado), (c) `active` verdadero → falso en `cardiolink_user_roles` (por el módulo o por SQL manual). Cuentas nuevas (sin ingresos) NO se revocan: su primera sesión debe valer. `tokens_desde = date_trunc('second', now()) + 2 s` y nunca retrocede (`greatest`). El margen de 2 s cubre la precisión de `created_at` y el desfase entre el reloj de Auth y el de la base; su valor real se mide en STAGING (paso S0 del plan 2B).
3. **Control de PostgREST y RPC** con `db-pre-request` (`ALTER ROLE authenticator SET pgrst.db_pre_request`): la función `guard_token_v1()` rechaza con HTTP 401 (`PT401`, hint `TOKEN_REVOCADO`). **Falla CERRADA para usuarios finales** (rol `authenticated`). Se distinguen tres situaciones: **A.** cuenta legítima sin revocaciones (y los roles `anon`/`service_role`, que este control no gobierna): permitido, sin otra consulta que una lectura por clave primaria; **B.** token revocado o sesión inválida (cerrada, inexistente, vencida, de otra cuenta, anterior a la revocación, sin `session_id`): denegado; **C.** error interno, NULL inesperado (p. ej. `created_at` nulo), claims ilegibles o ausentes con rol `authenticated`, `sub` inválido o imposibilidad de consultar la revocación: **denegado**, nunca habilita datos clínicos. Costo asumido: si el propio control se rompe, los usuarios autenticados reciben 401 hasta retirar el gancho (rollback instantáneo, sin tocar datos); por eso el plan 2B activa el gancho primero con una prueba de humo y criterios de aborto. Prueba local: S3 (A/C), S3b (error interno y NULL) y dos mutaciones que lo vuelven a abrir.
4. **Política RESTRICTIVA sobre `storage.objects`** (`FOR ALL TO authenticated USING/WITH CHECK token_vigente_v1()`). Al ser restrictiva se combina con AND con las políticas permisivas existentes, de modo que las restricciones clínicas se conservan (prueba S12). Cubre lectura, listado, escritura, actualización, borrado, descarga y la **generación de nuevas URL firmadas** (se firman con SELECT del llamador).
5. **Edge Functions**: las tres que reciben el JWT del usuario ya validan con `auth.getUser`, que devuelve 403 para sesiones cerradas. El portal público usa Edge Functions con `service_role` y no se ve afectado.
6. **Rollback independiente por componente**: (1) `_sesiones_PROPUESTA_rollback.sql` se NIEGA mientras el gancho o la política de Storage sigan activos y pide confirmación explícita si hay filas; (2) `_gancho_rollback.sql` (RESET + NOTIFY, efecto inmediato); (3) `_storage_rollback.sql`. Cada uno se prueba por separado (S13).

## 3. Verificaciones solicitadas
| Punto | Resultado local |
|---|---|
| Comparación segura iat/revocación, precisión y desfase | No se usa `iat`. `created_at ≥ tokens_desde` con margen de 2 s redondeado al segundo; sesiones de 1 s antes se rechazan, en/después valen (S4). Desfase real: S0 en STAGING |
| Renovación de sesión anterior | `iat` +0, +60 y +3600 s con sesión anterior: rechazado (S5) |
| Token de sesión cerrada no recupera acceso | Rechazado tras restablecer y con la cuenta activa de nuevo (S6, S9). Resultado NULL se trata como rechazo (mutación detectada) |
| Usuario legítimo vuelve a trabajar sin esperar | Nueva sesión posterior al margen vale de inmediato (S5, S9) |
| Cuenta desactivada no puede usar un flujo de reactivación no autorizado | Reactivar sigue exigiendo administrador por la función del módulo; reactivar NO mueve la fecha (S7). Un token anterior no sirve para reactivarse a sí mismo: el gancho lo rechaza antes |
| Pre-request no interfiere con service_role, portal ni funciones legítimas | S3, S14 |
| Storage conserva restricciones clínicas | S12 |
| Lectura, escritura, descarga, listado, URL firmadas nuevas | S11 |
| Las 29 funciones centrales | Sin cambios (hash idéntico, S1) |

## 4. URLs firmadas ya emitidas (no revocables)
Una URL firmada es una capacidad: quien la tiene accede hasta que vence, sin consultar la sesión. La política NO puede revocarlas. Vencimientos vigentes en el sistema: 120 s (vista previa), 300 s (descarga) y 24 h (documentos enviados al paciente por el portal; es un enlace pensado para terceros). Con la propuesta, tras revocar una cuenta no se pueden generar URL nuevas con el token anterior; las ya emitidas expiran solas. Decisión pendiente (no bloqueante): acortar el enlace de 24 h o regenerarlo en cada visita desde el portal.

## 5. Impacto de la Parte B de la corrección 0B
La Parte B (sólo Production) endurece la lectura del padrón con el rol activo; es independiente de sesiones. El gancho agrega la consulta de revocación antes de esas políticas, sin cambiar su resultado. No hay conflicto de orden: aplicar sesiones antes o después de la Parte B es equivalente.

## 6. Qué NO resuelve (honesto)
- Un token de una sesión **activa** de una cuenta que nunca fue revocada sigue valiendo hasta 1 h: es el comportamiento normal de JWT y no se modifica `jwt_expiry`.
- URL firmadas ya emitidas (punto 4).
- Logout voluntario (o cierre de sesión por otro medio) de una cuenta **nunca revocada**: no es un evento del módulo, el token sigue valiendo hasta su vencimiento (≤ 1 h). Sólo las cuentas con una fila de revocación (desactivadas, restablecidas o incorporadas con cambio forzado tras haber ingresado) exigen sesión viva y posterior a `tokens_desde`.
- Si Auth tarda más que el margen en registrar la sesión nueva, un ingreso inmediatamente posterior al restablecimiento puede ser rechazado una vez: se reintenta ingresando de nuevo (la medición S0 define si 2 s alcanzan).

## 7. Archivos
`pending_review_usuarios_v1_sesiones_PROPUESTA.sql`, `…_rollback.sql`, `…_gancho_rollback.sql`, `…_activar.sql`, `…_storage.sql`, `…_storage_rollback.sql`, ensayo y checks en `…_sesiones_PROPUESTA_ensayo_reversible.sql` / `…_checks.sql`; pruebas en `tests/qa-usuarios-v1/sesiones-qa.html`; plan en `pending_review_usuarios_v1_2B_PLAN_QA_Y_ORDEN.md`.

## Estado en STAGING (2026-11-26)
Componente 1 (base) y componente 2 (gancho db-pre-request) APLICADOS en STAGING con QA real aprobado (PostgREST y RPC: ver `pending_review_usuarios_v1_2B_PLAN_QA_Y_ORDEN.md` §7). Componente 3 (Storage): vía soportada confirmada (`supautils.policy_grants` autoriza a `postgres` sobre `storage.objects`) y ensayo reversible `ENSAYO_STORAGE_OK`; NO aplicado. S0: desfase de reloj Auth–base < ~35 ms; el margen de +2 s se mantiene. Fallo cerrado comprobado por HTTP. Production: sin tocar.
