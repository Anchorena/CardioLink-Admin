# Plan de QA DIRIGIDO · correcciones del Bloque 2A (para autorizar; NADA de esto se ejecutó)

Alcance: sólo regresiones directamente relacionadas con los cambios (no se repite el QA aprobado). Sólo STAGING (`yslhwdlzdknhskawqrtv`), cuentas sintéticas `qa2r_*`, el dueño inicia sesión él mismo en la página de QA. Reglas nuevas por lo aprendido:
- **Vigilancia de la base durante TODA prueba de conflicto**: `pg_stat_activity` (conexiones de `authenticator` con llamadas del módulo) antes, durante y después; criterio de corte: si aparece cualquier bucle (más de 2 llamadas activas del módulo sostenidas por más de 10 s), detener y eliminar las cuentas objetivo.
- Cada prueba de conflicto en su propia cuenta; nunca dos pruebas de conflicto en paralelo; primero UNA prueba aislada.
- Limpieza cuenta por cuenta (user_roles primero).

## Autorizaciones (separadas y en orden)
1. Corrección 40001→55000: checks previos → foto → ensayo reversible → aplicar el incremental → checks posteriores. Sin redesplegar.
2. Redesplegar `admin-users` con el código 2A (mapeo por HINT, tope 20 s, alta simultánea).
3. Bloques R y A de este plan.
4. SQL de sesiones y Storage (aparte): bloque S.

## R · Conflicto de revisión (después de 1 y 2)
| ID | Prueba | Esperado |
|---|---|---|
| R1 | UNA llamada `cambiar_estado` con revisión desactualizada, midiendo tiempo | HTTP 409 `REVISION` en < 3 s; 0 llamadas activas del módulo en `pg_stat_activity` a los 30 s |
| R2 | `restablecer_password` con revisión desactualizada | 409 `REVISION` en < 3 s; la contraseña no cambia |
| R3 | `cambiar_password_obligatorio` tras un restablecimiento intercalado (emisión vieja) | 409 `CREDENCIAL_CAMBIO` en < 3 s; la cuenta no se activa |
| R4 | UNA carrera: desactivar vs. restablecer con la misma revisión (dos conexiones) | uno 200 y el otro 409 `REVISION`, ambos < 5 s; estado final coherente; sin bucles |
| R5 | `ESTADO`, `RESERVA_VENCIDA`, `CREDENCIAL_VENCIDA` | conservan 409/410/410 (no se convirtieron en `REVISION`) |
| R6 | Latencia de lecturas del dueño (`listar`) durante R1–R4 | sin degradación (< 1 s) |

## A · Alta simultánea (después de 2)
| ID | Prueba | Esperado |
|---|---|---|
| A1 | Dos pedidos idénticos a la vez | un 201 con contraseña; el otro 409 `ALTA_EN_CURSO` con `reintentar_en_s`, sin contraseña; una sola cuenta de Auth y un rol |
| A2 | Tres pedidos idénticos | un 201 y dos `ALTA_EN_CURSO`; 0 compensaciones |
| A3 | Repetir la misma solicitud después del éxito | 200 `repetida`/`sin_password`; la contraseña original sigue vigente |
| A4 | Cuenta de Auth ajena con el mismo correo entre la reserva y la creación (carrera real no reproducible sin acceso a Auth: se prueba con una cuenta sintética creada por la propia función y la solicitud repetida de otra) | 409 sin tocar la cuenta ajena |
| A5 | Doble clic real desde la página de QA (dos `fetch` en el mismo tick) | idem A1 |

## S · Sesiones (después de 4; sólo con autorización específica)
1. Ensayo reversible `BEGIN…ROLLBACK` de `…_sesiones_PROPUESTA.sql` y de `…_storage.sql`: el SQL no cambia ninguna función ni política preexistente (hashes).
2. Aplicar; activar el gancho (`…_activar.sql`). Verificar que PostgREST lo ejecuta (un token revocado da 401 `TOKEN_REVOCADO`).
3. Cuenta sintética: guardar el token de una sesión cerrada, restablecer y completar el cambio (cuenta activa): ese token → 401 por PostgREST/RPC y **0 objetos / 403 por Storage** (lista y lectura de 1 byte con administrador sintético); el ingreso nuevo → 200. Repetir con desactivar→reactivar.
4. URLs firmadas: confirmar que una URL emitida antes sigue válida hasta vencer (esperado, documentado).
5. Anon y cuentas sin revocación: sin cambios; latencia p50/p95 de 50 pedidos con y sin gancho.
6. Reversa (`RESET` + DROP POLICY) y verificación de la API normal.
Criterio: cubre PostgREST, RPC y Storage; las Edge Functions ya rechazan (`getUser`); Realtime no aplica.

## Informe
PASS/FAIL por ID, tiempos medidos, estado del pool antes/durante/después, integridad por hash, residuos, auditoría generada, bloqueantes.
