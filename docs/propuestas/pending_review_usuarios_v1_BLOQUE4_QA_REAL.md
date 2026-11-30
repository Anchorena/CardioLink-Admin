# Gestión de usuarios V1 · Bloque 4 · QA REAL contra STAGING (2026-11-26)

Entorno: app del worktree compilada **sólo en el scratchpad** con la URL y la clave publicable de STAGING (`yslhwdlzdknhskawqrtv`) y servida en `http://127.0.0.1:9321/index.html` (el `app.js` del repo sigue apuntando a Production y no contiene la URL ni la clave de STAGING; comprobado por el script de compilación). `admin-users` v7. Cuentas sintéticas `qa4a_*` (1 administrador por fixture SQL; médicos, secretarias y negativos creados desde la propia interfaz). Sin SQL de esquema, sin redeploy, sin cambios de sesiones/Storage/`jwt_expiry`, sin Production, sin Humberto, sin habilitar incorporación, sin multicentro, sin commit. Las cuentas reales (Dueño, médico y secretaria de STAGING) no se tocaron: sus ingresos los probás vos (ver sección 9).

## 1. Checks previos (todo OK)
Rama `feat/gestion-usuarios-v1`; project-ref STAGING; `admin-users` v7 (hash `a65ee1b5…`, las otras 7 funciones sin cambios); concesión atómica `con_concesion`; gancho `pgrst.db_pre_request=cardiolink_usuarios_guard_token_v1`; política restrictiva de Storage (9 políticas, 6 permisivas, `storage=true`); pool 0 activas / 0 bloqueadas / 4 conexiones; foto de 24 claves tomada antes de empezar.

