# Gestión de usuarios V1 · F0 (preparación de Production, SOLO LECTURA) · INFORME

Ejecutado el 2026-11-27 (foto base 17:48 UTC) por autorización expresa del dueño ("F0 exclusivamente"). **No se ejecutó F1 ni ninguna fase posterior; Production no se modificó** (solo `SELECT`, `supabase projects/functions/secrets/backups list` y lectura de configuración). Tampoco se cambió `jwt_expiry`, se publicó una Edge Function, ni se hizo commit/push/merge/deploy. En STAGING solo se crearon y eliminaron 3 cuentas sintéticas para una prueba de compatibilidad (limpio: 0 residuos).

## 1. Veredicto
**F0 COMPLETADA. Sin hallazgos técnicos que impidan F1: el estado de Production coincide con las precondiciones ensayadas y no hay deriva.** Pero la recomendación es **NO-GO para F1 hoy**, y **GO condicionado** a tres condiciones que no son técnicas del paquete (ver §9): (1) CI operativo y validado en GitHub, (2) humo en STAGING con las cuentas reales de Médico y Secretaría, (3) decisión del dueño sobre la **ausencia de backups restaurables en Production**.

## 2. Resultado por ítem pedido
| # | Verificación | Resultado |
|---|---|---|
| 1 | Identidad inequívoca de Production | ✔ `supabase projects list`: ref `tupacclmhaqiahhlttyz`, "CardioLink Admin", us-east-1, ACTIVE_HEALTHY, PostgreSQL 17.6.1.127. Distinto de STAGING `yslhwdlzdknhskawqrtv`. Toda consulta usó `--project-ref` explícito. |
| 2 | Manifiesto e integridad del paquete | ✔ 25/25 archivos coinciden con md5/sha256 del manifiesto; regenerar el paquete da instalación `47faff59…` y rollback `caf04bd5…` **idénticos**; los 8 pasos SQL con cambios tienen `BEGIN/COMMIT` propios y `lock_timeout` (el paso 7 es una única sentencia `ALTER ROLE`, atómica); los 5 ensayos reversibles y los 3 archivos de checks están presentes. |
| 3 | Estado actual de tablas, funciones, RLS, triggers, constraints, permisos | ✔ **0 diferencias** entre el catálogo de hoy (foto previa) y la foto base F0: 34 tablas, 95 funciones, 65 políticas, 27 triggers, buckets, extensiones, `supautils`, rol `authenticator` y las 25 migraciones, iguales. Precondiciones de cada paso (`f0_precond.sql`) cumplidas — ver §4. |
| 4 | Versiones de Edge Functions | ✔ 7 funciones, todas v. activas e idénticas (versión + hash) a la foto previa: `appointment-cancellation-public` v7, `document-verify` v1, `patient-communications` v19, `patient-document-delivery` v7, `patient-document-open` v6, `patient-reminders-24h` v15, `portal-gateway` v15. **`admin-users` no existe** (se crea en F5). Lista de secretos idéntica a la previa. |
| 5 | Compatibilidad del frontend publicado con cada estado intermedio | ✔ Ver §5. El frontend publicado es **idéntico byte a byte a `main`** (`app.js`, `index.html`, `sw.js`; `?v=40132-identidad-protegida`). |
| 6 | Configuración de Auth y JWT | ✔ `jwt_expiry` remoto = **28000 s** (sin cambios; el cambio a 3600 sigue siendo F7 y no se tocó). Registro público desactivado (`enable_signup=false`), confirmación de email activa, MFA habilitado. Nota informativa: existe un valor de base `app.settings.jwt_exp=3600` en `pg_db_role_setting` que **no** es la configuración efectiva de Auth. |
| 7 | Integridad de datos, Storage y sesiones | ✔ Ver §6. |
| 8 | Backups y rollbacks | ⚠ **Backups: ninguno restaurable** (ver §3 B1). Rollbacks: ✔ 9/9 presentes e íntegros, ensayados en orden inverso hasta la huella inicial exacta (`publicacion-qa.html` I20/I21, 16/16). |
| 9 | Ausencia de modificaciones inesperadas vs. precondiciones ensayadas | ✔ Estructura idéntica (0 diferencias). Solo cambió el **uso** de hoy (ver §6): 2 mensajes nuevos, pacientes y atenciones al día. |
| 10 | Foto base reproducible | ✔ §7. |

