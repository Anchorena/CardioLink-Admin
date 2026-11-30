/* CardioLink · Gestión de usuarios V1 · Bloque 4 · PRIMER INGRESO (cambio obligatorio de contraseña) y PERFIL DESDE EL SERVIDOR.
   Se carga ANTES de app.js (necesita sólo el núcleo puro cardiolink-usuarios-permisos-core-v1.js). app.js lo llama en dos puntos del inicio de sesión:
   tras iniciar sesión y al reanudar una sesión guardada. Nada de lo clínico se carga ni se sincroniza hasta que esta verificación termina bien.
   Fuente de verdad: el SERVIDOR (cardiolink_mi_credencial_v1 y admin-users). El panel es una ayuda: la cuenta pendiente ya está sin acceso a datos por RLS
   (active=false) aunque este panel no existiera; si la verificación falla, la aplicación NO se habilita.
   Seguridad: las contraseñas viven sólo en variables locales y en los campos mientras se escriben (se vacían al terminar); no se guardan en ningún almacenamiento,
   caché ni consola. */
(function (root, factory) {
  const api = factory(root);
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.CardioLinkPrimerIngresoV1 = api;
})(typeof window !== 'undefined' ? window : null, function (root) {
  'use strict';
  const TIEMPO_MAX_MS = 110000;
  const nucleo = () => (root && root.CardioLinkUsuariosCoreV1) || null;

  // ---------------------------------------------------------------- perfil reconocible desde la identidad que confirma el servidor (función PURA)
  // No concede permisos: los permisos salen de rolBaseUsuarioActual() y del backend. Sólo da un perfil con nombre y rol para mostrar y para las pantallas
  // que lo leen, cuando no existe una entrada heredada en config.usuarios (que NO se crea ni se modifica).
  function perfilServidor(ctx) {
    const c = ctx || {}; const login = String(c.login || c.user || '').trim();
    if (c.esMedico) {
      const pid = String(c.professionalId || '').trim(); if (!pid) return null;
      return { id: 'backend_medico_' + pid, usuario: login || pid, nombre: c.nombreMedico || c.nombreProfesional || login || pid, rol: 'medico', profesionalId: pid, especialidad: c.especialidad || '', activo: true, perfilServidor: true };
    }
    if (c.esAdminOwner) {
      // cualquier owner/admin que no sea el dueño heredado se resuelve como administrador (igual que identidadBackendOwnerAdminV1)
      return { id: 'backend_admin_' + (login || 'sin_usuario'), usuario: login, nombre: c.nombreProfesional || login || 'Administrador', rol: 'admin', profesionalId: String(c.professionalId || ''), especialidad: '', activo: true, perfilServidor: true };
    }
    return null;
  }

  // ---------------------------------------------------------------- lectura de la credencial propia
  async function leerCredencial(client) {
    try {
      const r = await client.rpc('cardiolink_mi_credencial_v1');
      if (r && r.error) { const t = String(r.error.code || '') + ' ' + String(r.error.message || '') + ' ' + String(r.error.hint || ''); return /TOKEN_REVOCADO|PT401|JWT|401|invalid.*token/i.test(t) ? { tipo: 'sesion' } : { tipo: 'red' }; }
      if (!r || !r.data || typeof r.data !== 'object' || typeof r.data.estado !== 'string') return { tipo: 'red' };
      return { tipo: 'ok', k: r.data };
    } catch (_e) { return { tipo: 'red' }; }
  }
  // Escritura por admin-users (nunca por tablas). Devuelve la clasificación del núcleo; nunca lanza.
  async function invocar(client, cuerpo) {
    const N = nucleo(); const tope = new Promise((res) => setTimeout(() => res({ __tiempo: true }), TIEMPO_MAX_MS));
    try {
      const r = await Promise.race([client.functions.invoke('admin-users', { body: cuerpo }), tope]);
      if (r && r.__tiempo) return N.clasificarRespuesta({ status: 0, body: null });
      if (r.error) {
        const ctx = r.error.context; let status = 0; let body = null;
        if (ctx && typeof ctx.status === 'number') { status = ctx.status; try { body = typeof ctx.json === 'function' ? await ctx.json() : null; } catch (_e) { body = null; } }
        return N.clasificarRespuesta({ status, body });
      }
      return N.clasificarRespuesta({ status: 200, body: r.data });
    } catch (_e) { return N.clasificarRespuesta({ status: 0, body: null }); }
  }

  // ---------------------------------------------------------------- pantalla propia (cubre toda la aplicación; no se cierra con Escape ni fuera del panel)
  function h(tag, attrs, ...kids) {
    const n = document.createElement(tag);
    if (attrs) for (const [k, v] of Object.entries(attrs)) { if (v === null || v === undefined || v === false) continue; if (k === 'class') n.className = v; else if (k === 'text') n.textContent = v; else if (k.slice(0, 2) === 'on' && typeof v === 'function') n.addEventListener(k.slice(2), v); else if (v === true) n.setAttribute(k, ''); else n.setAttribute(k, String(v)); }
    kids.flat(Infinity).forEach((c) => { if (c === null || c === undefined || c === false) return; n.append(c.nodeType ? c : document.createTextNode(String(c))); });
    return n;
  }
  function pantalla(titulo, subtitulo) {
    const idT = 'clpi-t-' + Math.random().toString(36).slice(2, 8); const cuerpo = h('div', { class: 'cl-pi-cuerpo' }); const pie = h('div', { class: 'cl-pi-pie' });
    const tarjeta = h('div', { class: 'cl-pi-card', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': idT, tabindex: '-1' }, h('h1', { id: idT, text: titulo }), subtitulo ? h('p', { class: 'cl-pi-sub', text: subtitulo }) : null, cuerpo, pie);
    const fondo = h('div', { class: 'cl-pi-overlay', 'data-cl-primer-ingreso': '1' }, tarjeta); document.body.appendChild(fondo);
    fondo.addEventListener('keydown', (e) => {
      if (e.key !== 'Tab') return; const f = [...tarjeta.querySelectorAll('button,input')].filter((x) => !x.disabled && x.offsetParent !== null); if (!f.length) { e.preventDefault(); return; }
      const i = f.indexOf(document.activeElement); if (e.shiftKey && i <= 0) { e.preventDefault(); f[f.length - 1].focus(); } else if (!e.shiftKey && i === f.length - 1) { e.preventDefault(); f[0].focus(); }
    });
    return { fondo, cuerpo, pie, tarjeta, cerrar: () => fondo.remove() };
  }
  const boton = (t, clase, fn) => h('button', { type: 'button', class: clase, onclick: fn }, t);

  // Pantalla de bloqueo con reintento (error de red): el usuario elige reintentar o cerrar la sesión; nunca se habilita la aplicación sin verificar.
  function pantallaReintento(mensaje) {
    return new Promise((resolve) => {
      const p = pantalla('No pudimos verificar tu cuenta', 'Por seguridad CardioLink no se abre hasta confirmarlo con el servidor.');
      p.cuerpo.append(h('p', { class: 'cl-pi-error', role: 'alert', text: mensaje }));
      const re = boton('Reintentar', 'cl-pi-primario', () => { p.cerrar(); resolve('reintentar'); }); p.pie.append(re, boton('Cerrar sesión', 'cl-pi-secundario', () => { p.cerrar(); resolve('salir'); }));
      setTimeout(() => re.focus(), 30);
    });
  }

  // Panel "Configurá tu contraseña". Devuelve { ok:true, password } | { ok:false, mensaje, motivo }.
  function panelCambio(client, k, opts) {
    return new Promise((resolve) => {
      const N = nucleo(); const email = String((opts && opts.email) || ''); const usuarioRef = email.split('@')[0];
      const p = pantalla('Configurá tu contraseña', 'Tu contraseña es temporal: elegí una nueva para continuar. Hasta entonces no se carga ninguna información de CardioLink.');
      const inNue = h('input', { id: 'clpi-nueva', type: 'password', autocomplete: 'new-password', spellcheck: 'false' }); const inRep = h('input', { id: 'clpi-rep', type: 'password', autocomplete: 'new-password', spellcheck: 'false' });
      const ver = h('input', { type: 'checkbox', id: 'clpi-ver' }); const lista = h('ul', { class: 'cl-pi-req', 'aria-label': 'Requisitos de la contraseña' }); const coincide = h('p', { class: 'cl-pi-ayuda', role: 'status', 'aria-live': 'polite' });
      const estado = h('p', { class: 'cl-pi-estado', role: 'status', 'aria-live': 'polite', hidden: true });
      const guardar = boton('Guardar y continuar', 'cl-pi-primario', () => enviar()); const salir = boton('Cerrar sesión', 'cl-pi-secundario', () => finalizar({ ok: false, motivo: 'salir', mensaje: '' }));
      let ocupado = false; let hecho = false;
      const limpiar = () => { inNue.value = ''; inRep.value = ''; };
      function finalizar(r) { if (hecho) return; hecho = true; limpiar(); p.cerrar(); resolve(r); }
      const msg = (t, tipo) => { estado.textContent = t || ''; estado.hidden = !t; estado.dataset.tipo = tipo || ''; };
      function validar() {
        const req = N.requisitosPassword(inNue.value, { usuario: usuarioRef }); lista.replaceChildren(...req.map((r) => h('li', { class: r.ok ? 'ok' : '' }, (r.ok ? '✓ ' : '• ') + r.texto)), h('li', { text: 'El servidor también rechaza contraseñas demasiado comunes.' }));
        const iguales = inNue.value.length > 0 && inNue.value === inRep.value; coincide.textContent = inRep.value ? (iguales ? 'Las contraseñas coinciden.' : 'Las contraseñas no coinciden.') : '';
        guardar.disabled = ocupado || !(req.every((r) => r.ok) && iguales);
      }
      inNue.addEventListener('input', validar); inRep.addEventListener('input', validar);
      ver.addEventListener('change', () => { inNue.type = ver.checked ? 'text' : 'password'; inRep.type = ver.checked ? 'text' : 'password'; });
      const campo = (et, i) => h('div', { class: 'cl-pi-campo' }, h('label', { for: i.id, text: et }), i);
      p.cuerpo.append(usuarioRef ? h('p', { class: 'cl-pi-ayuda', text: 'Cuenta: ' + usuarioRef }) : null, campo('Nueva contraseña', inNue), campo('Confirmar contraseña', inRep), coincide, h('label', { class: 'cl-pi-check', for: 'clpi-ver' }, ver, ' Mostrar contraseñas'), lista, estado);
      p.pie.append(guardar, salir); validar(); setTimeout(() => inNue.focus(), 30);
      async function enviar() {
        if (ocupado) return; ocupado = true; [inNue, inRep, guardar, salir, ver].forEach((x) => { x.disabled = true; }); msg('Guardando…');
        const nueva = inNue.value;
        const r = await invocar(client, { accion: 'cambiar_password_obligatorio', password_nueva: nueva });
        ocupado = false;
        const reabrir = () => { [inNue, inRep, ver, salir].forEach((x) => { x.disabled = false; }); validar(); inNue.focus(); };
        if (!r.ok) {
          const cod = r.codigo || '';
          if (r.status === 401 || /SESION_INVALIDA|SESION_ANTERIOR|SIN_SESION|CREDENCIAL_VENCIDA|CREDENCIAL_CAMBIO|SIN_CAMBIO_PENDIENTE|ACCESO_DENEGADO|CUENTA_BLOQUEADA/.test(cod)) {
            const m = /CREDENCIAL_VENCIDA/.test(cod) ? 'Tu contraseña temporal venció. Pedile a quien administra el sistema que la restablezca.' : /CREDENCIAL_CAMBIO/.test(cod) ? 'Tu contraseña temporal fue restablecida mientras tanto. Ingresá de nuevo con la nueva.' : /SIN_CAMBIO_PENDIENTE/.test(cod) ? 'Tu cuenta ya no tiene un cambio pendiente. Ingresá de nuevo.' : 'Tu sesión ya no es válida. Ingresá de nuevo.';
            finalizar({ ok: false, motivo: 'sesion', mensaje: m }); return;
          }
          msg(r.tipo === 'incierto' ? r.mensaje + ' Podés reintentar con la misma contraseña: es seguro.' : r.mensaje, 'error'); reabrir(); return;
        }
        // el servidor confirmó: se vuelve a verificar el estado y la sesión antes de habilitar nada
        let sesionNueva = false;
        if (r.body && r.body.requiere_reingreso === true && email) {
          try { const s = await client.auth.signInWithPassword({ email, password: nueva }); if (s && s.error) { finalizar({ ok: false, motivo: 'reingreso', mensaje: 'Tu contraseña se cambió, pero no pudimos iniciar la sesión. Ingresá de nuevo con la contraseña nueva.' }); return; } sesionNueva = true; }
          catch (_e) { finalizar({ ok: false, motivo: 'reingreso', mensaje: 'Tu contraseña se cambió, pero no pudimos iniciar la sesión. Ingresá de nuevo con la contraseña nueva.' }); return; }
        }
        const v = await leerCredencial(client);
        if (v.tipo === 'sesion') { finalizar({ ok: false, motivo: 'sesion', mensaje: 'Tu sesión ya no es válida. Ingresá de nuevo con la contraseña nueva.' }); return; }
        if (v.tipo !== 'ok' || !(v.k.estado === 'activa' || v.k.estado === 'protegida')) {
          msg(v.tipo === 'ok' && v.k.estado === 'pendiente_cambio_password' ? 'El servidor todavía no confirmó el cambio. Reintentá con la misma contraseña.' : 'No pudimos confirmar el cambio con el servidor. Reintentá con la misma contraseña.', 'error'); reabrir(); return;
        }
        hecho = true; p.cerrar(); resolve({ ok: true, password: nueva, sesionNueva }); limpiar();
      }
    });
  }

  // ---------------------------------------------------------------- verificación completa (la llama app.js)
  // opts: { email }. Devuelve { ok:true, estado, password? } o { ok:false, motivo, mensaje } (app.js cierra la sesión local y vuelve al ingreso).
  async function verificar(client, opts) {
    const o = opts || {}; const N = nucleo();
    if (!client || !N) return { ok: false, motivo: 'modulo', mensaje: 'No se pudo verificar tu cuenta. Recargá la página.' };
    for (let intento = 0; intento < 50; intento++) {
      const l = await leerCredencial(client);
      if (l.tipo === 'sesion') return { ok: false, motivo: 'sesion', mensaje: 'Tu sesión ya no es válida. Ingresá de nuevo.' };
      if (l.tipo === 'red') { const d = await pantallaReintento('No hubo respuesta del servidor. Revisá tu conexión y reintentá.'); if (d === 'salir') return { ok: false, motivo: 'salir', mensaje: '' }; continue; }
      const k = l.k; const estado = k.estado;
      if (estado === 'activa' || estado === 'protegida' || estado === 'sin_rol') return { ok: true, estado };   // sin_rol: cuenta no gestionada por el módulo (comportamiento anterior)
      if (estado === 'desactivada') return { ok: false, motivo: 'desactivada', mensaje: 'Tu cuenta está desactivada. Consultá con quien administra el sistema.' };
      if (estado === 'password_temporal_vencida' || (estado === 'pendiente_cambio_password' && k.vencida === true)) return { ok: false, motivo: 'vencida', mensaje: 'Tu contraseña temporal venció. Pedile a quien administra el sistema que la restablezca.' };
      if (estado === 'pendiente_cambio_password') {
        const r = await panelCambio(client, k, o);
        if (r.ok) return { ok: true, estado: 'activa', password: r.password, primerIngreso: true };
        return r;
      }
      return { ok: false, motivo: 'desconocido', mensaje: 'No se pudo verificar el estado de tu cuenta. Consultá con quien administra el sistema.' };   // estado no reconocido: no se habilita
    }
    return { ok: false, motivo: 'reintentos', mensaje: 'No se pudo verificar tu cuenta. Reintentá más tarde.' };
  }

  return Object.freeze({ verificar, perfilServidor, leerCredencial, invocar });
});
