# Backups de Production · propuesta de respaldo integral (PROPUESTA — nada de esto se ejecutó)

Estado al 2026-11-27. **No se creó ninguna copia nueva de información clínica** desde tu instrucción. Todo lo de abajo son consultas de solo lectura (listas, conteos, la ayuda de la CLI y un `--dry-run` que solo imprime el comando) y lectura de la documentación oficial de Supabase.

## 1. Qué hay hoy (hechos verificados)
- **Production** `tupacclmhaqiahhlttyz`: `supabase backups list` → `backups: null`, `pitr_enabled: false`. Igual en STAGING. Es consistente con el plan gratuito (la documentación oficial dice que los respaldos diarios automáticos son de los planes Pro, Team y Enterprise; el plan de tu organización "Anchorena Matias" **no figura en la CLI**: confirmalo en el panel, Settings → Billing).
- Tamaño a respaldar: base **21 MB**; Storage **273 archivos / 337 MB** (`patient-documents` 250 archivos, 325 MB; `billing-copies` 23, 12 MB). Esquemas con contenido propio: `public` (34 tablas, 95 funciones, 65 políticas, 27 triggers, 4 secuencias, 0 vistas), `auth` (4 cuentas), `storage` (metadatos de 2 buckets), `supabase_migrations` (25).
- Extensiones: `pg_stat_statements`, `pgcrypto`, `plpgsql`, `supabase_vault`, `uuid-ossp`. **Vault: 0 secretos** (no hay clave raíz que perder). Sin `pg_cron`. 1 publicación (la de Realtime). 6 *event triggers* de la plataforma. Roles con login: solo los de la plataforma (`authenticator`, `postgres`).
- Edge Functions: 7 (`supabase functions download <nombre> --use-api` baja el código **sin Docker**).
- Herramientas locales: **no hay** `pg_dump`, `psql`, Docker ni `age`/`gpg`. Sí hay `openssl`, `hdiutil` (discos cifrados AES-256 de macOS), Homebrew y **FileVault activado**.
- `supabase db dump` corre `pg_dump` **dentro de Docker**. Con `--dry-run` imprimí el script: usa un rol temporal que la CLI ya crea cuando consulta (`cli_login_postgres.<ref>`, el mismo mecanismo de todas las consultas de este trabajo) contra el pooler. **No hace falta la contraseña de la base**: una vez instalado `pg_dump` 17 se puede ejecutar ese mismo script sin Docker.

## 2. Qué puede respaldarse, qué puede restaurarse y qué requiere procedimiento especial
| Componente | ¿Se respalda? (cómo) | ¿Se restaura efectivamente? | Observaciones / procedimiento especial |
|---|---|---|---|
| Esquema `public` (tablas, índices, funciones, triggers, políticas RLS, permisos) | Sí: `pg_dump --schema-only` | **Sí** | Quitar las líneas `ALTER … OWNER TO "supabase_admin"` al restaurar (la documentación lo indica). Los 6 *event triggers* y la publicación de Realtime los crea la plataforma. |
| Datos clínicos y administrativos (`public`) | Sí: `pg_dump --data-only --use-copy` | **Sí** | Restaurar con `session_replication_role = replica` (desactiva triggers durante la carga, para que no se disparen guardas/auditoría). |
| Auth: cuentas, identidades, contraseñas (hash) | Sí: datos del esquema `auth` (`users`, `identities`) | **Sí, parcialmente** | Se restauran cuentas y hashes: las personas entran con su misma contraseña. **No** conviene restaurar `sessions`/`refresh_tokens` (todas deberán volver a ingresar, que es lo correcto). El JWT secret y las claves API de un proyecto nuevo **son otras**: hay que cambiarlas en la app (`SUPABASE_URL` y clave) y publicar. |
| Usuarios y roles de la aplicación | Sí: `cardiolink_user_roles`, asociaciones y auditoría están en `public` | **Sí** | Van junto con `auth` (los `user_id` deben coincidir). |
| Storage: metadatos | Sí (esquema `storage`, tablas `buckets`/`objects`) | Sí | Solo metadatos. |
| **Storage: los archivos físicos** | **No lo cubre `pg_dump` ni los respaldos de Supabase**: "la base solo contiene metadatos" (doc. oficial). Hay que bajarlos por la API o el protocolo S3 | **Sí, subiéndolos de nuevo** por la API con las mismas rutas | Script propio (Python, sin instalar nada): lista de `storage.objects` + descarga con la clave de servicio **solo en esta computadora** (nunca en el frontend ni en GitHub) + `sha256` de cada archivo + comparación con el `eTag`/tamaño de los metadatos. 337 MB: minutos. |
| Edge Functions (código) | Sí: `functions download --use-api` (7) | **Sí**: `functions deploy` | Los **valores** de los secretos **no se pueden leer** de vuelta (la CLI solo muestra un hash): hay que tenerlos en tu gestor de contraseñas. Hoy se conocen solo los nombres. |
| Configuración de Auth/API/Storage | Parcial: `supabase config pull` (ya lo uso en una carpeta temporal) + capturas del panel | Manual | Los secretos de SMTP/Apple/Twilio salen enmascarados: guardarlos aparte. `jwt_expiry` 28000, `enable_signup=false`, confirmación de email, MFA, URLs de redirección. |
| Historial de migraciones | Sí (`supabase_migrations`) | Sí | |
| Contraseñas de roles propios | No (la documentación lo aclara) | — | Hoy no hay roles propios con login (solo los de la plataforma). |
| Vault / `pgsodium` | Sin secretos | — | 0 secretos: no aplica. |
| Sesiones activas | No tiene sentido | **No** | Por diseño, tras restaurar se vuelve a ingresar. |
| Realtime, cron, webhooks | Publicación Realtime en la base; sin cron | Re-habilitar a mano | Pasos en el panel. |

