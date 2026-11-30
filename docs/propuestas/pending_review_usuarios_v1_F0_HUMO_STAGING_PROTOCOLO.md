# Humo en STAGING con las cuentas REALES de Médico y Secretaría · ANTES de tocar Production (F0)

> **CORRECCIÓN (2026-11-27, tras la prueba 1 del humo en STAGING):** los usuarios `fisiologia1814`, `drm.anchorena` y `anchorena.dr` son las cuentas de **STAGING**; las cuentas de **Production** son otras (en la base de Production figuran los logins `matias` —dueño— y `geraldine` —secretaría— y un médico con `professional_id = rogelio` y sin login registrado). Además, el médico de STAGING está vinculado al profesional de prueba `medico_qa_staging`, que no existe en la configuración heredada: con la app **publicada** muestra "Perfil no configurado" (comportamiento esperado de esa app para una cuenta sin entrada heredada; el médico real de Production sí coincide con la entrada `rogelio`). Antes de F8 (humo real en Production) hay que confirmar con cada titular su usuario real; este protocolo no debe usarse tal cual contra Production.

Estado al 2026-11-27. **Todo esto ocurre en STAGING (`yslhwdlzdknhskawqrtv`); Production no se toca.** Lo hacen las personas titulares de cada cuenta: **nadie escribe ni comparte contraseñas** (cada quien escribe la suya en su navegador). Duración: 25–35 min. Solo lectura salvo los pasos ✎ (mensaje de prueba, que se envían a sí mismos o a una cuenta de STAGING; STAGING no tiene pacientes reales).
Si un paso marcado ⛔ falla: **detener, anotar la pantalla y el error (F12 → Red/Console) y avisar.** No se avanza a F1.

## 0. Qué se prueba y por qué dos aplicaciones
STAGING ya tiene instalado **todo el paquete** (los 9 pasos SQL, el gancho de sesiones activo, `admin-users` v8, H3-B). Eso es exactamente el estado en que quedará Production al terminar F5, **antes** de publicar el frontend nuevo (F6). Por eso se prueban las dos versiones de la aplicación contra ese mismo estado:

| Copia local | Dirección | Qué es | Qué demuestra |
|---|---|---|---|
| **A · Publicada** | `http://127.0.0.1:9322/index.html` | Exactamente lo que hoy está en GitHub Pages (`app.js?v=40132-identidad-protegida`, idéntica byte a byte a `main`), apuntada a STAGING | **La app actual de Production sigue funcionando con la base ya migrada** (intervalo F1→F6: lo que verá el equipo mientras se migra) |
| **B · Nueva** | `http://127.0.0.1:9321/index.html` | La rama `feat/gestion-usuarios-v1` (`?v=40134-usuarios-b4`) apuntada a STAGING | La app nueva con la base migrada (estado final tras F6) |

Ambas están servidas desde esta computadora mientras la sesión de Claude Code esté abierta. Son orígenes distintos (puertos distintos): no comparten sesión ni caché; ingresar en una no cierra la otra.
Antes de empezar: abrir F12 → pestañas **Red** (filtro `4xx`/`5xx`) y **Console**, y dejar abiertas todo el humo. **Criterio común:** ningún 401, 5xx ni `TOKEN_REVOCADO` inesperado.

## 1. Médico real (`fisiologia1814`) — repetir en A y luego en B
**1.1 Ingreso** ⛔ Usuario y contraseña propios. Entra directo (sin cambio obligatorio). En B además: encabezado con su nombre y rol Médico; sin "Perfil no configurado".
**1.2 Permisos** ⛔ Ve Dashboard, Agenda, Pacientes, HC, Pendientes, Mensajes. **No** ve Caja/Finanzas ni Usuarios y permisos (en B tampoco la sección de usuarios). Escribir a mano la dirección de una sección no permitida: sin acceso.
**1.3 Pacientes y HC** La lista carga (STAGING: 32 pacientes), la búsqueda funciona, la ficha abre con HC. Sin errores en Red.
**1.4 Atenciones** Agenda: ve solo las suyas (su `professional_id`).
**1.5 Mensajería** Mensajes: ve los generales y los dirigidos a él; no ve privados entre otras personas. ✎ Enviar un mensaje a sí mismo y marcarlo leído: el envío se completa y, tras recargar, el mensaje sigue y figura como leído.
**1.6 Documentos** Abrir un documento propio (PDF): se abre (URL firmada de 120 s). Un documento de otro profesional no debe estar disponible.
**1.7 Persistencia** Cerrar sesión con el botón, volver a ingresar, recargar, abrir segunda pestaña: sigue autenticado y los datos son los mismos.

