# Gestión de usuarios V1 · Bloque 1 · Decisiones, sesiones y evaluación multicentro

Estado: PROPUESTA. Los archivos aprobados del Bloque 1 siguen intactos (md5 verificado). No se ejecutó el ensayo en STAGING, no se aplicó SQL, no se tocó Production, no se crearon cuentas de Auth, no se tocó la interfaz, no hay commit.
Este documento complementa a `pending_review_usuarios_v1_REVISION_SEGURIDAD.md` y reemplaza su punto sobre el enfriamiento (ver sección 1).
La corrección está en `pending_review_usuarios_v1_CORRECCION_PROPUESTA.diff` (regenerado; `patch -p1 --dry-run` limpio).

## Decisiones recibidas y cómo quedan reflejadas
1. Asociaciones siempre opcionales: ninguna función del módulo las exige ni las escribe (prueba G3: ninguna función escribe `cardiolink_secretaria_medicos`).
2. Asociar después de activar: el flujo es alta → cambio de contraseña → cuenta activa → "Asociar" con las RPC actuales (la RPC exige rol activo en ambas cuentas; prueba D3).
3. Sin tablas de asociaciones pendientes: no existen en la propuesta.
4. RPC de asociaciones sin cambios: el md5 de las funciones de p1 se compara antes y después (prueba 05 de `sql-qa`).
5. Médico autónomo: un médico activo sin secretaria funciona (prueba D3); una secretaria sin médicos no ve ningún profesional (prueba D2).
6. `jwt_expiry` sin cambios. 7. Sin enfriamiento obligatorio de 7,8 h.

## 1. Solución recomendada para sesiones (JWT anterior al restablecimiento)

### Qué es exactamente el riesgo
Al restablecer, la cuenta pasa a `active=false`: mientras dura, ningún token (viejo o nuevo) obtiene acceso por las políticas que consultan el rol activo. El riesgo aparece al reactivarla: un access token emitido ANTES del restablecimiento, si sigue sin vencer, vuelve a funcionar. La renovación de ese token (refresh token) se corta revocando la sesión; el access token ya emitido no se puede revocar hasta su vencimiento.

### Comparación de las vías
| Vía | Qué cierra | Qué NO cierra | Cambia núcleo | Costo |
|---|---|---|---|---|
| Reducir `jwt_expiry` | Achica la ventana para todas las rutas (RLS, RPC, Storage, Edge) | No la elimina | No (config de Auth) | Más renovaciones; efecto en la PWA a evaluar; decidido: por ahora no |
| Validar sesión vigente en `ctx_rol_v1` (claim `session_id` en `auth.sessions`) | Cierre inmediato en toda ruta que use `ctx_rol_v1` | Rutas que no consultan el rol | SÍ (`ctx_rol_v1`) | Una búsqueda por clave en cada evaluación |
| Revocación con APIs oficiales (`signOut` global/local/others con el JWT de la persona) | Corta renovaciones; las Edge Functions que validan con `getUser(jwt)` rechazan la sesión revocada | NO invalida el access token ya emitido en RLS/Storage | No | Ninguno; ya incluida |
| Fecha de revocación de credenciales (`revocadas_desde` vs. claim `iat`) | Cierre inmediato en toda ruta con `ctx_rol_v1`; no depende de `auth.sessions` | Rutas que no consultan el rol | SÍ (`ctx_rol_v1`) | Una comparación; la más barata |
| Enfriamiento | Equivale a un cierre completo en rutas que consultan el rol activo | Nada en rutas sin rol | No | Espera para la persona |

Rutas que ninguna de estas vías protege: las que no consultan `user_roles.active` (p. ej. tablas legacy de la Parte B pendiente de la 0B). Ahí cualquier cuenta autenticada ya accede hoy; es un problema previo y distinto.

