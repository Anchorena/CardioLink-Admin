# Plan de QA real en STAGING · admin-users + seguridad de sesiones (para autorizar; NADA de esto se ejecutó)

Reglas: sólo STAGING (`yslhwdlzdknhskawqrtv`, `--project-ref` explícito); sólo cuentas SINTÉTICAS `qa2_*` creadas por la propia función; las cuentas reales (dueño, secretaria, médico, y Humberto) NO se tocan; Production fuera de alcance; yo no escribo contraseñas: el dueño inicia sesión él mismo en la página de QA local (pegada a STAGING) y las cuentas sintéticas ingresan con las temporales que devuelve la función. No se modifica `app.js` ni la interfaz: la página de QA es un archivo de `tests/` que no se publica.

## Autorizaciones que se necesitan (por separado, en este orden)
1. Desplegar `admin-users` en STAGING con sus variables (`ADMIN_USERS_ALLOWED_ORIGINS` con `http://127.0.0.1:<puerto>` y `ADMIN_USERS_MODO_PASSWORD=usuario`).
2. Bloques A a F (sólo la función; sin SQL nuevo).
3. Bloque S: aplicar la propuesta de sesiones con ensayo reversible previo y activar el gancho (SQL nuevo).

## Preparación
- Fotos de integridad por hash antes y después (las mismas 24 claves del ensayo del Bloque 1 + auth.users y auth.sessions).
- Lista de cuentas reales y de sus sesiones: no deben cambiar.
- Limpieza al final: borrar las cuentas `qa2_*` de Auth con la API de administración (el rol se elimina en cascada). Quedan sus eventos de auditoría (el historial es de sólo anexar): se informan, no se borran, salvo orden expresa con el rollback confirmado.

## A. Validaciones empíricas de Auth (cuentas sintéticas)
| ID | Qué se prueba | Resultado esperado | Si difiere |
|---|---|---|---|
| E1 | `refreshed_at` durante una renovación: iniciar sesión, anotar la fila de la sesión, renovar el token, comparar | `refreshed_at` avanza | La ventana calculada del Bloque 1 pierde valor (ya no se usa en la Edge Function) |
| E2 | `ban`: bloquear una cuenta con sesión viva; intentar renovar el token; intentar ingresar | Ingreso y renovación rechazados | Documentar: el bloqueo no basta; la desactivación depende del SQL |
| E3 | Desbloqueo con `ban_duration:'none'` | Vuelve a ingresar | Buscar el valor soportado |
| E4 | `signOut(jwt,'others')` con dos sesiones | Queda sólo la del JWT; las otras no renuevan | Revisar el cierre en `credencial_confirmar_v1` |
| E5 | `PUT /user` con la misma contraseña (modo `usuario`) y con una nueva; ¿pide reautenticación? | `same_password` 422; la nueva cierra las otras sesiones | Pasar a `ADMIN_USERS_MODO_PASSWORD=admin` (probado localmente) |
| E6 | Token de una sesión CERRADA contra la API de datos (`GET /rest/v1/…` con un token firmado antes del cierre) | **Se espera que PostgREST lo acepte** (confirma el riesgo) | Si lo rechaza, el requisito ya está cubierto por Auth |
| E7 | Token de una sesión ACTIVA anterior a un restablecimiento | Idem E6 (tras el restablecimiento la sesión se cierra) | — |
| E8 | La actualización administrativa de contraseña cierra todas las sesiones | Sí | Ajustar el orden en `restablecer_password` |
| E9 | `createUser` con `disable_signup=true` y con `app_metadata` | Crea la cuenta y guarda `app_metadata` | **Bloqueante** para `crear_usuario`: replantear (invitación) |
| E10 | `getUser` con sesión cerrada / cuenta bloqueada | 403 | La Edge Function agrega la comprobación propia |
| E11 | `listUsers` (paginación) y `email_exists` al crear un correo repetido | Código `email_exists` 422 | Ajustar la detección |

