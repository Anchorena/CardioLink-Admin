# Gestión de usuarios V1 · Cierre 5A, ensayo H3-B, Storage con service_role y Bloque 5C

Rama `feat/gestion-usuarios-v1` · STAGING `yslhwdlzdknhskawqrtv` · 2026-11-27. Sin commit, push ni merge. **Production solo con consultas de solo lectura.** H3-B **no** aplicado. Humberto intacto.

## 1. Cierre del Bloque 5A (QA manual del Dueño)
Verificado por consulta de solo lectura, **sin revertir ni modificar tu cambio**:
- **Persistencia:** la secretaria real (`drm.anchorena`) figura con nombre y apellido guardados (revisión 1 → 2, activa, rol sin cambios).
- **Auditoría:** evento `cambio_nombre` (id 963, origen servicio) con actor = el Dueño (`anchorena.dr`, rol owner), antes vacío → después con el nombre; visible en el historial administrativo de la cuenta.
- **Listado:** el Dueño autenticado recibe el nombre por `cardiolink_usuarios_nombres_v1` y `cardiolink_usuarios_listar_v1` trae la cuenta con revisión 2 (la interfaz los combina).
- **Asociaciones:** la secretaria figura en la lista de asociaciones (junto al médico y al dueño) y su nombre llega por el mismo mapa; las 2 asociaciones existentes siguen inactivas como antes.
- **Sin efectos colaterales:** la configuración heredada, las políticas, las funciones, los pacientes y las atenciones no cambiaron; los únicos cambios de la foto son tus acciones (nombre, ingreso de sesión).
**Bloque 5A: CERRADO.**

## 2. Ensayo reversible H3-B (protección de escritura + lectura) — STAGING: PASS
`ENSAYO_PROTECCION_OK` (diagnóstico + 25 verificaciones con **ambas protecciones aplicadas** + rollback exacto), md5 del ensayo `fc661e48…`, con las políticas y triggers reales. PGlite: 25/25 (incluye la mutación del ensayo). Sin residuos, foto de 24 claves idéntica.
- Diagnóstico previo (STAGING real): la secretaria lee los 10 mensajes sintéticos, también los privados ajenos.
- Con ambas protecciones: la secretaria 1 ve solo lo general, lo dirigido a su login, lo que creó ella y el antiguo con su remitente; la secretaria 2 solo lo suyo y lo general; remitente falso, privados ajenos, mensajes al rol médico y antiguos de otro remitente quedan ocultos; el dueño sigue viendo todo; la secretaria sigue viendo **todas las atenciones** igual que el dueño (H3-A no cambia) y no ve la configuración; UPDATE/DELETE de un mensaje que no ve afectan 0 filas; enviar, marcar leído (general y dirigido) y borrar lo propio funcionan; suplantar, modificar o borrar mensajes ajenos se rechaza (42501); desactivar la cuenta corta la lectura de inmediato; los mensajes **reales** de STAGING no cambian; rollback exacto (funciones, triggers y políticas idénticos).
- Archivos: `pending_review_atenciones_mensajes_secretaria_v1.sql` (escritura), `…_lectura_secretaria_v1.sql` (lectura) y sus rollbacks; ensayo generado `…_mensajes_proteccion_v1_ensayo_reversible.sql`. **No aplicados.** Orden sugerido al aplicar: escritura → lectura; rollback inverso.

## 3. Storage con `service_role` (STAGING, objeto sintético `qa5s/…`, clave nunca impresa)
- `service_role` por HTTP: subir 200, leer 200, listar el prefijo 1 objeto, borrar 200. Sin clave ni sesión: 400. Objeto borrado: 0 residuos (53 objetos como antes). `service_role` **sí** opera Storage por HTTP, como se esperaba (evita RLS y el gancho por diseño): la protección es custodiar la clave (verificado: no está en el frontend).
- Hallazgo del bucket: `patient-documents` solo admite `application/pdf` e `image/jpeg` (text/plain da 415; la prueba usa PDF).
- **Evidencia del caché de borde:** la lectura repetida mostró `cf-cache-status: HIT` aun con `cache-control: private, no-cache`; tras **borrar** el objeto, la **misma URL con la misma clave** siguió devolviendo 200; la **misma URL con otro parámetro** devolvió 400 (estado real); a los 75 s la lectura original dejó de servirse (invalidación documentada de hasta 60 s). Confirma que el borde puede servir lo ya atendido hasta la invalidación o el vencimiento del token, y que un parámetro único en la URL lo evita.

