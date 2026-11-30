# Gestión de usuarios V1 · Bloque 4 · Cierre del Bloque 3, primer ingreso, contraseña propia, perfil y legado (implementado LOCALMENTE; sin commit/push/deploy; nada aplicado a STAGING ni a Production)

Rama `feat/gestion-usuarios-v1`. Sin SQL adicional, sin redeploy de Edge Functions, sin cambios de sesiones/Storage/`jwt_expiry`, sin Production, sin Humberto, sin multicentro. Usa `admin-users` v7 y el contrato aprobado. Bloque 5 no iniciado.

## 1. Ajustes visuales pedidos (sin rediseñar)
- **Listado**: el médico muestra su nombre real (catálogo de profesionales) con el usuario como dato secundario (`@usuario`); la secretaria muestra su usuario como nombre y **no lo repite**; ninguna fila muestra el dominio técnico; asociaciones con texto claro ("Sin secretaria asignada", "Sin profesionales asociados", "1 profesional", "2 secretarias", "Al activarse"); contadores, colores, filtros y **Cuentas sin vincular** intactos.
- **Nuevo usuario**: al elegir el profesional se **sugiere** un usuario `nombre.apellido` (editable; nunca pisa lo escrito a mano; una sugerencia no editada se reemplaza por la del nuevo profesional); los profesionales se listan por nombre, sin identificadores (el id sólo se agrega si dos comparten nombre); **Crear usuario** queda deshabilitado mientras falten datos obligatorios; usuario de 3 a 32 caracteres con ejemplo `juan.perez`; la ayuda ya no muestra la cuenta técnica.
- **Detalle**: encabezado con nombre y usuario secundario; sin `@cardiolink.local`; "Profesional vinculado" sólo para médicos y con el nombre real; fechas `DD/MM/AAAA HH:mm` de 24 h; **Desactivar** en rojo; el modal no desborda horizontalmente (ancho máximo propio, probado).
- **Asociaciones**: nombres reales y usuario secundario, sin IDs; selección múltiple; **Guardar** deshabilitado sin cambios (y vuelve a deshabilitarse si se deshace el cambio o tras guardar); tras guardar se refrescan listado **y** detalle con lo que confirma el servidor; las RPC aprobadas no se modificaron.
- **Confirmaciones**: se reemplazó el `confirm()` nativo de "cerrar sin copiar la contraseña" por un modal propio ("¿Cerrar sin copiar la contraseña?" · *Volver* / *Cerrar sin copiar*), con foco, Escape y el mismo aviso de seguridad.
- **Historial**: los registros de **un** restablecimiento se muestran como una entrada "Contraseña temporal emitida" (motivo del administrador) con un detalle plegable "Incluye 3 registros del mismo restablecimiento". Agrupa **sólo** con certeza (consecutivos, mismo usuario y actor, última emisión = "revocación final" del servidor, ≤ 120 s); si no, muestra los registros sueltos. **No se oculta, borra ni modifica ningún registro**: los originales siguen visibles dentro del detalle.
- **Identificación de la secretaria por nombre y apellido**: **NO implementado a propósito**. El servidor no guarda ese dato; hace falta SQL/Auth. Propuesta mínima y comparación de opciones en `pending_review_usuarios_v1_BLOQUE4_PROPUESTA_NOMBRES.md`. La interfaz no simula persistencia ni usa `config.usuarios` como autoridad.

## 2. Primer ingreso: cómo se integra con el login existente
Módulo nuevo `cardiolink-primer-ingreso-v1.js` (se carga **antes** de `app.js`, después del núcleo puro; mismo patrón que `cardiolink-seguridad-local-v1.js`). `app.js` lo llama en **dos** puntos mínimos, y nada clínico se carga hasta que la verificación termina bien:
1. **Al iniciar sesión** (`intentarLogin`): `signInWithPassword` → `verificarPrimerIngresoV1()` → sólo si el servidor confirma, se sella la clave derivada local (con la contraseña **nueva** si hubo cambio) y sigue `cargarPermisoBackendRoles()` → atenciones → `init()`.
2. **Al reanudar una sesión guardada** (`loginSupabase`): la misma verificación **antes** de devolver `true`. Si falla: `signOut({scope:'local'})` (no borra datos locales), vuelve a la pantalla de ingreso con el motivo.

