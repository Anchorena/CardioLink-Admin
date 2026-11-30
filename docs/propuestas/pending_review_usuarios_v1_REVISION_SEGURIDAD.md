# Gestión de usuarios V1 · Bloque 1 · Revisión de seguridad y corrección propuesta

> Actualización: el enfriamiento (punto A.3) fue reemplazado por una ventana residual calculada; ver `pending_review_usuarios_v1_DECISIONES_Y_MULTICENTRO.md`. Pruebas vigentes: ensayo 20/20, SQL 14/14.

Estado: PROPUESTA. Los archivos aprobados del Bloque 1 NO se modificaron. La corrección está en
`pending_review_usuarios_v1_CORRECCION_PROPUESTA.diff` (se aplica con `patch -p1` desde la raíz; verificado con `--dry-run`).
No se aplicó SQL en STAGING ni en Production, no se crearon cuentas de Auth, no se tocó la interfaz, no hay commit.

## Regla de negocio incorporada: las asociaciones son opcionales
- Ninguna asociación es requisito para crear ni activar una cuenta; un médico sin secretaria trabaja de forma autónoma.
- Una secretaria sin médicos asociados NO gana permisos: ve cero profesionales.
- Las asociaciones se agregan o revocan después con las RPC existentes (sin cambios).
- Pruebas nuevas: D2 (secretaria activa sin asociaciones: accede pero `profesionales_autorizados` = []) y D3 (médico activo sin secretaria).

## A. Revisión de seguridad (puntos 1 a 7)

1. Estados inequívocos. Antes: "pendiente" y "vencida" se confundían. Ahora hay cinco estados excluyentes:
   protegida (owner/admin) · activa · pendiente_cambio_password (sin acceso, vigente) · password_temporal_vencida (sin acceso; hay que restablecer) · desactivada (por el administrador).
   El listado y `mi_credencial` los devuelven; una desactivada con contraseña temporal vencida sigue siendo "desactivada". Pruebas D11 y D12.
2. Una cuenta desactivada por el administrador nunca se reactiva sola. `activar_al_confirmar` es falso al desactivar; cambiar la contraseña sólo cierra la credencial. Sólo una orden explícita de activar la reactiva (y una pendiente reactivada vuelve a pendiente, no salta el cambio). Pruebas D8b, D9, D10.
3. JWT emitido antes de un restablecimiento. Riesgo real: un access token ya emitido sigue válido hasta `exp` (en Production ~7,8 h) y la RLS sólo mira `auth.uid()` + rol activo. Mientras la cuenta está inactiva (restablecida) ese token no sirve, pero al volver a `active=true` lo recuperaría quien lo haya robado. Solución propuesta, sin tocar la configuración de Auth ni `auth.sessions`:
   - `credencial_confirmar_v1(user, emision_id, session_id)` sólo habilita si (a) la emisión citada es la vigente, (b) la sesión que confirma existe, es de esa cuenta y se creó DESPUÉS del restablecimiento, y (c) no queda ninguna otra sesión viva de la cuenta (la Edge Function las revoca antes con `signOut(scope 'others')` usando la sesión nueva).
   - Enfriamiento opcional (`p_enfriamiento_seg` en `credencial_emitir_v1`, 0 a 48 h): la cuenta no se habilita antes de `activable_desde`. Para "sospecha de compromiso" conviene igualarlo a la vigencia del JWT.
   - Riesgo residual que el SQL NO puede cerrar: el access token ya emitido sigue siendo válido hasta `exp` aunque se revoque la sesión (los JWT no se revocan). Opciones, a decidir: (i) enfriamiento ≥ vigencia del JWT en restablecimientos por compromiso; (ii) reducir `jwt_expiry` (no se modificó); (iii) más adelante, exigir en `cardiolink_ctx_rol_v1` que el claim `session_id` exista en `auth.sessions` (cambio del núcleo RLS; fuera de este bloque).
4. Concurrencia. Cobertura: cambio de contraseña vs. restablecimiento del administrador → `emision_id` (la confirmación con una emisión vieja falla `CREDENCIAL_CAMBIO`); desactivar/reactivar → bloqueo de fila + revisión esperada (idempotente si ya está en el estado pedido); incorporar cuenta existente vs. alta → bloqueo por correo (ahora también en `alta_confirmar`); reservas → índice único + bloqueo. Probado de forma secuencial (PGlite tiene una sola conexión): una prueba con dos conexiones reales queda recomendada para STAGING en el Bloque 2.
5. SECURITY DEFINER. Las 8 funciones de escritura y las 5 de lectura lo necesitan (ningún rol de la API tiene privilegios sobre `cardiolink_user_roles`, ni lee `auth.*`). Se recortaron privilegios: los helpers ya no son ejecutables por nadie (sólo los usan las funciones como dueño); `service_role` ejecuta únicamente las 8 de escritura y sólo LEE las tablas (antes ejecutaba todo e insertaba/actualizaba). Pruebas A1, A3, A5b y la postcondición del SQL.
6. Reservas del alta. (a) Una solicitud cancelada o vencida ya no se reutiliza (`ESTADO` / `RESERVA_VENCIDA`). (b) `alta_confirmar` toma el mismo bloqueo por correo que reservar/incorporar. (c) La cuenta de Auth debe llevar `app_metadata.cardiolink_solicitud = <solicitud>`: sin ese vínculo, o con el de otra solicitud, no se adopta (`CUENTA_NO_VINCULADA`). `app_metadata` sólo lo escribe la API de administración (no el registro público, que además está deshabilitado). Se mantienen: cuenta anterior a la reserva, con ingresos o con otro correo → no se adopta.
7. Actor falsificable en el historial. El actor del historial lo fija únicamente el servidor: los eventos sólo se insertan desde funciones del módulo (ni `authenticated` ni `service_role` tienen INSERT/UPDATE/DELETE en las tablas) y los clientes no tienen forma de escribir `cardiolink_user_roles`, que es lo que dispara el trigger de auditoría. Eventos append-only también para el dueño (UPDATE/DELETE/TRUNCATE rechazados). Sin cambios de código en este punto; se reforzó con la prueba A3.