## 4. Bloque 5C — Compatibilidad y CI
### 4.1 STAGING ↔ Production (solo lectura; instantáneas de catálogo)
- **Base:** PostgreSQL 17.6 en ambos; extensiones idénticas; `supautils` idéntico; buckets y límites idénticos (`billing-copies` 10 MB PDF; `patient-documents` 20 MB PDF/JPEG; ambos privados).
- **Falta en Production (propio del módulo):** 4 tablas (`cardiolink_usuarios_*`), 33 funciones, 6 triggers (auditoría de roles, revocaciones, inmutabilidad), la política restrictiva de Storage y el **gancho de PostgREST** (`pgrst.db_pre_request`). Checks previos del maestro sobre Production: `aplicado=false`, **`precondiciones_ok=true`**; `user_roles` con 3 cuentas activas (owner, médico, secretaria) y **2 asociaciones activas** (en STAGING están inactivas); cuentas de Auth 4 (1 sin rol), 10 sesiones.
- **Solo en Production:** las 5 tablas legacy con política abierta (Parte B).
- **Funciones comunes con diferencias:** 14 (código o privilegios). Las que importan: `cardiolink_es_admin_u_owner`, `cardiolink_es_propio_profesional` y `cardiolink_has_communications_access` son ejecutables por **PUBLIC/anon** en Production (en STAGING, solo `authenticated`): son booleanas basadas en `auth.uid()` (anon obtiene `false`) pero conviene alinearlas en la publicación. El resto de las diferencias de código (`can_delete_clinical_document(s)`, `has_clinical_documents_access`, `verificacion_*`, `patient_documents_actor_guard`) corresponden a módulos aún no publicados en Production (documentos/portal/presentaciones: `presentacion_os_confirmar_v1` de 2 vs 4 argumentos); no son del módulo de usuarios.
- **Tablas con columnas distintas:** `cardiolink_atenciones`, `hc_evoluciones`, `presentaciones_os_v1` (otros módulos) y `cardiolink_user_roles` (STAGING ya tiene `nombre`/`apellido`: esperado).
- **Edge Functions:** Production está **atrasada** y sin `admin-users`: `document-verify` v1 (STAGING v8), `patient-document-delivery` v7 (v12), `portal-gateway` v15 (v20), `patient-reminders-24h` v15 (v18), `patient-document-open` v6 con hash distinto (STAGING v5), `patient-communications` v19 con el **mismo** hash que v26, `appointment-cancellation-public` v7 mismo hash. Para esta publicación solo hay que crear `admin-users`; **no** se pide tocar las demás.
- **Migraciones:** 31 (STAGING) vs 25 (Production); las versiones difieren por fecha de aplicación, no son comparables por nombre. El orden relevante para el módulo es el de los SQL propuestos (ver 5D).
- **JWT:** Production `jwt_expiry` **28000 s** (STAGING 3600) → ver `pending_review_usuarios_v1_JWT_3600_PLAN.md`. Otras diferencias de Auth/Storage observadas en Production: Storage Analytics habilitado y transformación de imágenes habilitada; el resto de Auth (`enable_signup=false`, `otp_length=8`, confirmaciones, MFA, `site_url`, pooler) coincide con STAGING.
- **`ADMIN_USERS_ALLOWED_ORIGINS`:** no existe en ninguno de los dos proyectos (STAGING solo tiene `ADMIN_USERS_USAR_LEASE`; funciona porque `localhost` se permite siempre). **Origen real de CardioLink en Production: `https://anchorena.github.io`** (GitHub Pages, app en `/CardioLink-Admin/`; el origen CORS es esquema + host, sin ruta). Valor a configurar en la publicación: `ADMIN_USERS_ALLOWED_ORIGINS=https://anchorena.github.io`, más `ADMIN_USERS_USAR_LEASE=si` (el maestro ya incluye la concesión). Las demás funciones de Production ya tienen sus `*_ALLOWED_ORIGINS`. `supabase/config.toml` solo agrega `[functions.admin-users] verify_jwt = false` (como `patient-communications`).
- **Orden de aplicación a Production (a detallar en 5D):** (1) Parte B → (2) maestro del módulo + incremental de nombres → (3) sesiones/gancho y política de Storage → (4) H3-B si se autoriza → (5) secretos y despliegue de `admin-users` v8 → (6) frontend. `jwt_expiry` es independiente.

