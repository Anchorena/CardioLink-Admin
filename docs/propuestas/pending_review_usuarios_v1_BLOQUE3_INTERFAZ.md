# Gestión de usuarios V1 · Bloque 3 · Interfaz "Usuarios y permisos" (implementada LOCALMENTE; sin commit/push/deploy)

Rama `feat/gestion-usuarios-v1` (worktree `CardioLink-Admin-gestion-usuarios`). STAGING `yslhwdlzdknhskawqrtv`: sin ningún cambio en este bloque (sin SQL, sin redeploy de `admin-users`, sin sesiones/Storage). Production, Humberto, `jwt_expiry`, `app.js` y los demás módulos: sin tocar.

## 1. Qué se construyó
Una tarjeta **"Usuarios y permisos"** dentro de *Configuración* (pestaña que antes decía "Usuarios y accesos"), visible sólo para Dueño y Administrador (`puedeGestionarUsuariosPermisos()` + `data-config-access="admin"`; el servidor valida igual cada RPC y cada acción). No hay pestaña nueva en el menú principal.
- **Pantalla principal**: encabezado y subtítulo pedidos; `+ Nuevo usuario`; `Cuentas sin vincular`; `Actualizar`; contadores Activos / Pendientes / Desactivados (seleccionables, funcionan como filtro); buscador por nombre y usuario (sin distinguir tildes); filtros Todos · Médicos · Secretaría · Activos · Pendientes · Desactivados · Credencial vencida; listado compacto (nombre, @usuario, rol, estado, asociaciones, `Detalles`). Estados = los 5 reales del servidor (`activa`, `pendiente_cambio_password`, `password_temporal_vencida`, `desactivada`, `protegida`), con color discreto y barra lateral. El servidor no guarda nombre completo: se muestra el nombre del profesional (médico) o el usuario.
- **Nuevo usuario**: Médico (profesional del catálogo entre los *disponibles* + acceso a "Profesionales y equipo" si falta; no hay otro catálogo) o Secretaría (sólo usuario, convención del servidor 3-32, minúsculas). Contraseña generada por el servidor; sin asociaciones en el alta. `solicitud_id` UUID v4 conservada en reintentos; se renueva sólo si cambian los datos o hay un rechazo definitivo. Ante un resultado incierto (red, 5xx, 504, `parcial`, `ALTA_EN_CURSO`) se bloquean los datos y se ofrece *Reintentar con los mismos datos* / *Consultar estado* / *Descartar solicitud* (`cancelar_alta`). Un `200` sin contraseña informa "la cuenta ya existe" y ofrece restablecer (nunca reconstruye credenciales). Botón deshabilitado mientras corre.
- **Entrega de credenciales**: usuario, temporal (oculta por defecto, se re-oculta a los 45 s), vencimiento, aviso de "una sola vez" y de cambio obligatorio; copiar usuario / contraseña / instrucciones de acceso; no se envía nada por email ni WhatsApp. La contraseña sólo vive en una variable del modal: se descarta de la respuesta, se borra al cerrar y se pide confirmación si se cierra sin copiarla. Nada en localStorage, sessionStorage, IndexedDB, cookies, logs ni caché.
- **Detalle**: nombre, usuario, rol, estado, profesional vinculado, asociaciones, estado de credenciales, último ingreso, creación; acciones según estado: Administrar asociaciones, Restablecer contraseña, Desactivar, Reactivar, Reactivar con contraseña nueva, Consultar historial (RPC, etiquetas legibles). Dueño/Administrador: sin acciones y con aviso; no hay eliminación definitiva.
- **Confirmaciones**: Desactivar (pierde el acceso; se conservan datos y asociaciones), Restablecer (pierde el acceso hasta completar el cambio obligatorio), Reactivar / Reactivar con contraseña nueva; motivo opcional (≤ 200). Usan la `revision` del listado. `409 REVISION`: "Este usuario fue modificado. Actualizá los datos y volvé a intentar." + recarga, **sin reintento automático**.
- **Cuentas sin vincular / incorporar**: lista de la RPC (`incorporable`, motivos de no incorporable, coincidencias con usuarios heredados). El formulario de incorporación exige reescribir el correo, deja "cambio forzado" desmarcado y **está DESHABILITADO por defecto** (`CardioLinkUsuariosV1.habilitarIncorporacion()` sólo para QA con cuentas sintéticas tras aprobación). No se incorpora nada solo; Humberto intacto.
- **Asociaciones**: desde el médico (secretarias) o la secretaria (médicos), múltiples y opcionales, sólo con la cuenta activa; reutiliza las RPC existentes `cardiolink_listar_asociaciones_v1` y `cardiolink_asociar_secretaria_medico_v1` (una llamada por cambio, recarga del estado real si falla). No se duplica lógica ni se crean tablas. La integración operativa completa es del Bloque 4.
- **Contraseña (preparado)**: modal "Configurá tu contraseña" (primer ingreso: nueva + confirmar) y "Cambiar contraseña" (Mi perfil: actual + nueva + confirmar; botón junto al usuario de la sesión, para todos los roles), con los requisitos REALES de `admin-users` (≥ 10, letra y número, sin repetición, sin el usuario) como guía; el servidor decide. `CardioLinkUsuariosV1.revisarCredencialPropia()` queda lista pero **NO conectada al login** (Bloque 4).