## 3. Bloqueantes y riesgos encontrados
**B1 · Production no tiene ningún backup restaurable.** `supabase backups list`: `backups: []`, `pitr_enabled: false` (igual en STAGING). En este equipo no hay `pg_dump`, `psql` ni Docker. El plan F0 original exigía "copia de seguridad/snapshot del proyecto": **no se puede cumplir tal cual**. Mitigación hecha: respaldo lógico de solo lectura de lo que el paquete toca o que sus rollbacks recrean (`f0_respaldo.sh`): `user_roles` (3), asociaciones (2) + eventos (2), la fila de configuración heredada (1,5 MB), los 56 mensajes, y el DDL (9 funciones, 10 políticas, 8 políticas de Storage, privilegios de 34 tablas, 27 triggers, ajustes de `authenticator`) con sha256. **Limitación: no es un backup de la base** (no cubre pacientes, HC, atenciones ni los 273 archivos de Storage), y el paquete **no toca esas tablas**. Es un riesgo **preexistente** (no lo causa la migración) pero conviene resolverlo: la base pesa solo 21 MB. **Decisión del dueño:** habilitar backups/PITR del plan de Supabase (o confirmar en el panel que existen y la CLI no los lista) **o** aceptar por escrito el respaldo lógico limitado. Recomiendo resolverlo antes de F2 como mínimo.
> El respaldo contiene datos reales (mensajes, configuración, cuentas): quedó en `…/scratchpad/f0/f0/respaldo/` (permisos 700), **fuera del repositorio**. El scratchpad puede borrarse: si se lo quiere conservar, moverlo a una ubicación segura elegida por el dueño.

**B2 · El CI todavía no está operativo.** No existe `.github/workflows` en `main`; la rama no está subida; no hay `gh`. Activarlo requiere push + PR + crear el workflow desde la web (el token de la CLI no tiene permiso `workflow`): todo con tu autorización. Detalle y plan en §8. **Hallazgo nuevo al ensayarlo:** `main` tiene hoy **1 prueba desactualizada no registrada** (`tests/config-v1a-presentacion.js`: espera `?v=1a`, el HTML publicado trae `?v=1a-fase6-branding-pdf`). Con el registro actual el CI de `main` daría rojo. Su corrección (3 líneas en la prueba, ya hecha en el árbol de trabajo) debe viajar en el PR "solo CI" (§8). Con esa corrección el ensayo local del PR de CI da **verde** (50 suites; 40 sin fallas; las 10 históricas, 19 fallas, todas registradas; 0 no registradas).

**B3 · Humo en STAGING con cuentas reales: pendiente (acción del dueño y de las titulares).** Protocolo listo: `pending_review_usuarios_v1_F0_HUMO_STAGING_PROTOCOLO.md`. Dejé servidas dos copias locales apuntadas a STAGING: la **publicada** (`http://127.0.0.1:9322`) y la **nueva** (`http://127.0.0.1:9321`).

**Observaciones (sin acción del paquete):**
- Producción en uso: hoy el Dueño y la Secretaría ingresaron hace 4 h y 2 h; el Médico tiene 7 sesiones activas (varios dispositivos). Hace falta una **ventana de poco uso** para F2–F4.
- 4 cuentas de Auth y 3 roles: la 4.ª cuenta (sin rol, último ingreso hace ~67 días) **no se toca** y no se ve afectada por el gancho (sin sesiones).
- Pacientes: 1062 totales; 4 sin nombre y 17 sin DNI (es dato de uso; el paquete no toca pacientes). Los resúmenes de datos (`pacientes_md5` etc.) **varían con el uso**: para comparar fases usar las claves estructurales (§7).
- `cardiolink_permite_atencion_v1` y otras 3 funciones con `anon` siguen abiertas: deuda DT-11, fuera del paquete.

