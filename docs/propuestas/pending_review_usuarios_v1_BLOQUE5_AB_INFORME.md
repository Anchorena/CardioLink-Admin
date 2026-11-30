# Gestión de usuarios V1 · Bloque 5 · Informe de 5A (cierre funcional) y 5B (seguridad)

Rama `feat/gestion-usuarios-v1` · STAGING `yslhwdlzdknhskawqrtv` · 2026-11-26. **Nada se aplicó ni se desplegó**: sin SQL, sin Edge Functions, sin cambios de políticas, sin Production, sin commit. Las consultas a STAGING y Production fueron de **solo lectura** (catálogos, conteos y nombres de claves; no se leyeron valores de pacientes). Humberto intacto. 5C (compatibilidad y CI) y 5D (preparación de publicación) **todavía no se hicieron**; se entregan después de este informe.

## 5A · Cierre funcional

### 5A.1 Nombre y apellido de secretarías (opción A)
Decisión de diseño: una sola fuente de identidad por rol. Médico = catálogo profesional (sin cambios). Secretaría = `cardiolink_user_roles.nombre/apellido` en el servidor. Nunca se lee ni se escribe `config.usuarios` / `data.usuarios` (la prueba de Node lo fija).

| Pieza | Archivo | Qué hace |
|---|---|---|
| SQL incremental | `pending_review_usuarios_v1_incr_nombres.sql` | 2 columnas nullable + CHECK (ambos o ninguno, solo `secretaria`, 1–60, sin espacios al borde/dobles, sin `< >` ni control) + `cardiolink_usuario_nombre_v1` (escritura, solo `service_role`, revalida actor, revisión optimista, evento `cambio_nombre`) + `cardiolink_usuarios_nombres_v1` (lectura owner/admin) + `cambio_nombre` en el CHECK de la auditoría. **No modifica ninguna función, política ni permiso existente.** |
| Rollback | `..._incr_nombres_rollback.sql` | Quita 2 funciones, CHECK y columnas. La auditoría conserva los eventos (el CHECK ampliado queda: restaurarlo fallaría con eventos existentes; es inocuo). |
| Checks | `..._incr_nombres_checks.sql` | Solo lectura. Estados `sin_nombres` / `con_nombres` / `parcial`. |
| Edge `admin-users` v8 | `supabase/functions/admin-users/core.mjs` | Acción nueva `editar_nombre` (user_id, nombre, apellido, revision; solo admin). `crear_usuario` acepta `nombre`/`apellido` opcionales (juntos, solo secretaría; se validan **antes** de reservar nada). El nombre se carga **después** de confirmar el alta; si falla, el alta no se deshace y se responde `nombre_pendiente: true`. El nombre no se registra en logs. Errores nuevos: `NOMBRE_INVALIDO`, `ROL_NO_APLICA`. |
| Interfaz | `cardiolink-usuarios-permisos-core-v1.js`, `...-v1.js` (v3-nombres en `index.html`) | Lista/detalle muestran "Nombre Apellido" + `@usuario`; "Completar/Editar nombre" en el detalle de secretarías; campos opcionales en Nuevo usuario con sugerencia `nombre.apellido` que no pisa lo escrito; búsqueda por nombre; historial "Nombre actualizado". |

Diferencia respecto de la propuesta del Bloque 4: la lectura va en una **función aparte** y no dentro de `cardiolink_usuarios_listar_v1`, para no reemplazar una función vigente (rollback trivial, sin precondición por md5).

**Compatibilidad y orden de despliegue (todo reversible):**
- Cuentas antiguas: nombre vacío → se muestra el usuario, como hoy; se completan con "Completar nombre".
- Interfaz nueva con servidor sin el SQL: la lectura de nombres falla en silencio, no se ofrece editar ni cargar nombres y todo lo anterior sigue igual (prueba dirigida).
- Edge v8 sin el SQL: el alta sin nombre funciona igual que v7; con nombre responde 201 con `nombre_pendiente`; `editar_nombre` responde un 500 controlado sin detalles internos (prueba dirigida).
- Orden recomendado: SQL → Edge v8 → interfaz. Revertir: interfaz/Edge v7 primero, SQL rollback al final.
- Seguridad: el nombre es solo para mostrar; no autoriza nada; el actor sale del JWT; la secretaría no puede editar nombres (403); no hay `service_role` en el frontend (verificado).

