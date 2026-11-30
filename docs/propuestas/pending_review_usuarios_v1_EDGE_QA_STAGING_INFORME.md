# admin-users · QA real en STAGING · Informe (Bloque 2)

Proyecto `yslhwdlzdknhskawqrtv` (CardioLink Staging). Rama `feat/gestion-usuarios-v1`. Sin commit. Production sin tocar. No se aplicó SQL de objetos (sólo datos sintéticos `qa2r_*` y lecturas). No se modificó `ctx_rol_v1`, las 29 funciones, políticas, otras Edge Functions, `app.js`, interfaz, `jwt_expiry` ni Humberto.

## 1. Versión desplegada
`admin-users` **v2** en STAGING (v1 = despliegue inicial; v2 = redespliegue sin cambios de código durante el diagnóstico; mismo bundle sha `d0eca6ea…`). Código desplegado: `core.mjs` sha256 `5d9f798c0e599728a58e503f24fd232f3d128679b5fce9bd02111dd39afb8ecd`, `index.ts` sha256 `97301cbdb9b942177dbf1edbb0a6fa513f2841b365b893201476548295bc8c46`. Las otras 7 funciones conservan sus versiones. Modo de cambio de contraseña: `usuario` (PUT /user), confirmado por E5.
**El código local ya cambió (Bloque 2A) y NO está desplegado**: `core.mjs` `bb4fd578…`, `index.ts` `a983119a…` (alta simultánea, mapeo por HINT, tope de 20 s por llamada SQL).

## 2. Hallazgos que requieren decisión (reales)
1. **RESUELTO EN STAGING (Bloque 2A, ver §9) — antes BLOQUEANTE para Production — los conflictos de revisión (SQLSTATE 40001) provocan reintentos que degradan la API.** Un `cambiar_estado`/`restablecer_password` con revisión desactualizada, o el perdedor de una carrera, tardó entre 63 y 127 s y respondió 500 `ERROR_INTERNO` en vez de 409 `REVISION`. Mientras tanto, la capa de PostgREST siguió repitiendo la llamada SIN fin aparente (más de 25 minutos, hasta 11 conexiones del pool en un bucle de transacciones) hasta que se eliminaron las cuentas objetivo: saturó el pool y bloqueó otras lecturas (un `listar` del dueño no respondía) y hasta provocó deadlocks con la limpieza. Causa: el SQL usa `ERRCODE '40001'` (serialization_failure) para REVISION (4 lugares) y CREDENCIAL_CAMBIO (1), y algún componente de la plataforma trata 40001 como reintentable. No se pudo ver qué componente reintenta; la correlación es total: todos los errores de otro tipo (23505, 22023, 42501, 55000) respondieron en 1–2 s. **Corrección propuesta (no aplicada):** usar SQLSTATE `55000` con el mismo `HINT` (la Edge Function ya traduce por HINT). Validada en local: ensayo 20/20 y `admin-users-qa` 39/39. Diff: `pending_review_usuarios_v1_SQLSTATE_REVISION_PROPUESTA.diff`. Estado 2A: corrección incremental, rollback, checks y ensayo reversible preparados y probados en local (`pending_review_usuarios_v1_INCREMENTAL_REVISION_55000.md`); el maestro ya la incluye. Requiere autorización para aplicarla en STAGING; después repetir REVISION y UNA carrera midiendo tiempos.
2. **Alta duplicada simultánea (K1):** dos pedidos idénticos a la vez terminan AMBOS en error (502 `AUTH_NO_DISPONIBLE` y 409 `ESTADO`), sin cuenta, rol ni residuos (la reserva queda cancelada y la cuenta creada se compensó). Es seguro pero molesto (doble clic). Corregido en `core.mjs` local (Bloque 2A, sin desplegar): una solicitud repetida con reserva de menos de 60 s responde `ALTA_EN_CURSO` sin tocar Auth, y una repetida que falla ya no cancela la reserva de la original.
3. **Riesgo de sesiones confirmado** (sección 5).

