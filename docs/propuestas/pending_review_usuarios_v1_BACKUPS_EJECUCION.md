# B1 · Respaldo completo de Production y ensayo de restauración (2026-11-28)

> Complementa `pending_review_usuarios_v1_BACKUPS_PROPUESTA.md`. **No contiene datos reales.** Los datos están solo en el disco cifrado (ver §1). Lectura de Production únicamente: no se modificó nada.

## 1. Dónde está cada cosa
| Qué | Dónde | Notas |
|---|---|---|
| Imagen cifrada (AES-256) | `~/CardioLink-Respaldos/cardiolink-respaldos.sparsebundle` | Se monta en `/Volumes/CardioLinkRespaldos`. Contraseña solo en el gestor del dueño (no está en el llavero ni en archivos). Fuera del repo y de iCloud |
| Respaldo completo | `…/respaldo-production-2026-11-28/` | 307 archivos con `SHA256SUMS` |
| Respaldo temporal del F0 (config heredada, mensajes, roles) | `…/F0-respaldo-temporal-2026-11-27/` | 11 archivos + `SHA256SUMS`, verificado idéntico a la copia original |
| Herramientas | `…/herramientas/` | Instalador Postgres.app 17.12 + hash, 7 scripts (sin secretos) |
| Segunda copia externa | Pendrive `MATIAS ECO`, carpeta `CardioLink-Respaldo-Cifrado/` (imagen cifrada completa + `SHA256SUMS_imagen.txt`) | Verificada el 2026-11-28 (§6) |
| Copia temporal original del F0 | **Eliminada** el 2026-11-28 del scratchpad tras verificar las dos copias | — |

## 2. Contenido del respaldo completo
| Componente | Archivo | Resultado |
|---|---|---|
| Base completa (esquemas, datos, Auth, metadatos de Storage, RLS, funciones, triggers, privilegios) | `db/postgres_completo.dump` (pg_dump 17.12, formato personalizado) | 75 tablas con datos, 4.466 filas, 65 políticas RLS, 95 funciones en `public` |
| Roles, membresías y configuración por rol (p. ej. el gancho de sesiones del rol `authenticator`) | `db/roles_y_config.json` | 16 roles, 19 membresías, 9 configuraciones. Sin contraseñas |
| Conteo de filas por tabla | `db/conteos_filas.tsv` | 76 tablas |
| Archivos físicos de Storage | `storage/patient-documents/` (250), `storage/billing-copies/` (23) | 273 de 273 coinciden en nombre y tamaño con la base |
| Edge Functions (código) | `edge/functions/` | 7 funciones + `_shared` (versiones activas) |
| Configuración de API/Auth/Storage/Realtime | `config/auth_y_api_config_remota.toml` | Incluye `jwt_expiry = 28000`; sin secretos (referencias `env()`) |
| Secretos de Edge Functions | `config/secretos_nombres_y_huellas.txt` | 21 nombres con huella SHA-256. **Los valores no se pueden leer** |
| Integridad | `SHA256SUMS` | 307 archivos, 0 fallas al re-verificar |

## 3. Ensayo de restauración (servidor local temporal, aislado, dentro del disco cifrado)
Servidor PostgreSQL 17.12 sin TCP (`listen_addresses` vacío), socket unix en el disco cifrado, sin credenciales de Production. Apagado y borrado al terminar; sin procesos activos.
- Roles recreados: 16 de 16.
- `pg_restore`: 7 errores, **todos de la extensión `supabase_vault`** (ver §4.1). Ningún otro objeto falló.
- Filas: 75 de 75 tablas restauradas, **4.466 de 4.466 filas iguales** a las de Production (`vault.secrets` tiene 0 filas).
- Estructura: 65 políticas RLS, 34 tablas de `public` con RLS activo, 95 funciones, 6 event triggers, 4 usuarios de Auth, 273 metadatos de Storage.
- La configuración por rol (gancho de sesiones) **no** viaja en `pg_dump`: está en `roles_y_config.json` y se reaplica a mano (§5).

## 4. Qué se respalda, qué se restaura y limitaciones
| Componente | ¿Se respalda? | ¿Se restaura de verdad? | Limitación / procedimiento especial |
|---|---|---|---|
| Datos clínicos y administrativos (tablas `cardiolink_*`) | Sí | **Sí**, ensayado: filas idénticas | — |
| Esquema, RLS, funciones, triggers, privilegios | Sí | **Sí**, ensayado | Dueños (`supabase_admin`, etc.) requieren los roles creados antes |
| Usuarios de Auth (correo, hash de contraseña, metadatos) | Sí (en el volcado) | **Sí**, ensayado (4 usuarios) | Las sesiones activas no se conservan: todos deben volver a ingresar |
| Roles y membresías | Sí (JSON) | Sí, ensayado | Las contraseñas de roles propios no se guardan (no hay roles propios con contraseña) |
| Gancho de sesiones (`pgrst.db_pre_request`) y demás config por rol | Sí (JSON) | **Manual** | `ALTER ROLE … SET …` con los valores del JSON |
| Archivos de Storage | Sí (273 archivos) | **Manual** | Se vuelven a subir con script (`supabase storage cp -r`) y deben coincidir con `storage.objects` (índice incluido en `storage/_indice_objetos_segun_base.tsv`) |
| Edge Functions | Sí (código) | Sí, con `supabase functions deploy` | Requiere autorización; no se restauran solas |
| Secretos de Edge Functions | **Solo nombres** | **No desde este respaldo** | Hay que volver a cargarlos desde su origen (ver §4.2) |
| Configuración de Auth/API | Sí (TOML) | Manual desde el panel o CLI | `config push` está prohibido en este proyecto sin autorización expresa |
| `supabase_vault` | Sin secretos (0) | No ensayable con herramientas comunes | §4.1 |
| Backups propios del proveedor | **No existen** (sin copias diarias ni PITR en el plan actual) | — | Ver §7 |