La verificación lee `cardiolink_mi_credencial_v1` (el **servidor** manda; el panel visual es sólo ayuda: la cuenta pendiente ya está sin acceso a datos por RLS con `active=false`):

| Estado del servidor | Resultado |
|---|---|
| `activa` / `protegida` / `sin_rol` | Se habilita (sin_rol = cuenta no gestionada: comportamiento anterior) |
| `pendiente_cambio_password` | Pantalla completa "Configurá tu contraseña" (sin Escape, sin salida que habilite); `cambiar_password_obligatorio` (sólo `password_nueva`); tras la confirmación vuelve a verificar el estado y la sesión; si el servidor pide `requiere_reingreso` renueva la sesión con la contraseña nueva |
| `password_temporal_vencida` o pendiente con `vencida` | No se habilita: "Tu contraseña temporal venció. Pedile a quien administra el sistema que la restablezca." |
| `desactivada` | No se habilita: "Tu cuenta está desactivada…" |
| estado desconocido / módulo sin cliente | **Fail-closed**: no se habilita |
| sesión revocada o inválida (401/PT401/TOKEN_REVOCADO) | No se habilita: "Tu sesión ya no es válida. Ingresá de nuevo." |
| error de red | Pantalla bloqueante con *Reintentar* / *Cerrar sesión*; **nunca** habilita sin respuesta |

Casos del cambio: contraseña rechazada (PASSWORD_DEBIL) → mensaje y campos editables; **resultado incierto** (red al guardar) → el panel sigue y avisa que reintentar con la misma contraseña es seguro (el servidor detecta el reintento); el servidor no confirma (sigue pendiente) → no se habilita; temporal vencida / restablecida mientras tanto / sin cambio pendiente / sesión inválida → cierra la sesión local con el motivo; **recarga o cierre/reapertura con el cambio interrumpido** → vuelve a exigirlo (el estado vive en el servidor, no en el navegador); cambio ya aplicado y respuesta perdida → la siguiente verificación ve la cuenta activa y no lo repite.
Seguridad: la contraseña vive sólo en los campos y en variables locales (se vacían al terminar); no hay `localStorage`/`sessionStorage`/IndexedDB/cookies/caché/consola (probado con espías). Datos locales preexistentes: no se tocan al cerrar la sesión local; la separación entre usuarios sigue siendo la existente (claves por `uid`, bloqueo de sesión ajena): como la verificación ocurre **antes** de cargar nada, una cuenta rechazada no ve ni carga datos de otra sesión.

## 3. Cambio de contraseña propia (Mi perfil · Dueño/Administrador/Médico/Secretaría)
Botón "Cambiar contraseña" junto al usuario de la sesión (oculto sin sesión). Tres campos (actual, nueva, confirmar), requisitos reales del servidor, `cambiar_password_propia` con `password_actual` + `password_nueva`; el servidor reautentica y cierra las otras sesiones. Tras el éxito se **verifica que la sesión siga vigente** (`getUser`) o se **renueva** si el servidor pide reingreso; si no queda válida se informa y se ofrece "Ingresar de nuevo" (no se afirma que todo salió bien). La clave derivada local se renueva con la nueva contraseña; no se guarda la contraseña en ningún lado. Se quitó el flujo obligatorio de este módulo (lo resuelve el módulo de primer ingreso).

