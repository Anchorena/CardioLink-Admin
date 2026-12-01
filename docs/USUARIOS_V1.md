# Gestión de usuarios y asociaciones V1 — estado definitivo

**Estado: CERRADO el 2026-11-30.** Publicado en Production (base de datos, Edge Function `admin-users` v1 y frontend en GitHub Pages). PR-B #46 fusionado en `main` (`1a32158`).

## Qué quedó en producción
- **Base de datos (F1–F4):** cierre de 5 tablas heredadas y 3 funciones sin `anon`; módulo de usuarios (3 tablas, 23 funciones); nombres de secretarias; sesiones revocables con gancho de PostgREST (`cardiolink_usuarios_guard_token_v1`, falla cerrado) y política restrictiva de Storage; aislamiento de mensajes entre secretarias (H3-B).
- **Edge Function (F5):** `admin-users` v1 (`verify_jwt=false`, la sesión se valida adentro). Sin sesión 401, origen ajeno 403.
- **Frontend (F6):** pantalla Usuarios y permisos, primer ingreso, cambio de contraseña propia. Caché del service worker `cardiolink-v4.1.0-usuarios-v1-b4`.
- **Auth (F7):** `jwt_expiry` de Production = 3600 s (antes 28000).
- **Humo final (F8):** Dueño, Médico y Secretaría reales ingresaron correctamente con sesión nueva.

## Reglas operativas vigentes
- La incorporación de cuentas existentes está deshabilitada.
- No hay multicentro.
- No usar `supabase config push` (sobrescribiría configuración de Auth remota).
- Cambios de SQL en Production: solo con autorización expresa, con respaldo previo y rollback (`docs/propuestas/pending_review_usuarios_v1_PUBLICACION_rollback_completo.sql`; exportar antes `cardiolink_usuarios_eventos_v1`).
- Rollback instantáneo del control de sesiones: `pending_review_usuarios_v1_sesiones_PROPUESTA_gancho_rollback.sql`.
- Rollback del frontend: revertir el commit de fusión en `main`.

## Mantenimiento pendiente (no bloquea)
1. Resguardar fuera de Supabase los secretos de Edge Functions (`RESEND_API_KEY`, `TURNSTILE_SECRET_KEY`, `VERIFY_TURNSTILE_SECRET_KEY`, `APPOINTMENT_CANCEL_TOKEN_SECRET`, `PATIENT_REMINDERS_CRON_SECRET`): no son recuperables desde Supabase.
2. Plan de Supabase confirmado: **Free**. Production no tiene respaldos restaurables del proveedor; el respaldo vigente es la imagen cifrada local y su copia externa. Repetir un respaldo completo antes de cualquier cambio de base de datos.
3. Deuda técnica registrada y no corregida: 10 suites históricas y "Borrar mensaje" (DT-01…DT-14, `tests/fallas-conocidas.tsv`).

## Siguiente módulo
Portal del paciente (autorregistro por QR/enlace y acceso a estudios). No iniciado.