## B. Funcional de punta a punta (función real, base real, cuentas sintéticas)
Crear médico y secretaria; ingreso con la temporal; cambio obligatorio (la temporal no se reutiliza; contraseña débil rechazada); acceso a datos sólo después del cambio (probar una lectura con el JWT antes y después); desactivar/reactivar y reactivar con contraseña nueva; restablecer; incorporar una cuenta preexistente SINTÉTICA (sin cambio y con cambio forzado); contraseña propia de médico, secretaria, administrador (sintético con rol admin creado por SQL de QA aprobado) y dueño (sólo con la contraseña propia de la cuenta de prueba, nunca la real); asociaciones DESPUÉS de activar con las RPC existentes; médico sin secretaria y secretaria sin médicos (cero profesionales).
Negativos reales: sin JWT, JWT de secretaria/médico, origen no permitido, cuerpo grande, acción inventada, `owner/admin` como objetivo, revisión vieja.

## C. Concurrencia con dos conexiones reales
Se usan dos clientes simultáneos (dos pestañas/hilos de la página de QA o dos procesos) contra la función desplegada. Casos: (1) `crear_usuario` duplicado con la misma solicitud; (2) misma persona/profesional con solicitudes distintas; (3) reset del administrador mientras la persona cambia su contraseña; (4) desactivar vs. activar simultáneos; (5) dos restablecimientos simultáneos; (6) incorporar vs. crear con el mismo correo.
Esperado: una sola cuenta/rol, sin estados intermedios con acceso, la emisión vieja rechazada, ninguna cuenta desactivada que quede activa. El SQL usa bloqueos de fila y de asesoría por correo; esta prueba confirma que se comportan como en la simulación.

## D. Fallos parciales reales
Sin código de prueba en la función. Se verifican en STAGING los comportamientos de Auth de los que depende cada compensación (E2, E8, E9, E11) y el borrado real de una cuenta recién creada; los fallos intermedios se cubren localmente con inyección de fallas (F5 a F22).

## E. Higiene
Respuestas y registros de la función (Logs de la plataforma) sin contraseñas ni tokens; `Cache-Control: no-store` en todas las respuestas; CORS sólo para los orígenes configurados; rastro de auditoría completo y sin secretos.

## S. Seguridad de sesiones (propuesta; requiere la autorización 3)
1. Ensayo reversible `BEGIN…ROLLBACK` de `…_sesiones_PROPUESTA.sql` y comparación de hashes (el SQL no debe cambiar ninguna función ni política preexistente).
2. Aplicar; ejecutar `…_activar.sql`. Verificar que el proyecto alojado acepta el `ALTER ROLE` y que el gancho se ejecuta.
3. Con una cuenta sintética: guardar el token de una sesión cerrada, restablecer, completar el cambio (cuenta activa): el token guardado contra la API de datos debe dar **401 `TOKEN_REVOCADO`**; el ingreso nuevo, 200. Repetir con desactivar/reactivar.
4. Anon y cuentas sin revocación: sin cambios. Medir latencia (50 pedidos) con y sin gancho sobre un endpoint real de lectura: documentar p50/p95.
5. Comprobar Storage y Realtime con el token revocado: informar si quedan expuestos (si hay documentos clínicos en Storage, preparar la fase 2).
6. Probar la reversa (`RESET`) y que la API vuelve a la normalidad; dejar el gancho activo sólo si todo pasa.
Criterio: el requisito para publicar en Production se considera cumplido únicamente si 3 y 5 pasan (o si lo expuesto por 5 se cubre con la fase 2 autorizada).

## Informe de cierre
PASS/FAIL por ID, diferencias con las pruebas locales (39 + 12 + 9), integridad de datos y de cuentas reales, residuos (cuentas, sesiones, eventos), bloqueantes reales y decisiones pendientes.