## 2. PASS/FAIL por flujo
| Flujo | Resultado | Evidencia |
|---|---|---|
| Login existente: Administrador (sintético) | **PASS** | perfil, navegación, permisos y sincronización normales; orden de red: `token` → `cardiolink_mi_credencial_v1` → identidad/rol → lecturas clínicas |
| Login existente: Dueño, Médico real y Secretaría real | **PENDIENTE de tu prueba manual** | no se usan contraseñas reales; los equivalentes sintéticos de Médico y Secretaría pasan |
| Circuito completo del **médico** (14 pasos) | **PASS** | ver sección 3 |
| Circuito completo de la **secretaria** | **PASS** | ver sección 4 |
| Primer ingreso · temporal vencida | **PASS** | "Tu contraseña temporal venció…"; sin panel, sesión local cerrada, 0 datos |
| Primer ingreso · cuenta desactivada | **PASS** | Auth la rechaza ("Usuario o contraseña incorrectos."); 0 datos |
| Primer ingreso · error de red al verificar | **PASS** | pantalla "No pudimos verificar tu cuenta" con *Reintentar / Cerrar sesión*; no se habilita; al reintentar con respuesta real aparece el panel |
| Primer ingreso · recarga y cierre/reapertura durante el cambio | **PASS** | la sesión persiste en el navegador; al recargar la verificación vuelve a exigir el cambio; `usuarioSupabase` sigue sin asignarse (el cierre del navegador es el mismo camino: sesión reanudada) |
| Primer ingreso · sesión revocada | **PASS (real)** | un administrador restableció la cuenta en otra pestaña: con el panel abierto, guardar devuelve "Tu sesión ya no es válida. Ingresá de nuevo." y la contraseña nueva NO se aplicó; con sesión activa, `PT401 TOKEN_REVOCADO` y, al recargar, "Tu sesión ya no es válida." |
| Primer ingreso · confirmación fallida | **PASS** | si la verificación posterior no confirma (sigue pendiente) el panel se mantiene: "El servidor todavía no confirmó el cambio." |
| Primer ingreso · estado de credencial desconocido | **PASS** | fail-closed: "No se pudo verificar el estado de tu cuenta."; sin sesión local |
| Primer ingreso · reintento después de un error | **PASS con observación** | error de red al guardar → panel vigente y reintento seguro; reintentar un cambio que el servidor ya aplicó devuelve "Tu cuenta ya no tiene un cambio pendiente. Ingresá de nuevo." y con la contraseña elegida se entra (seguro; ver hallazgo H2) |
| Cuenta pendiente sin datos por API directa | **PASS** | con el token de la cuenta pendiente: `cardiolink_pacientes`, `hc_resumen`, `hc_evoluciones`, `atenciones`, `copias_facturacion` = 0 filas y Storage = 0 objetos (STAGING tiene 32 pacientes, 69 atenciones) |
| Sin datos de otra sesión | **PASS** | al ingresar otro usuario cambia `cardiolink_cache_owner_v1` y el médico queda con sus 2 atenciones (la caché de 68 de la sesión anterior no se muestra); con el panel abierto `data.pacientes=0` y `usuarioSupabase=null` |
| Contraseña propia · Médico / Secretaría / Administrador | **PASS** | actual incorrecta ("La contraseña actual no es correcta."), nueva inválida y no coincidente (botón deshabilitado), éxito ("Contraseña actualizada. Tus otras sesiones se cerraron…"), sesión vigente (`getUser`), campos vacíos, ingreso con la nueva y rechazo de la anterior |
| Contraseña propia · Dueño | **PENDIENTE de tu prueba manual** | no hay fixture seguro de dueño (un `owner` sintético tendría acceso total); `cambiar_password_propia` es independiente del rol y pasó con otros 3 roles |
| Perfil: sin "Perfil no configurado" | **PASS** | médico (lucas, rogelio), secretaria y administrador sintético: ninguno lo muestra; el administrador sin entrada heredada ni professional_id usa el perfil del servidor (`backend_admin_qa4a_adm`) |
| `config.usuarios` / `data.usuarios` no se escriben | **PASS** | `data.usuarios` idéntica (6 entradas) tras todo; invocar los 3 puntos de entrada heredados no escribe nada; la foto final tiene idéntica la configuración |
| Asociaciones: secretaria con varios médicos, desde ambos perfiles, desasociar/reasociar | **PASS** | secretaria → 2 médicos; desde el médico se desasocia ("Sin secretaria asignada") y se reasocia; contadores y detalle se refrescan |
| Asociaciones conservadas al desactivar | **PASS** | tras desactivar a la secretaria sus 2 asociaciones siguen `activo=true`; reactivar vuelve a "2 profesionales" |
| Permisos efectivos según asociaciones | **PASS en lo asociativo; ver H3** | `cardiolink_profesionales_autorizados_secretaria_v1` pasa de `[]` a `["lucas_drago","rogelio"]`; secretaria sin HC (0 filas) y sin acceso a `usuarios_listar` (42501) |
| Legado neutralizado | **PASS** | los 7 campos/botones deshabilitados; `agregarUsuarioSistema`, `limpiarUsuariosDuplicados` y `loadUserForm3101` invocadas directamente muestran el aviso y no escriben; sección plegada; datos y dependencias intactos |
| Evidencia para ocultar el panel de asociaciones heredado | **Presentada** | las asociaciones nuevas funcionan en ambos sentidos, se preservan al desactivar y se reflejan en la RPC de autorizados: se puede poner `OCULTAR_ASOCIACIONES_LEGADO=true` cuando lo apruebes (no se hizo) |
| Ajustes visuales | **PASS** | usuario sugerido editable (`lucas.drago`, editable a `qa4a_med`); Crear deshabilitado sin datos; nombres reales + `@usuario`; sin `@cardiolink.local` ni ids técnicos; fechas `DD/MM/AAAA HH:mm` 24 h; Guardar sólo con cambios; modal propio de cierre sin copiar (sin `confirm()`); historial real agrupado ("Incluye 3 registros del mismo restablecimiento", los 3 visibles al desplegar); modal sin desborde (657/657 px a 683 px de ancho) en claro y oscuro (`body.dark`) |
| Sin contraseñas persistidas | **PASS** | búsqueda de las 13 contraseñas de la tanda en localStorage, sessionStorage, IndexedDB (`cardiolink_sellado_v1`), Cache Storage y cookies: 0 coincidencias |