## 4. Precondiciones de cada paso contra Production (lectura)
| Paso | Precondición exigida por el SQL | Estado Production |
|---|---|---|
| 1 Cierre legacy | 5 tablas con RLS, **1 política exacta** (`TO authenticated`, `ALL`, `true/true`), **0 filas** | ✔ las 5 (`atenciones`, `medicos`, `obras_sociales`, `pacientes`, `prestaciones`): RLS sí, 1 política exacta, 0 filas; 0 `INSERT/UPDATE/DELETE` desde que existen las estadísticas; sin vistas/funciones que las citen; `anon` y `authenticated` hoy tienen `SELECT` (lo que el paso cierra) |
| 2 ACL anon | 3 funciones `SECURITY DEFINER`, `authenticated` y `service_role` con `EXECUTE` | ✔ las 3 existen, definer, `authenticated`/`service_role` ✔, `anon` ✔ (hoy abierta). Las 9 políticas que las usan son `TO authenticated` |
| 3 Maestro | tablas base, 10 columnas de `user_roles`, Parte 1 de asociaciones, 2 índices únicos, RLS sin privilegios, módulo **no** instalado | ✔ todo; `p3_modulo_ya_instalado=false` |
| 4 Nombres | maestro aplicado | (se cumple tras el paso 3) |
| 5 Sesiones | maestro aplicado; `auth.sessions` | ✔ `auth.sessions` existe |
| 6 Storage | RLS en `storage.objects`; política no existe | ✔ RLS sí; política inexistente; 8 políticas actuales de Storage registradas |
| 7 Gancho | pasos 5 y 6 aplicados | `authenticator` hoy: solo `statement_timeout=8s`, `lock_timeout=8s`, `supautils/safeupdate` (sin gancho) |
| 8 H3-B escritura | `cardiolink_ctx_rol_v1`; guarda/trigger inexistentes | ✔ |
| 9 H3-B lectura | `cardiolink_ctx_rol_v1` y `cardiolink_login_cliente_v1`; política inexistente | ✔ |