**Lo que NO existe hoy:** ninguna restauración "de un clic" ni punto en el tiempo (PITR). Un desastre total se recupera **reconstruyendo** (ver §5), en horas, con la última copia manual.

## 3. Alternativas disponibles (sin dar por hecho un plan superior)
| Opción | Costo | Cubre | Límites |
|---|---|---|---|
| **A. Copia lógica manual local y cifrada (recomendada)**: `pg_dump` + script de Storage + código de funciones + configuración, en un disco cifrado AES-256 fuera del repositorio, con verificación y ensayo de restauración | **USD 0** (requiere instalar `postgresql@17` con Homebrew) | Todo lo de la tabla, incluidos los archivos de Storage | Es **manual** (RPO = la fecha de la última corrida). Se corre antes de cada fase de la migración y luego a diario/semanal (se puede programar con `launchd` en esta Mac, sin servicios externos) |
| B. Plan Pro de Supabase | Referencia pública: ≈ USD 25/mes (verificar en Billing) | Respaldo diario automático, 7 días; restauración desde el panel | **No incluye los archivos de Storage**; no es descargable; el proyecto queda inaccesible mientras se restaura. **Igual habría que mantener A para Storage.** |
| C. Pro + PITR | ≈ USD 100/mes adicionales por 7 días (más el Pro) | Recuperación a un instante (RPO ≈ 2 min) | Costo desproporcionado para 21 MB; tampoco cubre Storage |
| D. Servicios de terceros o GitHub Actions que envíen la base a la nube | Variable | — | **No recomendada**: sacaría datos clínicos a un tercero o a GitHub. No sin tu autorización expresa |
Recomendación: **A ahora** (cierra el bloqueante sin gastar), y evaluar **B** más adelante como complemento operativo, no como reemplazo.

## 4. Diseño de la solución A
**Destino seguro (fuera del repositorio):** un disco cifrado de macOS (`hdiutil create -encryption AES-256 -type SPARSEBUNDLE -fs APFS`, p. ej. `~/CardioLink-Backups.sparsebundle`, ~5 GB dispersos), con una contraseña **que escribís vos** (no pasa por el chat; guardada en tu gestor de contraseñas). FileVault ya cifra el disco de la Mac. **Segunda copia** del mismo archivo cifrado en un disco externo desconectado (fuera de la computadora; elegís dónde). Nada va a GitHub, a STAGING ni a servicios de terceros.
**Contenido de cada instantánea** (`AAAA-MM-DD_hhmm_<fase>/`): `roles.sql`; `schema.sql` (`public`); `data_public.sql.gz` y `data_auth.sql.gz` (sin `sessions`/`refresh_tokens`), `storage_meta.sql.gz`, `migraciones.sql.gz`; `storage/<bucket>/<ruta>` (archivos físicos); `functions/<7 funciones>/`; `config/` (config remota sin secretos + lista de nombres de secretos); `foto_base/` (la foto de 24 claves y el catálogo de F0); `SHA256SUMS`; `MANIFIESTO.txt` (conteos por tabla, tamaños, versión de `pg_dump`, hora).
**Verificación de integridad (cada corrida):** `gzip -t`; `shasum -c`; conteos y md5 por tabla contra una consulta en vivo en la misma ventana; cada archivo de Storage: tamaño y `sha256` vs metadatos; `pg_restore --list`/lectura del SQL sin errores.
**Ensayo de restauración en entorno aislado:** en **PostgreSQL 17 local** (Homebrew; sin red, sin datos fuera de esta Mac), base vacía + roles de plataforma simulados: cargar `schema.sql` + datos con `session_replication_role = replica` y verificar: mismos conteos y md5 de las 34 tablas, mismas 95 funciones/65 políticas/27 triggers (foto de F0 comparada con `f0_comparar.py`), y que `cardiolink_user_roles` ↔ `auth.users` coinciden. Limitación honesta: un Postgres común **no corre** el servicio de Auth ni Storage; esas dos piezas se ensayan por su tabla (datos) y por el script de archivos (subida a una carpeta local) — la restauración **real** de Auth/Storage requiere un proyecto Supabase nuevo (el plan gratuito permite 2 proyectos activos y ya hay 2: se haría pausando STAGING o al momento de un desastre real). **Después del ensayo se elimina el entorno local de forma segura.**
**Cadencia propuesta:** instantánea **antes de F1, F2, F3, F4, F5 y F6** (cada una etiquetada), más una semanal mientras dure la migración y luego mensual. Retención: las últimas 4 semanales + las de cada fase hasta cerrar V1.

