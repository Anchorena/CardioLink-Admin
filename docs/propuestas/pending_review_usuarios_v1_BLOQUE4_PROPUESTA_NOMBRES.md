# Gestión de usuarios V1 · Bloque 4 · PROPUESTA: nombre y apellido de las secretarias (NO ejecutada; espera decisión)

Estado: **solo propuesta**. No se escribió SQL ejecutable, no se tocó STAGING ni Production y la interfaz no simula ninguna persistencia. Hoy el listado y el detalle muestran el **usuario** de la secretaria (p. ej. `xime`) como nombre principal, sin repetirlo como dato secundario; el médico muestra el nombre real del catálogo de profesionales.

## 1. Evaluación de las fuentes de datos existentes

| Fuente | ¿Tiene nombre y apellido de la secretaria? | Persistencia | ¿Sirve? |
|---|---|---|---|
| `cardiolink_user_roles` (tabla de roles) | No: sólo `cardiolink_user_key` (el usuario), rol, activo, revisión | Servidor | No alcanza: no hay columna de nombre |
| `auth.users` (`raw_user_meta_data` / `raw_app_meta_data`) | No se cargan nombres al crear (admin-users v7 sólo envía correo técnico y contraseña) | Servidor | Posible, ver opción B |
| Catálogo de profesionales (`data.profesionales`) | Sí, pero **sólo de profesionales de la atención** (médicos); la secretaria no es un profesional | Configuración heredada (`config`) | No corresponde |
| Configuración heredada `config.usuarios` (campo `nombre`) | Sí, para las secretarias cargadas a mano en la pantalla vieja | Local/sincronizada, **sin garantías** (guardado entero por Dueño/Admin) | Sólo como ayuda visual; **no es fuente confiable** (puede estar ausente, desactualizada, o coincidir por alias) y no debe usarse como autoridad |

Conclusión: el servidor no guarda hoy el nombre de una secretaria. Mostrarlo de forma confiable exige **un dato nuevo en el servidor** (SQL y, para cargarlo al crear, un cambio en `admin-users`). Por eso no se implementó y se presenta esta propuesta mínima.

## 2. Requisitos de seguridad (los fija el Bloque 3, no cambian)
- El nombre es **sólo para mostrar**: nunca autoriza nada. Los permisos siguen saliendo de `cardiolink_user_roles.base_role` y de las asociaciones.
- No se escribe `config.usuarios` ni se hace *upsert* ciego de la configuración (el diseño del Bloque 1 lo descartó por el riesgo de pisado).
- El nombre lo escribe **sólo** el servidor, con el mismo control que el resto de `admin-users` (actor dueño/administrador, auditoría en `cardiolink_usuarios_eventos_v1`).
- El propio usuario **no** puede cambiarlo (por eso no `user_metadata`, que el cliente puede modificar con `auth.updateUser`).

## 3. Opciones

**Opción A (recomendada): columna propia de nombre en la tabla de roles.**
- SQL mínimo (migración aditiva, reversible): agregar a `cardiolink_user_roles` las columnas `nombre text null` y `apellido text null` (longitud máxima 60, sin espacios dobles, restricciones `CHECK`), más una función de escritura `cardiolink_usuario_nombre_v1(p_actor uuid, p_user_id uuid, p_nombre text, p_apellido text, p_revision int)` sólo para `service_role` (como las demás), que valida al actor, usa la revisión optimista, registra el evento `cambio_nombre` y devuelve el estado.
- Lectura: `cardiolink_usuarios_listar_v1` agrega `nombre` y `apellido` a cada cuenta (campos nuevos al final del JSON: los clientes viejos los ignoran).
- Edge Function `admin-users`: `crear_usuario` acepta `nombre` y `apellido` opcionales y una acción nueva `editar_nombre` (revisión + `solicitud_id`, igual que `cambiar_estado`). Requiere **redesplegar `admin-users` (v8)**.
- Interfaz (ya preparada): `nombreVisible()` usaría `apellido, nombre` / `nombre apellido` cuando existan y caería al usuario si no; campos opcionales "Nombre" y "Apellido" en Nuevo usuario; acción "Editar nombre" en el detalle.
- Rollback: `ALTER TABLE … DROP COLUMN nombre, apellido` + quitar la función; el resto no depende de las columnas.
- Cuentas ya creadas: quedan con nombre vacío y muestran el usuario (comportamiento actual) hasta que el administrador use "Editar nombre".

**Opción B: `app_metadata` de Supabase Auth** (`full_name`), escrito por `admin-users` con la clave de servicio. Sin tabla nueva, pero el nombre vive en `auth.users`, la lectura requiere que la RPC (`SECURITY DEFINER`) consulte `auth`, y la auditoría y la revisión optimista quedan fuera de nuestras tablas. Menos recomendable.

**Opción C (provisoria, sin servidor): mostrar `config.usuarios[].nombre` cuando coincida el usuario.** Sólo lectura local y no confiable; mezcla dos fuentes y puede mostrar un nombre ajeno si el alias coincide. **No se implementó.** Si se quiere una mejora visual inmediata antes de la opción A, se puede agregar como ayuda explícitamente rotulada, pero no se recomienda.

## 4. Qué se necesita para avanzar
Decisión sobre A, B o C y, para A/B, autorización para: (1) revisar/ensayar el SQL en PGlite y luego en STAGING, (2) redesplegar `admin-users` en STAGING, (3) QA dirigido en STAGING. Production no se toca hasta cerrar el resto de los pendientes registrados.

Estimación de alcance (opción A): 1 migración, 1 función de escritura, 1 cambio de lectura, 1 acción nueva y 1 campo en `crear_usuario` en `admin-users`, ~40 líneas en la interfaz y 6 pruebas nuevas.
