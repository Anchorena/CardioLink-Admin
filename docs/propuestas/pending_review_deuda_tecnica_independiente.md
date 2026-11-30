# Deuda técnica independiente (registrada; fuera del alcance de Gestión de usuarios V1)

Registrada el 2026-11-27. Ninguno de estos puntos bloquea Gestión de usuarios V1 ni fue corregido en este trabajo (por decisión del dueño). Cada ítem tiene evidencia y la solución mínima sugerida.

## A. Diez suites históricas con expectativas obsoletas (clase A; registradas en `tests/fallas-conocidas.tsv`)
| ID | Suite | Falla | Causa verificada | Corrección sugerida |
|---|---|---|---|---|
| DT-01 | `pacientes-backfill-sync` | `guardarPacientePanel()` "sigue guardando config+atenciones como antes" | exige `saveConfig(); saveAtenciones();` incondicional; el código hace `saveConfig(); if(vinculadas) saveAtenciones();` | actualizar el patrón a la forma condicional manteniendo que se guardan ambos cuando corresponde |
| DT-02 | `solicitudes-turno-presentacion` | "la migración no otorga ni define ningún DELETE" | `/grant[^;]*delete/i` coincide con un comentario SQL | acotar la expresión a sentencias (excluir comentarios) |
| DT-03 | `mensajeria-medico-remitente-v1` (7–11) | recuperación de pendientes | el sandbox no define `claveSegV1` | agregar la función al sandbox (misma que `app.js`) |
| DT-04 | `documentos-qr-v2a-f2` | QR "bandera apagada por defecto" | `index.html` activa la bandera a propósito | invertir la expectativa (bandera activa) |
| DT-05 | `documentos-verificacion-publica-v2a-f3` | lista cerrada de hosts | espera `SITEKEY_PRODUCCION_PENDIENTE`; ya hay Site Key real | esperar la clave real |
| DT-06 | `documentos-seguridad-4c1` (F15) y `run-bloque4c1` | frase de documentación | busca "módulo de copias para facturación"; la documentación dice "Copias para facturación" | alinear la frase |
| DT-07 | `portal-frontend` | contenedores de Turnstile | espera 3; el portal tiene 5 formularios protegidos | actualizar el conteo |
| DT-08 | `portal-gateway-logica` | `manejarSolicitud` no menciona `cobertura_habitual` | coincide con un comentario | evaluar el código sin comentarios |
| DT-09 | `cardiolink-sync-medico-guards` (6) | pines de forma de código | refactor posterior (comparación normalizada de `professional_id`, `loginRem`, firma de `saveDocument406`, guarda de `docsSeguros`) | reescribir cada pin sobre el comportamiento, no sobre el texto |
Prioridad sugerida: DT-07, DT-08, DT-01 y DT-02 (abortan en la primera falla y pueden ocultar fallas nuevas).

## B. Otros hallazgos preexistentes
| ID | Hallazgo | Evidencia | Solución mínima sugerida |
|---|---|---|---|
| DT-10 | **"Borrar" un mensaje interno solo lo quita en el equipo local; vuelve al recargar** | `eliminarMensajeInterno294` filtra `atenciones` local y llama `saveAtenciones()`; solo `eliminarAtencion` llama a `delete()` en el servidor. Verificado desde la interfaz contra STAGING (el mensaje seguía en el servidor) | llamar al servidor al borrar mensajes propios (la guarda de H3-B ya lo permite) y manejar el error |
| DT-11 | Otras 4 funciones `SECURITY DEFINER` ejecutables por `anon` en STAGING y Production (`cardiolink_identidad_pendientes_v1`, `cardiolink_pendiente_mutar_v1`, `cardiolink_permite_atencion_v1`, `cardiolink_has_appointment_requests_access`) | `pg_proc`/ACL; las que mutan abren con `auth.uid() IS NULL → 'Sesión requerida'` | revisarlas una a una (no revocar en bloque); `guard_token`/`token_vigente` con `anon` son a propósito |
| DT-12 | `observacionClinica` y `motivoConsulta` viajan en filas de atenciones que la secretaría lee por API | 0 de 279 cargadas en Production; el ocultamiento es de interfaz | moverlas a la HC o enmascararlas por vista/RPC |
| DT-13 | Los 4 pines de versión/forma de pruebas acoplan versiones de `app.js`/caché a pruebas de otros módulos | cada publicación obliga a editar 4 pruebas | desacoplar: una sola prueba de versión coherente entre `index.html` y `sw.js` |
| DT-14 | Production: 3 funciones con `anon` (resueltas por el paso 2 del paquete) y Edge Functions atrasadas respecto de STAGING (otros módulos) | comparación STAGING↔Production | publicar esos módulos por su propio camino |