## 5. Procedimiento de restauración (resumen)
| Escenario | Qué se hace |
|---|---|
| E1. Daño o borrado de **datos** en una tabla | Restaurar solo esa tabla desde la última instantánea (SQL de datos) en una transacción, tras comparar contra el estado actual; sin tocar el resto |
| E2. Problema de la **migración** | **No se usa el backup**: se usan los rollbacks del paquete (ya ensayados hasta la huella inicial). El backup es la red de seguridad si un rollback fallara |
| E3. Pérdida total del proyecto | (1) proyecto nuevo y extensiones; (2) `schema.sql` + datos (`replica`) + `auth` + `storage` metadatos + migraciones; (3) subir los archivos de Storage; (4) `functions deploy` + secretos desde tu gestor; (5) Auth/config manual; (6) cambiar URL y clave en la app y publicar; (7) humo completo. Todos deben reingresar. Estimación: horas |

## 6. Dónde quedó el respaldo lógico temporal y cómo protegerlo o eliminarlo
- **Ubicación exacta:** `/private/tmp/claude-501/-Users-matias-Documents-GitHub-CardioLink-Admin/6fdfa380-0984-4e13-af14-80b39f5bb34a/scratchpad/f0/f0/respaldo/` (11 archivos JSON + `SHA256SUMS`, 1,6 MB; directorio con permisos `700`: solo tu usuario). **Fuera del repositorio** (no está en `docs/propuestas/f0`, que solo tiene agregados: conteos, hashes y catálogo). No se subió a ningún lado.
- **Contenido real a tener en cuenta (lo verifiqué ahora, solo nombres de campos):** `datos_config_legacy.json` (1,5 MB) es la fila de configuración heredada: **incluye una copia del padrón de pacientes (≈1100 entradas con DNI, correo y teléfono), la tabla de sueldos de la secretaría, y para 5 perfiles el logo, la firma y las matrículas**. `datos_mensajes.json` tiene los 56 mensajes internos con su texto. `datos_user_roles.json` tiene las 3 cuentas (usuario/rol). El resto es definición (DDL). **Debe tratarse como dato clínico y administrativo sensible.**
- **Protección actual:** directorio `700`, disco con FileVault, carpeta temporal de la sesión (puede borrarse sola). **No recomiendo dejarlo ahí.**
- **Opciones:** (a) **moverlo** (no copiarlo) al disco cifrado de la §4 apenas lo crees y borrar el original; o (b) **eliminarlo ya**. En una Mac con FileVault y SSD APFS, un `rm -r` de la carpeta es suficiente (el sobrescrito "seguro" no es fiable en SSD; el cifrado de FileVault protege el resto); además vaciar la Papelera si pasó por Finder. Comando para (b), que **no ejecuté** y podés correr vos (o autorizarme): `rm -r "/private/tmp/claude-501/-Users-matias-Documents-GitHub-CardioLink-Admin/6fdfa380-0984-4e13-af14-80b39f5bb34a/scratchpad/f0/f0/respaldo"`. Como la solución A reemplaza a este respaldo (y lo supera), mi recomendación es **(b)** una vez creado el destino cifrado y hecha la primera instantánea completa.

## 7. Decisiones que necesito (nada se hace hasta tu respuesta)
1. ¿Autorizás instalar `postgresql@17` con Homebrew (incluye `pg_dump`/`psql` 17 y el entorno local de ensayo)? Alternativa: instalar Docker Desktop (más pesado).
2. Destino: ¿disco cifrado `~/CardioLink-Backups.sparsebundle` creado por vos (contraseña tuya) + copia en disco externo? ¿O preferís otro lugar?
3. ¿Autorizás la **primera instantánea completa** (lectura de Production: base, Auth, Storage físico, funciones, configuración) hacia ese destino cifrado, y el posterior ensayo de restauración local?
4. Confirmar en Billing el plan de la organización (y si querés evaluar Pro como complemento).
5. ¿Eliminar el respaldo temporal actual al terminar (recomendado) o moverlo al disco cifrado?
