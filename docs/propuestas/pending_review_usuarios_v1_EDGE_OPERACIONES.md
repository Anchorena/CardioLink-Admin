# Edge Function `admin-users` · Operaciones, contrato de respuestas y recuperación (Gestión de usuarios V1 · Bloque 2)

Estado: **código local, NO desplegado.** Complementa y actualiza `pending_review_usuarios_v1_CONTRATO_EDGE.md` (donde difieren, manda este documento: el cambio obligatorio usa la emisión y la sesión; reactivar puede ir con contraseña nueva).
Archivos: `supabase/functions/admin-users/{core.mjs,index.ts}` y el registro en `supabase/config.toml`. La lógica vive en `core.mjs` (pura, sin Deno ni Supabase); `index.ts` sólo conecta las dependencias reales.

## 1. Configuración
| Dato | Dónde | Notas |
|---|---|---|
| `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY` | Secretos de la función (Supabase los inyecta) | `service_role` sólo en el servidor; nunca en el repositorio, la respuesta ni el log |
| `ADMIN_USERS_ALLOWED_ORIGINS` | Secreto/variable de la función | Lista separada por comas con los orígenes de la app. `localhost`/`127.0.0.1` siempre permitidos (QA local) |
| `ADMIN_USERS_MODO_PASSWORD` | Variable de la función | `usuario` (por defecto) o `admin`; se decide con la prueba real E5/E8 del plan de QA |
| `[functions.admin-users] verify_jwt = false` | `supabase/config.toml` | La verificación real es interna (ver §2); mismo criterio que `patient-communications` |
Despliegue (sólo con autorización): `supabase functions deploy admin-users --project-ref <STAGING> --no-verify-jwt`.

