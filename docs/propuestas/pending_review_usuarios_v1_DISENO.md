# Gestión de usuarios y asociaciones V1 · Bloque 1 (base SQL) · Diseño técnico

Rama `feat/gestion-usuarios-v1` (desde `origin/main` 75d356a, tras el PR #44), **sin commit**. Estado: **escrito y probado en PostgreSQL local; NADA aplicado en STAGING ni en Production.**
Alcance de este bloque: sólo SQL (tablas, funciones, auditoría) + el contrato de la futura Edge Function `admin-users`. No hay cambios en `app.js`, interfaz, Edge Functions ni Auth.

## 1. Qué resuelve
Que Dueño/Administrador gestionen médicos y secretarias desde CardioLink sin entrar a Supabase: listar cuentas (activas e inactivas) y cuentas de Auth sin rol, dar de alta médico/secretaria, incorporar de forma explícita una cuenta de Auth preexistente, activar/desactivar, restablecer la contraseña temporal y auditar todo. Reutiliza sin tocarlas las RPC y tablas de asociaciones (`cardiolink_asociar_secretaria_medico_v1`, `cardiolink_listar_asociaciones_v1`, `cardiolink_secretaria_medicos[_eventos_v1]`).

## 2. Decisiones de seguridad (todas verificadas por pruebas)
1. **Validación del actor sólo en el servidor.** Lecturas: `auth.uid()` debe ser owner/admin ACTIVO. Escrituras: sólo `service_role` (la Edge Function) puede ejecutarlas y cada función **revalida `p_actor` en SQL** (owner/admin activo); nadie confía en el rol local, en `user_metadata` ni en lo que mande el cliente.
2. **Cuentas owner/admin protegidas:** no se crean, incorporan, activan, desactivan ni restablecen (42501 `CUENTA_PROTEGIDA`); tampoco una cuenta puede operar sobre sí misma.
3. **Sin secretos:** ninguna tabla guarda contraseñas ni derivados de hashes (el ensayo lo comprueba por catálogo). La contraseña temporal la genera y fija la Edge Function; SQL sólo sabe "hay una pendiente de cambio" (bandera + fechas).
4. **Auth y sesiones intactos desde SQL:** ninguna función escribe en el esquema `auth` ni toca `auth.sessions`, tokens, identidades o contraseñas (comprobado sobre el código de las funciones). Bloqueo/desbloqueo, contraseña y sesiones son responsabilidad de la Edge Function vía API de administración.
5. **No se adoptan cuentas huérfanas por accidente.** El alta es en dos pasos (reservar → la Edge Function crea la cuenta → confirmar): la confirmación rechaza cualquier cuenta anterior a la reserva, con ingresos previos, con otro correo o con rol (`CUENTA_PREEXISTENTE`/`CUENTA_AUTH_INVALIDA`). Una cuenta preexistente (p. ej. Humberto) sólo entra por la operación explícita `incorporar`, donde el administrador elige la cuenta y **reescribe su correo** para confirmarla.
6. **SECURITY DEFINER con `search_path = pg_catalog, public`**, objetos calificados, `REVOKE ALL` a PUBLIC/anon/authenticated/service_role y `GRANT` explícito a cada clase (checks y ensayo lo verifican función por función). Tablas con RLS activa y sin acceso de clientes.
7. **Auditoría append-only:** UPDATE/DELETE/TRUNCATE rechazados incluso para `postgres`/`service_role`; un trigger en `cardiolink_user_roles` registra **todo** cambio (también SQL manual: origen `sql`, actor NULL) con antes/después; los pasos que ocurren en Auth se registran con detalle acotado (`codigo`, `paso`, `intento`, ≤ 80 caracteres).

## 3. Cambio obligatorio de la contraseña temporal: del lado servidor, no sólo un modal
- Una cuenta **nueva** (o **restablecida**) queda con `cardiolink_user_roles.active = false` **mientras debe cambiar la contraseña**. Toda la RLS existente exige rol activo ⇒ la cuenta no ve ni escribe nada, aunque su cliente ignore el modal.
- Sólo `cardiolink_usuario_credencial_confirmar_v1` (service_role) levanta esa condición, y la Edge Function la llama **después de cambiar ella misma la contraseña en Auth** para el usuario del JWT verificado. Si el cliente cambia la contraseña por su cuenta (`auth.updateUser`), la cuenta sigue sin acceso hasta pasar por la Edge Function.
- La confirmación activa la cuenta **sólo si correspondía** (`activar_al_confirmar`): una cuenta que el administrador desactivó mientras estaba pendiente no se reactiva sola; reactivarla no salta el cambio obligatorio.
- La contraseña temporal vence (por defecto 72 h; 1–168): vencida, no se confirma y hay que restablecer.
- Estados visibles (`estado`): `activa`, `pendiente_cambio_password`, `desactivada`, `protegida` (owner/admin). La interfaz futura detecta "debés cambiar tu contraseña" con `cardiolink_mi_credencial_v1()` (cualquier cuenta autenticada, sólo la propia).

Consecuencia operativa a conocer: la RPC de asociaciones existente exige rol **activo** en ambas cuentas, así que **una cuenta pendiente no puede asociarse hasta su primer cambio de contraseña**. Se asocia después (una secretaria sin asociaciones no ve documentos de profesionales: comportamiento ya vigente).

## 4. Modelo de datos (3 tablas nuevas, estrictamente necesarias)
| Tabla | Para qué |
|---|---|
| `cardiolink_usuarios_eventos_v1` | Auditoría append-only. `user_id` sin FK (sobrevive al borrado). Sin contraseñas ni hashes. |
| `cardiolink_usuarios_credenciales_v1` | `debe_cambiar`, `activar_al_confirmar`, `emitida_en/por`, `expira_en`, `cambiada_en`. FK a `cardiolink_user_roles` (cascade). |
| `cardiolink_usuarios_altas_v1` | Reservas de alta/incorporación: idempotencia por `solicitud_id`, concurrencia (índices únicos parciales por correo y profesional mientras `reservada`), vigencia (30 min por defecto), no-adopción. |
No se agrega ninguna columna a tablas existentes. Se usan el índice único de `professional_id` (existe en STAGING y Production aunque falta en la migración del repo: el apply lo exige) y el de `cardiolink_user_key`.

## 5. Funciones (23: 8 internas, 5 de lectura, 8 de escritura, 2 de trigger)
| Clase | Función | Quién | Qué hace |
|---|---|---|---|
| Lectura | `cardiolink_usuarios_listar_v1()` | owner/admin autenticado | Todas las cuentas con rol: estado, protegida, profesional (con nombre del catálogo), revisión, credencial, estado de Auth (existe, confirmada, último ingreso, bloqueada), nº de asociaciones. |
| Lectura | `cardiolink_usuarios_cuentas_sin_rol_v1()` | idem | Cuentas de Auth sin rol: incorporable, alta en curso, SSO/anónima/eliminada/bloqueada, coincidencias con usuarios legacy (sugiere rol y profesional). |
| Lectura | `cardiolink_usuarios_profesionales_disponibles_v1()` | idem | Profesionales activos del catálogo (sin `general`, sin vinculados ni reservados). |
| Lectura | `cardiolink_usuarios_historial_v1(user, límite)` | idem | Auditoría reciente (límite 1–200), con el administrador identificado. |
| Propia | `cardiolink_mi_credencial_v1()` | cualquier autenticado | Estado de la propia cuenta (`pendiente_cambio_password`, `debe_cambiar`, vencimiento). |
| Escritura | `cardiolink_usuario_alta_reservar_v1` / `_alta_confirmar_v1` / `_alta_cancelar_v1` | service_role | Alta en dos pasos (ver §2.5). |
| Escritura | `cardiolink_usuario_incorporar_v1` | service_role | Incorporación explícita de una cuenta preexistente (activa por defecto, o pendiente con `p_forzar_cambio`). |
| Escritura | `cardiolink_usuario_estado_v1` | service_role | Activar/desactivar (idempotente por estado objetivo; revisión obligatoria en un cambio real). |
| Escritura | `cardiolink_usuario_credencial_emitir_v1` | service_role | Restablecimiento: cuenta sin acceso hasta que el titular cambie la nueva contraseña (SQL primero, Auth después). |
| Escritura | `cardiolink_usuario_credencial_confirmar_v1` | service_role | Confirma el cambio (idempotente; respeta vencimiento y `activar_al_confirmar`). |
| Escritura | `cardiolink_usuario_evento_auth_v1` | service_role | Registra pasos de Auth (bloqueo, desbloqueo, contraseña, creación, compensación). |
| Interna | actor_ok, login, estado_calc, catalogo, legacy_coincidencias, legacy_choque, ctx, evento | (sin acceso de clientes) | Helpers. |
Códigos de error estables (`SQLSTATE` + `HINT`): `ACTOR_NO_AUTORIZADO`, `CUENTA_PROTEGIDA`, `PARAMETRO`, `USUARIO_INVALIDO`, `PROFESIONAL_INVALIDO`, `PROFESIONAL_OCUPADO`, `USUARIO_EXISTE`, `CUENTA_AUTH_EXISTE`, `ALTA_EN_CURSO`, `SOLICITUD_DISTINTA`, `CHOQUE_LEGACY`, `CUENTA_AUTH_INVALIDA`, `CUENTA_PREEXISTENTE`, `CUENTA_BLOQUEADA`, `CONFIRMACION_NO_COINCIDE`, `RESERVA_VENCIDA`, `CREDENCIAL_VENCIDA`, `ESTADO`, `NO_ENCONTRADO`, `REVISION` (40001).

## 6. Concurrencia, idempotencia y recuperación
- **Idempotencia:** alta e incorporación por `solicitud_id` (mismos parámetros → `repetida`; otros → `SOLICITUD_DISTINTA`); activar/desactivar por **estado objetivo** (si ya está, `cambio:false` aunque la revisión sea vieja); confirmar y cancelar repetibles.
- **Concurrencia:** `FOR UPDATE` sobre la fila de rol, advisory lock por correo, índices únicos parciales (reservas), `p_revision_esperada` obligatoria en un cambio real (40001 `REVISION`: recargar y reintentar).
- **Orden y recuperación (la dirección segura primero):** desactivar = SQL (corta todo el acceso por RLS) → Auth (bloqueo); si Auth falla la cuenta ya está sin acceso y se reintenta. Reactivar = Auth (desbloqueo) → SQL (otorga acceso, último paso). Restablecer = SQL (sin acceso) → Auth (nueva contraseña). Cambiar contraseña = Auth → SQL (confirmar). Alta = reservar → crear en Auth → confirmar; si falla la creación se cancela la reserva; si falla la confirmación, la cuenta de Auth queda **huérfana e inofensiva** (sin rol) y el administrador decide con `incorporar` o la elimina por el panel (la interfaz no borra cuentas). Los estados ambiguos son visibles en el listado (`estado` + `auth.bloqueada`).

## 7. Relación con la configuración legacy (sin tocarla)
- **No se escribe `__cardiolink_config_v1`** (hash idéntico tras la suite; comprobado también por el texto de las funciones). El dueño/admin la guarda entera con un `upsert` ciego (`app.js`), así que una escritura del servidor se pisaría; además la identidad de backend ya alcanza: médico (perfil `usr_sin_config` + nombre del catálogo) y secretaría (`backend_secretaria`).
- Sólo se **lee** el catálogo de profesionales y los usuarios legacy: un login que ya figura en la configuración (por usuario, id o alias) sólo se acepta con el **mismo rol y el mismo profesional** (`CHOQUE_LEGACY`); p. ej. `matias`/`humberto` no pueden crearse como secretaria.
- Limitación conocida (fuera de alcance): una secretaria nueva no aparece como destinatario individual en el directorio de mensajería (que sólo lista usuarios de la configuración y médicos).
- El formulario legacy `agregarUsuarioSistema()` se neutraliza en el Bloque de interfaz (no aquí).

## 8. Humberto (sin modificar su cuenta ahora)
La cuenta de Auth del usuario legacy `humberto` (correo de dominio interno `.local`) existe sin rol (último ingreso 21/09/2026). Con este módulo: aparece en `cuentas_sin_rol` con `coincidencias_legacy` = usuario `humberto` (médico, `humberto_drago`); el administrador usa `incorporar` con su correo reescrito, rol `medico` y profesional `humberto_drago` (el catálogo debe tenerlo activo; Lucas está inactivo en Production). Por defecto queda **activo** (conserva su contraseña); con `p_forzar_cambio=true` queda pendiente. El ensayo prueba este caso con una cuenta sintética (alias legacy `drago`); ninguna cuenta real se toca.

## 9. Procedimiento (cada paso con autorización explícita)
1. **STAGING, solo lectura:** `checks.sql` → `aplicado=false`, `precondiciones_ok=true` (verificado hoy en STAGING) + foto por hash de políticas, privilegios, funciones, roles, asociaciones y configuración (la del ensayo generado).
2. **STAGING, ensayo reversible:** pegar `ensayo_reversible.sql` → debe terminar en `ENSAYO_USUARIOS_OK: N bloques …` (aplica, prueba, hace rollback y compara; todo se revierte; usa cuentas sintéticas, no reales).
3. **STAGING, aplicar** `pending_review_usuarios_v1.sql` → `checks.sql` (`aplicado=true`, 3 tablas con RLS, 23 funciones, `grants_ok`, `search_path_fijo_en_todas`, 2 triggers en `user_roles`) → misma foto: sólo cambian las tablas/funciones nuevas.
4. Production: sólo con la Edge Function y la interfaz listas (Bloques 2-3) y autorización aparte; ensayo reversible previo en ventana de poco uso.
5. **Rollback:** `pending_review_usuarios_v1_rollback.sql` (se niega si hay auditoría o credenciales, salvo `SET LOCAL cardiolink.rollback_confirmado = 'si'`; revisar antes las cuentas pendientes de cambio).

## 10. QA realizado (local, PostgreSQL real vía PGlite; `tests/qa-usuarios-v1/`)
- `sql-qa.html`: apply con pre/postcondiciones sobre el estado de Production, re-apply rechazado, nada existente cambia (hash), rollback exacto y se niega con datos, ciclos apply→rollback→apply, precondiciones que abortan (sin índice, con privilegios abiertos, sin p1).
- `ensayo-qa.html`: el ensayo **generado** (11 bloques, 172 aserciones —varias dentro de bucles— positivas y negativas: privilegios, autorización, alta/reserva/confirmación, no adopción, incorporación, ciclo de vida y contraseña temporal, concurrencia, protección owner/admin, lecturas, auditoría, ausencia de secretos y de escrituras en Auth/config) + 8 pruebas negativas por mutación (la suite FALLA si se debilita una defensa).
- Compatibilidad con STAGING verificada en solo lectura (columnas de `auth.users`, índices, catálogo y usuarios legacy, PostgreSQL 17.6).

## 11. Límites y decisiones pendientes
- No hay Edge Function ni interfaz (contrato en `pending_review_usuarios_v1_CONTRATO_EDGE.md`). Production queda sin tocar.
- **`jwt_expiry` de Production ≈ 7,8 h:** tras desactivar, el token vivo sigue 7,8 h; la RLS lo corta de inmediato (cuenta sin rol activo = sin acceso, padrón incluido tras el Bloque 0B), pero el bloqueo de renovación depende de la Edge Function. Recomendación: bajar el vencimiento del JWT en Auth (decisión del Dueño, fuera de este bloque).
- Decidir: vigencia por defecto de la contraseña temporal (72 h) y de la reserva de alta (30 min); si Humberto se incorpora activo (recomendado) o con cambio obligatorio.