## 5. El frontend publicado frente a cada estado intermedio (lo que pediste verificar especialmente)
**Método (3 capas):** (a) análisis estático del frontend publicado (40 archivos, descargados de GitHub Pages) y de los Edge/portales del repositorio; (b) comparación estática de qué objetos existentes toca cada SQL; (c) **prueba por API contra STAGING en el peor caso** (todos los pasos aplicados + gancho activo, frontend viejo): **35/35** (`foto_base_2026-11-27/compat_api_staging_salida.txt`).
- **Qué usa el frontend publicado:** solo tablas `cardiolink_*` (8), **19 RPC** (las 19 existen hoy en Production), 2 buckets, y 2 Edge Functions (`patient-communications`, `patient-document-delivery`). **0 referencias a las 5 tablas legacy**; los portales públicos solo llaman a Edge Functions, nunca a la base.
| Fase | Cambio | ¿Interrumpe al frontend publicado? | Evidencia |
|---|---|---|---|
| F1 paso 1 | `DROP POLICY` + `REVOKE` en 5 tablas legacy **vacías** | **No.** Nadie las usa (0 referencias; 0 escrituras en su historia; `service_role` conserva sus privilegios). Hoy dan 404 a quien intente leerlas | C-atenciones/medicos/obras_sociales/pacientes/prestaciones: ya no accesibles |
| F1 paso 2 | `REVOKE EXECUTE … FROM PUBLIC, anon` en 3 funciones | **No.** Todos los llamadores usan JWT de la persona (rol `authenticator`→`authenticated`): `app.js` tras el ingreso, `patient-communications` y la futura `admin-users` con el token del usuario. Las 9 políticas que las usan son `TO authenticated` | `anon` → 401; con sesión → 200 (3/3) |
| F2 pasos 3–4 | 27 funciones **nuevas**, 4 tablas nuevas, 2 columnas, triggers sobre `user_roles` | **No.** Reemplazan **0** funciones existentes; el frontend publicado no lee columnas ni escribe `user_roles` (sin privilegios); las asociaciones publicadas (`listar/asociar`) no cambian | R-admin/médico/secretaría y T-*: sin 401/5xx |
| F3 pasos 5–6 | tablas de revocación, política restrictiva de Storage (token vigente) | **No** (con revocaciones vacías todo token vigente pasa) | S-admin `createSignedUrl` 200; sin 401 |
| F3 paso 7 | `ALTER ROLE authenticator SET pgrst.db_pre_request=…` | **No para sesiones activas**: los tokens ya emitidos (28000 s) siguen valiendo salvo revocación explícita. Rollback instantáneo (`gancho_rollback`). Es el paso con mayor alcance: se aplica **último**, con el humo del Dueño | H1: desactivar una cuenta → su token 401 al instante, **la otra cuenta sigue en 200** |
| F4 paso 8 | guarda de escritura de mensajes (solo **secretaría**) | **No** para el frontend publicado: este siempre envía `creadoUid` propio y remitente propio; los turnos no se ven afectados; marcar leído = UPDATE condicionado (permitido) | M1, M2 (sin `creadoUid` → 403), M10, M11 |
| F4 paso 9 | aislamiento de **lectura** de mensajes para secretaría | **Sí, por diseño**: deja de ver mensajes privados ajenos. Simulación sobre Production con la secretaría real: **53 de 56 visibles** (6 generales + 20 dirigidos a ella + 27 enviados por ella); **3 ocultos, los 3 entre otras personas** (0 firmados por ella, 0 dirigidos al rol secretaría). **No se pierde ningún mensaje legítimo** | `f0_sim_h3b.sql`; M3 (STAGING) |
| F5 | crear `admin-users` v8 | **No** (función nueva; las otras 7 no se tocan) | — |
| F6 | frontend nuevo | Es el cambio visible (login verificado, perfil, usuarios) | humo B |
| F7 | `jwt_expiry` 28000→3600 | Los tokens nuevos duran 1 h; la app renueva sola | validado antes (14/15 + 11/11) |

**Límites honestos de esta evidencia:** (i) STAGING no pasó por los estados intermedios en vivo; probé el estado final (el más exigente) y los pasos por separado en PGlite; (ii) el envío de mensajes por un **médico real** no pude probarlo con cuenta sintética (su regla exige login en la configuración) → obligatorio en el humo; (iii) los hashes de las Edge Functions de Production no permiten leer su código: la ausencia de uso de tablas legacy en ellas se verificó en el código del repositorio, y se confirma con el humo.

## 6. Integridad de datos, Storage y sesiones (hoy)
Pacientes 1062 · atenciones 684 (627 turnos, 56 mensajes, 1 config) · roles 3 (médico, dueño, secretaría; todos activos) · asociaciones 2 (activas) + 2 eventos · cuentas de Auth 4 (todas confirmadas, ninguna baneada) · sesiones 8 (todas aal1; antigüedad 0–3 días) · refresh tokens 10 (8 activos) · Storage `patient-documents` 250 objetos (324,9 MB, privado, PDF/JPEG) y `billing-copies` 23 (12,1 MB, privado, PDF), 0 sin dueño y 0 sin metadata · `roles_sin_auth` 0 · 0 residuos sintéticos · base 21 MB · conexiones: 1 activa · 0 transacciones largas · 0 locks pendientes. Mensajes: 56 (31 sin `creadoUid`: anteriores a la regla; el paso 8 no los modifica).