### 4.2 Nueve suites que fallan también en HEAD — clasificación (sin tocar ninguna aserción)
| Suite | Clase | Evidencia |
|---|---|---|
| `pacientes-backfill-sync` | **A** expectativa obsoleta | La prueba exige `saveConfig(); saveAtenciones();` incondicional; el código actual hace `saveConfig(); if(vinculadas) saveAtenciones();` (cambio deliberado de persistencia) |
| `solicitudes-turno-presentacion` | **A** expectativa floja | `/grant[^;]*delete/i` coincide con un **comentario** SQL ("no hay grant ni policy de delete"); no hay ningún GRANT DELETE real (revisado: descarta D) |
| `mensajeria-medico-remitente-v1` (7–11) | **A** harness obsoleto | `claveSegV1 is not defined`: el sandbox no incluye la función de claves por usuario que `app.js` usa ahora; las pruebas suponen la cola global |
| `documentos-qr-v2a-f2` | **A** (documentada) | La aserción pide la bandera QR apagada; `index.html` la activa a propósito |
| `documentos-verificacion-publica-v2a-f3` | **A** (documentada) | Espera `SITEKEY_PRODUCCION_PENDIENTE`; el archivo ya tiene la Site Key real |
| `documentos-seguridad-4c1` (F15) | **A** deriva de redacción | Busca la frase "módulo de copias para facturación"; la documentación hoy dice "Copias para facturación" |
| `aranceles-v2` (U5) | **B** adaptador | `ENOENT node:vm` en el navegador; con un `node:vm` mínimo en el adaptador pasa **37/37** |
| `copias-facturacion-v1` (S1) | **B** adaptador | `fs.readdirSync is not a function`; con `readdirSync` en el adaptador pasa **12/12** |
| `proyeccion-cobros-v1` (P9) | **B** adaptador | Idem; con `readdirSync` pasa **9/9** |
No hay ninguna **C** (defecto funcional), **D** (seguridad) ni **E** (regresión de esta rama) entre las nueve. Las A siguen sin corregirse (decisión tuya: cada una es una actualización de la expectativa con su justificación). Cambio de infraestructura de prueba (no de aserciones): `tests/qa-usuarios-v1/ejecutar-suite-node.html` ahora implementa `readdirSync` y un `node:vm` mínimo.
- Siguen necesitando **Node real** (el adaptador no alcanza): `finanzas-v5-seguridad-local`, `finanzas-v5-no-cobrar-extra-modal`, `finanzas-v5-produccion-solo-lectura`, `finanzas-v5-rango-mensual` y `portal-frontend` (más `run-bloque4c1`).

### 4.3 CI completo con Node real
- Ya existe el diseño: `tests/ci-suites.sh` (corre `*.test.cjs` con `node --test` y `tests/*.js`, y **compara base ↔ head** fallando solo ante fallas nuevas) y `docs/propuestas/pruebas-node22.workflow.yml` (para copiar a `.github/workflows/`; hoy el repositorio **no tiene `.github/`**, así que no hay CI activo). Sin dependencias de npm; Node 22.
- Esta estación **no tiene Node** y no instalé nada (descargar un binario requiere tu permiso). Dos caminos: **(a)** autorizarme a descargar Node 22 LTS desde nodejs.org a un directorio aislado, verificar su hash y correr `sh tests/ci-suites.sh run head.tsv` en la rama y en `main` y luego `comparar`; **(b)** activar el workflow en GitHub (requiere push/PR: no se hace sin tu autorización).
- Intenté usar el binario de la app de escritorio como Node: abrió otra instancia en lugar de ejecutar el script; la detuve de inmediato (solo queda tu instancia original).

### 4.4 Error de consola "An unknown error occurred when fetching the script"
**Reproducido** en el navegador integrado del panel: es el registro del Service Worker de la PWA (`sw.js?v=382`): la app lo captura y registra `No se pudo registrar la PWA…` como aviso. `sw.js` responde 200 (1041 bytes) y los 71 recursos cargan bien; `getRegistrations()` queda vacío. **Origen: el navegador integrado del panel (no registra Service Workers), no la aplicación ni el servidor.** No se pudo contrastar en un Chrome real (la sonda automática no terminó) → queda como **no atribuible a la aplicación; confirmar abriendo la app en tu Chrome** (el registro debería funcionar). Sin impacto funcional.

## 5. Preparación del cambio de JWT a 3600 s
Plan completo en `pending_review_usuarios_v1_JWT_3600_PLAN.md` (por qué, cómo —panel o API con solo `jwt_exp`; **no** `supabase config push` porque sobrescribiría 13 valores remotos—, efecto, verificación, criterios de detención y rollback). **No ejecutado.**

## 6. Integridad final de STAGING
Foto de 24 claves igual a la posterior al QA de nombres salvo tus acciones manuales (sesión de Auth, último ingreso y el nombre de la secretaria). Pacientes 32, atenciones 70, cuentas de Auth 3, roles 3, objetos de Storage 53, **0 residuos** (`qa*`, `qa5m`, `qa5s`), guarda y política de H3-B **no** presentes, `admin-users` v8 (resto idéntico), políticas/ACL/triggers sin cambios. Pool: 0 activas, 0 bloqueadas.

## 7. Bloqueantes reales para publicar
1. **JWT de Production 28000 s:** autorizar el cambio a 3600 (plan listo) o aceptar el riesgo.
2. **Parte B** sin aplicar en Production (decidir A "rol activo" o B "cierre total").
3. **H3-B:** autorizar la aplicación (escritura → lectura) en STAGING y luego en la publicación.
4. **Consolidar el SQL maestro** con los nombres y dar el orden definitivo (5D).
5. **Node real** para cerrar las 5 suites restantes y el CI (autorizar descarga de Node 22 o activar el workflow).
6. **Funciones de Production ejecutables por anon** (3): alinear con STAGING en la publicación.
7. Prueba visual con el humo final de cuentas reales de Médico y Secretaría, y 5D.
