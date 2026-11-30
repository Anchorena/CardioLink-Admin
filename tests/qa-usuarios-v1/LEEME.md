# QA reproducible · Gestión de usuarios V1 · Bloque 1 (SQL)

Dos páginas (sin Node, sin credenciales, sin tocar Supabase). Usan PostgreSQL real (PGlite desde jsDelivr) sobre `stubs.sql` (estado de STAGING/Production verificado en solo lectura: `cardiolink_user_roles` con su trigger de sellado e índices, `auth.users` mínimo, configuración legacy tipo Production) + el SQL REAL de la parte 1 de asociaciones (p1) del repo + `stubs_post_p1.sql` (profesionales autorizados de la Secretaría, definición real).

| Página | Qué prueba | Esperado |
|---|---|---|
| `sql-qa.html` | Apply (precondiciones/postcondiciones), re-apply rechazado, nada existente cambia (hash de políticas, privilegios, funciones, roles, asociaciones, configuración), rollback exacto, rollback que se niega con datos y se confirma, ciclos apply→rollback→apply, precondiciones que abortan | 14/14 |
| `ensayo-qa.html` | El `ensayo_reversible.sql` GENERADO (aplica → 172 aserciones positivas/negativas con cuentas sintéticas → rollback → compara) y 8 pruebas por mutación (la suite debe FALLAR si se debilita una defensa) | 12/12 |

```bash
cd <raíz del repo>
python3 -m http.server 9301 --bind 127.0.0.1
# abrir http://127.0.0.1:9301/tests/qa-usuarios-v1/sql-qa.html
# abrir http://127.0.0.1:9301/tests/qa-usuarios-v1/ensayo-qa.html
```
(el resultado queda en `window.__results`; si el navegador cachea la página, recargar sin caché).

## Límites
- Los stubs imitan a Supabase; la validación definitiva es el ensayo reversible en STAGING (`docs/propuestas/pending_review_usuarios_v1_ensayo_reversible.sql`) y, más adelante, el QA con sesiones reales junto con la Edge Function y la interfaz.
- No hay Edge Function ni interfaz en este bloque; el contrato está en `pending_review_usuarios_v1_CONTRATO_EDGE.md`.
- Si se cambia `pending_review_usuarios_v1_ensayo_pruebas.sql` o los SQL de apply/rollback, regenerar el ensayo: `sh docs/propuestas/pending_review_usuarios_v1_generar_ensayo.sh`.

## Bloque 2 · Edge Function `admin-users` (código local, NO desplegada)
Mismo servidor local (`python3 -m http.server 9301 --bind 127.0.0.1` desde la raíz del repo). Todo en memoria: PostgreSQL real (PGlite) con el SQL del Bloque 1 aplicado + un Auth SIMULADO (`admin-users-entorno.mjs`, comportamiento tomado del código fuente de Supabase Auth). Sin red, sin Supabase, sin cuentas reales.

| Página | Qué prueba | Esperado |
|---|---|---|
| `admin-users-qa.html` | Lógica pura, tubería HTTP (método, origen, tamaño, JSON, límites), 26 flujos con SQL real e inyección de fallas (alta, incorporación, desactivar/reactivar, restablecer, cambio obligatorio, contraseña propia de los 4 roles, carreras, compensaciones, asociaciones opcionales, secretos) y revisión estática de `index.ts`/`config.toml` | 45/45 |
| `admin-users-mutaciones.html` | 15 mutaciones del código (quitar una defensa): la suite debe FALLAR en cada una | 15/15 |
| `sesiones-qa.html` | PROPUESTA de seguridad de sesiones (tabla de revocaciones + disparadores + función de control + política restrictiva de Storage sobre un `storage.objects` de prueba): no cambia nada preexistente, rechaza tokens anteriores a un restablecimiento/desactivación, rollback exacto | 12/12 |
| `incremental-qa.html` | SQL INCREMENTAL 40001 → 55000: checks, ensayo reversible, mutaciones, aplicación con equivalencia exacta con el maestro, rollback, precondiciones | 11/11 |

`tests/admin-users-v1.js` corre con Node >= 18 la parte pura y estática (previsto para CI). Todavía no se ejecutó (este entorno no tiene Node); su lógica es la misma que corre en el navegador.
Límite: el gancho `db-pre-request` de PostgREST y el comportamiento real de Auth sólo se pueden verificar en STAGING (`docs/propuestas/pending_review_usuarios_v1_EDGE_PLAN_QA_STAGING.md`).

`admin-users-real-staging.mjs` es el arnés del QA REAL en STAGING (sin claves; la página que lo carga vive fuera del repositorio y el dueño inicia sesión él mismo). NO usarlo contra Production.

## Bloque 2B (local, nada aplicado en STAGING)
- `admin-users-qa.html` (67/67, ambos modos: ventana por edad y concesión atómica; incluye RS1–RS12 de `admin-users-casos-reservas.mjs`), `admin-users-mutaciones.html` (23 mutaciones), `incremental-qa.html` (11, incremental 55000), `sql-qa.html` (14) y `ensayo-qa.html` (20) sobre el maestro ya con la concesión.
- `concesion-qa.html` (15): incremental de la concesión sobre el estado de STAGING (`fixtures/pending_review_usuarios_v1_sin_concesion.sql`), equivalencia con el maestro, rollback, ensayo reversible y mutaciones del ensayo.
- `sesiones-qa.html` (24): componente base, política restrictiva de Storage (sobre un `storage.objects` de prueba), rollbacks independientes, ensayo reversible y 8 mutaciones. El gancho `db-pre-request` y el `storage.objects` real sólo se prueban en STAGING (plan 2B).
- Servidor local: `python3 -m http.server 9301 --bind 127.0.0.1` desde la raíz del repo; abrir cada página y leer `window.__results` / `window.__done`.

