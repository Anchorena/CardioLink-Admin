# Contrato de la futura Edge Function `admin-users` (Gestión de usuarios V1)

> **Actualizado por el Bloque 2:** la implementación real, los errores y la recuperación están en `pending_review_usuarios_v1_EDGE_OPERACIONES.md`, y la seguridad de sesiones en `pending_review_usuarios_v1_SESIONES_INFORME.md`. Donde difieren, mandan esos documentos (p. ej. el cambio obligatorio usa la emisión y la sesión; reactivar puede ir con contraseña nueva).

Estado: **contrato, sin implementar ni desplegar.** Define qué debe hacer la Edge Function sobre la base SQL del Bloque 1 (`pending_review_usuarios_v1.sql`). Diseño y decisiones: `pending_review_usuarios_v1_DISENO.md`.
La interfaz **lee directo por RPC** (`cardiolink_usuarios_listar_v1`, `_cuentas_sin_rol_v1`, `_profesionales_disponibles_v1`, `_historial_v1`, `cardiolink_mi_credencial_v1`: validan `auth.uid()` en el servidor). **Toda escritura pasa por la Edge Function.**

## 1. Reglas generales (obligatorias)
1. `service_role` sólo como secreto de la función (`SUPABASE_SERVICE_ROLE_KEY`); nunca en el cliente, el repositorio ni los logs.
2. `verify_jwt = false` en `config.toml` **y** verificación interna idéntica a `patient-communications`: `auth.getUser(jwt)` con cliente atado al JWT; el `actor` es `user.id` (jamás un `actor` del cuerpo).
3. Autorización de cada acción (salvo `cambiar_password_obligatorio`): cliente atado al JWT llama `cardiolink_es_admin_u_owner()` (debe dar `true`) **además** de que cada función SQL revalida `p_actor`. Sin ambas, 403 genérico.
4. Acciones cerradas (lista fija abajo); cuerpo validado (tipos, longitudes, UUID); sin pasarela genérica a la API de administración.
5. **La contraseña** se genera con CSPRNG (16 caracteres, alfabeto sin ambiguos), se envía a Auth y se devuelve **una sola vez** en la respuesta (`Cache-Control: no-store`); **nunca** se registra, se persiste ni se incluye en eventos (`cardiolink_usuario_evento_auth_v1` rechaza claves fuera de `codigo|paso|intento`).
6. Sin SQL directo sobre `auth.sessions`, tokens ni contraseñas. Revocar sesiones sólo con la API de administración (`ban_duration`, y `signOut` con el JWT de la propia sesión cuando se tiene). Verificar en STAGING: valor de desbloqueo (`none`), efecto del bloqueo sobre la renovación del token y el modo de revocar todas las sesiones de un usuario por id.
7. CORS restringido a los orígenes de la app; límite de intentos por actor/IP; respuestas de error con código estable (tabla §4), sin mensajes internos.
8. Los pasos de Auth se registran con `cardiolink_usuario_evento_auth_v1(actor, user_id, accion, ok, {codigo?, paso?, intento?})`.

## 2. Acciones
Todas devuelven `{ok:true, ...}` o `{ok:false, codigo, mensaje}`. `revision` es la `revision` que mostró el listado (control de concurrencia).

### 2.1 `crear_usuario` { solicitud_id (uuid, nuevo por envío), usuario, rol: "medico"|"secretaria", professional_id? }
1. SQL `cardiolink_usuario_alta_reservar_v1(actor, solicitud_id, usuario, rol, professional_id)` → `{email, vence_en, repetida}`. Si `repetida` y estado `confirmada`: devolver el estado actual (la contraseña ya no se puede mostrar → "restablecer").
2. Auth Admin `createUser({email, password: <generada>, email_confirm: true})`. Registrar `auth_usuario_creado`.
   - Si falla: SQL `alta_cancelar_v1(actor, solicitud_id)` y error.
3. SQL `cardiolink_usuario_alta_confirmar_v1(actor, solicitud_id, user_id, vence_horas=72)`.
   - Si falla: **compensar** borrando la cuenta recién creada **sólo si** la respuesta de `createUser` fue de esta ejecución (`auth_compensacion`); si no se puede, queda una cuenta huérfana inofensiva (sin rol; visible en `cuentas_sin_rol`); informar `parcial:true`.
4. Responder `{user_id, email, password_temporal, expira_en, estado:"pendiente_cambio_password"}`.
Reintento con el mismo `solicitud_id`: pasos idempotentes (la cuenta de Auth existente de esta misma solicitud se detecta por correo + `created_at` posterior a la reserva y se confirma; nunca se adopta otra).

### 2.2 `incorporar_cuenta` { solicitud_id, user_id, email_confirmado, rol, professional_id?, forzar_cambio=false }
1. SQL `cardiolink_usuario_incorporar_v1(actor, solicitud_id, user_id, email_confirmado, rol, professional_id, forzar_cambio, 72)`.
2. Sólo si `forzar_cambio`: nueva contraseña temporal en Auth (`updateUserById`) y registrar `auth_password_emitida`; devolver `password_temporal` una vez. Si falla este paso: la cuenta queda pendiente sin acceso con su contraseña anterior; reintentar con `restablecer_password`.
3. Sin `forzar_cambio` (caso Humberto recomendado): no se toca su contraseña; la cuenta queda activa.

