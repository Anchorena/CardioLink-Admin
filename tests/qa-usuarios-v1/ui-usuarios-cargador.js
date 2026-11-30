/* Carga el módulo de interfaz (con una mutación opcional ?mut=N para la prueba de mutaciones). Sin ?mut carga el archivo tal cual. */
(function () {
  'use strict';
  const MUTACIONES = window.UI_MUTACIONES = [
    ['la solicitud_id se regenera en cada envío (un error de red duplicaría cuentas)', "if (!sol.id || sol.firma !== firma) { sol.id = Core.nuevaSolicitudId(); sol.firma = firma; }", "{ sol.id = Core.nuevaSolicitudId(); sol.firma = firma; }"],
    ['la contraseña temporal quedaría en la página al cerrar el modal (se ocultaría en vez de quitarse)', "m.cerrado = true; fondo.remove();", "m.cerrado = true; fondo.style.display = 'none';"],
    ['la contraseña temporal se guardaría en sessionStorage', "pintar(); ponerEstado(estado, '');\n", "pintar(); ponerEstado(estado, ''); sessionStorage.setItem('p', secreto);\n"],
    ['el conflicto de revisión mostraría otro texto', "mensajeDetalle(r.mensaje, 'error'); await cargar({ silencioso: true }); return; }", "mensajeDetalle('Error', 'error'); await cargar({ silencioso: true }); return; }"],
    ['la incorporación de cuentas existentes estaría habilitada por defecto', "incorporar: false", "incorporar: true"],
    ['una cuenta protegida ofrecería desactivar', "a.desactivar ? boton('Desactivar'", "true ? boton('Desactivar'"],
    ['tras un resultado incierto no se bloquearían los datos de la solicitud', "bloquear(true); ponerEstado(est, '');", "ponerEstado(est, '');"],
    ['el alta enviaría una contraseña elegida por el cliente', "usuario: v.valor, rol: form.rol, ...", "usuario: v.valor, rol: form.rol, password: 'x', ..."],
    ['la tarjeta no se ocultaría a quien no es dueño ni administrador', "card.classList.toggle('hidden-permission', !permitido());", "", { permiso: '0' }],
    ['la comprobación visual de permiso daría siempre "permitido"', "function permitido() { try { return typeof puedeGestionarUsuariosPermisos === 'function' && !!puedeGestionarUsuariosPermisos(); } catch (_e) { return false; } }", "function permitido() { return true; }", { permiso: '0' }],
    ['el cierre de credenciales no pediría confirmación si no se copió la contraseña', "if (!forzar && secreto && !copiada) {", "if (false) {"],
    ['el cambio propio enviaría la nueva contraseña sin la actual', "{ accion: 'cambiar_password_propia', password_actual: inAct.value, password_nueva: nueva }", "{ accion: 'cambiar_password_propia', password_nueva: nueva }"],
    ['la sugerencia de usuario pisaría lo escrito a mano', "if (form.usuario !== '' && form.usuario !== ultimaSugerencia) return;", ""],
    ['Guardar asociaciones quedaría habilitado sin cambios', "    guardar.disabled = true;\n    checks.forEach(({ cb }) => cb.addEventListener", "    guardar.disabled = false;\n    checks.forEach(({ cb }) => cb.addEventListener"],
    ['el cierre sin copiar usaría el confirm() nativo del navegador en lugar del modal propio', "confirmarCierreSinCopiar(() => m.cerrar(true)); return false;", "if (confirm('x')) m.cerrar(true); return false;"],
    ['la configuración heredada seguiría con el alta habilitada', "if (el && !el.disabled) { el.disabled = true; el.setAttribute('aria-disabled', 'true'); } });\n    card.querySelectorAll", "});\n    card.querySelectorAll"],
    ["el pedido de editar nombre enviaría una revisión fija", "nombre: v.nombre, apellido: v.apellido, revision: c.revision });", "nombre: v.nombre, apellido: v.apellido, revision: 1 });"],
    ["el alta de un médico enviaría nombre y apellido", "...(conNombre ? { nombre: nv.valor, apellido: av.valor } : {}) });", "...{ nombre: form.nombre || 'x', apellido: form.apellido || 'y' } });"],
    ["no se avisaría que el nombre quedó pendiente tras el alta", "aviso: r.body.nombre_pendiente ?", "aviso: false ?"],
    ["se ofrecería editar el nombre aunque el servidor no tenga la función", "a.editarNombre && S.nombresDisponibles ? boton(", "a.editarNombre ? boton("],
    ["un conflicto de revisión cerraría el modal de nombre y perdería lo escrito", "if (r.ok) { m.cerrar(true); await cargar({ silencioso: true }); mensajeDetalle(r.body.cambio === false", "m.cerrar(true); if (r.ok) { await cargar({ silencioso: true }); mensajeDetalle(r.body.cambio === false"],
    ["los nombres del servidor no se mezclarían con el listado", "if (x && c.rol === 'secretaria') { c.nombre = x.nombre; c.apellido = x.apellido; }", "if (x && c.rol === 'secretaria') { /* sin mezclar */ }"],
    ["la sugerencia de usuario por nombre pisaría lo escrito a mano", "if (form.usuario !== '' && ultimaSugerencia !== form.usuario) return;", ""],
    ["el panel heredado de asociaciones seguiría visible", "const OCULTAR_ASOCIACIONES_LEGADO = true;", "const OCULTAR_ASOCIACIONES_LEGADO = false;"],
  ];
  const mut = new URLSearchParams(location.search).get('mut');
  const x = new XMLHttpRequest(); x.open('GET', '../../cardiolink-usuarios-permisos-v1.js?' + Date.now(), false); x.send(); let src = x.responseText;
  if (mut !== null && MUTACIONES[Number(mut)]) {
    const [, de, a] = MUTACIONES[Number(mut)]; if (src.split(de).length !== 2) { window.__mutacionInaplicable = true; } else src = src.replace(de, a);
  }
  const s = document.createElement('script'); s.textContent = src + '\n//# sourceURL=cardiolink-usuarios-permisos-v1.js'; document.body.appendChild(s);
})();