## 3. Resultados funcionales y de seguridad (PASS/FAIL por operación)
| Operación / control | Resultado |
|---|---|
| Tubería real: sin JWT 401; JWT falso/firma alterada/clave publicable 401; GET 405; origen malo 403; preflight 204; esquema (acción inventada, `__proto__`, actor en el cuerpo, rol owner/admin, tipos, faltantes) 422; JSON inválido 422; > 4 KB 413; Content-Type 422; `Cache-Control: no-store` | PASS (20/20, fase B) |
| 1 Alta de médico sin secretaria (201, temporal una vez, pendiente, sin datos clínicos, cambio obligatorio, trabaja autónomo) | PASS |
| 2 Alta de secretaria sin médicos (cero profesionales autorizados) | PASS |
| 3 Alta duplicada secuencial (misma solicitud idempotente sin contraseña; mismo usuario 409; mismo profesional 409; secretaria con profesional 422; médico sin profesional 422) | PASS |
| 4 Incorporación de cuenta Auth preexistente (sin cambio forzado no toca contraseña ni sesiones; con cambio forzado cierra sesiones y emite temporal; idempotente; correo equivocado 422) | PASS |
| 5 Contraseña temporal (16 caracteres, una vez, no reutilizable) | PASS |
| 6 Cambio obligatorio (activa; la temporal deja de servir) | PASS |
| 7 Rechazo de temporal reutilizada (`same_password` real de Auth → 422 `PASSWORD_IGUAL_TEMPORAL`) y débil | PASS |
| 8–10 Activar / desactivar / reactivar (ban real; sin ingreso; asociaciones conservadas con la fila idéntica antes/durante/después) | PASS (el primer FAIL de C15 fue del comparador del harness, repetido con comparación correcta) |
| 11 Restablecer (cierra todas las sesiones, la vieja no ingresa, pendiente hasta el cambio) | PASS |
| 12 Contraseña propia (actual incorrecta 422, igual 422, cambio 200, otras sesiones cerradas, sesión actual conserva acceso) — cuenta secretaria | PASS |
| 12b Contraseña propia con rol médico/administrador/dueño | Cubierto en local (39/39); en STAGING sólo secretaria: cambiar la contraseña de cuentas sintéticas admin/owner no se ejecutó |
| 13 Cancelar alta (vigente 200; idempotente; confirmada 409; solicitud cancelada no se reutiliza) | PASS |
| 14 Asociar DESPUÉS de activar (RPC existente) | PASS |
| 15 Conservar asociaciones al desactivar | PASS |
| 16 Reintentos y fallos parciales | Reintentos PASS; fallos parciales intermedios sólo en local (no hay forma segura de inyectarlos en STAGING sin código de prueba) |
| Negativos D: médico, secretaria, cuenta sin rol, cuenta pendiente → 403 en las 5 acciones administrativas; cuenta desactivada 401; contraseña temporal vencida 410 y listada como "vencida"; dueño/administrador sintéticos como objetivo protegidos (desactivar, restablecer, incorporar, activar) y sin cambios; un administrador no se desactiva a sí mismo; un administrador sintético SÍ administra | PASS |
| Revisión desactualizada / simultáneas | **FALLA real: ver hallazgo 1** (409 esperado, llegó 500 tras 127 s) |
| Límite de intentos (por actor, en memoria): 5 respuestas 422 y luego 429 | PASS |