### 2.3 `cambiar_estado` { user_id, activo, revision, motivo? }
- **Desactivar:** SQL `cardiolink_usuario_estado_v1(actor, user_id, false, revision, motivo)` (corta el acceso por RLS al instante) → Auth `ban_duration` largo → registrar `auth_bloqueo` (ok/fallo). Si Auth falla: responder `{ok:true, parcial:true, pendiente:"bloqueo_auth"}`; el listado muestra `activo=false` y `auth.bloqueada=false`; reintentar es idempotente.
- **Activar:** Auth desbloqueo → registrar `auth_desbloqueo` → SQL `estado_v1(actor, user_id, true, revision)` (último paso: otorga acceso). Si el SQL devuelve `pendiente_cambio_password` la cuenta sigue sin acceso hasta que cambie la contraseña.
- Las asociaciones **no se modifican** en ningún caso.

### 2.4 `restablecer_password` { user_id, revision, motivo? }
1. SQL `cardiolink_usuario_credencial_emitir_v1(actor, user_id, revision, motivo, 72)` (la cuenta queda **sin acceso**).
2. Auth `updateUserById(user_id, {password})` con una contraseña nueva generada → `auth_password_emitida`. Devolver `password_temporal` una vez.
Si el paso 2 falla: la cuenta queda sin acceso con la contraseña vieja (seguro); reintentar.

### 2.4b `cancelar_alta` { solicitud_id }
SQL `cardiolink_usuario_alta_cancelar_v1(actor, solicitud_id)`.

### 2.5 `cambiar_password_obligatorio` { password_nueva } — **la usa el propio usuario, no un administrador**
1. Verificar el JWT (`user.id` = `uid`). Leer su fila de `cardiolink_usuarios_credenciales_v1` (service_role) o con `cardiolink_mi_credencial_v1()` atado al JWT: debe estar `debe_cambiar` y no vencida; si no, `CREDENCIAL_VENCIDA` / sin cambio.
2. Validar `password_nueva` (largo mínimo según la política de Auth; **distinta de la temporal**: verificarlo con un intento de `signInWithPassword` que debe fallar, o exigir que no coincida con la última generada si se conserva sólo en memoria durante la sesión de alta — decisión de implementación).
3. Auth `updateUserById(uid, {password: password_nueva})` (el servidor cambia la contraseña él mismo) → `auth_password_cambiada`.
4. SQL `cardiolink_usuario_credencial_confirmar_v1(uid)` → activa la cuenta si correspondía. Si falla: el usuario tiene la contraseña nueva pero sigue pendiente; repetir la acción (idempotente).
5. Responder `{estado}`; el cliente refresca la sesión (`refreshSession`) y recarga el rol.

## 3. Estados y qué hace la interfaz con ellos
`activa` · `pendiente_cambio_password` (sin acceso; la cuenta propia ve el modal obligatorio, el administrador ve "pendiente de primer ingreso" y puede restablecer o desactivar) · `desactivada` · `protegida` (owner/admin: sin acciones). Una cuenta pendiente no puede asociarse hasta cambiar la contraseña (la RPC de asociaciones exige rol activo).

## 4. Mapa de errores (HINT SQL → HTTP)
| HINT | HTTP | Significado |
|---|---|---|
| `ACTOR_NO_AUTORIZADO` | 403 | No es owner/admin activo |
| `CUENTA_PROTEGIDA` | 403 | Objetivo owner/admin (o uno mismo) |
| `PARAMETRO`, `USUARIO_INVALIDO`, `PROFESIONAL_INVALIDO`, `CONFIRMACION_NO_COINCIDE`, `CUENTA_AUTH_INVALIDA` | 422 | Datos inválidos |
| `USUARIO_EXISTE`, `CUENTA_AUTH_EXISTE`, `PROFESIONAL_OCUPADO`, `ALTA_EN_CURSO`, `SOLICITUD_DISTINTA`, `CHOQUE_LEGACY` | 409 | Conflicto (mensaje claro; `CUENTA_AUTH_EXISTE` ⇒ ofrecer "incorporar") |
| `REVISION` (40001) | 409 | La cuenta cambió: recargar |
| `ESTADO`, `RESERVA_VENCIDA`, `CUENTA_PREEXISTENTE`, `CUENTA_BLOQUEADA`, `CREDENCIAL_VENCIDA` | 409/410 | Estado no admite la operación |
| `NO_ENCONTRADO` | 404 | Objetivo inexistente |

## 5. Pruebas que debe tener la implementación (Bloque 2)
Sin JWT, JWT de secretaria/médico/admin inactivo y `es_admin_u_owner=false` → 403 sin efectos; cada acción con fallo simulado en el paso Auth y en el paso SQL (estados resultantes de §2); reintento idempotente; la contraseña nunca aparece en logs, respuestas de error ni auditoría; `crear_usuario` repetido no crea una segunda cuenta; owner/admin como objetivo → 403.