## 4. "Perfil no configurado": solución
Causa: una cuenta creada con el módulo nuevo no tiene entrada en `config.usuarios` y `perfilUsuarioActual()` caía a `usr_sin_config`. Ahora, **antes** de ese fallback, `perfilDesdeServidorV1()` arma un perfil **sólo en memoria** desde la identidad que confirma el servidor (rol backend, `professional_id`, nombre del catálogo) mediante `perfilServidor()` (función pura, probada). No escribe `config.usuarios`, no duplica nada y **no concede permisos** (siguen saliendo de `rolBaseUsuarioActual()`/backend). **Candados fail-closed** (los que ya fijaba `tests/perfil-medico-professional-id-v1.js`, que sigue pasando sin cambiar ninguna aserción previa): para un médico sólo se arma si el profesional existe en el catálogo, no es el del dueño (`matias`) y **ninguna** entrada heredada lo referencia (si existe —activa, desactivada o de otro rol— manda la configuración heredada o el perfil mínimo); además usa el id canónico del catálogo y no falla fuera del navegador (`typeof window`). Resultados: médico nuevo (con profesional) → perfil de médico con su nombre; Dueño existente y Administrador → perfil por backend/legado como antes; médico sin profesional vinculado → sin perfil inventado (cae al mínimo); **secretaria** → perfil mínimo existente (sin rol de datos clínicos; su nombre real depende de la propuesta de nombres). Se verificó en pruebas puras + análisis de `app.js`; la comprobación en pantalla con cuentas reales queda en el plan de QA (sección 8). Compatibilidad: la lectura de `data.usuarios` y los alias heredados no cambiaron.

## 5. Estado del legado
- **Una sola interfaz operativa**: Usuarios y permisos. Lectura de `data.usuarios`/`config.usuarios` intacta (perfiles, mensajería, agenda, comunicaciones, sincronización, config-v1).
- **Alta heredada neutralizada en el punto de entrada, no sólo con CSS**: `agregarUsuarioSistema`, `limpiarUsuariosDuplicados` y `loadUserForm3101` quedan detrás de `ALTA_USUARIO_LEGACY_HABILITADA=false` (muestran un aviso y no escriben). Reversión de emergencia: una constante a `true` (el código original sigue debajo). La interfaz además deshabilita campos y botones del formulario heredado.
- **Información heredada**: dentro de un `<details>` plegado "Compatibilidad: configuración heredada de usuarios (sólo lectura)", con aviso de dónde se administra ahora.
- **Panel de asociaciones heredado**: se mantiene visible con una nota ("se administran desde el detalle de cada médico o secretaria"); se ocultará (`OCULTAR_ASOCIACIONES_LEGADO=true`) **sólo** después de verificar la integración nueva en STAGING.
- **No se borró ningún dato histórico.**

## 6. Inventario de archivos del Bloque 4
Nuevos: `cardiolink-primer-ingreso-v1.js`, `tests/primer-ingreso-v1.js`, `tests/qa-usuarios-v1/primer-ingreso-qa.html`, este documento y `pending_review_usuarios_v1_BLOQUE4_PROPUESTA_NOMBRES.md`.
Modificados en el Bloque 4: `app.js` (+58/−5: dos llamadas de verificación en el login, `perfilDesdeServidorV1`, neutralización del alta heredada), `cardiolink-usuarios-permisos-core-v1.js` y `cardiolink-usuarios-permisos-v1.js` (textos, listado, detalle, Nuevo usuario, asociaciones, modal de cierre, historial agrupado, contraseña propia, legado), `cardiolink-usuarios-permisos-v1.css`, `index.html` (orden y versiones de scripts), `sw.js` (caché `cardiolink-v4.1.0-usuarios-v1-b4`, `app.js?v=40133-usuarios-b4`), `tests/usuarios-permisos-v1.js`, `tests/qa-usuarios-v1/ui-usuarios-*` y `ejecutar-suite-node.html`.
Tests existentes tocados: `tests/perfil-medico-professional-id-v1.js` (**sólo se agregó**: el adaptador carga el módulo real y 3 casos nuevos —médico nuevo sin entrada heredada, el perfil del servidor no pisa a la configuración heredada, administrador sin entrada—; los casos 1 a 5 y 4b quedaron intactos y pasan), `tests/config-v1a-presentacion.js` (expectativas **obsoletas confirmadas**: fijaban `?v=1a` y contaban un comentario HTML como carga; ahora verifican el orden y una sola etiqueta `<script>`) y `tests/identidad-protegida-v1.js` (la versión de `app.js` se valida con patrón numérico, no con un valor fijo). No se debilitó ninguna prueba.