### 4.1 Vault
Production tiene 0 secretos en el Vault, por lo que no hay nada que perder. La extensión `supabase_vault` no existe en un PostgreSQL común, por eso 7 sentencias fallan en un ensayo local. En una restauración real sobre un proyecto de Supabase la extensión existe y esas sentencias funcionan. Si algún día se usa el Vault, su clave raíz **no** está en ningún respaldo lógico.

### 4.2 Secretos de las Edge Functions (valores no recuperables)
Para reconstruir Production desde cero hay que tener los valores en el gestor de contraseñas del dueño. Los creados por la plataforma (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_JWKS`, `SUPABASE_PUBLISHABLE_KEYS`, `SUPABASE_SECRET_KEYS`, `SUPABASE_DB_URL`) se regeneran solos. **A resguardar por el dueño:** `RESEND_API_KEY`, `RESEND_FROM_EMAIL`, `TURNSTILE_SECRET_KEY`, `VERIFY_TURNSTILE_SECRET_KEY`, `APPOINTMENT_CANCEL_TOKEN_SECRET`, `PATIENT_REMINDERS_CRON_SECRET`, y los valores de configuración `*_ALLOWED_ORIGINS`, `APPOINTMENT_CANCELLATION_PUBLIC_URL`, `VERIFY_TURNSTILE_ACTION`, `VERIFY_TURNSTILE_HOSTNAMES`. Si se pierde `APPOINTMENT_CANCEL_TOKEN_SECRET`, se invalidan los enlaces de cancelación ya enviados.

## 5. Procedimientos de restauración (resumen)
Nunca restaurar sobre Production sin autorización expresa y sin un respaldo nuevo previo. Siempre ensayar primero en un proyecto aparte o en local.
- **E1 · Restauración local de ensayo:** `herramientas/scripts/ensayo_restauracion.sh <carpeta del respaldo>`.
- **E2 · Pérdida parcial (una tabla o función):** extraer solo ese objeto del volcado con `pg_restore --table` o `--function` hacia una base local y copiar lo necesario con una transacción corta.
- **E3 · Proyecto nuevo (desastre):** crear proyecto, restaurar roles y volcado (`pg_restore --no-owner` si los roles difieren), reaplicar la configuración por rol, subir Storage con script, desplegar las 7 funciones, cargar los secretos, y recién entonces apuntar el frontend.

## 6. Segunda copia externa (hecha y verificada el 2026-11-28)
Se copió la imagen cifrada completa (`cardiolink-respaldos.sparsebundle`, 629 MB) a un pendrive FAT32 con el volumen desmontado, sin formatear ni borrar nada del pendrive (sus 42 elementos previos quedaron intactos).
- 84 de 84 archivos de la imagen con hash idéntico al origen; la copia es una imagen cifrada.
- Montada en solo lectura con la contraseña: 307 de 307 archivos del respaldo completo, 11 de 11 del respaldo temporal del F0 y el instalador de herramientas verifican contra sus `SHA256SUMS`.
- El respaldo temporal original del scratchpad era idéntico a su copia en el pendrive y se eliminó. Pendrive expulsado de forma segura.
- Para restaurar desde el pendrive: `hdiutil attach "<pendrive>/CardioLink-Respaldo-Cifrado/cardiolink-respaldos.sparsebundle"` (pide la contraseña **una sola vez**).

## 7. Plan de Supabase y alternativas
Se comprueba en `https://supabase.com/dashboard/org/onwhldvfdqcahzumuwjq/billing`. La API de Production informa `backups` vacío y PITR desactivado, lo que coincide con el plan Free. Con este respaldo local el bloqueante B1 se puede cerrar sin cambiar de plan. Pasar a Pro daría copias diarias del proveedor (7 días, sin archivos de Storage); PITR es un adicional aparte. Ambas son opciones, no condición para F1.

## 8. Cadencia propuesta
Un respaldo completo nuevo **inmediatamente antes de F1, F2, F3, F4, F5 y F6**, y semanal mientras haya actividad. Cada uno en su carpeta fechada del disco cifrado, con manifiesto y re-verificación. Retener al menos los 3 últimos.