## 4. E1 a E11 (Auth real)
| ID | Resultado |
|---|---|
| E1 `refreshed_at` | `NULL` al crear la sesión; se completa (junto con `updated_at`) en la renovación. `jwt_expiry` de STAGING = 3600 s. |
| E2 `ban` | Rechaza ingreso nuevo (`user_banned`), la renovación del refresh token y `GET /user` (403). NO cierra las sesiones. PostgREST sigue aceptando el access token de la cuenta bloqueada (200); la barrera es el rol activo del SQL (rol efectivo nulo). La Edge Function lo rechaza (401). |
| E3 Desbloqueo | `ban_duration: 'none'` desbloquea; la sesión vieja vuelve a renovar (las sesiones sobreviven al ban). |
| E4 `signOut others` | 204; la otra sesión no renueva (`refresh_token_not_found`) y su token da 403 `session_not_found` en Auth; la sesión propia sigue viva. |
| E5 `same_password` | `PUT /user` con la misma contraseña → 422 `same_password`; contraseña débil → 422 `weak_password`; contraseña nueva válida → 200 sin reautenticación. |
| E6 Token de sesión cerrada vs PostgREST | **PostgREST ACEPTA el token** (rol efectivo `secretaria`/`admin`). |
| E7 Token de sesión activa al reset | El reset la cierra (`refresh_token_not_found`); su token sigue aceptado por PostgREST cuando la cuenta vuelve a estar activa. |
| E8 Actualización administrativa de contraseña | Cierra TODAS las sesiones. |
| E9 `createUser` con registro público deshabilitado | PASS: 22 cuentas creadas, todas con `app_metadata.cardiolink_solicitud` y correo confirmado. |
| E10 `getUser` con sesión revocada | 403 `session_not_found` (también la Edge Function da 401): getUser SÍ rechaza los tokens de sesiones revocadas, verificado. |
| E11 `email_exists`/`listUsers` | Sólo parcial: el camino de reintento tras `email_exists` no se disparó en la carrera K1 (el error fue otro). Cubierto en local. |
Distinción verificada: el **access token** (JWT) sólo lo vence el tiempo; el **refresh token** se corta cerrando la sesión; una **sesión revocada** deja de existir en `auth.sessions`; el estado **activa/inactiva** vive en SQL (`user_roles.active`).

## 5. Seguridad de sesiones (diagnóstico sin aplicar la propuesta)
Escenario: cuenta activa → sesiones cerradas (por logout o por reset) → cuenta activa otra vez → tokens anteriores aún no vencidos (hasta 3600 s).
| Vía | Token de sesión cerrada ANTES del reset | Token de sesión activa AL reset | Control |
|---|---|---|---|
| PostgREST (tablas, p. ej. padrón) | ACCEDE (200, filas) | ACCEDE | — |
| RPC (`ctx_rol_v1`, `profesionales_autorizados…`) | ACCEDE | ACCEDE | — |
| Storage autenticado (lista y lectura de 1 byte de un documento, con administrador sintético) | ACCEDE (200/206) tras cerrar la sesión y tras logout global | — | — |
| Auth `/user` | 403 | 403 | OK |
| Edge Functions (`admin-users`; `patient-communications` y `patient-document-delivery` usan el mismo `getUser`) | 401 | 401 | OK |
| URL firmada emitida antes del cierre | sigue válida hasta vencer (120 s en la app; 300 s en la prueba): comportamiento esperado, distinto del acceso autenticado | — | aceptable |
| Realtime | N/A: no hay tablas publicadas y la app no lo usa | — | — |
Desactivar→reactivar sin restablecer: el token y el refresh token anteriores vuelven a funcionar (la sesión no se cierra con el ban).

**Gancho pre-request:** `ALTER ROLE authenticator SET pgrst.db_pre_request` fue ACEPTADO por el usuario de la base del proyecto alojado en un ensayo con ROLLBACK (verificado que no persistió; el rol ya tiene otros ajustes propios de Supabase). Falta la prueba de efecto real, que exige activarlo (no autorizado). La documentación de PostgREST lo describe como la vía heredada.