## 2. Secretaría real (`drm.anchorena`) — repetir en A y luego en B
**2.1 Ingreso** ⛔ Directo (cuenta activa). En B su rol es Secretaría.
**2.2 Permisos** ⛔ Ve Agenda, Sala de espera, Pacientes (ficha administrativa), Carga, Pendientes, Mensajes y Documentos de profesionales asociados. **No** ve HC/evoluciones, Caja, Finanzas ni Configuración de usuarios. En B no ve el panel de asociaciones heredado (en A, la versión publicada, ese panel es una herramienta del Dueño: no debe mostrarse a la secretaría).
**2.3 Agenda y turnos** ⛔ Ve las atenciones de todos los profesionales. ✎ Crear un turno de prueba, cambiarle el estado y eliminarlo: **los tres pasos funcionan** (la guarda de mensajes de H3-B no debe afectar a los turnos).
**2.4 Mensajería (lo que más cambió con H3-B)** ⛔
- Recibe los mensajes generales, los dirigidos a ella y los suyos; **no ve** mensajes privados entre otras personas.
- ✎ Enviar un mensaje general y uno al médico: se envían sin cartel de error.
- Abrir Mensajes: al abrir se marcan como leídos; recargar y comprobar que siguen leídos.
- "Borrar" un mensaje solo lo quita de este equipo y vuelve al recargar: **es un comportamiento anterior conocido (DT-10), no un fallo de la migración.**
**2.5 Documentos** Solo los de médicos con asociación activa; descargar uno permitido.
**2.6 Sin accesos indebidos** En Red: ninguna respuesta con HC ni datos de Caja; sin 401/403 inesperados.
**2.7 Persistencia** Cerrar y reingresar; recargar; segunda pestaña. Al alternar entre la cuenta del médico y la de la secretaría **en el mismo navegador** no se mezclan datos (la caché local se aparta por usuario).

## 3. Dueño (`anchorena.dr`) — solo en B, 3 min
- Configuración › Usuarios y permisos lista las 3 cuentas con su estado; la secretaría figura con el nombre cargado. **No tocar ninguna cuenta ni contraseña.**
- El historial de la secretaría muestra su último ingreso.

## 4. Cierre
- [ ] Sin 401/403/5xx inesperados en Red ni errores rojos en Console, en A y en B.
- [ ] Anotar fecha, hora, quién hizo cada parte, versión (A/B) y resultado (OK / observaciones con captura).
- [ ] Si todo está OK: la fecha y el resultado quedan registrados en el informe F0 como condición cumplida para F1.
- **Si algo ⛔ falla en A pero no en B** (o al revés): detener; es un hallazgo de compatibilidad que se resuelve **antes** de F1.

## 5. Qué ya verifiqué por API en STAGING (para que el humo se concentre en lo visual)
Con 3 cuentas sintéticas descartables (administrador, médico, secretaría; ya eliminadas) ejecuté las **mismas llamadas de lectura del frontend publicado** contra el estado final del paquete: **35/35** (`foto_base_2026-11-27/compat_api_staging_salida.txt`). Incluye: ninguna RPC de lectura da 401/5xx; lectura de las 8 tablas que usa la app; las 5 tablas legacy ya no son accesibles; las 3 funciones cerradas a `anon` siguen ejecutables con sesión; la secretaría envía, lee y marca como leído como lo hace la app publicada, no ve privados ajenos y no puede alterar mensajes ajenos; sigue creando y actualizando turnos; URL firmada de Storage con la política restrictiva activa; y al desactivar una cuenta su token deja de servir al instante sin afectar a otra. **No pude evaluar** el envío de un mensaje del médico con la cuenta sintética (su regla exige un login registrado en la configuración): por eso el paso 1.5 con el médico real es obligatorio.