**Pruebas locales (todas verdes):** SQL en PostgreSQL real (PGlite) **32/32** (checks, aplicar, re-aplicar, rollback exacto, revisión optimista, validaciones, privilegios por rol, CHECK, auditoría, compatibilidad con `cambiar_estado`, 9 mutaciones detectadas); `admin-users` **95/95** (79 previas + 16 nuevas, incluida la compatibilidad v8 sin SQL); interfaz **33/33** (25 previas sin tocar + 8 nuevas) y **8 mutaciones nuevas de la interfaz, todas detectadas** (más la heredada del alta; se corrigió además un defecto del propio listado de mutaciones —faltaba una coma— que dejaba fuera las últimas entradas); Node del módulo **37/37**; `primer-ingreso` 12, `perfil-medico-professional-id` 10/10, `identidad-protegida` 12/12, `config-v1a-presentacion` OK. Ajustes de expectativas por contrato ampliado (no se debilitó ninguna aserción): 8 acciones en vez de 7, una RPC más en la lista de lecturas, `editarNombre` en las acciones disponibles, pin de `OCULTAR_ASOCIACIONES_LEGADO`.

### 5A.2 Panel heredado de asociaciones
`OCULTAR_ASOCIACIONES_LEGADO = true`: el panel `cfgAsociacionesSecretariaV1` queda con `hidden`; **no se borra código, contenido ni RPC**, ni datos históricos. El alta heredada sigue neutralizada (`ALTA_USUARIO_LEGACY_HABILITADA=false`). Reversible con una constante. Probado (el contenido sigue en el documento; la gestión nueva está en el detalle).

## 5B · Seguridad (solo lectura y propuestas)

### 5B.1 H3 — secretaría sin médicos asociados y las atenciones
**Causa exacta.** Tabla `cardiolink_atenciones` (RLS activa, no forzada). Política SELECT/INSERT/UPDATE/DELETE de `authenticated` → `cardiolink_atencion_permitida_v2(payload, rol, prof)`; para `secretaria` devuelve `tipoRegistro <> 'config'`, **sin consultar `cardiolink_secretaria_medicos`**. STAGING y Production son idénticos (mismo md5 de las 5 políticas y de las 5 funciones). No tiene relación con las 5 tablas legacy de la Parte B: son tablas distintas y otro problema.

**Se distinguen dos cosas:**
| | Qué pasa | ¿Es un defecto? |
|---|---|---|
| **H3-A** Atenciones (turnos, cobros, observaciones) | Toda secretaría activa lee y edita las atenciones de **todos** los profesionales, esté o no asociada | **No: es el diseño documentado.** `BUSINESS_RULES`: una secretaría no asociada "sí conserva Agenda, Sala de espera, Carga y la edición asistencial y administrativa de las atenciones". La asociación gobierna documentos, copias y confirmación de cobros, no la agenda. No se toca. |
| **H3-B** Mensajes internos (`tipoRegistro='mensaje'`) | La secretaría puede **leer** todos (también los dirigidos a otras personas), **insertar** con remitente/`creadoUid` falsos, **modificar** y **borrar** cualquiera. El rol médico sí tiene aislamiento (predicados de destino y UPDATE/DELETE bloqueado). | **Sí, brecha real** de permisos de backend (el control hoy es solo de interfaz). |