## Bloque 2B en STAGING (seguridad de sesiones)
- `admin-users-real-staging.mjs`: fases `S0` (desfase de reloj, junto con `docs/propuestas/pending_review_usuarios_v1_sesiones_S0_medicion_reloj.sql`), `H0` (cuentas qa7h_* y línea base), `H1` (cuenta legítima, anon, portal, rendimiento), `H2` (desactivar/reactivar/refresh), `H3` (restablecer y margen). Se corren con la página de QA real y la sesión del dueño de STAGING.
- Ensayo reversible de Storage: `docs/propuestas/pending_review_usuarios_v1_sesiones_PROPUESTA_storage_ensayo_reversible.sql` (envolver en `BEGIN; … ROLLBACK;`; termina en `ENSAYO_STORAGE_OK`).

## Fases 5 y 6 del Bloque 2B
- `admin-users-casos-revocacion-final.mjs` (casos RF 1-9, se corren dentro de `admin-users-qa.html` con un tercer entorno `crearEntorno({ sesiones: true })`, que carga además el componente base de sesiones): revocación final del restablecimiento, fallos parciales (Auth sin aplicar, timeout de Auth con efecto tardío, falla de la revocación final, login concurrente, reactivar con contraseña nueva, cuenta desactivada, secretos). `admin-users-mutaciones.html` agrega 3 mutaciones del modo `rf`.
- `admin-users-real-staging.mjs`, fases `ST0` (línea base y hueco previo, ANTES de la política de Storage), `ST1` (sin revocación: mismos resultados; escenario R-A con `ST1(cuenta, true)`), `ST2` (restablecer) y `ST3` (limpia los objetos sintéticos con el dueño). Las lecturas usan un parámetro único en la URL porque la caché de borde de Supabase puede repetir una lectura idéntica (misma URL y mismo token).

## Bloque 3 · interfaz "Usuarios y permisos" (local, sin Supabase)
- `ui-usuarios-qa.html` (23 pruebas de comportamiento contra `ui-usuarios-mock.js`, un servidor simulado con el contrato real de admin-users; `?permiso=0` prueba el modo sin permiso). `ui-usuarios-mutaciones.html` debilita 12 defensas del módulo (`ui-usuarios-cargador.js` aplica la mutación) y exige que la suite falle. `ui-usuarios-qa.html?escena=lista|detalle|nuevo|credenciales|sinvincular|incorporar|password|…&tema=oscuro` arma las escenas de las capturas; `ui-usuarios-movil.html` las muestra a 390 px.
- `ejecutar-suite-node.html?suite=tests/usuarios-permisos-v1.js` corre una suite de Node en el navegador (sin Node en el equipo). Servir el repositorio desde su raíz, p. ej. `python3 -m http.server 9301`.

## Bloque 4 · primer ingreso, contraseña propia, perfil y legado (local, sin Supabase)
- `ui-usuarios-qa.html` ahora corre 25 pruebas (listado/detalle con nombres y sin dominio técnico, Nuevo usuario con sugerencia de usuario, asociaciones con nombres y Guardar sólo con cambios, historial agrupado, modal propio de cierre sin copiar, contraseña propia con renovación/invalidación de sesión, legado neutralizado); `?permiso=0` sigue probando el modo sin permiso. `ui-usuarios-mutaciones.html` queda en 16 mutaciones (se reemplazó la del cambio obligatorio, que ahora vive en el módulo de primer ingreso, y se agregaron: cambio propio sin la contraseña actual, sugerencia que pisa lo escrito, Guardar habilitado sin cambios, `confirm()` nativo, legado con alta habilitada). Esa página es lenta en un panel en segundo plano: correrla en Chrome headless con tiempo virtual (`--headless=new --virtual-time-budget=1500000 --dump-dom`).
- `primer-ingreso-qa.html` (21 pruebas de `cardiolink-primer-ingreso-v1.js` contra un servidor simulado: cuenta activa/protegida/sin rol, desactivada, vencida, estado desconocido, sesión revocada, error de red con reintento, panel de cambio obligatorio, validación, éxito, rechazo, resultado incierto, no confirmado, reingreso, recarga/reapertura, reintento seguro, `perfilServidor`, sin almacenamiento ni consola). `?escena=panel|panel-error|panel-ok|reintento[&tema=oscuro]` arma las capturas.
- `tests/primer-ingreso-v1.js` (11) verifica la integración con el login real de `app.js`, el orden de carga en `index.html`, `sw.js` y la neutralización del alta heredada; correr con `ejecutar-suite-node.html?suite=tests/primer-ingreso-v1.js`.
- `ejecutar-suite-node.html?suite=a.js,b.js` acepta varias suites y resume cada una en `window.__resumen`.