## 2. Contratos usados (nada nuevo)
Lecturas: `cardiolink_usuarios_listar_v1`, `_cuentas_sin_rol_v1`, `_profesionales_disponibles_v1`, `_historial_v1`, `cardiolink_mi_credencial_v1` (+ las dos RPC de asociaciones ya aprobadas). Escrituras: sólo `supabaseClient.functions.invoke('admin-users')` con las 7 acciones del contrato (el JWT de la sesión lo reenvía el cliente; sin claves de servicio, sin escritura directa en tablas). Errores: se usa el `mensaje` estable del servidor; `REVISION` y `ALTA_EN_CURSO` tienen texto propio.

## 3. Inventario de archivos
| Archivo | Tipo | Cambio |
|---|---|---|
| `cardiolink-usuarios-permisos-core-v1.js` | NUEVO (166 líneas) | núcleo puro: estados, filtros, contadores, validaciones, clasificación de respuestas, textos |
| `cardiolink-usuarios-permisos-v1.js` | NUEVO (~565) | interfaz y cliente (RPC + admin-users), modales accesibles |
| `cardiolink-usuarios-permisos-v1.css` | NUEVO (~75) | estilos acotados `.cl-up*`; claro/oscuro/móvil |
| `index.html` | modificado (+4/−1) | hoja de estilos, 2 scripts (después de config y asociaciones), rótulo de la pestaña |
| `cardiolink-config-v1.js` | modificado (+3/−1) | título/descripción de la sección, tarjeta nueva en `usuarios`, rótulo "Compatibilidad / configuración heredada" para el formulario legado |
| `sw.js` | modificado (1 línea) | nombre de caché `…-usuarios-v1-b3` |
| `tests/usuarios-permisos-v1.js` | NUEVO | suite de Node (núcleo + pruebas estáticas del módulo, 21) |
| `tests/qa-usuarios-v1/ui-usuarios-{mock,pruebas,escenas,cargador}.js`, `ui-usuarios-qa.html`, `ui-usuarios-mutaciones.html`, `ui-usuarios-movil.html`, `ejecutar-suite-node.html` | NUEVOS | QA de comportamiento contra un servidor simulado con el contrato real; mutaciones; escenas para capturas; adaptador para correr suites de Node en el navegador |
| `docs/propuestas/capturas_usuarios_v1_b3/*.png` | NUEVOS | 20 capturas (claro, oscuro, móvil) |
`app.js` NO se modificó. Legado: `cfgUsuariosSistemaV1A` (formulario `agregarUsuarioSistema`, lista, panel de asociaciones heredado) y `cfgRoles310` se conservan sin cambios; el formulario heredado sólo recibe el rótulo "Compatibilidad".

## 4. Pantalla legacy y duplicidad
Identificada: tarjeta `cfgUsuariosSistemaV1A` ("Usuarios, roles y permisos": nombre real, usuario, rol, profesional, `agregarUsuarioSistema()` que escribe `config.usuarios`, y el panel de asociaciones `cfgAsociacionesSecretariaV1`). **No se eliminó ni neutralizó** (hay dependencias: perfiles locales, `usuarioLoginCorto`, permisos heredados). Duplicidades que quedan hasta el Bloque 4: (a) alta de usuario heredada vs. nueva (la heredada NO crea cuenta ni rol real); (b) panel de asociaciones heredado vs. asociaciones del detalle. Decisión pendiente: neutralizar `agregarUsuarioSistema` (el diseño del Bloque 1 lo prevé) cuando el flujo nuevo esté aprobado.