Datos expuestos por H3-B: STAGING 5 mensajes, **Production 54** (48 dirigidos a una persona concreta; 19 del dueño y 3 de médicos entre ellos). Rol afectado: solo `secretaria` (owner/admin ven todo por diseño; el médico ya está aislado). Una sola secretaría activa en Production, con asociación; en STAGING una, sin asociaciones. Dependencias del frontend: la app envía con `creadoUid` propio y marca lecturas modificando `leidoPor` de filas ajenas (UPDATE), por lo que una política que bloquee el UPDATE rompería ese circuito.

**Corrección mínima propuesta (no aplicada):** `pending_review_atenciones_mensajes_secretaria_v1.sql` (+ rollback). Un trigger aditivo que, solo para el rol `secretaria` y solo sobre filas que son o pretenden ser mensajes, exige: INSERT con `creadoUid` = su cuenta y destino válido; UPDATE solo agregando elementos a `leidoPor` (el resto idéntico, sin convertir atenciones en mensajes); DELETE solo de mensajes propios. No toca políticas, funciones ni otros roles. Probado en PGlite con copia exacta de la política y de `permitida_v2` (`tests/qa-usuarios-v1/h3-mensajes-qa.html`, **17/17**: reproduce el diagnóstico antes, conserva lo legítimo —leer, editar atenciones, enviar, marcar leído, borrar propio— y rechaza lo indebido; 5 mutaciones detectadas; 1 mutante equivalente documentado).

**Lo que NO cierra:** la **lectura** de mensajes ajenos por parte de la secretaría. Aislarla exige saber con qué login figura la secretaría en `destino: usuario:<login>` (hoy es el alias de la configuración heredada, no la cuenta nueva) y arriesga ocultar mensajes legítimos. Se deja como decisión (ver matriz): requiere la unificación de identidad.

### 5B.2 Parte B — 5 tablas legacy de Production (solo lectura, hoy)
`atenciones`, `medicos`, `obras_sociales`, `pacientes`, `prestaciones`: existen solo en Production (STAGING no las tiene); **0 filas** cada una; sin triggers, sin vistas, sin funciones que las nombren, sin publicación realtime; ningún archivo del repo las consulta; FK interna `atenciones → pacientes`; RLS activa con una única política `true/true` **PERMISSIVE ALL TO authenticated** (no aplica a `anon`, aunque `anon` conserva GRANTs de tabla que la RLS neutraliza); escaneos de catálogo bajos (3–19) y 0 inserciones/actualizaciones. Consecuencia: **cualquier sesión autenticada, aun sin rol activo, puede escribir datos en ellas.** Impacto real hoy: nulo (vacías, sin uso), pero es superficie de escritura abierta.
**Propuesta mínima ya preparada y probada en el Bloque 0B** (`pending_review_padron_acceso_rol_v1_b_legacy.sql` + rollback): reemplazar la política abierta por la condición de rol activo. No borra tablas ni filas. Alternativa más estricta (negar a `authenticated`) descartada por ahora por no cambiar el contrato de tablas sin uso conocido. Sin riesgo funcional.

### 5B.3 RS14 — operación Auth tardía sobre una cuenta activa
Mecanismo: un intento anterior que devolvió 504 aplica en Auth una contraseña **aleatoria que nunca se mostró ni se registró** después de que otra ejecución recuperó el alta o de que la persona activó su cuenta.
- **Bloqueo recuperable:** sí. La contraseña elegida por la persona deja de regir; el administrador usa "restablecer contraseña" (temporal de 72 h).
- **Acceso indebido / compromiso de credenciales:** **no**. Nadie conoce esa contraseña, la cuenta conserva sus permisos y el servidor sigue siendo quien decide el estado.
- **Revocación de sesiones:** no se debilita. La actualización administrativa de contraseña cierra las sesiones y el gancho de PostgREST exige sesión posterior a `tokens_desde`.
- **Impacto operativo:** un usuario bloqueado, resoluble en minutos con la acción existente. Requiere coincidir un timeout de Auth con un efecto remoto más lento que la ventana de 120 s (tope 15 s + presupuesto 100 s lo hacen improbable); solo existe con la concesión de intentos activa.
**Recomendación: aceptar, sin mitigación de código.** Se documenta como procedimiento ("ante un usuario que no puede ingresar tras un alta con error de red: restablecer contraseña") y se vigila con la auditoría existente (`auth_password_emitida` sin `credencial_confirmada` posterior). No se reconstruye el módulo de altas.

