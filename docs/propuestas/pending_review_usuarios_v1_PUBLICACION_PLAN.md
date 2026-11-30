# Gestión de usuarios V1 · PLAN DE PUBLICACIÓN a Production (PREPARADO — NO EJECUTAR sin autorización expresa)

Estado al 2026-11-27. Production `tupacclmhaqiahhlttyz`. **Nada de este plan se ejecutó en Production.** Rama `feat/gestion-usuarios-v1`, sin commit/push/merge. Humberto intacto. Incorporación de cuentas existentes **deshabilitada** (`incorporar: false`). Multicentro fuera de alcance.

## 1. Qué se publica (inventario y diff)
**Base de datos (9 pasos, en este orden; md5 en `pending_review_usuarios_v1_PUBLICACION_MANIFIESTO.txt`):**
| # | Paso | Archivo | Rollback independiente |
|---|---|---|---|
| 1 | Parte B · cierre total de las 5 tablas legacy vacías | `padron_acceso_rol_v1_b_legacy_cierre_total.sql` | `..._cierre_total_rollback.sql` |
| 2 | ACL · cierre a `anon` de 3 funciones | `acl_funciones_anon_v1.sql` | `..._rollback.sql` |
| 3 | Módulo · SQL maestro (Bloque 1: 4 tablas, funciones, auditoría) | `usuarios_v1.sql` | `usuarios_v1_rollback.sql` (exige `set_config('cardiolink.rollback_confirmado','si',false)`) |
| 4 | Módulo · nombres de secretarias | `usuarios_v1_incr_nombres.sql` | `..._incr_nombres_rollback.sql` |
| 5 | Sesiones · base (revocaciones, disparadores, token vigente) | `usuarios_v1_sesiones_PROPUESTA.sql` | `..._PROPUESTA_rollback.sql` |
| 6 | Sesiones · política restrictiva de Storage | `..._PROPUESTA_storage.sql` | `..._storage_rollback.sql` |
| 7 | Sesiones · gancho de PostgREST (`ALTER ROLE authenticator`) | `..._PROPUESTA_activar.sql` | `..._gancho_rollback.sql` (efecto inmediato) |
| 8 | H3-B · guarda de escritura de mensajes | `atenciones_mensajes_secretaria_v1.sql` | `..._rollback.sql` |
| 9 | H3-B · aislamiento de lectura de mensajes | `atenciones_mensajes_lectura_secretaria_v1.sql` | `..._rollback.sql` |
Generados: `…_PUBLICACION_instalacion_completa.sql` (1148 líneas, los 9 pasos en orden) y `…_rollback_completo.sql` (en orden inverso). El maestro (paso 3) **no** contiene los nombres: el orden maestro → incremental es el aprobado y probado; se publica así (no se reescribe el maestro para no invalidar la evidencia de las pruebas ya hechas).
**Edge Function:** crear `admin-users` **v8** (no existe en Production). Archivos: `supabase/functions/admin-users/core.mjs` (sha256 `d7c55c20…`) e `index.ts` (`4d66ca1b…`); `supabase/config.toml` agrega solo `[functions.admin-users] verify_jwt = false`.
**Frontend (8 modificados + 4 nuevos):** `app.js` (+68 −… login/perfil/primer ingreso; `?v=40134-usuarios-b4`), `index.html`, `sw.js` (CACHE `cardiolink-v4.1.0-usuarios-v1-b4`), `cardiolink-config-v1.js` (4 líneas), nuevos `cardiolink-primer-ingreso-v1.js`, `cardiolink-usuarios-permisos-core-v1.js`, `cardiolink-usuarios-permisos-v1.js` (`?v=3-nombres`), `cardiolink-usuarios-permisos-v1.css`. **No commitear** `supabase/.temp/` (metadatos locales del CLI) ni `docs/propuestas/capturas*` salvo que se quiera conservarlas.
**Pruebas y documentación:** 3 suites Node nuevas (`usuarios-permisos-v1`, `primer-ingreso-v1`, `admin-users-v1`), 4 expectativas ajustadas en el Bloque 4 (`config-v1a-presentacion`, `identidad-protegida-v1`, `perfil-medico-professional-id-v1`), páginas de QA en `tests/qa-usuarios-v1/`, ~75 documentos de `docs/propuestas/`.
**No se publica:** `jwt_expiry` (cambio de configuración aparte), Edge Functions existentes, multicentro, incorporación de cuentas.