### Recomendación (sin tocar `ctx_rol_v1` ni `jwt_expiry`)
Capas, todas ya incluidas en la corrección propuesta:
1. Al restablecer, la cuenta queda inactiva de inmediato.
2. Revocación con la API oficial: la persona ingresa con la temporal, la Edge Function ejecuta `signOut(scope 'others')` y el SQL sólo habilita si no queda otra sesión viva y la sesión que confirma es posterior al restablecimiento.
3. Ventana residual CALCULADA (nueva, reemplaza al enfriamiento fijo): `credencial_emitir_v1(..., p_enfriamiento_seg, p_jwt_exp_seg)`. Si la Edge Function informa la vigencia del JWT, la habilitación espera hasta `última actividad de cada sesión viva + vigencia del JWT` (última actividad = el mayor entre `created_at`, `updated_at` y `refreshed_at`). Sin sesiones o con actividad antigua la espera es 0.
   - Olvido de contraseña (sin sospecha): no se informa `p_jwt_exp_seg`; espera 0.
   - Sospecha de compromiso: se informa; la espera es la mínima necesaria (0 a la vigencia del JWT) y no un valor fijo.
   - Pruebas D8e: sesión inactiva hace 9 h con JWT de 8 h → sin espera; activa hace 2 h → espera de ~6 h; rango inválido rechazado; sin parámetro → sin espera. Hay una prueba por mutación que debe fallar si el cálculo se quita.
   - El enfriamiento fijo (`p_enfriamiento_seg`) sigue disponible para el administrador que quiera una espera absoluta.
4. Camino de largo plazo (con aprobación expresa del cambio del núcleo): `revocadas_desde` comparado con `iat` dentro de `ctx_rol_v1`. Conviene hacerlo junto con el cambio que `ctx_rol_v1` necesitará para multicentro, para tocar esa función una sola vez.

### Límites de la ventana calculada (honestos)
- Sólo ve las sesiones que existen al restablecer. Si la persona cerró sesión antes (la fila se borra) pero un token capturado seguía vivo, no se ve. Para sospecha seria, combinar con `p_enfriamiento_seg` fijo.
- La columna `refreshed_at` existe en `auth.sessions` de STAGING (verificado en sólo lectura: `timestamp sin zona`, UTC). Falta confirmar empíricamente con una cuenta de prueba que se actualiza en cada renovación de token; esa verificación va al Bloque 2.
- La Edge Function puede obtener la vigencia del JWT de `exp - iat` del propio token del administrador; no hace falta leer la configuración de Auth.

## 2. Impacto futuro de multicentro (evaluación, sin implementar ni cambiar esquema)

### Qué del Bloque 1 dificultaría una migración
- El módulo trata una fila de `cardiolink_user_roles` como "la cuenta": estado, activación, revisión y protección son globales. En multicentro serían por membresía (usuario + centro).
- `professional_id` es único en todo el sistema y proviene del catálogo en la configuración legacy (uno por instalación). Con varios centros el identificador debería ser (centro, profesional) y un mismo profesional tendría una membresía por centro.
- La protección "owner/admin no se administra desde el módulo" es global; pasaría a distinguir administrador de plataforma y administrador de centro.
- `eventos` y `altas` no tienen columna de centro. `eventos` es de sólo anexar (impide UPDATE), así que un respaldo de datos por UPDATE no sería posible; se resuelve agregando la columna con valor por defecto constante o tratando NULL como "centro original" (por verificar cuando llegue el momento).
- Las asociaciones (ya en producción, no son del Bloque 1) tienen clave (secretaria, médico) y claves foráneas a `cardiolink_user_roles(user_id)`.

### Qué es reutilizable
- Credenciales, emisión, sesiones y ventana de JWT: son de la persona, no del centro; se reutilizan tal cual.
- La Edge Function `admin-users` y su contrato (sólo cambiaría el "ámbito" de cada operación).
- Estados, idempotencia, revisión optimista, auditoría con `antes/despues` y `detalle` en jsonb (extensibles sin cambio de esquema), patrón apply/rollback/checks/ensayo y el arnés PGlite.
- El módulo no depende de las políticas de acceso: sus funciones usan `actor_ok_v1`, no `ctx_rol_v1`. Los puntos de cambio están concentrados: `actor_ok_v1`, `estado_calc_v1`, `catalogo_v1`, `ctx_v1` y 8 listas literales de `owner/admin`.

