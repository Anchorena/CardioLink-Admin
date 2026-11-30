# F1 · Cierres de superficie (pasos 1 y 2) · secuencia exacta (PREPARADA — NO EJECUTAR sin autorización expresa de F1)

Estado al 2026-11-28. B1, B2 y B3 cerrados; GO técnico. Production sin modificar.

## 1. Alcance
| Incluye | No incluye |
|---|---|
| **Paso 1** `pending_review_padron_acceso_rol_v1_b_legacy_cierre_total.sql` (md5 `e8c34cffe376a84c1373f370134bb657`): en las 5 tablas heredadas (`atenciones`, `medicos`, `obras_sociales`, `pacientes`, `prestaciones`; vacías, sin uso) quita la política abierta y revoca todos los privilegios de `anon` y `authenticated`. `service_role` y el propietario conservan acceso. No borra tablas ni filas | F2–F8 |
| **Paso 2** `pending_review_acl_funciones_anon_v1.sql` (md5 `081119fcf0e92268885cd02b12601c15`): `REVOKE EXECUTE … FROM PUBLIC, anon` en `cardiolink_es_admin_u_owner()`, `cardiolink_es_propio_profesional(text)` y `cardiolink_has_communications_access()`; deja `authenticated`, `service_role` y propietario (mismo ACL que STAGING) | Módulo de usuarios, sesiones, H3-B, `admin-users`, frontend, JWT, secretos, Storage |

Cada paso es **una sola transacción** que aborta sin cambios si falla una precondición o una postcondición. Ninguno modifica datos clínicos ni administrativos. Rollbacks exactos: `…_cierre_total_rollback.sql` y `…_acl_funciones_anon_v1_rollback.sql` (probados: vuelven a la huella inicial).

## 2. Antes de empezar (todo de solo lectura, inmediatamente antes de F1)
| # | Control | Criterio de paso |
|---|---|---|
| P1 | Tu autorización expresa **de F1 solamente** | Recibida en el chat |
| P2 | Ventana de poco uso | 0 altas/restablecimientos, 0 escrituras en atenciones/pacientes y 0 sesiones nuevas en 30 min |
| P3 | **Respaldo nuevo**: `sh ~/…/respaldo_completo.sh pre-F1` (disco cifrado montado por vos) | Manifiesto sin fallas, 273/273 archivos de Storage, ensayo de restauración con filas idénticas, cambios de filas vs. el respaldo del 28/11 explicados |
| P3b | Copia externa del respaldo nuevo al pendrive (mismo procedimiento aprobado) | Hashes idénticos y montaje verificado |
| P4 | Foto base nueva (`f0_foto_base.sh pre_F1`) comparada con la de F0 | 0 diferencias estructurales |
| P5 | md5 de los 2 archivos SQL contra el manifiesto | Coinciden |
| P6 | Precondiciones leídas en Production | 5 tablas: RLS activa, 1 política cada una, 0 filas; 3 funciones: SECURITY DEFINER, `authenticated` y `service_role` ejecutan |

## 3. Ejecución
1. **Paso 1** (una transacción). **Control C1:** 5 tablas con 0 políticas, RLS activa, sin privilegios de `anon`/`authenticated`, `service_role` intacto, 0 filas; una llamada anónima a `rest/v1/<tabla>` ya no devuelve filas ni datos.
2. **Paso 2** (una transacción), solo si C1 pasó. **Control C2:** las 3 funciones sin `anon` ni `PUBLIC`, con `authenticated` y `service_role`; una llamada anónima a cada una es rechazada; una llamada con sesión real sigue respondiendo.
3. **Humo (C3, lo hacés vos, ~3 min):** Dueño ingresa en la app publicada, abre la agenda y un paciente con su HC; (opcional) Secretaría ingresa y abre la agenda. El portal público de verificación/cancelación sigue cargando. Sin 401/5xx inesperados.
4. **Cierre (C4):** foto post-F1 comparada con la previa. **Diferencia esperada y única:** ACL de 5 tablas y de 3 funciones, −5 políticas. Sin cambios en pacientes, atenciones, roles, asociaciones, configuración, Auth, Storage ni Edge (7 funciones, mismas versiones).

## 4. Criterios de detención y reversa
Detener ante: error en un paso, un control que no coincide, una cuenta real sin poder ingresar, cualquier 401/5xx inesperado, o cualquier diferencia fuera de lo esperado en la foto. Reversa inmediata: rollback del paso 2 y luego del paso 1 (cada uno en su transacción), y se repite la foto para confirmar que coincide con la previa. Si algo no se pudiera revertir, se restaura el objeto puntual desde el respaldo (§5 de `…_BACKUPS_EJECUCION.md`, escenario E2).

## 4b. RESULTADO DE LA EJECUCIÓN (2026-11-28, autorizada por el dueño: "Autorizo F1")
- **Previos:** P2 sin actividad en 30 min (sábado 19:09 y 19:50 -03; último ingreso 27/11 20:01), P4 estructura idéntica a F0, P5 md5 = manifiesto, P6 precondiciones cumplidas.
- **Respaldo nuevo `respaldo-production-2026-11-28_1944_pre-F1`:** 307 archivos sin fallas, 273/273 archivos de Storage, ensayo de restauración con 4.466/4.466 filas idénticas (solo falla la extensión `supabase_vault`, ya documentado), 0 cambios de filas respecto del respaldo anterior. Copia externa en el pendrive actualizada: imágenes idénticas (126/126 archivos por hash).
- **Paso 1** aplicado 22:50:49 UTC, código 0. **C1:** las 5 tablas con 0 políticas, RLS activa, sin privilegios de `anon`/`authenticated`, `service_role` intacto, 0 filas.
- **Paso 2** aplicado 22:51:16 UTC, código 0. **C2:** las 3 funciones sin `anon` ni `PUBLIC`; `authenticated` y `service_role` intactos. Llamadas anónimas por la API: 401 `permission denied` (las 5 tablas heredadas, `cardiolink_pacientes` y 2 funciones; la tercera respondió 404 por mi nombre de parámetro de prueba, y su privilegio de `anon` figura en `false` en la base).
- **C4 (foto tras F1 vs. previa):** única diferencia = ACL de 5 tablas y de 3 funciones, −5 políticas (65 → 60). Sin cambios en tablas de datos, Auth, Storage, triggers, extensiones, migraciones ni en las 7 Edge Functions.
- **Rollback listo (no usado):** `pending_review_acl_funciones_anon_v1_rollback.sql` y luego `pending_review_padron_acceso_rol_v1_b_legacy_cierre_total_rollback.sql`.
- **Pendiente de F1:** humo C3 del dueño (agenda y un paciente con HC en la app publicada).
- **Mantenimiento futuro (no bloquea):** resguardar los valores de `RESEND_API_KEY`, `TURNSTILE_SECRET_KEY`, `VERIFY_TURNSTILE_SECRET_KEY`, `APPOINTMENT_CANCEL_TOKEN_SECRET`, `PATIENT_REMINDERS_CRON_SECRET` (herramienta: `~/CardioLink-Respaldos/verificar_secreto.sh`).

## 5. Intervenciones tuyas en F1
1. Autorizar F1.
2. Montar el disco cifrado (contraseña, una vez) para el respaldo; conectar el pendrive y montar la copia para su verificación.
3. Humo C3.
Todo lo demás lo ejecuto y verifico yo, y te informo el resultado de cada control.