## 7. Foto base reproducible y cómo comparar fase por fase
Archivos (en el repositorio, sin commit): `docs/propuestas/f0/foto_base_2026-11-27/` (sin datos sensibles; con `SHA256SUMS`) y `docs/propuestas/f0/herramientas/` (17 scripts). Contenido de la foto: **24 claves** (`u1_foto.sql`), **catálogo completo** (tablas/columnas/RLS/ACL, funciones con md5 de código + ACL + config, políticas, triggers, buckets, extensiones, ajustes de `authenticator`, migraciones), Edge Functions, contadores (incl. uso de las 5 tablas legacy), precondiciones, integridad.
- **Tomar una foto:** `sh f0_foto_base.sh <etiqueta>` (p. ej. `tras_F1`) → `scratchpad/f0/<etiqueta>/`.
- **Comparar:** `python3 -I f0_comparar.py scratchpad/f0/f0 scratchpad/f0/tras_F1` → diferencias de las 24 claves, del catálogo, de Edge y de contadores.
- Las rutas `S`/`W` están fijas al principio de cada script (la carpeta de trabajo de esta sesión): ajustarlas si se ejecutan en otro equipo.
- **Claves estables para decidir (estructurales):** `funciones_md5/n`, `politicas_md5/n`, `triggers_md5`, `acl_md5`, `tablas_n`, `tablas_modulo` + el catálogo. **Las claves de datos** (`pacientes_md5`, `atenciones_n`, `auth_sessions_*`, etc.) cambian con el uso real: no son criterio de detención por sí solas.
- **Diferencia esperada:** F1 → ACL de 5 tablas y de 3 funciones, −5 políticas. F2 → +27 funciones, +4 tablas (`tablas_modulo` 0→4), +2 columnas, +triggers. F3 → +4 funciones, +1 tabla de revocaciones (`tablas_modulo` 4→5), +1 política de Storage, `authenticator` con el gancho. F4 → +1 trigger, +1 política, +3 funciones. Cualquier otra diferencia = detener.
- **Antes de cada fase:** repetir `f0_precond.sql` y comparar contra la foto base; si hay diferencias estructurales no previstas, no se ejecuta.

## 8. CI y publicación del PR (preparado, NO ejecutado)
**Conviene separar en dos PR** para que el CI esté vivo **antes** de migrar y sin publicar el frontend nuevo (un merge a `main` publica en GitHub Pages = Production):
- **PR-A «ci: pruebas Node 22 con barrera de fallas conocidas»** (contra `main`, **sin cambios de producto**): `tests/ci-suites.sh` (modos `run/comparar/verificar`), `tests/fallas-conocidas.tsv` (19 filas), `tests/config-v1a-presentacion.js` (corrección de 3 líneas de la prueba desactualizada), `pending_review_ci_node22_PROCEDIMIENTO.md`; y `.github/workflows/pruebas-node22.yml` **creado desde la web de GitHub sobre esa rama** (Add file → Create new file; contenido de `docs/propuestas/pruebas-node22.workflow.yml`; el token de la CLI no tiene scope `workflow`). Ensayo local (árbol de `main` + esos 3 archivos, Node 22.23.5): 50 suites, 40 sin fallas, 10 históricas con 19 fallas **todas registradas**, 0 no registradas → **verde**. Validación en GitHub: el PR dispara el workflow (`pull_request`); además `workflow_dispatch` manual. **Prueba negativa recomendada:** un commit descartable con una prueba rota debe poner el check en rojo (se borra la rama). Recién con PR-A verde y fusionado, el CI queda **permanente** (opcional: marcarlo como check requerido en la protección de rama: es una configuración del repositorio, decisión del dueño).
- **PR-B (borrador) «feat: Gestión de usuarios V1»** (la rama actual): **no se fusiona hasta F6**. CI esperado: 53 suites, 43 sin fallas, 10 históricas, 0 nuevas.
  - **Commits sugeridos (rama `feat/gestion-usuarios-v1`):** (1) `feat(usuarios): Edge Function admin-users v8` — `supabase/functions/admin-users/*`, `supabase/config.toml`, `tests/admin-users-v1.js`; (2) `feat(usuarios): UI de usuarios y permisos, primer ingreso y perfil` — `app.js`, `index.html`, `sw.js`, `cardiolink-config-v1.js`, 4 archivos nuevos del módulo, `tests/usuarios-permisos-v1.js`, `tests/primer-ingreso-v1.js`; (3) `test: actualizar 4 pines de versión y contrato del ingreso` — 4 `*.test.cjs`, `tests/identidad-protegida-v1.js`, `tests/perfil-medico-professional-id-v1.js`; (4) `docs(usuarios): propuestas SQL, informes y protocolos` — `docs/propuestas/*` (81 archivos), `tests/qa-usuarios-v1/*` (36), capturas (46 imágenes, 5,9 MB: opcionales). **Excluir `supabase/.temp/`.** Mensajes terminados con la línea de coautoría que corresponde.
  - Cuerpo del PR: resumen, fases F0–F8 con sus puertas y rollbacks, evidencia (43/10/0; 35/35 de compatibilidad; 16/16 de instalación desde cero), y "NO fusionar hasta F5 completa".