### Propuesta definitiva de revocación (todas las vías)
1. **API de datos (PostgREST, RPC):** la propuesta existente (tabla de revocaciones + disparadores + función de control en `db-pre-request`). Protege los dos escenarios confirmados.
2. **Storage:** el gancho de PostgREST NO lo cubre. Las políticas de Storage dependen de `cardiolink_has_clinical_documents_access()`, `cardiolink_ctx_rol_v1()`, `cardiolink_can_delete_clinical_document()` y `cardiolink_copia_facturacion_puede_eliminar_v1()`: agregar a esas 4 funciones la misma comprobación (función auxiliar `cardiolink_usuarios_token_vigente_v1()`). Es una modificación de funciones centrales: requiere autorización y ensayo.
3. **Edge Functions:** ya protegidas por `getUser`.
4. **Endurecimiento opcional:** que la comprobación incluya "la sesión del token existe en `auth.sessions`", para cubrir también cierres de sesión comunes (logout) y no sólo restablecimientos y desactivaciones. Cambio de comportamiento para todos los usuarios; decisión aparte.
5. **Parte B (tablas legacy):** NO existen en STAGING (sólo en Production). Allí cualquier cuenta autenticada pasa por la política `true`: el gancho rechazaría tokens revocados, pero una cuenta sin rol seguiría accediendo; la Parte B es independiente y sigue siendo necesaria.
6. **Si el gancho no funciona al activarlo:** única alternativa completa es agregar la comprobación a las 29 funciones.

## 6. Estabilización de STAGING (tras el hallazgo 1)
- Los reintentos NO terminaban solos: 4 a 11 conexiones del pool de PostgREST permanecieron en un bucle de transacciones durante más de 25 minutos (todas las conexiones cambiaban de estado cada pocos milisegundos), atados a llamadas de las funciones `estado_v1`/`credencial_emitir_v1` sobre cuentas sintéticas. El bucle terminó en cuanto se eliminaron esas cuentas (la llamada pasó a un error no reintentable). Un intento de cortar las conexiones con `pg_terminate_backend` fue denegado por el entorno y NO se ejecutó.
- Dos intentos de limpieza en bloque fallaron con deadlock contra esos bucles; se limpió cuenta por cuenta (una transacción por cuenta, bloqueando `user_roles` primero, el mismo orden que las funciones).
- Recuperación: 0 llamadas activas del módulo; `listar` del dueño 200 en ~0,4 s con 3 cuentas; lecturas anónimas y de la Edge Function entre 0,1 y 1,2 s.

## 7. Integridad final, limpieza y auditoría
- Cuentas, roles, asociaciones y datos preexistentes: **idénticos** a la foto de inicio del Bloque 2 (pacientes 32, roles 3, asociaciones 2, configuración legacy, políticas 60, funciones 96 con sus privilegios, tablas, triggers, cuentas de Auth 3). Checks del Bloque 1: aplicado, 3 tablas con RLS, 23 funciones, `grants_ok`, `search_path` fijo, 2 triggers en `user_roles`; `revision_sqlstate = anterior_40001` (incremental no aplicado).
- Limpieza: 22 cuentas `qa2r_*` de Auth con sus roles, credenciales, reservas y asociaciones eliminadas; 0 residuos sintéticos.
- Diferencias esperadas respecto de la foto inicial: eventos de asociaciones 15 → 16 (el nuevo es de una asociación sintética; los 15 originales mantienen su hash); sesiones 3 → 4 y `auth_users_md5` (el dueño inició sesión en la página de QA; su `last_sign_in_at` y una sesión nueva). Ninguna cuenta real fue objetivo de operaciones del módulo.
- **Auditoría conservada: 257 eventos** (origen: servicio 175, usuario 52, sql 30), desde 15:34 hasta 16:26 UTC. Incluye 28 `rol_baja` generados por la propia limpieza. Por acción: activar 21, alta_cancelada 2, alta_confirmada 25, alta_reservada 27, auth_bloqueo 6, auth_compensacion 1, auth_desbloqueo 7, auth_password_cambiada 18, auth_password_emitida 4, auth_usuario_creado 26, cambio_rol 2, credencial_confirmada 17, credencial_emitida 31, cuenta_incorporada 3, desactivar 11, rol_alta 28, rol_baja 28.
- Datos de prueba por SQL (sólo filas sintéticas): fixtures de cuentas "preexistentes", administrador/dueño sintéticos (cambio de rol), temporal vencida y una reserva vigente; ningún objeto nuevo.