## 3. Circuito del médico (`qa4a_med`, profesional `lucas_drago`)
1 elegir profesional disponible (3 ofrecidos, por nombre) → 2 crear (3,9 s) → 3 temporal mostrada una vez (copia/cierre con modal propio) → 4 cerrar sesión del administrador → 5 ingresar con la temporal → 6 **"Configurá tu contraseña"**; antes del cambio sólo salió `token` y `cardiolink_mi_credencial_v1` → 7 sin datos clínicos (API directa: 0 filas) → 8 contraseña definitiva (débil/usuario/no coincide: botón deshabilitado) → 9 activación confirmada por el servidor (`mi_credencial`) → 10 accede (32 pacientes) → 11 perfil "Dr. Drago Lucas · Médico" sin "Perfil no configurado"; trabaja **sin secretaria** → 12 cerrar sesión → 13 ingreso con la definitiva → 14 la temporal anterior queda rechazada.

## 4. Circuito de la secretaria (`qa4a_sec`)
Cambio obligatorio y activación correctos; perfil "Secretaría" reconocible (`backend_secretaria`); **antes de asociar**: `autorizados=[]`, sin HC; con asociaciones a 2 médicos: `autorizados=[lucas_drago, rogelio]`; sin acceso al módulo de usuarios (42501 / tarjeta oculta); contraseña propia OK.

## 5. Hallazgos
- **H1 (corregido, frontend) · lecturas clínicas antes del cambio obligatorio.** Con una cuenta pendiente, `app.js` asignaba `usuarioSupabase` *antes* de verificar y la carga clínica automática (`listo410()`, sondeo cada 500 ms) disparaba `cardiolink_pacientes`, `hc_resumen` y `hc_evoluciones`. El servidor las respondía vacías (RLS), pero no debían salir. Corrección mínima: `usuarioSupabase` se asigna recién cuando el servidor confirma la cuenta (ingreso y reanudación); `verificarPrimerIngresoV1(email)` recibe el correo. Verificado en STAGING: antes del cambio sólo `token` + `mi_credencial`. Pruebas actualizadas (`tests/primer-ingreso-v1.js` +1, `tests/usuarios-permisos-v1.js`); `app.js?v=40134-usuarios-b4`.
- **H2 (informativo)** · reintentar un cambio que el servidor ya aplicó (respuesta perdida) cierra la sesión con "Ingresá de nuevo"; es seguro y la contraseña elegida funciona, pero no completa el ingreso sola. No es un cambio de backend.
- **H3 (preexistente, informativo)** · la secretaria recibe **todas** las filas de `cardiolink_atenciones` por API (69, también antes de asociar) y la app las muestra (68 locales) aunque la asociación sólo le autoriza 2 profesionales: la política heredada de atenciones no usa las asociaciones. Es el pendiente "Parte B de seguridad legacy" ya registrado; no lo introduce este bloque.
- **H4 (informativo)** · con la sesión revocada, el modal de contraseña propia puede mostrar "No tenés permiso para esta operación." (403) en lugar de "sesión inválida". Texto menor; no hay cambio de seguridad.
- **H5 (observación)** · en el primer ingreso de la cuenta creada por fixture SQL se vio un 401 transitorio en la primera carga de pacientes (antes de H1); no se reprodujo en más de 25 ingresos posteriores, incluidas cuentas creadas por `admin-users`. No se investiga: es propio de un fixture SQL.