## 2. Ensayo de instalación desde cero y equivalencia (hecho en local y contra STAGING)
- `tests/qa-usuarios-v1/publicacion-qa.html` (PostgreSQL real): parte de un estado tipo Production, aplica los 9 pasos, valida checks y comportamiento integrado, **revierte todo en orden inverso hasta la huella inicial exacta** y reinstala: **16/16**.
- **Equivalencia con el estado aprobado de STAGING** (solo lectura): tras instalar desde cero, el módulo es **idéntico**: 34 funciones (código, privilegios, SECURITY DEFINER, configuración), 2 políticas, 7 triggers, 5 tablas (columnas, RLS y privilegios por rol anon/authenticated/service_role), 20 restricciones y el gancho en `authenticator`.

## 3. Orden exacto de publicación (con puertas de control)
**F0 · Preparación (sin cambios):** verificar el manifiesto (md5); ventana de poco uso (0 altas/restablecimientos, 0 escrituras en atenciones/pacientes y 0 sesiones nuevas en 30 min, como en 0B); copia de seguridad/snapshot del proyecto; checks de solo lectura en Production (`usuarios_v1_checks.sql` → `precondiciones_ok=true`; sesiones; conteos de pacientes/atenciones/roles/asociaciones); foto de integridad (24 claves). Ensayos reversibles dentro de `BEGIN…ROLLBACK` en Production de los pasos con ensayo propio (`usuarios_v1_ensayo_reversible.sql`, `…_incr_nombres_ensayo_reversible.sql`, `…_sesiones_PROPUESTA_ensayo_reversible.sql`, `…_mensajes_proteccion_v1_ensayo_reversible.sql`); los pasos 1 y 2 se verifican por checks previos/posteriores y rollback exacto (PGlite 14/14 y 12/12).
**F1 · Cierres de superficie (pasos 1–2).** Puerta: tablas legacy sin privilegios para `anon`/`authenticated` y 0 filas; 3 funciones sin `anon`; la app y el portal público siguen funcionando (humo: ingresar y abrir un paciente; el portal no usa esas funciones).
**F2 · Módulo (pasos 3–4).** Puerta: `checks_usuarios_v1` aplicado, `checks_incr_nombres` `con_nombres`, foto sin cambios en pacientes/atenciones/roles/asociaciones/configuración.
**F3 · Sesiones (pasos 5 → 6 → 7).** El gancho va **último y se prueba al instante** con un token real de tu cuenta (debe seguir operando) y con el rollback del gancho a mano. Puerta: `checks_sesiones` completo; cuenta del Dueño opera sin errores 401.
**F4 · H3-B (pasos 8 → 9).** Puerta: la secretaria real (revisión previa de sus mensajes) ve los generales, los dirigidos a su login y los suyos; la app envía, marca leído y recibe; atenciones/agenda intactas.
**F5 · Edge Function.** Secretos: `ADMIN_USERS_ALLOWED_ORIGINS=https://anchorena.github.io` (origen real de la app: GitHub Pages) y `ADMIN_USERS_USAR_LEASE=si`; `ADMIN_USERS_MODO_PASSWORD` por defecto (`usuario`, como en STAGING). Despliegue solo de esta función: `supabase functions deploy admin-users --project-ref tupacclmhaqiahhlttyz --no-verify-jwt --use-api`. Puerta: sin sesión → 401; origen no permitido → 403; las otras 7 funciones con versión y hash sin cambios.
**F6 · Frontend.** Publicación de `main` en GitHub Pages (PR + merge: requiere tu autorización; no se hace desde acá). El Service Worker cambia de caché (`…-usuarios-v1-b4`): los equipos se actualizan al recargar. Puerta: login del Dueño, Usuarios y permisos, listado con 3 cuentas.
**F7 · JWT** (independiente; ver `pending_review_usuarios_v1_JWT_3600_PLAN.md`).
**F8 · Humo final dirigido con cuentas REALES** (ver §5).

## 4. Edge Functions antiguas: cuáles necesitan actualización (justificación)
**Ninguna.** Este paquete solo requiere **crear** `admin-users`. Las diferencias de versión de Production responden a otros módulos (documentos/QR/verificación pública, portal, presentaciones) con su propia publicación:
| Función (Production → STAGING) | ¿Necesaria para este paquete? | Motivo |
|---|---|---|
| `document-verify` v1 → v8 | No | Verificación pública de documentos (módulo aparte) |
| `patient-document-delivery` v7 → v12 | No | Envío al paciente; usa el JWT de la persona: sigue válido con el gancho y la política de Storage (token vigente) |
| `patient-document-open` v6 (hash distinto de STAGING v5) | **No tocar** | Production tiene una versión más nueva/divergente: reemplazarla sería un retroceso |
| `portal-gateway` v15 → v20, `patient-reminders-24h` v15 → v18 | No | Portal y recordatorios usan `service_role`; el módulo no cambia sus tablas |
| `patient-communications` v19 (mismo hash que v26), `appointment-cancellation-public` v7 (mismo hash) | No | Idénticas |
Las políticas de H3-B solo filtran filas `tipoRegistro='mensaje'` para el rol secretaría; ninguna de estas funciones lee mensajes como usuario secretaria.

