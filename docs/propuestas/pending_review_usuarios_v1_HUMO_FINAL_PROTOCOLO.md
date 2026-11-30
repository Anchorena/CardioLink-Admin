# Humo final manual · Gestión de usuarios V1 · cuentas REALES de Médico y Secretaría

> **CORRECCIÓN (2026-11-27, tras la prueba 1 del humo en STAGING):** los usuarios `fisiologia1814`, `drm.anchorena` y `anchorena.dr` son las cuentas de **STAGING**; las cuentas de **Production** son otras (en la base de Production figuran los logins `matias` —dueño— y `geraldine` —secretaría— y un médico con `professional_id = rogelio` y sin login registrado). Además, el médico de STAGING está vinculado al profesional de prueba `medico_qa_staging`, que no existe en la configuración heredada: con la app **publicada** muestra "Perfil no configurado" (comportamiento esperado de esa app para una cuenta sin entrada heredada; el médico real de Production sí coincide con la entrada `rogelio`). Antes de F8 (humo real en Production) hay que confirmar con cada titular su usuario real; este protocolo no debe usarse tal cual contra Production.

Se ejecuta **después de publicar** (y puede ensayarse antes en STAGING). Lo hacen las personas titulares de cada cuenta (o el dueño con ellas): **nadie escribe ni comparte contraseñas**. Duración estimada: 15–20 min. **Regla:** el protocolo es de **solo lectura** salvo los pasos marcados ✎, que requieren la autorización expresa del dueño y solo usan datos de prueba descartables; no se modifica ningún usuario real ni dato clínico.
**Si algo marcado ⛔ falla: detener, no seguir, avisar** (ver criterios de detención del plan de publicación).
Herramientas: la app en el navegador + las herramientas del navegador (F12 → pestaña Red/Console) para ver errores 401/403/5xx.

## 0. Antes de empezar
- [ ] Anotar hora de inicio y la versión de la app (pie de la pantalla) y que el Service Worker se actualizó (recargar con Ctrl/Cmd+Shift+R una vez).
- [ ] El dueño confirma que no hay altas ni restablecimientos en curso.
- [ ] Abrir F12 → Console y Red (filtro `4xx`/`5xx`): durante todo el humo **no debe aparecer ningún 401/403/5xx inesperado**.

## 1. Médico real (`fisiologia1814`)
**1.1 Inicio de sesión** ⛔ Ingresar con su usuario y contraseña (sin cambiar contraseña). Debe entrar directo (no pide cambio obligatorio: su cuenta está activa). Encabezado con su nombre/usuario y rol Médico; sin "Perfil no configurado" ni "mínimo".
**1.2 Permisos correspondientes** ⛔ Ve: Dashboard, Agenda, Pacientes, HC, Pendientes, Mensajes. **No** ve: Configuración › Usuarios y permisos, Caja/Finanzas, Usuarios ni roles. Probar escribir a mano la URL de una sección no permitida: queda sin acceso.
**1.3 Padrón** Abrir Pacientes: la lista carga (cantidad coherente con el padrón) y la búsqueda por apellido/DNI funciona. Abrir una ficha: datos administrativos y HC visibles (el médico tiene acceso clínico). Sin errores en Red.
**1.4 Atenciones** Agenda del día: ve **solo sus** atenciones (las de su `professional_id`); cambiar de profesional no muestra las de otros. ✎ *(opcional, con autorización)*: crear un turno de prueba con el paciente "PRUEBA HUMO" y cancelarlo al terminar.
**1.5 Mensajería interna** Mensajes: ve los generales y los dirigidos a él/su login; **no** ve mensajes privados entre otras personas. ✎ *(opcional)*: enviar un mensaje de prueba a sí mismo y marcarlo leído.
**1.6 Acceso a documentación** Abrir un documento propio de un paciente suyo (PDF): se abre (URL firmada de corta duración). Intentar abrir/descargar un documento de **otro** profesional: no debe estar disponible.
**1.7 Ausencia de accesos indebidos** En Red: ninguna respuesta con datos de otros profesionales; ninguna llamada a `admin-users` (el médico no administra usuarios); sin llamadas con `anon` a tablas de datos.
**1.8 Persistencia** Cerrar sesión con el botón y volver a ingresar: la agenda y los datos siguen; abrir en una segunda pestaña: sigue autenticado. Si se hizo ✎, el turno/mensaje de prueba sigue o se eliminó según corresponda tras recargar.

## 2. Secretaria real (`drm.anchorena`)
**2.1 Inicio de sesión** ⛔ Ingreso directo (cuenta activa, sin cambio obligatorio). Rol Secretaría; en Usuarios (solo el Dueño) su nombre y apellido figuran como cargó el dueño.
**2.2 Permisos correspondientes** ⛔ Ve: Agenda, Sala de espera, Pacientes (ficha administrativa), Carga, Pendientes, Mensajes, Documentos de profesionales asociados. **No** ve: HC/evoluciones, Caja, Finanzas, sueldo, Configuración de usuarios y permisos. No ve el panel de asociaciones heredado.
**2.3 Padrón** Pacientes: lista y búsqueda; la ficha muestra solo datos administrativos (sin HC).
**2.4 Atenciones** Agenda general: ve las atenciones de **todos** los profesionales (diseño operativo: no depende de asociaciones); Sala de espera operativa. ✎ *(opcional)*: crear y eliminar un turno de prueba.
**2.5 Mensajería interna** Recibe los generales y los dirigidos a su usuario; **no** ve privados ajenos; puede enviar un mensaje y marcarlo leído (✎ opcional, mensaje de prueba). No puede modificar ni borrar mensajes de otras personas.
**2.6 Acceso a documentación** Solo documentos de médicos con **asociación activa**; los de médicos no asociados no aparecen. Descargar uno permitido.
**2.7 Ausencia de accesos indebidos** En Red: sin datos clínicos ni de otros módulos restringidos; la configuración heredada no se descarga para ella; sin 401/403 inesperados.
**2.8 Persistencia** Cerrar y reingresar; recargar; segunda pestaña. Verificar que **no** se mezclan datos entre usuarios al alternar sesiones en el mismo equipo (la caché local se aparta por usuario).

## 3. Dueño (verificación cruzada, 3 min)
- [ ] Usuarios y permisos lista las 3 cuentas reales con su estado y el nombre de la secretaria; **no tocar** ninguna cuenta ni contraseña.
- [ ] El historial de la secretaria muestra el evento de nombre y el último ingreso del humo.

## 4. Cierre
- [ ] Sin 401/403/5xx inesperados en Red/Console.
- [ ] Registrar fecha, versión, quién hizo cada parte y el resultado (OK / observaciones).
- [ ] El dueño ejecuta (o autoriza) la verificación de integridad del lado servidor (foto de 24 claves y pool).
- **Criterio de detención:** cualquier ⛔ fallido, una cuenta real que no pueda ingresar, datos de otros usuarios visibles, o errores 5xx repetidos → se revierte la fase indicada en el plan (primero el gancho de sesiones si hay 401/5xx generalizados).