- **Acciones que requieren tu autorización expresa:** crear las 2 ramas, hacer los commits, `git push`, abrir los PR, crear el workflow en la web y, mucho después, fusionar. **Ninguna se ejecutó.**

## 9. Procedimiento de recuperación ante una falla parcial (confirmado)
**Principios (verificados en los archivos):** cada paso SQL se aplica **por separado** (nunca el archivo completo, que es para ensayos), en **su propia transacción** (`BEGIN … COMMIT`, `lock_timeout 5 s`, `statement_timeout 30 s`): ante cualquier error PostgreSQL **revierte todo el paso** y no queda nada a medias; cada paso se **rechaza a sí mismo** si ya está aplicado (no se puede aplicar dos veces) y exige sus precondiciones; si un `LOCK` no se consigue en 5 s falla rápido en vez de bloquear la aplicación.
| Situación | Qué hacer |
|---|---|
| El paso falla con error (precondición, lock, timeout) | Nada que revertir. Correr los *checks* del paso y la comparación de foto: debe dar **igual a la foto anterior**. Corregir la causa y repetir el mismo archivo. |
| La conexión se corta y no se sabe si hubo `COMMIT` | **No repetir.** Correr el *checks* del paso + `f0_comparar.py` contra la foto previa; si `aplicado=true` → aplicado, seguir con la puerta de control; si no → repetir. Mirar `pg_stat_activity` por una sesión colgada. |
| Paso aplicado pero la puerta de control (humo/checks) falla | Ejecutar **el rollback de ese paso**; los pasos posteriores no se aplican. Reaplicar cuando se corrija. |
| Falla dentro de F3 (p. ej. paso 5 aplicado, 6 falla) | El 5 ya está confirmado: reintentar 6 **o** `…_PROPUESTA_rollback.sql` (5 solo se revierte si 6 y 7 no están). Orden de reversa: **7 → 6 → 5**. |
| Errores 401/5xx generalizados tras el paso 7 | **Primero** `…_gancho_rollback.sql` (efecto inmediato; no toca datos); recién después investigar. |
| Falla en F2 | Reversa: `incr_nombres_rollback` (4) y luego `usuarios_v1_rollback` (3). **El rollback del maestro elimina las tablas del módulo con su auditoría**: antes **exportar** `cardiolink_usuarios_eventos_v1`; exige `set_config('cardiolink.rollback_confirmado','si',false)`. |
| Falla al desplegar `admin-users` | No afecta a nada más: se elimina/desactiva esa función; los secretos nuevos se pueden quitar. Las otras 7 siguen intactas (se compara contra `edge.json`). |
| Problema tras publicar el frontend | Revertir el merge de `main`: el Service Worker repone la versión anterior. La base es compatible con ambas versiones (§5). |
| Reversa total | `…_PUBLICACION_rollback_completo.sql` (9 → 1): **vuelve a la huella inicial exacta** (probado en `publicacion-qa.html` I20) y se puede reinstalar (I21). Tras cualquier reversa: `f0_comparar.py` contra la foto base. |
| Datos | El paquete **no modifica ni borra** pacientes, HC, atenciones, documentos ni Storage; los cierres legacy se hacen sobre tablas vacías. El respaldo lógico de §3 cubre lo que el módulo agrega o recrea. |
**Criterios de detención:** cualquier diferencia estructural no esperada en la foto, un ⛔ del humo, una cuenta real que no pueda ingresar, datos de otro usuario visibles, o 5xx repetidos.