## 2. Seguridad de la tubería (en este orden)
1. `OPTIONS`: preflight sólo para orígenes permitidos. Otro método ≠ `POST` → 405.
2. Origen presente y no permitido → 403 (sin tocar nada). Sin `Origin` (herramientas de servidor) se permite, pero igual exige JWT.
3. Límite por IP (120/min, en memoria por instancia). `Authorization: Bearer <jwt>` con forma válida o 401.
4. `Content-Type: application/json`, cuerpo ≤ 4096 bytes (413), JSON objeto, `accion` ∈ lista cerrada de 7 (sin acciones heredadas como `__proto__`), claves exactamente las del esquema (una clave extra, por ejemplo `actor`, → 422), tipos validados (UUID, rol sólo `medico|secretaria`, enteros, longitudes).
5. Identidad: `auth.getUser(jwt)` contra Auth (valida firma, vencimiento, sesión vigente y cuenta no bloqueada). El actor es SIEMPRE `user.id`; el `sub` del token debe coincidir.
6. Límite por actor y acción (429). Acciones administrativas: `cardiolink_es_admin_u_owner()` como el usuario debe dar `true` → si no, 403 `ACCESO_DENEGADO` sin efectos. Además CADA función SQL revalida `p_actor` (probado: aunque la comprobación fallara, SQL rechaza).
7. Respuestas siempre con `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, CORS por pedido. Errores con código estable y mensaje en español comprensible; nunca mensajes internos, trazas ni tokens.
8. Registro: sólo claves `accion, http, codigo, paso, nombre, ambito` (el resto se descarta); jamás contraseñas, tokens ni correos. Auditoría de cada paso de Auth con `cardiolink_usuario_evento_auth_v1` (sólo `codigo|paso|intento`).
9. Ámbito: `resolverAmbito(actor)` es el único punto que lo decide (V1 = `consultorio_actual`). No hay multicentro.

## 3. Acciones
Todas `POST` JSON. Éxito: `{ok:true, …}`. Error: `{ok:false, codigo, mensaje, …}` (`parcial:true` cuando hubo un efecto a medias).
| Acción | Quién | Cuerpo | Efecto principal | Respuesta de éxito |
|---|---|---|---|---|
| `crear_usuario` | owner/admin | `solicitud_id`, `usuario`, `rol` (médico/secretaria), `professional_id?` | Reserva (30 min) → crea la cuenta en Auth con `app_metadata.cardiolink_solicitud` → confirma (cuenta inactiva + credencial 72 h) | 201 `{user_id, usuario, email, password_temporal, expira_en, estado:"pendiente_cambio_password"}` |
| `incorporar_cuenta` | owner/admin | `solicitud_id`, `user_id`, `email_confirmado`, `rol`, `professional_id?`, `forzar_cambio?` | Incorpora una cuenta preexistente; sin `forzar_cambio` NO toca contraseña ni sesiones (queda activa) | 200 `{user_id, estado, repetida?, password_temporal? (sólo con cambio forzado)}` |
| `cambiar_estado` | owner/admin | `user_id`, `activo`, `revision`, `motivo?`, `restablecer?` | Desactivar: SQL (corta acceso) y luego bloqueo en Auth. Activar: desbloqueo y luego SQL. Con `restablecer:true` (sólo al activar): queda pendiente con contraseña temporal nueva y todas las sesiones cerradas | 200 `{estado, cambio, revision}` (+`password_temporal` con `restablecer`) |
| `restablecer_password` | owner/admin | `user_id`, `revision`, `motivo?` | La cuenta queda SIN acceso, se emite una contraseña temporal (72 h), se cierran todas sus sesiones | 200 `{user_id, password_temporal, estado, expira_en, revision}` |
| `cancelar_alta` | owner/admin | `solicitud_id` | Cancela una reserva no confirmada | 200 `{estado, cambio}` |
| `cambiar_password_obligatorio` | la propia persona (pendiente) | `password_nueva` | Cambia la contraseña, cierra las demás sesiones y confirma con la emisión y la sesión; activa la cuenta SÓLO si no fue desactivada por el administrador | 200 `{estado, cambio, requiere_reingreso}` |
| `cambiar_password_propia` | cualquier persona con cuenta activa (médico, secretaria, administrador, dueño) | `password_actual`, `password_nueva` | Reautentica con la actual, cambia, cierra las otras sesiones | 200 `{cambio:true, requiere_reingreso}` |
`owner`/`admin` como objetivo de crear, incorporar, desactivar o restablecer → rechazado (esquema y SQL); sí pueden cambiar su PROPIA contraseña.
Las asociaciones no forman parte de ninguna acción: son opcionales y se hacen después, con las RPC existentes.

### Contraseñas
- Temporal: 16 caracteres, CSPRNG (`crypto.getRandomValues`) con muestreo por rechazo (sin sesgo), alfabeto de 56 símbolos sin ambiguos, al menos una mayúscula, una minúscula y un dígito. Se devuelve **una sola vez**; un reintento idempotente NUNCA la vuelve a mostrar (`sin_password:true`).
- Nueva (la elige la persona): ≥ 10 caracteres (≤ 72 bytes), con letra y dígito, sin repetición trivial, sin palabras comunes ni el usuario/correo; Auth aplica además su propia política (`PASSWORD_DEBIL`).
- Distinta de la temporal: modo `usuario` → Auth rechaza `same_password` (PUT /user de la persona); modo `admin` → sondeo: la nueva NO debe poder ingresar con la contraseña vigente. Si la contraseña ya se aplicó en un intento anterior (hay evidencia `auth_password_cambiada` posterior a la emisión) un reintento no se confunde con la temporal.
- No se almacena ninguna contraseña ni derivado; la auditoría sólo registra "se emitió/cambió".

## 4. Códigos de error
`SIN_SESION` 401 · `SESION_INVALIDA` 401 · `ACCESO_DENEGADO`/`ACTOR_NO_AUTORIZADO`/`CUENTA_PROTEGIDA`/`ORIGEN_NO_PERMITIDO` 403 · `METODO_NO_PERMITIDO` 405 · `CUERPO_INVALIDO`/`PARAMETRO`/`USUARIO_INVALIDO`/`PROFESIONAL_INVALIDO`/`CONFIRMACION_NO_COINCIDE`/`CUENTA_AUTH_INVALIDA`/`PASSWORD_DEBIL`/`PASSWORD_IGUAL_TEMPORAL`/`PASSWORD_ACTUAL_INCORRECTA` 422 · `CUERPO_DEMASIADO_GRANDE` 413 · `DEMASIADOS_INTENTOS` 429 · `NO_ENCONTRADO` 404 · `USUARIO_EXISTE`/`CUENTA_AUTH_EXISTE`/`PROFESIONAL_OCUPADO`/`ALTA_EN_CURSO`/`SOLICITUD_DISTINTA`/`CHOQUE_LEGACY`/`REVISION`/`ESTADO`/`CUENTA_PREEXISTENTE`/`CUENTA_BLOQUEADA`/`CUENTA_NO_VINCULADA`/`CREDENCIAL_CAMBIO`/`SESION_ANTERIOR`/`SESIONES_ANTERIORES`/`ENFRIAMIENTO`/`USAR_CAMBIO_OBLIGATORIO`/`SIN_CAMBIO_PENDIENTE`/`REAUTENTICACION` 409 · `RESERVA_VENCIDA`/`CREDENCIAL_VENCIDA` 410 · `AUTH_NO_DISPONIBLE`/`AUTH_PASSWORD_NO_APLICADA`/`SESIONES_NO_REVOCADAS` 502 · `TIEMPO_AGOTADO` 504 (tope de 20 s por llamada SQL; verificar el estado antes de reintentar) · `ERROR_INTERNO` 500. `ALTA_EN_CURSO` (409) también responde a una solicitud de alta REPETIDA con reserva de menos de 60 s (campo `reintentar_en_s`). **El conflicto de revisión se identifica sólo por su HINT** (`REVISION`, `CREDENCIAL_CAMBIO`): un 55000/40001 sin HINT conocido es 500, y cada HINT de la clase 55000 conserva su propio código. La tabla con mensajes está en `ERRORES` de `core.mjs`.

## 5. Estrategia de recuperación ante fallos parciales (probada con inyección de fallas)
| Punto de falla | Estado resultante | Recuperación |
|---|---|---|
| `crear_usuario`: falla Auth al crear (la ejecución CREÓ la reserva) | Reserva cancelada; sin cuenta ni rol | Nueva solicitud (la cerrada no se reutiliza) |
| `crear_usuario`: falla Auth en una solicitud REPETIDA | La reserva NO se cancela (puede haber una original en curso); `reintentable:true` | Reintentar con la misma solicitud |
| `crear_usuario` repetido < 60 s (doble clic, reintento inmediato) | `ALTA_EN_CURSO`, sin tocar Auth ni la reserva | Esperar `reintentar_en_s` y repetir con la misma solicitud |
| `crear_usuario`: falla SQL al confirmar | Se borra la cuenta recién creada (compensación auditada) → `parcial, compensada:true` | Nueva solicitud |
| …y falla también el borrado | Cuenta huérfana sin rol ni acceso (inofensiva); `compensada:false` | Reintento con la MISMA solicitud: se retoma sólo si la cuenta lleva ese `solicitud_id` en `app_metadata`; se emite contraseña nueva |
| `crear_usuario`: cuenta ajena con el mismo correo (carrera) | Se cancela la reserva; la cuenta ajena no se toca | Ofrecer "incorporar cuenta existente" |
| `incorporar_cuenta` con cambio forzado: falla la contraseña en Auth | Cuenta pendiente, sin acceso, con su contraseña anterior | `restablecer_password` |
| `cambiar_estado` desactivar: falla el bloqueo en Auth | SQL ya cortó el acceso; `parcial, pendiente:"bloqueo_auth"` | Reintento idempotente |
| `cambiar_estado` activar: falla el desbloqueo | Nada cambió | Reintentar |
| `restablecer_password`: falla la contraseña en Auth | Cuenta sin acceso con la contraseña vieja; `parcial` y la `revision` nueva | Reintentar con la `revision` devuelta |
| `cambiar_password_obligatorio`: falla la confirmación SQL tras cambiar la contraseña | Contraseña cambiada, cuenta pendiente | Repetir la acción (idempotente) |
| …Auth no cierra las otras sesiones | El servidor las cierra con la API oficial y reintenta una vez; si no puede: 502 `SESIONES_NO_REVOCADAS`, cuenta pendiente | Reintentar |
| Reset del administrador durante el cambio de la persona | La confirmación con la emisión vieja se rechaza (`CREDENCIAL_CAMBIO`); la cuenta NO se activa | Ingresar con la contraseña nueva |
| Desactivación durante el cambio | Queda desactivada (no se activa sola) | Reactivar explícitamente |

## 6. Supuestos sobre Auth (código fuente `github.com/supabase/auth`, rama principal; la documentación publicada es silenciosa en varios puntos)
| # | Supuesto | Confianza | Verifica |
|---|---|---|---|
| 1 | Actualización administrativa de contraseña cierra TODAS las sesiones | Código leído | E8 |
| 2 | `PUT /user` de la persona: `same_password` si es igual; cierra las OTRAS sesiones y conserva la actual | Código leído | E5 |
| 3 | `GET /user` con sesión cerrada → 403 `session_not_found`; cuenta bloqueada → 403 | Código leído | E10 |
| 4 | `signOut(scope='others')` borra las demás sesiones de la persona | Código leído | E4 |
| 5 | `ban_duration` `'none'` desbloquea; efecto del bloqueo sobre refresh tokens y sobre sesiones existentes | **No confirmado** | E2, E3 |
| 6 | `createUser` funciona con el registro público deshabilitado y acepta `app_metadata` | **No confirmado** (la documentación calla) | E9 |
| 7 | `refreshed_at` de `auth.sessions` se actualiza en cada renovación | **No confirmado** | E1 |
| 8 | Reautenticación exigida por Auth para cambiar contraseña (`reauthentication_needed`) | Depende de la configuración del proyecto | E5 |
La lógica no depende de un supuesto no confirmado sin una red de seguridad: ver las pruebas F20 (otras sesiones sin cerrar), F21 (modo `admin`), F22 (reautenticación) y F12/F14.

## 7. Límites conocidos
- El límite de intentos es en memoria por instancia (complemento del de la plataforma); no hay contador persistente (no se agregó SQL).
- `buscarPorEmail` recorre `listUsers` (10 páginas × 200): suficiente para un consultorio; si crece, reemplazar por una búsqueda por correo.
- La seguridad definitiva de sesiones (token ya emitido de una sesión cerrada) depende de `pending_review_usuarios_v1_SESIONES_INFORME.md`.

## 8. Pruebas locales
`tests/qa-usuarios-v1/admin-users-qa.html` (PostgreSQL real vía PGlite + Auth simulado): 39 pruebas — lógica pura, tubería HTTP, 26 flujos con SQL real e inyección de fallas, secretos, revisión estática. `admin-users-mutaciones.html`: 12 mutaciones, la suite debe fallar en todas. `tests/admin-users-v1.js`: corredor Node de la parte pura y estática (previsto para CI; no se pudo ejecutar acá por falta de Node). `sesiones-qa.html`: propuesta de seguridad de sesiones (9). Plan real: `pending_review_usuarios_v1_EDGE_PLAN_QA_STAGING.md`.

## 9. Mitigación de reservas (Bloque 2B-1): tope de Auth, ventana y concesión atómica
- **Tope de 15 s por llamada a Auth** y de 20 s por RPC; presupuesto de 100 s por solicitud (`TIEMPO_AGOTADO` 504). El tope NO cancela la operación remota: Auth puede aplicar después una creación o un cambio de contraseña. Por eso un timeout nunca devuelve contraseña, no cancela la reserva ni elimina la cuenta, y la repetición espera la ventana.
- **Ventana de recuperación 120 s** (> presupuesto de 100 s + tope de 15 s): una solicitud repetida antes de la ventana recibe 409 `ALTA_EN_CURSO` sin tocar Auth.
- **Antes de recuperar**: se verifica la cuenta real en Auth (vínculo `cardiolink_solicitud`, sin ingresos, creada después de la reserva), que no exista credencial emitida y que la reserva siga `reservada`; si no, se cancela con `CUENTA_PREEXISTENTE`/`CUENTA_AUTH_EXISTE` o se informa `yaConfirmada` (nunca se devuelven contraseñas anteriores ni se elimina una cuenta que no creó la misma ejecución).
- **Concesión atómica** (SQL propuesto `…_incr_alta_intento.sql`, interruptor `ADMIN_USERS_USAR_LEASE=si`): `alta_intentar_v1` bloquea la fila de la reserva y concede UN intento por ventana devolviendo un `intento_id`. El intento se **reemplaza**, no se libera: otro intento no puede liberar ni prolongar el ajeno. `alta_intento_vigente_v1` permite a la ejecución comprobar, **antes de tocar Auth** y **antes de confirmar**, que sigue siendo la titular; si la perdió devuelve `ALTA_EN_CURSO` y no modifica Auth ni confirma (RS11). Idempotencia: una segunda solicitud dentro de la ventana no obtiene concesión (RS12).
- **Residual honesto**: una llamada remota ya enviada antes de perder la concesión no se puede cancelar. Está acotado por tope (15 s) y presupuesto (100 s) frente a la ventana (120 s), y su peor efecto es que la contraseña informada por la ejecución vigente no funcione (se resuelve con "restablecer"); nunca se filtra una contraseña ni se sobrescribe una contraseña ya entregada por una operación confirmada (la confirmación es atómica en SQL y sólo la gana una ejecución).
- **Orden de aplicación/despliegue**: ver `pending_review_usuarios_v1_2B_PLAN_QA_Y_ORDEN.md` §1 (SQL → despliegue con interruptor apagado → interruptor encendido).

## 10. Resultado en STAGING de la concesión (Vía A) y riesgo residual de operaciones tardías
- **Aplicado**: incremental de concesión (2 columnas + 2 funciones, service_role) con ensayo reversible previo `ENSAYO_CONCESION_OK`; integridad idéntica (24 claves de la foto; sólo cambió el conjunto de funciones). `admin-users` redesplegada (v6, `core.mjs` d74451ff…, `index.ts` 4d66ca1b…) con `ADMIN_USERS_USAR_LEASE=si`.
- **Hallazgo de la QA real (corregido)**: con la concesión, una repetida cuya concesión se evaluaba justo después de que otra ejecución confirmó el alta devolvía 409 `ESTADO`. Ahora relee la reserva y responde 200 "ya creada" (sin contraseña). Prueba de regresión local RS13; mutación asociada.
- **Riesgo residual (RS14, medido)**: una actualización de contraseña enviada a Auth por un intento anterior (que devolvió 504 sin exponer nada) puede aplicarse DESPUÉS de que otra ejecución recuperó el alta e incluso de que la persona activó su cuenta. Efecto: la contraseña elegida por la persona deja de regir (**bloqueo**), porque Auth quedó con una contraseña aleatoria que NUNCA se mostró ni se registró. No hay **compromiso**: nadie conoce esa contraseña; la cuenta sigue activa y con sus permisos; el administrador la recupera con "restablecer contraseña" (nueva temporal de 72 h y cambio obligatorio). Diferencia: (a) *temporal inválida* = cuenta pendiente, la temporal informada no funciona → se resuelve reintentando/restableciendo; (b) *cuenta activa comprometida* = no ocurre por este camino. Alcance: sólo si coinciden un timeout de Auth y un efecto remoto que tarda más que la ventana de 120 s; el tope de 15 s por llamada y el presupuesto de 100 s lo hacen improbable. Una llamada de recuperación sólo se envía si la cuenta no ingresó nunca, no tiene credencial emitida y la reserva sigue siendo `reservada`, y la concesión se verifica antes de enviarla y antes de confirmar; una operación tardía NO vuelve a pasar por esas verificaciones (ya está en Auth), de ahí el residual.
- **No verificable en el STAGING real**: timeouts de Auth y la pérdida de concesión en vuelo no se pueden provocar sobre Auth real; se cubren localmente con Auth simulado (RS2, RS3, RS7, RS8, RS11, RS13, RS14) y, en la base real, con la prueba SQL de propiedad (A concedida → B tras la ventana → A deja de ser vigente).

## 11. Revocación final del restablecimiento (Bloque 2B, fase 6) — sólo `core.mjs`, sin SQL nuevo
**Hallazgo.** El restablecimiento registraba la revocación (fecha `tokens_desde` = segundo actual + 2 s) al EMITIR la credencial y DESPUÉS actualizaba la contraseña en Auth. Una sesión abierta con la contraseña ANTERIOR entre ambos pasos nacía después de esa fecha si Auth tardaba más de 1-2 s (el tope es 15 s) y, para la base, era una sesión vigente.
**Qué ya lo cubría (importa para medir la gravedad).** (a) La cuenta queda con `active=false` desde la emisión: el control de acceso clínico (`cardiolink_ctx_rol_v1`) la deniega mientras tanto; (b) la confirmación (`credencial_confirmar_v1`) exige que NO quede ninguna otra sesión viva de la cuenta, y la Edge Function las cierra con `signOut(others)` antes de confirmar y activar. Por eso el riesgo real era de defensa en profundidad, no un acceso a datos clínicos.
**Corrección.** Después de que Auth confirma la nueva contraseña, `emitirPasswordTemporal` vuelve a emitir la credencial (`cardiolink_usuario_credencial_emitir_v1`, ya existente, con la revisión devuelta por el paso anterior): el disparador de revocación fija una fecha POSTERIOR a la actualización de Auth. La temporal sólo se entrega cuando esa revocación final quedó confirmada. Es un cambio sólo de `core.mjs` (una llamada RPC más y un código de error nuevo `REVOCACION_FINAL_NO_CONFIRMADA`); no cambia SQL, privilegios ni funciones centrales. La opción de configuración `revocacionFinal:false` existe sólo para que las pruebas demuestren el comportamiento anterior; no hay variable de entorno ni forma de apagarla en producción.
**Orden garantizado.** 1) cuenta SIN acceso + revocación inicial (SQL); 2) contraseña en Auth; 3) revocación final (SQL) confirmada; 4) recién entonces se entrega la temporal; 5) la activación sólo la hace la persona al confirmar con esa temporal (y la confirmación cierra cualquier otra sesión).
**Fallos parciales (QA local RF, todos con la cuenta sin acceso y sin entregar contraseña).**
| Situación | Respuesta | Estado |
|---|---|---|
| Auth no aplica la contraseña | 502 `AUTH_PASSWORD_NO_APLICADA` (parcial, con la revisión) | la vieja sigue en Auth pero la cuenta no tiene acceso; no hay revocación final; reintento completa |
| Timeout de Auth (la operación remota puede terminar después) | 504 `AUTH_TIEMPO_AGOTADO` | no se intenta la revocación final (no se sabe si Auth cambió); tras la operación tardía la vieja deja de servir; reintento completa |
| Auth actualizado y falla la revocación final | 502 `REVOCACION_FINAL_NO_CONFIRMADA` (parcial) | NO se entrega la contraseña aplicada; cuenta sin acceso; la vieja ya no ingresa; reintento completa |
| Ingreso con la contraseña vieja justo antes de la revocación final | falla en Auth (ya cambió) | el restablecimiento termina bien |
| Sesión con la contraseña vieja abierta 2,6 s después de la primera revocación (Auth lento, sin cerrar sesiones) | sin la corrección: vigente; con la corrección: NO vigente | además la confirmación la cierra |
| Cambio obligatorio inmediato tras recibir la temporal | 200 activa | la sesión de la persona nace después de la emisión final |
**Efectos secundarios aceptados.** Cada restablecimiento deja DOS eventos de auditoría `credencial_emitida` (el del administrador y el de "revocación final tras actualizar la contraseña"); la vigencia de la temporal se cuenta desde la emisión final. Con dos administradores restableciendo a la vez, la contraseña entregada a uno puede no ser la vigente (igual que antes: gana la última escritura en Auth; no abre ningún acceso). No se cubre `incorporar_cuenta` con cambio forzado (el SQL de incorporación no devuelve la revisión): queda protegida por la confirmación (cierra las otras sesiones) y por `active=false`.