## 5. Pruebas locales (sin Supabase, sin repetir QA aprobada)
- Suite de Node `tests/usuarios-permisos-v1.js`: **21/21** (ejecutada en el navegador con el adaptador, porque este equipo no tiene Node).
- QA de interfaz `ui-usuarios-qa.html`: **23/23** (+1 modo sin permiso), contra un servidor simulado con revisión optimista, idempotencia por `solicitud_id`, 409 REVISION, ALTA_EN_CURSO, errores de red con efecto aplicado, 200 sin contraseña, incorporación y asociaciones; con espías de localStorage/sessionStorage/IndexedDB/cookies/portapapeles/consola.
- Mutaciones de interfaz `ui-usuarios-mutaciones.html`: **14/14** (2 líneas base + 12 mutantes, todos detectados); cada defensa debilitada hace fallar la suite (solicitud regenerada, contraseña en el DOM o en sessionStorage, texto de REVISION, incorporación habilitada, protegida con "Desactivar", datos sin bloquear tras resultado incierto, contraseña en el alta, permiso visual, confirmación al cerrar sin copiar, pedido extra en el cambio obligatorio).
- Regresión de las suites existentes que tocan lo modificado: `tests/asociaciones-ui-v1.js` PASS; `tests/config-v1a-presentacion.js`: falla `el módulo se carga una sola vez…` por una causa PREEXISTENTE y ajena (busca `cardiolink-config-v1.js?v=1a` y el `index.html` ya tenía `?v=1a-fase6-branding-pdf`); las 5 pruebas anteriores pasan.
- No se ejecutó el CI completo (no hay Node en este equipo).

## 6. Plan de QA en el navegador contra STAGING (NO ejecutado; espera autorización)
Precondiciones: app servida desde `localhost` (origen siempre permitido por `admin-users`; para otro origen, agregarlo a `ADMIN_USERS_ALLOWED_ORIGINS`), compilada con la URL/clave publicable de STAGING (como el `stg/` del QA anterior); sesión de Dueño de STAGING iniciada por el usuario; sólo cuentas sintéticas (`qa*`); limpieza por SQL de datos sintéticos al final; vigilancia del pool (`pg_stat_activity`).
1. Visibilidad: Dueño/Admin ven la pestaña; Médico y Secretaría no (y una llamada manual a las RPC/`admin-users` es rechazada por el servidor).
2. Listado real: contadores = `listar_v1`; estados y etiquetas; filtros y búsqueda; protegidas sin acciones.
3. Alta de secretaria y de médico (profesional libre) → credenciales mostradas una vez; la persona ingresa y cambia su contraseña; ya no figura como pendiente.
4. Reintento real con la misma `solicitud_id` (corte de red simulado con DevTools) → `200 sin contraseña` + restablecer; sin cuentas duplicadas.
5. Conflicto de revisión real (dos pestañas): mensaje exacto, recarga, sin reintento.
6. Desactivar / reactivar / reactivar con contraseña nueva / restablecer: efectos en Auth y en el acceso a datos; tokens anteriores rechazados (QA 2B ya aprobada: sólo se verifica la interfaz).
7. Asociaciones desde ambos perfiles; secretaria sin asociaciones sin permisos extra.
8. Cuentas sin vincular: sólo lista y diálogo; incorporar **con cuentas sintéticas** y habilitación explícita; Humberto no se toca.
9. Cambio de contraseña propio ("Mi perfil") con cada rol; primer ingreso (requiere la integración del Bloque 4).
10. Modo oscuro, móvil, teclado (Tab/Esc/foco), y cache: `Cache-Control: no-store` de `admin-users` + nada guardado en el navegador.

## 7. Bloqueantes y decisiones reales
1. **Primer ingreso de una cuenta pendiente**: no puede completarse todavía. Una cuenta pendiente tiene `active=false`; `app.js` (login) no llama a `revisarCredencialPropia()` y la app seguramente la trata como "sin rol". Requiere un cambio mínimo en el login (o un listener de `onAuthStateChange`) → Bloque 4 (autorizar tocar `app.js`).
2. **Origen permitido** de `admin-users` para el entorno de QA/Production (`ADMIN_USERS_ALLOWED_ORIGINS`): confirmar el origen de GitHub Pages antes de Production.
3. **Legado**: decidir cuándo neutralizar `agregarUsuarioSistema` y el panel de asociaciones heredado (duplicidad documentada, no eliminada).
4. **Discrepancia menor**: el mensaje de `USUARIO_INVALIDO` del servidor dice "3 a 40 caracteres" y el SQL acepta 3 a 32; la interfaz sigue el SQL (más estricto). Corregir el texto del servidor en un redeploy futuro.
5. Sin nombre completo: el servidor no almacena nombres; las secretarias se muestran por usuario. Si se quiere "nombre completo", hace falta un campo (SQL), fuera de este bloque.
6. Mantenidos los pendientes de Production: RS14, Parte B de seguridad legacy, caché de borde de Storage, URLs firmadas previas, `service_role` contra Storage por HTTP, diferencias STAGING/Production, vigencia de JWT en Production, incorporación de cuentas existentes, QA integral de credenciales.

## 8. Diff revisado
Cambios en archivos existentes: `index.html` (+4/−1), `cardiolink-config-v1.js` (+3/−1), `sw.js` (±1). El resto son archivos nuevos. Sin cambios en `app.js`, SQL, Edge Functions ni `supabase/config.toml` (la modificación de `config.toml` es de bloques anteriores: registro de `admin-users`).