## 10. GO / NO-GO para F1
**Recomendación: NO-GO para F1 hasta cumplir 3 condiciones; GO inmediato después.** F1 en sí (cerrar 5 tablas vacías y 3 funciones a `anon`) es el paso de **menor riesgo** del paquete y está técnicamente listo; la razón de esperar es la que vos fijaste (CI y humo primero) y la ausencia de respaldo:
1. **CI operativo y validado** (PR-A verde en GitHub y prueba negativa en rojo) — requiere tu autorización de push/PR.
2. **Humo en STAGING** con Médico y Secretaría reales, en la app publicada (A) y la nueva (B) — protocolo listo.
3. **Decisión sobre backups** (habilitar/confirmar en el panel de Supabase, o aceptar el respaldo lógico limitado). Mínimo antes de F2.
Además, al comenzar F1: ventana de poco uso, foto base nueva comparada con la de hoy (debe dar 0 diferencias estructurales), y tu autorización expresa **de F1 solamente**.

## 11. Matriz de bloqueantes (actualizada el 2026-11-27, tras la aprobación de F0)
| # | Bloqueante | Estado | Qué falta | Quién |
|---|---|---|---|---|
| B1 | Sin backups restaurables en Production | **Propuesta lista, sin ejecutar** (`pending_review_usuarios_v1_BACKUPS_PROPUESTA.md`: solución A, USD 0, cifrada, con ensayo de restauración local) | 5 decisiones (instalar `postgresql@17`, destino cifrado, autorizar 1.ª instantánea y ensayo, confirmar plan en Billing, destino del respaldo temporal) | Dueño |
| B2 | CI no operativo | **En curso.** Rama `ci/pruebas-node22` subida (commit `f0d9a53`, 5 archivos, verificado localmente: 50 suites, 19 fallas todas registradas, 0 no registradas). El PR no se pudo abrir por API (el token no tiene permiso de PR) | (1) Abrir el PR-A en la web (texto listo en `docs/propuestas/f0/PR-A_titulo_y_cuerpo.md`); (2) crear el workflow desde la web; (3) ver el check verde y la prueba negativa; (4) revisar el diff y autorizar el merge | Dueño (1–2, 4), yo acompaño (3) |
| B3 | Humo en STAGING con cuentas reales | **En curso, guiado una prueba por vez** (copias locales `:9322` publicada y `:9321` nueva) | Ejecutar y reportar las pruebas de solo lectura; las escrituras requieren autorización y datos descartables | Dueño y titulares |
| — | PR-B (Gestión de usuarios) | Separado y sin fusionar; sin commit ni push | Se prepara después de PR-A; no se fusiona hasta F6 | — |
**GO/NO-GO para F1: NO-GO** mientras B1, B2 y B3 sigan abiertos. F1 no se ejecuta ni se solicita todavía.