## 8. Correcciones del Bloque 2A (sólo locales; nada aplicado ni redesplegado)
| Tema | Cambio | Pruebas locales |
|---|---|---|
| Conflicto de revisión | SQL maestro con 55000 + HINT; incremental/rollback/checks/ensayo reversible | `incremental-qa` 11/11; `ensayo-qa` 20/20; `sql-qa` 14/14 |
| Mapeo HTTP | 409 sólo por HINT `REVISION`/`CREDENCIAL_CAMBIO`; 55000 desconocido = 500; cada HINT 55000 conserva su código; tope de 20 s por llamada SQL → 504 | unitarias + F32 con SQL real |
| Alta simultánea | `ALTA_EN_CURSO` (ventana 60 s), repetida que falla no cancela, recuperación con la misma solicitud, sin contraseñas previas, sin eliminar cuentas ajenas | F27–F31; `admin-users-qa` 45/45; mutaciones 15/15 |
| Sesiones | Propuesta definitiva: PostgREST/RPC (gancho) + Storage (política restrictiva) + Edge (ya `getUser`); URLs firmadas aparte | `sesiones-qa` 12/12 |

## 9. Bloque 2A aplicado en STAGING (QA dirigido)
**Fase 1 · SQL incremental (40001 → 55000):** estabilidad previa OK (0 consultas activas del módulo ni bloqueadas); checks previos `anterior_40001`; md5 de las 3 funciones = el esperado; ensayo reversible `BEGIN…ROLLBACK` → `ENSAYO_INCR_OK` y foto de 24 claves idéntica; aplicado definitivamente (exit 0). Verificado: de las 119 funciones públicas cambiaron EXACTAMENTE 3 (`estado_v1`, `credencial_emitir_v1`, `credencial_confirmar_v1`), con 3 + 1 + 1 = **5 líneas distintas, cada una sólo `40001 → 55000`**; privilegios, configuración, propietario y `SECURITY DEFINER` idénticos; datos, políticas, ACL y triggers idénticos. Checks posteriores: `corregido_55000`, 0 funciones con 40001, 23 funciones, `grants_ok`.
**Fase 2 · `admin-users` v3** (antes v2): `core.mjs` sha256 `bb4fd578c67118eefa6ffa405a53258b807c55f8416e70289d517f5389322c85`, `index.ts` sha256 `a983119a9630216bb3cd04ec55d1bf6fb463328243c21f7ee3ee3cc0d1ea80f8`, bundle sha `e1a18eb7…`. Las otras 7 funciones: misma versión y mismo sha (sin cambios).
**Fase 3 · resultados (todos PASS; cuentas sintéticas; vigilancia de `pg_stat_activity` tras CADA prueba: siempre 0 llamadas activas del módulo, 0 bloqueos, 0 llamadas en la muestra de 6 s):**
| Prueba | Resultado | Tiempo |
|---|---|---|
| R1 `cambiar_estado` con revisión desactualizada (un único conflicto) | 409 `REVISION`; cuenta intacta | **1,1 s** (antes 63–127 s y 500) |
| R2 `restablecer_password` con revisión desactualizada | 409 `REVISION`; contraseña intacta | 1,3 s |
| Sin revisión | 422 de esquema | 0,07 s |
| R5 `ESTADO` (clase 55000) | 409 `ESTADO` (conserva su propio HINT) | 1,1 s |
| Camino normal con revisión correcta | 200 | 1,4 s |
| B1 alta simultánea con el MISMO `solicitud_id` | un 201 + un 409 `ALTA_EN_CURSO` (sin contraseña); la contraseña informada es la vigente | 3,6 s |
| Reintento de esa solicitud tras el éxito | 200 `repetida` sin contraseña | 1,2 s |
| B2 mismo usuario, solicitudes distintas | un 201 + un 409 controlado (`ALTA_EN_CURSO`) | 2,3 s |
| B3 incorporación simultánea (misma solicitud) | un 200 + un 409 `USUARIO_EXISTE`; una sola incorporación | 0,8 s |
| B4 reset del administrador vs cambio de contraseña de la persona | cambio 200 activa; reset 409 `REVISION`; estado final coherente | 1,5 s |
| B5 desactivar vs restablecer, misma revisión | uno 200 y otro 409 `REVISION`; estado final = el del ganador | 1,3 s |
| B6 dos restablecimientos, misma revisión | uno 200 y otro 409 `REVISION`; la temporal del ganador es la vigente | 1,2 s |
| C `ALTA_EN_CURSO` con reserva joven (< 60 s) | 409 con `reintentar_en_s`, sin contraseña, sin tocar Auth | 0,6 s |
| C recuperación con reserva vieja (> 60 s) | 201 con contraseña vigente, sin duplicados | 1,7 s |
| T1 timeout: fila bloqueada ~45 s por una sesión de la base | 504 `TIEMPO_AGOTADO` | **8,9 s** |
**Timeout y ejecución tardía.** El 504 llegó a los 8,9 s, no a los 20 s: el rol `authenticator` ya tiene `lock_timeout = 8 s` y `statement_timeout = 8 s` (ajustes de la plataforma), así que la base corta la espera antes que el tope de 20 s de la función (que queda como segunda red). La operación NO se ejecutó después: con la fila ya liberada, la cuenta siguió activa, sin evento `desactivar` ni bloqueo en Auth. No se asume que un timeout HTTP cancele el SQL: se verificó que el SQL quedó cancelado por el propio timeout de la base. Consistencia final: sin cuentas duplicadas, sin altas confirmadas sin rol, sin compensaciones, sin pendientes con rol activo; la única reserva restante era la fixture joven.
**¿Una operación legítima puede superar los 60 s y confundirse con una reserva huérfana?** Medido: una alta tarda 1,7–3,6 s. Cota teórica actual: cada llamada SQL está acotada a 8 s (3 llamadas ≈ 24 s) pero las llamadas a Auth NO tienen tope en la función (sólo el límite de la plataforma, ~150 s). Si Auth se colgara, la original podría seguir viva pasados los 60 s; una repetida entraría a "recuperación", reemplazaría la contraseña de la cuenta creada y la original informaría una contraseña ya inválida (sin duplicar cuentas ni cancelar la reserva). **Mitigación propuesta (no aplicada, requiere autorización y redespliegue):** (1) tope de 15 s también en las llamadas a Auth (`AbortSignal`), de modo que ninguna ejecución supere ~85 s; (2) subir `ALTA_EN_CURSO_MS` de 60 s a 120 s. Costo: tras un fallo real hay que esperar hasta 2 minutos para reintentar con la misma solicitud (o usar una solicitud nueva tras `cancelar_alta`).
**Fase 4:** 9 cuentas sintéticas y 1 reserva eliminadas; 0 residuos. Integridad: idéntica a la foto previa a la QA salvo lo ya explicado (evento de asociaciones sintético, sesión del dueño, y `funciones_md5` por las 3 funciones del incremental). **Auditoría conservada: 340 eventos** (servicio 233, usuario 67, sql 40; 83 desde el aplicado). Pool: 0 llamadas activas, 0 bloqueos; lecturas anónimas y de la Edge Function entre 0,17 y 0,95 s.
**Bloqueantes reales restantes:** ninguno para el Bloque 2B por esta línea. Pendiente de decisión: la mitigación de los 60 s; la seguridad de sesiones (SQL de sesiones y Storage, no aplicado); el resto del plan 2A (R3 `CREDENCIAL_CAMBIO` real no reproducible sin una carrera exacta; se cubrió en local y en el ensayo SQL).