## 6. Nombres de secretarias · resumen A / B / C (NO se aplicó ninguna; sin SQL ni redeploy)
| | **A · columnas `nombre`/`apellido` en `cardiolink_user_roles`** | **B · `app_metadata` de Auth** | **C · mostrar `config.usuarios[].nombre`** |
|---|---|---|---|
| Fuente | Tabla de roles (servidor) | `auth.users` (servidor) | Configuración heredada (local) |
| Cambios | 1 migración aditiva + función de escritura + `listar` devuelve los campos + `admin-users` v8 (`crear_usuario` con nombre y acción `editar_nombre`) + ~40 líneas de UI | `admin-users` v8 escribe `app_metadata`; la RPC lee `auth`; sin tabla nueva | Sólo UI (leer por usuario) |
| Seguridad | Sólo `service_role`; actor admin/owner, revisión optimista, auditoría; la persona no puede editarlo | Sólo servidor (no `user_metadata`); sin revisión ni auditoría propia | Sin garantías: puede faltar, estar desactualizado o coincidir por alias |
| Persistencia | Fila de rol, auditada | En Auth, sin nuestra auditoría | Configuración local sincronizada (pisable) |
| Compatibilidad legacy | Total (campos nuevos al final del JSON; clientes viejos los ignoran) | Total | Mezcla dos fuentes |
| Futuro multicentro | Bien si luego se pasa a una tabla de personas; coherente con roles por centro | Naturalmente por persona | Mala: la configuración es por centro |
| **Recomendación** | **A**: única que da validación, auditoría y revisión en el servidor | menos recomendable | no recomendable |
Detalle y rollback en `pending_review_usuarios_v1_BLOQUE4_PROPUESTA_NOMBRES.md`.

## 7. Suites preexistentes (registro; sin corregir ni reclasificar)
**Nueve suites que fallan también en `HEAD`** (copia limpia sin los cambios del bloque; pendiente evaluar cada una antes del cierre de Production, sin dar por hecho si son defectos funcionales o expectativas desactualizadas): `tests/pacientes-backfill-sync.js` · `tests/solicitudes-turno-presentacion.js` · `tests/mensajeria-medico-remitente-v1.js` (casos 7 a 11) · `tests/aranceles-v2.js` (U5) · `tests/copias-facturacion-v1.js` (S1) · `tests/documentos-qr-v2a-f2.js` (estático) · `tests/documentos-verificacion-publica-v2a-f3.js` (hostname) · `tests/documentos-seguridad-4c1.js` (F15) · `tests/proyeccion-cobros-v1.js` (P9). Ninguna aserción se modificó.
**Requieren Node real (CI)**: no corren en el adaptador del navegador (`node:vm` / `require.resolve`): `tests/finanzas-v5-seguridad-local.js`, `tests/finanzas-v5-no-cobrar-extra-modal.js`, `tests/finanzas-v5-produccion-solo-lectura.js`, `tests/finanzas-v5-rango-mensual.js`, `tests/portal-frontend.js`; además `tests/run-bloque4c1.js` no se ejecutó. Varias de las nueve podrían deberse también al adaptador: confirmarlas con Node real.

## 8. Limpieza e integridad final
7 cuentas sintéticas eliminadas (roles, credenciales, altas, asociaciones; sesiones e identidades en cascada); residuo `qa4a` = 0 en cuentas, roles y altas; credenciales/revocaciones/asociaciones huérfanas = 0. **Auditoría conservada**: eventos de usuarios 661 → 727 y de asociaciones 18 → 22. Foto de 24 claves idéntica a la inicial salvo ese registro de auditoría de asociaciones (configuración, pacientes 32, roles 3, cuentas reales 3, asociaciones 2, Storage 53 objetos y políticas 9 sin cambios). `admin-users` v7 y las otras 7 funciones sin cambios; gancho, concesión y política de Storage intactos; pool 0 activas / 0 bloqueadas / 4 conexiones. Contraseñas sintéticas de la tanda borradas del scratchpad.

## 9. Tu prueba manual
Aplicación local (STAGING): **http://127.0.0.1:9321/index.html** (copia en el scratchpad; sigue sirviéndose). Pendiente de tu parte, **sin cambiar contraseñas reales**: ingreso de Dueño, Médico y Secretaría reales (carga de perfil, navegación, permisos, sincronización); abrir Configuración › Usuarios y permisos como Dueño y revisar listado, detalle, historial y asociaciones.

## 10. Bloqueantes reales
Ninguno de código. Para seguir: decisión sobre A/B/C (A y B requieren SQL y redeploy: no se hacen sin autorización), evaluación de las 9 suites y de Node real antes de Production, y tu autorización para cerrar el Bloque 4. El Bloque 5 no se inició.
