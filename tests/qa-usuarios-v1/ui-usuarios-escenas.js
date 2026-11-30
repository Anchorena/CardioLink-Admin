/* Ayudantes de la QA de interfaz + escenas para capturas (?escena=lista|detalle|detalle-pendiente|detalle-protegida|nuevo|nuevo-incierto|credenciales|sinvincular|incorporar|password|confirmar|asociaciones&tema=oscuro). */
(function () {
  'use strict';
  const $ = (s, r) => (r || document).querySelector(s); const $$ = (s, r) => [...(r || document).querySelectorAll(s)];
  const dormir = (ms) => new Promise((r) => setTimeout(r, ms));
  async function esperar(fn, ms) { const t0 = Date.now(); while (Date.now() - t0 < (ms || 3000)) { try { const v = fn(); if (v) return v; } catch (_e) { /* aún no */ } await dormir(25); } return null; }
  function tipear(el, v) { el.value = v; el.dispatchEvent(new Event('input', { bubbles: true })); el.dispatchEvent(new Event('change', { bubbles: true })); }
  const modales = () => $$('.cl-up-backdrop'); const tope = () => modales().slice(-1)[0] || null;
  const boton = (raiz, txt) => $$('button', raiz || document).find((b) => b.textContent.trim() === txt) || $$('button', raiz || document).find((b) => b.textContent.trim().startsWith(txt));
  const filas = () => $$('#clupLista > li.cl-up-row');
  const filaDe = (usuario) => filas().find((f) => f.dataset.usuario === usuario);
  async function cerrarTodo() { for (let i = 0; i < 12 && modales().length; i++) { window.__confirmar = true; const m = tope(); const sin = boton(m, 'Cerrar sin copiar'); const x = $('.modal-close', m); if (sin) sin.click(); else if (x) x.click(); await dormir(20); if (tope() === m && !boton(m, 'Cerrar sin copiar')) m.remove(); } window.__confirmar = true; }
  async function reiniciar(opts) {
    await cerrarTodo(); const s = UsuariosMockV1.crearServidor(); window.__srv = s; supabaseClient = s.cliente; if (opts && opts.tiempo) s.S.tiempo = opts.tiempo;
    window.__esp.confirms.length = 0; window.CardioLinkUsuariosV1.recargar(); await esperar(() => filas().length > 0); return s;
  }
  async function abrirDetalleDe(usuario) { const f = filaDe(usuario); $('.cl-up-abrir', f).click(); return esperar(() => tope() && $('h2', tope()) && $('h2', tope()).textContent === 'Detalle del usuario' && tope()); }
  window.QAH = { $, $$, dormir, esperar, tipear, modales, tope, boton, filas, filaDe, cerrarTodo, reiniciar, abrirDetalleDe };

  const escena = new URLSearchParams(location.search).get('escena'); if (!escena) return;
  window.__escenaLista = false;
  window.addEventListener('load', async () => {
    document.getElementById('resultados').style.display = 'none';
    const H = window.QAH; await H.esperar(() => H.filas().length > 0);
    const s = window.__srv;
    if (escena === 'detalle') await H.abrirDetalleDe('xime');
    else if (escena === 'detalle-pendiente') await H.abrirDetalleDe('ana');
    else if (escena === 'detalle-medico') await H.abrirDetalleDe('humberto');
    else if (escena === 'nuevo-vacio') { H.boton(document, '+ Nuevo usuario').click(); await H.esperar(() => H.tope()); await H.dormir(150); }
    else if (escena === 'historial') { const x = s.porId(H.filaDe('xime').dataset.user); const t0 = Date.now(); const ev = (id, accion, seg, extra) => Object.assign({ id, user_id: x.user_id, accion, actor: 'adm-1', actor_usuario: 'matias', origen: 'servicio', motivo: null, registrado_en: new Date(t0 - seg * 1000).toISOString() }, extra || {});
      s.S.historial[x.user_id] = [ev(9, 'credencial_emitida', 2, { motivo: 'revocación final tras actualizar la contraseña (SESIONES)' }), ev(8, 'auth_password_emitida', 1), ev(7, 'credencial_emitida', 0, { motivo: 'olvidó la contraseña' }), ev(5, 'desactivar', 400000), ev(3, 'alta_confirmada', 900000)];
      const m = await H.abrirDetalleDe('xime'); H.boton(m, 'Consultar historial').click(); await H.esperar(() => H.$('.cl-up-hist', m)); const d = H.$('.cl-up-hist details', m); if (d) d.open = true; }
    else if (escena === 'legado') { await H.dormir(1800); const c = document.getElementById('cfgUsuariosSistemaV1A'); if (c) c.scrollIntoView(); }
    else if (escena === 'detalle-protegida') await H.abrirDetalleDe('matias');
    else if (escena === 'asociaciones') { const m = await H.abrirDetalleDe('xime'); H.boton(m, 'Administrar asociaciones').click(); await H.esperar(() => H.$('.cl-up-checks')); }
    else if (escena === 'confirmar') { const m = await H.abrirDetalleDe('xime'); H.boton(m, 'Restablecer contraseña').click(); await H.dormir(120); }
    else if (escena === 'nuevo') { H.boton(document, '+ Nuevo usuario').click(); await H.esperar(() => H.tope()); await H.dormir(150); H.$('select', H.tope()).value = 'rogelio_perez'; H.$('select', H.tope()).dispatchEvent(new Event('change')); }
    else if (escena === 'nuevo-incierto') { s.S.fallas.push({ accion: 'crear_usuario', tipo: 'red_antes' }); H.boton(document, '+ Nuevo usuario').click(); await H.esperar(() => H.tope()); await H.dormir(150); H.boton(H.tope(), 'Secretaría').click(); H.tipear(H.$('input[type=text]', H.tope()), 'maria'); H.boton(H.tope(), 'Crear usuario').click(); await H.esperar(() => H.$('.cl-up-incierto:not([hidden])')); }
    else if (escena === 'credenciales') { H.boton(document, '+ Nuevo usuario').click(); await H.esperar(() => H.tope()); await H.dormir(150); H.boton(H.tope(), 'Secretaría').click(); H.tipear(H.$('input[type=text]', H.tope()), 'maria'); H.boton(H.tope(), 'Crear usuario').click(); await H.esperar(() => H.tope() && H.$('h2', H.tope()).textContent.startsWith('Usuario creado')); H.boton(H.tope(), 'Mostrar').click(); }
    else if (escena === 'sinvincular') { H.boton(document, 'Cuentas sin vincular').click(); await H.esperar(() => H.$$('.cl-up-sv-row').length === 3); }
    else if (escena === 'incorporar') { window.CardioLinkUsuariosV1.habilitarIncorporacion(); H.boton(document, 'Cuentas sin vincular').click(); await H.esperar(() => H.$$('.cl-up-sv-row').length === 3); H.$$('.cl-up-sv-row').find((r) => r.textContent.includes('humberto@')).querySelector('button').click(); await H.dormir(250); }
    else if (escena === 'password') window.CardioLinkUsuariosV1.abrirCambioPassword();
    else if (escena === 'cerrar-sin-copiar') { H.boton(document, '+ Nuevo usuario').click(); await H.esperar(() => H.tope()); await H.dormir(150); H.boton(H.tope(), 'Secretaría').click(); H.tipear(H.$('input[type=text]', H.tope()), 'maria'); H.boton(H.tope(), 'Crear usuario').click(); await H.esperar(() => H.tope() && H.$('h2', H.tope()).textContent.startsWith('Usuario creado')); H.$('.modal-close', H.tope()).click(); await H.dormir(100); }
    else if (escena === 'filtro') { H.boton(document, 'Pendientes').click(); }
    await H.dormir(250); window.__escenaLista = true;
  });
})();