### 5B.4 Storage
Evidencia propia (STAGING, medida) + documentación oficial de Supabase (consultada hoy; los puntos que el documento no confirma se marcan):
| Punto | Qué ocurre | Mitigable con configuración soportada | Recomendación |
|---|---|---|---|
| Caché de borde tras revocar la sesión | La **misma** lectura (misma URL y mismo token) ya atendida puede repetirse (≥ 20 min observado); cualquier otra URL/objeto/listado/firma/subida/borrado se deniega. La documentación indica que las respuestas autenticadas se cachean según el acceso **al momento del pedido hasta que el JWT vence** y que **revocar o vencer el token no purga su entrada**; borrar o actualizar el objeto invalida todas sus entradas (hasta 60 s). | No hay configuración soportada para que el borde reverifique en cada pedido (la documentación no menciona `no-store`/`cacheControl 0` para objetos privados). Solo existe la purga manual del caché (documentada, **no verificada hoy**). | **Aceptar** y documentar: acotado por la vigencia del JWT (1 h en STAGING) y es contenido que ese cliente ya había recibido. Procedimiento de emergencia: borrar/reemplazar el objeto o purgar. |
| URLs firmadas 120 s (vista previa del personal) | Siguen valiendo hasta vencer tras revocar | No revocables por diseño | Aceptar: más cortas que cualquier ventana operativa. |
| URLs firmadas 300 s (`patient-document-open`) | Ídem | ídem | Aceptar. |
| URLs firmadas 24 h (`patient-document-delivery`, enlace para el paciente) | Ídem; es un enlace pensado para terceros | Acortar la vigencia (constante) o regenerar al abrir | **Postergable**: decisión de producto (mejor diseño: firmar al abrir, con el enlace corto de 7 días revocable ya existente); no bloquea. |
| `service_role` por HTTP contra Storage | **No probado** (no se usa ni se obtiene la clave). `service_role` evita RLS y el gancho de sesiones **por diseño**. | Sin configuración: depende de custodiar la clave | Aceptar con control: no hay `service_role` en el frontend (verificado en `app.js`, `index.html` y la interfaz de usuarios); las Edge Functions no cambiaron. Probarlo requiere la clave en un entorno controlado (no se hace sin autorización). |
Contenido **ya descargado** por un usuario no se retira (no hay mecanismo ni expectativa razonable); lo que sigue siendo entregado por el servidor es solo lo cacheado para ese mismo token/URL hasta que el JWT vence o la URL firmada expira. Nada de esto justifica cambios de código ni de SQL.

## Decisiones que necesitan respuesta del dueño
1. Nombres (5A): autorizar, **en este orden y por separado**, ensayo/aplicación del SQL de nombres en STAGING, redeploy de `admin-users` v8 en STAGING y QA real dirigido. Production no.
2. H3-B: ¿se aprueba preparar el ensayo en STAGING de la guarda de **escritura** de mensajes? ¿Y se posterga el aislamiento de **lectura** hasta unificar la identidad de la secretaría?
3. Parte B: ¿se aprueba aplicar la corrección ya preparada (rol activo) junto con la publicación a Production?
4. RS14: ¿se acepta el riesgo residual con procedimiento (sin código)?
5. Storage: ¿se aceptan el caché de borde y las URLs de 120/300 s, y se posterga la de 24 h?

## No hecho todavía
5C (comparación STAGING↔Production de esquema/funciones/políticas/buckets/JWT/orígenes, nueve suites, error de consola) y 5D (inventario, diff, orden, SQL maestro definitivo, plan de QA, limpieza de configuraciones de prueba) y la matriz final de pendientes.