## 7. Pruebas locales (sin Supabase) · resultados
| Suite | Qué cubre | Resultado |
|---|---|---|
| `ui-usuarios-qa.html` | interfaz completa contra el servidor simulado | **25/25** |
| `ui-usuarios-qa.html?permiso=0` | modo sin permiso (tarjeta oculta, 0 llamadas) | **1/1** |
| `ui-usuarios-mutaciones.html` | 2 líneas base + 16 mutaciones (debilitar una defensa debe fallar) | **18/18** |
| `primer-ingreso-qa.html` | módulo de primer ingreso (todos los estados, red, reingreso, recarga, sin almacenamiento) | **21/21** |
| `tests/primer-ingreso-v1.js` | integración con `app.js` / `index.html` / `sw.js`, alta heredada neutralizada | **11/11** |
| `tests/usuarios-permisos-v1.js` | núcleo puro de la interfaz | **34/34** |
| `tests/perfil-medico-professional-id-v1.js` | perfil (código real de `app.js`), con 3 casos nuevos | **10/10** |
| `tests/config-v1a-presentacion.js`, `identidad-protegida-v1.js`, `asociaciones-ui-v1.js`, `config-secretaria-v1.js`, `prerrequisitos-seguridad-clinica-v1.js`, `carga-paginada-v1.js`, `documentos-fecha-hora-v1.js`, `documentos-pdf-imagenes-v1.js`, `documentos-reposo-laboral-v1.js`, `documentos-sesion-vencida-v1.js`, `documentos-guardar-imprimir-enviar-v1.js` | regresión de zonas que leen `app.js`/`index.html`/`sw.js` | **todas PASS** (9, 12, 21, 62, 9, 26, 11, 8, 7, 11, 15) |

Cobertura: login habitual, primer ingreso, cuenta pendiente sin datos clínicos, temporal vencida, cambio obligatorio correcto y con error, cambio propio, recuperación tras recarga, sesión revocada, perfil nuevo, asociaciones múltiples, médico independiente, secretaria sin asociaciones, alta heredada neutralizada, permisos por rol, sin filtraciones entre sesiones, sin persistencia de contraseñas y modales/accesibilidad.

**Suites que fallan, con la MISMA falla en `HEAD` (copia limpia sin los cambios de este bloque, comprobado): no son regresiones del Bloque 4 y no se tocaron.** `pacientes-backfill-sync.js` (espera `saveConfig(); saveAtenciones();` y el código hace `saveConfig(); if(vinculadas) saveAtenciones();`), `solicitudes-turno-presentacion.js` (`/grant[^;]*delete/i` contra la migración `20260819180000_…`), `mensajeria-medico-remitente-v1.js` casos 7 a 11 (`claveSegV1` queda fuera del tramo que el test extrae de `app.js`), `aranceles-v2.js` U5, `copias-facturacion-v1.js` S1, `documentos-qr-v2a-f2.js` (estático), `documentos-verificacion-publica-v2a-f3.js` (hostname), `documentos-seguridad-4c1.js` F15 (documentación), `proyeccion-cobros-v1.js` P9. Varias podrían deberse además al adaptador (sin `readdirSync`/`node:vm`); con Node real (CI) conviene confirmarlas. No ejecutables en el adaptador: `finanzas-v5-seguridad-local`, `finanzas-v5-no-cobrar-extra-modal`, `finanzas-v5-produccion-solo-lectura`, `finanzas-v5-rango-mensual` (`node:vm`) y `portal-frontend` (`require.resolve`).
**Límite honesto:** este equipo no tiene Node; todo corrió en el navegador (Chrome headless y panel). La parte del login de `app.js` se verificó por análisis del código y por pruebas del módulo, no ejecutando el arranque real completo: eso es lo que cubre el QA en STAGING (sección 8).