## 5. Humo final dirigido (cuentas reales; sin cambiar contraseñas)
1. **Dueño:** ingreso; Usuarios y permisos lista 3 cuentas; abrir historial; el nombre de la secretaria visible; *no* cambiar su contraseña.
2. **Médico real (`fisiologia1814`):** ingreso, agenda y paciente; no ve usuarios ni mensajes ajenos.
3. **Secretaria real (`drm.anchorena`):** ingreso, agenda, sala de espera, carga de un turno de prueba (y su eliminación); mensajería: recibe los generales y los suyos, envía uno, marca leído; **no** ve mensajes privados ajenos; no ve la configuración ni Usuarios y permisos.
4. **Sesiones:** cerrar sesión y volver a ingresar en los tres; token revocado de una cuenta sintética creada para la prueba y luego eliminada (en Production solo si lo autorizás).
5. **Storage:** abrir un documento propio (URL firmada de 120 s) con cada rol que corresponda.
6. Verificación de integridad (foto de 24 claves) y pool.

## 6. Criterios de detención (cualquiera → detener y revertir la fase)
Una cuenta real que no pueda ingresar o recibe 401 inesperado; error en un paso de SQL (la transacción del paso se revierte sola; no se avanza); `checks` que no coincidan; cambio no esperado en pacientes/atenciones/roles/asociaciones/configuración; sesiones de Auth que cambien de forma anómala; 5xx de PostgREST tras el gancho; latencia sostenida > 2× en consultas de la app; cualquier diferencia entre el md5 aplicado y el manifiesto.

## 7. Plan de recuperación
- **Por paso:** cada SQL tiene rollback propio y exacto (probado en conjunto en orden inverso: vuelve a la huella inicial). El **gancho** se retira en un instante (`..._gancho_rollback.sql`); si la API se vuelve inestable es lo primero que se revierte.
- **Orden de reversa completo:** `…_rollback_completo.sql` (9 → 1). La reversa del maestro **elimina las tablas del módulo con su auditoría**: antes de usarla se exporta `cardiolink_usuarios_eventos_v1`.
- **Edge:** eliminar `admin-users` o desactivarla; la app anterior sigue funcionando (el alta de usuarios heredada ya no estaría, por diseño).
- **Frontend:** revertir el merge (Pages publica de `main`); el Service Worker restituye la versión anterior.
- **Datos:** el módulo no modifica pacientes, atenciones ni la configuración; los roles solo ganan 2 columnas opcionales.

## 8. Verificación de residuos (hecha)
Código publicable sin referencias a cuentas ni prefijos sintéticos; `app.js` apunta a Production con la clave publicable; sin claves de servicio ni contraseñas incrustadas (las coincidencias son validaciones que las rechazan); `ALTA_USUARIO_LEGACY_HABILITADA=false`, `incorporar: false`, `OCULTAR_ASOCIACIONES_LEGADO=true`; sin instrumentación de QA (`__esp`, `UsuariosMockV1`, `QAH`) fuera de `tests/`; el único `console.log` de `admin-users` registra un objeto filtrado (acción, código HTTP, paso, ámbito; nunca nombres ni contraseñas); sin `.env` versionados. **Observación:** el proyecto STAGING figura en archivos **ajenos a este módulo y sin cambios** (portal público, verificación pública y una lista permitida de la UI de asociaciones): son referencias deliberadas, no residuos.

## 9. Decisiones y autorizaciones que se necesitan para ejecutar
1. Ventana y autorización expresa de F0–F8 (por fases) en Production.
2. Actualizar los 4 pines de las pruebas (3 de versión y 1 de forma de llamada) en la misma publicación, con la evidencia del informe de CI.
3. Cómo activar el workflow de CI (ver informe de CI) antes del PR.
4. Cambio de `jwt_expiry` a 3600 s (aprobado conceptualmente): fecha y canal.
5. ¿Se publican también las capturas y los ~75 documentos de `docs/propuestas/` en el repositorio?