### Cómo evolucionarían los roles globales
Secuencia posible (cada paso con su aprobación): (1) tabla de centros y un "centro original" que contiene todo lo existente; (2) membresías (usuario, centro, rol, activo, profesional) rellenadas desde `cardiolink_user_roles`, que seguiría vigente como compatibilidad; (3) `ctx_rol` por centro, elegido por una afirmación del token; (4) políticas con predicado de centro y padrón por centro; (5) funciones del módulo `_v2` con parámetro de centro, conviviendo con las `_v1`. Los roles de plataforma quedarían separados de los de centro.

### Asociaciones existentes
Se conservan: se agrega el centro con valor por defecto "centro original" a todas las filas existentes y la clave pasa a (centro, secretaria, médico). Las RPC actuales quedan como envoltorios del centro original. Una asociación seguiría siendo N:M y sólo tendría sentido dentro de un centro.

### Ajustes mínimos ahora
Ninguno de esquema. Tampoco recomiendo refactorizar hoy las 8 listas de `owner/admin` en una función: los puntos son pocos y localizables con una búsqueda, y reescribir SQL ya validado agrega riesgo sin ahorrar trabajo real. Sí conviene dejar anotado en el contrato Edge que cada operación resuelve su ámbito en un único lugar (sin parámetro nuevo hoy).

### ¿La corrección propuesta compromete lo multicentro?
No. Lo que agrega (`emision_id`, `activable_desde`, lectura de sesiones, vínculo `app_metadata` de la solicitud, privilegios mínimos) es de la persona o de la operación, no del centro. Único punto a recordar para el futuro: `activar_al_confirmar` hoy activa la fila de rol; con membresías pasaría a activar las membresías pendientes de esa persona.

## 3. Confirmación de la solución de asociaciones
Asociar después de activar, con las RPC actuales, sin tablas nuevas, sin tocar RPC, con asociaciones opcionales y sin ampliar permisos por no tener asociaciones (secretaria sin médicos ve cero profesionales). Confirmada y probada.

## 4. Propuesta definitiva del Bloque 1
- Base aprobada (3 tablas, 23 funciones, auditoría por trigger, rollback, checks, ensayo reversible) + el diff: cinco estados, `emision_id`, confirmación con sesión posterior al restablecimiento y sin otras sesiones vivas, ventana residual calculada opcional y enfriamiento fijo opcional, reservas no reutilizables y vinculadas a la solicitud (`app_metadata`), privilegios mínimos (`service_role` ejecuta sólo las 8 funciones de escritura y sólo lee las tablas; helpers sin ejecución directa).
- Validación local: ensayo 20/20 (incluye 17 pruebas negativas, 13 de ellas por mutación) y SQL 14/14, sin credenciales ni Supabase.
- Contrato Edge: crear el usuario con `app_metadata.cardiolink_solicitud`; guardar `emision_id`; `credencial_confirmar_v1(user, emision, session_id)`; `signOut others` antes de confirmar; informar `p_jwt_exp_seg` sólo en restablecimientos por sospecha.
- Validaciones empíricas pendientes (Bloque 2, STAGING): `refreshed_at` en cada renovación, efecto del `ban` sobre refresh tokens, `none` para desbloquear, efecto de `signOut others` sobre refresh tokens, rechazo `same_password`, y una prueba de concurrencia con dos conexiones.
- Pendiente de decisión menor: vigencias por defecto (reserva 30 min, contraseña temporal 72 h) y el modo de incorporar a Humberto (activo o con cambio obligatorio).

## 5. Próximo paso (con autorización)
Aplicar el diff a los archivos del Bloque 1, regenerar el ensayo y ejecutar el ensayo reversible en STAGING (`yslhwdlzdknhskawqrtv`) con las condiciones ya definidas: checks previos, foto de integridad por hash, BEGIN…ROLLBACK con `ENSAYO_USUARIOS_OK`, checks posteriores, ausencia de residuos e integridad de roles, asociaciones, pacientes y configuración legacy.