## 8. Plan de QA dirigido en STAGING (NO ejecutado; espera tu autorización)
Entorno: copia de la app del worktree compilada **sólo en el scratchpad** con URL y clave publicable de STAGING (`yslhwdlzdknhskawqrtv`), `admin-users` v7; cuentas sintéticas `qa9u_*` (los inicios de sesión con cuentas reales los hacés vos). Sin tocar Production ni Humberto.
1. **Primer ingreso real**: crear secretaria y médico sintéticos → iniciar sesión con la temporal → panel obligatorio → cambiar → verificar que recién entonces carga la aplicación; que antes del cambio no hubo lecturas clínicas (`network`: sólo `cardiolink_mi_credencial_v1`/`admin-users`).
2. **Interrupción**: cerrar la pestaña / recargar en medio del cambio → reabrir → vuelve a exigirlo; cuenta sin acceso a datos mientras tanto (RLS).
3. **Temporal vencida** (ajustar `expira_en` de la cuenta sintética) y **cuenta desactivada**: mensajes y no habilitación.
4. **Sesión revocada** (restablecer desde otra sesión durante el panel) y **error de red** (modo sin conexión en el panel).
5. **Cambio de contraseña propia** con Dueño/Administrador (tu sesión), Médico y Secretaría sintéticos: éxito, contraseña actual incorrecta, sesión renovada, otras sesiones cerradas.
6. **Perfil**: médico nuevo (nombre y profesional correctos, sin "Perfil no configurado"), secretaria nueva sin médicos, médico con secretarias, secretaria con varios médicos, Dueño y Administrador; permisos sin cambios.
7. **Asociaciones** en ambos sentidos (sólo con cuenta activa; se conservan al desactivar/reactivar).
8. **Legado**: alta heredada neutralizada (aviso, sin escritura de `config.usuarios`), sección plegada; perfiles, mensajería, agenda, comunicaciones y configuración sin regresión.
9. **Sin persistencia de contraseñas** (almacenamiento, IndexedDB, caché, consola) y **sin filtración entre sesiones** (cerrar sesión y entrar con otro usuario en la misma pestaña).
10. Limpieza de cuentas `qa9u_*`, foto de integridad idéntica a la del cierre del 2B y verificación de que `admin-users` v7 y las otras funciones no cambiaron.

## 9. Bloqueantes y decisiones reales
- **Nombre y apellido de la secretaria**: requiere decisión y, para A/B, SQL + redeploy de `admin-users` (propuesta aparte; no se ejecuta sin autorización).
- **Ocultar el panel de asociaciones heredado** y **retirar definitivamente el código del alta heredada**: esperan la verificación en STAGING.
- **Incorporación de cuentas existentes**: permanece **deshabilitada** (decisión vigente).
- No hay otro bloqueante de código. La QA real de este bloque necesita tu autorización y, para los pasos con cuentas reales, tu inicio de sesión.

## 10. Pendientes de Production registrados (sin cambios)
RS14 · Parte B de seguridad legacy · caché de borde de Storage · URLs firmadas previas · `service_role` contra Storage por HTTP · diferencias STAGING/Production · JWT de Production · `ADMIN_USERS_ALLOWED_ORIGINS` · incorporación de cuentas existentes (deshabilitada) · CI completo. Humberto intacto. Nada de este bloque se aplica a Production.