## 12. Registro del humo manual en STAGING (en curso)
| Prueba | App | Cuenta | Resultado | Observaciones |
|---|---|---|---|---|
| 1. Ingreso del Médico | A · publicada (`:9322`) | `fisiologia1814` (STAGING) | **OK** | Entra directo, sin cambio de contraseña; carga 32 pacientes, 2 resúmenes, 10 evoluciones. **O-1:** un 401 transitorio en la primera llamada a `cardiolink_identidad_pendientes_v1` justo tras ingresar (18:38:27 GMT): `Proxy-Status: PostgREST; error=PGRST303`, `WWW-Authenticate: invalid_token, "JWT issued at future"`. Es el rechazo de un token cuyo `iat` queda unos milisegundos adelantado respecto del reloj del nodo de PostgREST; se produce **antes** de llegar a la base, por lo que **no puede deberse** al gancho de sesiones ni a ningún paso del paquete. Las dos llamadas siguientes dieron 200. Preexistente y transitorio; no bloquea. **O-2:** "Perfil no configurado / Rol sin_configurar": esperado en STAGING (el médico está vinculado al profesional de prueba `medico_qa_staging`, ausente de la configuración heredada). |
| 2. Pacientes del Médico | A · publicada (`:9322`) | `fisiologia1814` (STAGING) | **OK** | Lista con **38** pacientes (el padrón de STAGING tiene 32); la ficha abre con HC. **O-3:** la diferencia 38 vs 32 se atribuye a que la app arma la lista con el padrón + pacientes que figuran solo en atenciones (hay 27 nombres en atenciones sin coincidencia exacta con el padrón; cruce aproximado). No lo toca el paquete (no modifica `cardiolink_pacientes` ni `cardiolink_atenciones` salvo el trigger de mensajes de H3-B, aún no involucrado en esta prueba). Sin errores nuevos. |
| 3. Agenda y Pendientes del Médico | A · publicada (`:9322`) | `fisiologia1814` (STAGING) | **OK** (captura de Console pendiente de adjuntar) | Agenda con turnos; Pendientes sin errores. |
| 3 (captura de Console) | A · publicada | `fisiologia1814` | **OK** | Sin errores rojos. Solo la advertencia `Configuración: no se guarda (rol no confirmado o sin permiso para escribir la fila completa)`: es el comportamiento de la app publicada para una cuenta que no escribe la configuración (preexistente; en esta cuenta además el rol heredado no está configurado). |

### 12b. Humo por interfaz con cuentas SINTÉTICAS (hecho por mí en el navegador integrado, STAGING, 2026-11-27)
Cuentas descartables que imitan el mapeo de Production con la configuración heredada (`rogelio` médico con `professional_id rogelio`, `secretaria`); eliminadas al terminar (STAGING volvió a 3 cuentas, 3 roles, 5 mensajes; los 5 mensajes preexistentes restaurados con el **mismo md5** que antes). Se ejercitó **la app publicada (A, `:9322`)** contra el estado final del paquete, y la **nueva (B, `:9321`)** con la secretaría.
| Prueba | App | Resultado |
|---|---|---|
| Ingreso del médico `rogelio` | A | ✔ Reconocido como **Dr. Rogelio Anchorena · Médico · Cardiología** (perfil completo, como en Production); menú sin Caja, Solicitudes, Proyección ni Configuración |
| Pacientes (padrón 32), Agenda, Pendientes, Copias | A (médico) | ✔ cargan, sin errores de página |
| Mensajes: el médico envía a la secretaría | A | ✔ guardado en el servidor con `creadoUid` y remitente propios |
| Ingreso de la secretaría | A | ✔ "Secretaría · Rol: Secretaría"; sin Historia clínica ni Caja; ve Agenda de todos, Pacientes, Pendientes, Carga |
| Secretaría: recibe lo general y lo dirigido a ella; **no** ve el mensaje dirigido a otro usuario (`medico_qa_staging`) | A | ✔ (H3-B de lectura) |
| Secretaría envía un mensaje (con H3-B de escritura activa) | A y B | ✔ "Supabase sincronizado de forma segura: 1 atención confirmada"; guardado con `creadoUid` |
| Secretaría: botón **Marcar leídos** | A y B | ✔ persiste en el servidor (agrega su login a `leidoPor`, también en mensajes ajenos generales: permitido por la guarda); no marca los que no ve |
| Médico: botón **Marcar leídos** (RPC) | A | ✔ persiste; no marca los dirigidos a otros |
**Corrección:** abrir la pantalla Mensajes **no** marca nada como leído; solo lo hace el botón **Marcar leídos** (leí el código publicado). Por lo tanto, abrir Mensajes es una prueba de solo lectura.
**No se pudo probar con cuentas sintéticas:** abrir un documento PDF (los documentos de STAGING pertenecen a `matias` y a `medico_qa_staging`, no a `rogelio`); queda para las cuentas reales de STAGING (el médico `fisiologia1814` posee 6 documentos del profesional `medico_qa_staging`).
**Nota del entorno de prueba:** en el navegador integrado el Service Worker no se registró (404/“unknown error fetching the script”); es un detalle de la copia local servida con `http.server`, no de la app.