## B. Asociaciones de una cuenta nueva (propuesta; sin implementar)
- Con la regla de negocio, no hace falta nada en el Bloque 1: la cuenta se crea y se activa sin asociaciones.
- Recomendado: asociar DESPUÉS de activar, con las RPC actuales (la UI del Bloque 3 puede ofrecer "Asociar ahora" apenas la cuenta pasa a activa). Cumple "no acceso temprano", "reutilizar RPC" y "no modificar RPC aprobadas".
- Configurar todo durante el alta y aplicarlo al habilitar exigiría una tabla nueva de asociaciones pendientes y una función de servicio que escriba en `cardiolink_secretaria_medicos` (hoy el módulo no escribe esa tabla y la RPC exige un administrador autenticado). Es un cambio de modelo → DECISIÓN PENDIENTE; no se implementó.

## C. Contraseñas y sesiones
- `jwt_expiry` sin cambios. No se guardan contraseñas ni derivados. El SQL sólo LEE `auth.sessions` (en una única función; la prueba G2 lo verifica) y nunca la escribe; no se modifica la configuración de Auth.
- Verificar que la contraseña nueva difiere de la temporal: lo resuelve la Edge Function con Auth. Orden previsto: la persona ingresa con la temporal → `PUT /user` con su JWT (Auth rechaza la misma contraseña con `same_password`; a validar en STAGING) → como respaldo, intento de inicio de sesión con la temporal que debe fallar → `signOut(scope 'others')` → `credencial_confirmar_v1(user, emision, session_id)`.
- Formas soportadas de invalidar sesiones: `signOut` con scope global/local/others usando el JWT de la persona; no existe revocación por id de usuario desde administración. Por eso la confirmación exige "ninguna otra sesión viva".
- A validar empíricamente en STAGING durante el Bloque 2: efecto del `ban` sobre refresh tokens, valor `none` para desbloquear, efecto de `signOut others` sobre refresh tokens y el rechazo `same_password`.

## D. Cambios para la Edge Function (CONTRATO_EDGE.md)
- Crear el usuario con `app_metadata: { cardiolink_solicitud: <solicitud_id> }`.
- Las respuestas de `alta_confirmar`, `incorporar` (con cambio obligatorio) y `credencial_emitir` devuelven `emision_id`; la Edge Function lo guarda junto a la contraseña temporal que muestra una sola vez (nunca en el servidor).
- `credencial_confirmar_v1` cambia de firma: `(p_user_id, p_emision, p_session_id)`; errores nuevos: `CREDENCIAL_CAMBIO`, `SESION_INVALIDA`, `SESION_ANTERIOR`, `SESIONES_ANTERIORES`, `ENFRIAMIENTO`.
- `credencial_emitir_v1` suma `p_enfriamiento_seg` (default 0).

## E. Resultado de las pruebas locales de la propuesta (PGlite, sin credenciales ni Supabase)
- `ensayo-qa`: 19/19 al momento (ahora 20/20; ensayo completo + 4 negativos + 12 por mutación, 7 nuevas: sesión anterior, emisión vieja, sesiones vivas, enfriamiento, cuenta sin vínculo, solicitud cerrada, estado vencida).
- `sql-qa`: 14/14 (apply, re-apply, rollback, ciclos y precondiciones).
- Los tres archivos de prueba y el generador se actualizaron en la propuesta; el ensayo reversible se regenera con `sh docs/propuestas/pending_review_usuarios_v1_generar_ensayo.sh` después de aplicar el diff.
- El ensayo crea sesiones sintéticas en `auth.sessions` para cuentas sintéticas dentro de la transacción que termina en ROLLBACK (el módulo en sí no escribe sesiones). Es una excepción de la prueba, no del módulo.

## F. Decisiones pendientes
1. Aprobar o ajustar la corrección propuesta (diff).
2. Enfriamiento por defecto en restablecimientos por sospecha de compromiso (propuesta: igual a la vigencia del JWT) y si se reduce `jwt_expiry`.
3. Asociaciones durante el alta: dejar "asociar después de activar" (recomendado) o extender el modelo.
4. Vigencias por defecto (reserva 30 min, contraseña temporal 72 h) y el caso Humberto (incorporar activo o con cambio obligatorio).
