/* CardioLink · Gestión de usuarios V1 · Bloque 3 · INTERFAZ "Usuarios y permisos" (Configuración; sólo Dueño y Administrador).
   Cargar DESPUÉS de app.js, de cardiolink-config-v1.js y de cardiolink-usuarios-permisos-core-v1.js.
   Lecturas: las 5 RPC aprobadas (cardiolink_usuarios_listar_v1, _cuentas_sin_rol_v1, _profesionales_disponibles_v1, _historial_v1, cardiolink_mi_credencial_v1).
   Escrituras: SÓLO la Edge Function admin-users (supabaseClient.functions.invoke, que reenvía el JWT de la sesión). Nunca escribe tablas ni usa claves de servicio.
   Asociaciones: reutiliza las RPC existentes (cardiolink_listar_asociaciones_v1 / cardiolink_asociar_secretaria_medico_v1); no duplica su lógica.
   Seguridad del cliente: ningún control visual es autorización (el servidor decide); la contraseña temporal sólo vive en la memoria del modal y se descarta al cerrarlo
   (no se escribe en localStorage, sessionStorage, IndexedDB, logs ni caché). No toca el login ni el resto de CardioLink. */
(function () {
  'use strict';
  const Core = window.CardioLinkUsuariosCoreV1;
  if (!Core) { console.warn('Usuarios y permisos: falta el núcleo (cardiolink-usuarios-permisos-core-v1.js).'); return; }

  const CARD_ID = 'cfgUsuariosPermisosV1';
  const TIEMPO_MAX_MS = 110000;           // un poco más que el presupuesto del servidor (100 s)
  const S = { cuentas: [], generadoEn: null, cargando: false, promesa: null, error: '', filtro: 'todos', texto: '', cargadoUnaVez: false, cargadoEn: 0, incorporar: false, detalle: null, pilaModales: [] };

  // ---------------------------------------------------------------- utilidades de DOM (sólo textContent: nada de innerHTML con datos)
  function h(tag, attrs, ...kids) {
    const n = document.createElement(tag);
    if (attrs) for (const [k, v] of Object.entries(attrs)) {
      if (v === null || v === undefined || v === false) continue;
      if (k === 'class') n.className = v; else if (k === 'text') n.textContent = v;
      else if (k.slice(0, 2) === 'on' && typeof v === 'function') n.addEventListener(k.slice(2), v);
      else if (v === true) n.setAttribute(k, ''); else n.setAttribute(k, String(v));
    }
    kids.flat(Infinity).forEach((c) => { if (c === null || c === undefined || c === false) return; n.append(c.nodeType ? c : document.createTextNode(String(c))); });
    return n;
  }
  const $ = (id) => document.getElementById(id);
  const agregar = (cont, ...hijos) => { hijos.flat(Infinity).forEach((x) => { if (x !== null && x !== undefined && x !== false) cont.append(x); }); };   // append(null) escribiría el texto "null"
  let seqId = 0; const uid = (p) => 'clup-' + p + '-' + (++seqId);

  // ---------------------------------------------------------------- acceso al servidor
  function permitido() { try { return typeof puedeGestionarUsuariosPermisos === 'function' && !!puedeGestionarUsuariosPermisos(); } catch (_e) { return false; } }
  function sesionActiva() { try { return typeof supabaseClient !== 'undefined' && !!supabaseClient && typeof usuarioSupabase !== 'undefined' && !!usuarioSupabase; } catch (_e) { return false; } }
  function cliente(requiereAdmin) {
    if (typeof supabaseClient === 'undefined' || !supabaseClient) throw new Error('Sin conexión con el servidor.');
    if (requiereAdmin !== false && !permitido()) throw new Error('Sólo el dueño o un administrador pueden gestionar usuarios.');
    return supabaseClient;
  }
  function mensajeLectura(error) {
    const cod = String((error && (error.code || error.hint)) || ''); const msg = String((error && error.message) || '');
    if (cod === '42501' || /ACTOR_NO_AUTORIZADO|dueño o un administrador/.test(cod + msg)) return 'No tenés permiso para ver esta información.';
    if (/TOKEN_REVOCADO|PT401|JWT/i.test(cod + msg)) return 'Tu sesión venció. Ingresá de nuevo.';
    if (/Failed to fetch|NetworkError|network/i.test(msg)) return 'No hay conexión con el servidor. Reintentá.';
    return 'No se pudo consultar el servidor. Reintentá en unos segundos.';
  }
  async function leer(nombre, args, requiereAdmin) {
    let r;
    try { r = await cliente(requiereAdmin).rpc(nombre, args || {}); } catch (e) { throw new Error(mensajeLectura(e)); }
    if (r.error) throw new Error(mensajeLectura(r.error));
    if (r.data === null || r.data === undefined) throw new Error('El servidor no devolvió datos.');
    return r.data;
  }
  // Escritura: SIEMPRE por admin-users. Devuelve la clasificación de Core.clasificarRespuesta (nunca lanza).
  async function invocar(cuerpo) {
    const propia = !!cuerpo && (cuerpo.accion === 'cambiar_password_obligatorio' || cuerpo.accion === 'cambiar_password_propia');   // las usa cualquier cuenta sobre sí misma
    let c; try { c = cliente(!propia); } catch (e) { return Core.clasificarRespuesta({ status: 403, body: { ok: false, codigo: 'ACCESO_DENEGADO', mensaje: e.message } }); }
    const tope = new Promise((res) => setTimeout(() => res({ __tiempo: true }), TIEMPO_MAX_MS));
    try {
      const r = await Promise.race([c.functions.invoke('admin-users', { body: cuerpo }), tope]);
      if (r && r.__tiempo) return Core.clasificarRespuesta({ status: 0, body: null });
      if (r.error) {
        const ctx = r.error.context; let status = 0; let body = null;
        if (ctx && typeof ctx.status === 'number') { status = ctx.status; try { body = typeof ctx.json === 'function' ? await ctx.json() : null; } catch (_e) { body = null; } }
        return Core.clasificarRespuesta({ status, body });
      }
      return Core.clasificarRespuesta({ status: 200, body: r.data });
    } catch (_e) { return Core.clasificarRespuesta({ status: 0, body: null }); }
  }

  // ---------------------------------------------------------------- modales (accesibles; reutilizan .modal-backdrop del sistema)
  function abrirModal({ titulo, subtitulo, ancho, bloqueable, onCerrar }) {
    const previo = document.activeElement; const idT = uid('t');
    const cuerpo = h('div', { class: 'cl-up-modal-body' }); const pie = h('div', { class: 'cl-up-actions' });
    const cerrarBtn = h('button', { type: 'button', class: 'modal-close', 'aria-label': 'Cerrar' }, '×');
    const tarjeta = h('div', { class: 'cl-up-card', role: 'dialog', 'aria-modal': 'true', 'aria-labelledby': idT, style: ancho ? 'max-width:' + ancho + 'px' : null, tabindex: '-1' },
      h('div', { class: 'modal-header cl-up-mh' }, h('div', null, h('h2', { id: idT, text: titulo }), subtitulo ? h('p', { class: 'muted', text: subtitulo }) : null), cerrarBtn), cuerpo, pie);
    const fondo = h('div', { class: 'modal-backdrop cl-up-backdrop' }, tarjeta);
    const m = { el: fondo, cuerpo, pie, ocupado: false, cerrado: false };
    m.cerrar = (forzar) => {
      if (m.cerrado) return; if (m.ocupado && !forzar) return;
      if (typeof onCerrar === 'function' && onCerrar(forzar) === false) return;
      m.cerrado = true; fondo.remove(); S.pilaModales = S.pilaModales.filter((x) => x !== m);
      if (previo && previo.focus && document.contains(previo)) previo.focus();
    };
    m.ocupar = (v) => { m.ocupado = !!v; tarjeta.setAttribute('aria-busy', v ? 'true' : 'false'); tarjeta.querySelectorAll('button,input,select,textarea').forEach((el) => { if (v) { el.dataset.clupPrev = el.disabled ? '1' : '0'; el.disabled = true; } else if (el.dataset.clupPrev !== undefined) { el.disabled = el.dataset.clupPrev === '1'; delete el.dataset.clupPrev; } }); };
    cerrarBtn.addEventListener('click', () => m.cerrar());
    fondo.addEventListener('keydown', (e) => {
      if (S.pilaModales[S.pilaModales.length - 1] !== m) return;
      if (e.key === 'Escape') { e.stopPropagation(); m.cerrar(); return; }
      if (e.key !== 'Tab') return;
      const f = [...tarjeta.querySelectorAll('button,input,select,textarea,a[href],summary,[tabindex="0"]')].filter((el) => !el.disabled && el.offsetParent !== null);
      if (!f.length) { e.preventDefault(); return; }
      const a = document.activeElement; const i = f.indexOf(a);
      if (e.shiftKey && (i <= 0)) { e.preventDefault(); f[f.length - 1].focus(); } else if (!e.shiftKey && (i === f.length - 1)) { e.preventDefault(); f[0].focus(); }
    });
    fondo.style.zIndex = String(10050 + S.pilaModales.length * 2);
    document.body.appendChild(fondo); S.pilaModales.push(m);
    const enfocar = () => { const cand = [...tarjeta.querySelectorAll('input:not([type=hidden]),select,textarea,button:not(.modal-close)')].filter((el) => !el.disabled); const f = cand.find((el) => el.matches('input,select,textarea')) || cand[0] || tarjeta; if (f && f.focus) f.focus(); };
    setTimeout(enfocar, 30); m.enfocar = enfocar;
    return m;
  }
  function boton(texto, clase, onClick, extra) { return h('button', Object.assign({ type: 'button', class: clase || 'secondary', onclick: onClick }, extra || {}), texto); }

  // Aviso/estado dentro de un modal (aria-live)
  function zonaEstado() { return h('p', { class: 'cl-up-estado', role: 'status', 'aria-live': 'polite' }); }
  function ponerEstado(z, texto, tipo) { z.textContent = texto || ''; z.dataset.tipo = tipo || ''; z.hidden = !texto; }

  // ---------------------------------------------------------------- carga y listado
  async function cargar(opts) {
    if (S.cargando && S.promesa) return S.promesa;
    S.cargando = true; if (!(opts && opts.silencioso)) renderLista();
    S.promesa = (async () => {
      try {
        const [d, nom] = await Promise.all([leer('cardiolink_usuarios_listar_v1'), leer('cardiolink_usuarios_nombres_v1').catch(() => null)]);
        S.cuentas = Array.isArray(d.cuentas) ? d.cuentas : []; S.generadoEn = d.generado_en || null; S.error = ''; S.cargadoEn = Date.now();
        S.nombresDisponibles = !!(nom && nom.nombres && typeof nom.nombres === 'object');   // sin la función de nombres en el servidor, todo sigue como antes (se muestra el usuario)
        if (S.nombresDisponibles) S.cuentas.forEach((c) => { const x = nom.nombres[c.user_id]; if (x && c.rol === 'secretaria') { c.nombre = x.nombre; c.apellido = x.apellido; } });
      } catch (e) { S.error = e.message || 'No se pudo cargar el listado.'; }
      finally { S.cargando = false; S.cargadoUnaVez = true; S.promesa = null; renderTodo(); if (S.detalle) renderDetalle(); }
    })();
    return S.promesa;
  }
  const buscar = (userId) => S.cuentas.find((c) => c.user_id === userId) || null;

  function renderTodo() { renderResumen(); renderFiltros(); renderLista(); }
  function renderResumen() {
    const z = $('clupResumen'); if (!z) return; const r = Core.resumen(S.cuentas); z.replaceChildren();
    [['activos', 'Activos', r.activos], ['pendientes', 'Pendientes', r.pendientes], ['desactivados', 'Desactivados', r.desactivados]].forEach(([id, et, n]) => {
      z.append(h('button', { type: 'button', class: 'cl-up-chip' + (S.filtro === id ? ' is-on' : ''), 'aria-pressed': S.filtro === id ? 'true' : 'false', 'aria-label': n + ' ' + et.toLowerCase() + ' (filtrar)', 'data-chip': id, onclick: () => { S.filtro = S.filtro === id ? 'todos' : id; renderTodo(); } },
        h('strong', { text: String(n) }), h('span', { text: et })));
    });
  }
  function renderFiltros() {
    const z = $('clupFiltros'); if (!z) return; z.replaceChildren();
    Core.FILTROS.forEach((f) => z.append(h('button', { type: 'button', class: 'cl-up-pill' + (S.filtro === f.id ? ' is-on' : ''), 'aria-pressed': S.filtro === f.id ? 'true' : 'false', 'data-filtro': f.id, onclick: () => { S.filtro = f.id; renderTodo(); } }, f.etiqueta)));
  }
  function badgeEstado(c) { const i = Core.estadoInfo(c.estado); return h('span', { class: 'cl-up-badge cl-up-' + i.clase, text: i.etiqueta }); }
  function renderLista() {
    const z = $('clupLista'); const st = $('clupEstadoLista'); if (!z || !st) return; z.replaceChildren();
    if (!S.cargadoUnaVez && !S.error) { st.textContent = 'Cargando usuarios…'; st.dataset.tipo = ''; st.hidden = false; return; }
    if (S.error) { st.textContent = S.error; st.dataset.tipo = 'error'; st.hidden = false; z.append(h('li', { class: 'cl-up-vacio' }, boton('Reintentar', 'secondary', () => cargar()))); return; }
    const lista = Core.filtrar(S.cuentas, { filtro: S.filtro, texto: S.texto });
    st.hidden = false; st.dataset.tipo = '';
    st.textContent = S.cargando ? 'Actualizando…' : (lista.length === 1 ? '1 usuario' : lista.length + ' usuarios') + (S.filtro !== 'todos' || S.texto ? ' con el filtro actual' : '');
    if (!lista.length) { z.append(h('li', { class: 'cl-up-vacio', text: S.cuentas.length ? 'Ningún usuario coincide con la búsqueda o el filtro.' : 'Todavía no hay usuarios con acceso gestionado.' })); return; }
    z.classList.toggle('cl-up-largo', lista.length > 12);
    lista.forEach((c) => {
      const nombre = Core.nombreVisible(c); const usuario = Core.usuarioCorto(c.usuario || c.email); const secundario = Core.usuarioSecundario(c);
      z.append(h('li', { class: 'cl-up-row', 'data-estado': c.estado, 'data-user': c.user_id, 'data-usuario': usuario },
        h('div', { class: 'cl-up-id' }, h('strong', { text: nombre }), secundario ? h('span', { class: 'muted', text: secundario }) : null),
        h('span', { class: 'cl-up-rol', text: Core.etiquetaRol(c.rol) }),
        h('span', { class: 'cl-up-est' }, badgeEstado(c)),
        h('span', { class: 'cl-up-aso', 'data-etq': 'Asociaciones', text: Core.textoAsociaciones(c) }),
        h('button', { type: 'button', class: 'cl-up-abrir', 'aria-label': 'Abrir detalles de ' + nombre, onclick: () => abrirDetalle(c.user_id) }, 'Detalles')));
    });
  }

  // ---------------------------------------------------------------- tarjeta principal
  function construirTarjeta() {
    const buscarInput = h('input', { type: 'search', id: 'clupBuscar', placeholder: 'Buscar por nombre o usuario', 'aria-label': 'Buscar usuario por nombre o usuario', autocomplete: 'off', oninput: (e) => { S.texto = e.target.value; renderLista(); } });
    return h('div', { id: CARD_ID, class: 'cl-up full-config-card', 'data-config-group-card': 'usuarios', 'data-config-access': 'admin' },
      h('div', { class: 'cl-up-head' },
        h('div', null, h('h3', { text: 'Usuarios y permisos' }), h('p', { class: 'muted', text: 'Administrá el acceso a tu consultorio.' })),
        h('div', { class: 'cl-up-head-actions' },
          boton('+ Nuevo usuario', 'primary cl-up-primary', () => abrirNuevoUsuario()),
          boton('Cuentas sin vincular', 'secondary', () => abrirSinVincular()),
          boton('Actualizar', 'secondary cl-up-small', () => cargar(), { 'aria-label': 'Actualizar listado' }))),
      h('div', { id: 'clupResumen', class: 'cl-up-resumen', role: 'group', 'aria-label': 'Resumen: tocá un contador para filtrar' }),
      h('div', { class: 'cl-up-barra' }, buscarInput, h('div', { id: 'clupFiltros', class: 'cl-up-filtros', role: 'group', 'aria-label': 'Filtros' })),
      h('p', { id: 'clupEstadoLista', class: 'cl-up-estado', role: 'status', 'aria-live': 'polite' }),
      h('ul', { id: 'clupLista', class: 'cl-up-lista', role: 'list' }),
      h('p', { class: 'muted cl-up-nota', text: 'Las cuentas de Dueño y Administrador están protegidas. No hay eliminación definitiva: desactivar conserva los datos y las asociaciones.' }));
  }
  function visible(el) { return !!el && !el.hidden && !el.classList.contains('hidden-permission') && el.offsetParent !== null; }
  function intentarCargar() {
    const card = $(CARD_ID); if (!card || !permitido() || !visible(card)) return;
    if (!S.cargadoUnaVez && !S.cargando) cargar();
    else if (Date.now() - S.cargadoEn > 60000 && !S.cargando) cargar({ silencioso: true });
  }
  function montar() {
    let card = $(CARD_ID);
    if (!card) {
      const body = document.querySelector('[data-config-v1-body="usuarios"]') || document.querySelector('#config .config-grid'); if (!body) return;
      card = construirTarjeta(); body.prepend(card); renderTodo();
    }
    card.classList.toggle('hidden-permission', !permitido());
    montarBotonPassword();
    intentarCargar();
  }

  // ---------------------------------------------------------------- DETALLE
  function fila2(etq, valor) { return h('div', { class: 'cl-up-kv' }, h('dt', { text: etq }), h('dd', null, valor)); }
  function abrirDetalle(userId) {
    if (S.detalle) S.detalle.modal.cerrar(true);
    const m = abrirModal({ titulo: 'Detalle del usuario', ancho: 720, onCerrar: () => { S.detalle = null; } });
    S.detalle = { userId, modal: m, historial: null, asoc: null }; renderDetalle();
  }
  function textoCredencial(c) {
    const k = c.credencial; if (!k) return c.estado === 'protegida' ? 'No aplica (cuenta protegida)' : 'Sin cambio pendiente';
    if (c.estado === 'password_temporal_vencida') return 'Contraseña temporal vencida (' + Core.formatearFecha(k.expira_en) + '): hay que restablecerla.';
    if (k.debe_cambiar) return 'Cambio de contraseña pendiente · la temporal vence el ' + Core.formatearFecha(k.expira_en);
    return k.cambiada_en ? 'Contraseña elegida por la persona el ' + Core.formatearFecha(k.cambiada_en) : 'Sin cambio pendiente';
  }
  function renderDetalle() {
    const d = S.detalle; if (!d) return; const m = d.modal; const c = buscar(d.userId);
    m.cuerpo.replaceChildren(); m.pie.replaceChildren();
    if (!c) { agregar(m.cuerpo, h('p', { text: 'No se encontró la cuenta. Es posible que se haya actualizado el listado.' })); agregar(m.pie, boton('Cerrar', 'secondary', () => m.cerrar())); return; }
    const nombre = Core.nombreVisible(c); const secundario = Core.usuarioSecundario(c); const a = Core.accionesDisponibles(c);
    const est = zonaEstado(); d.est = est; ponerEstado(est, d.mensaje || '', d.tipoMensaje || '');
    const mostrarProfesional = c.rol !== 'secretaria' && (c.rol === 'medico' || !!c.profesional_nombre);
    agregar(m.cuerpo,
      h('div', { class: 'cl-up-dhead' }, h('div', null, h('h3', { text: nombre }), secundario ? h('p', { class: 'muted', text: secundario }) : null), h('div', { class: 'cl-up-badges' }, h('span', { class: 'cl-up-rol', text: Core.etiquetaRol(c.rol) }), badgeEstado(c))),
      c.estado === 'protegida' ? h('p', { class: 'cl-up-aviso', text: 'Cuenta protegida: su rol y su estado no se modifican desde este módulo.' }) : null,
      est,
      h('dl', { class: 'cl-up-kvs' },
        fila2('Estado', Core.estadoInfo(c.estado).etiqueta + (c.activo === false && c.estado !== 'desactivada' && c.estado !== 'protegida' ? ' (sin acceso hasta completar el cambio)' : '')),
        mostrarProfesional ? fila2('Profesional vinculado', c.profesional_nombre || 'Sin profesional') : null,
        c.rol === 'secretaria' && S.nombresDisponibles ? fila2('Nombre y apellido', Core.nombreCompleto(c) || 'Todavía sin cargar') : null,
        fila2('Asociaciones', Core.textoAsociaciones(c)),
        fila2('Credencial', textoCredencial(c)),
        fila2('Último ingreso', c.auth && c.auth.ultimo_ingreso ? Core.formatearFecha(c.auth.ultimo_ingreso) : 'Todavía no ingresó'),
        c.auth && c.auth.bloqueada ? fila2('Ingreso', 'Bloqueado') : null,
        fila2('Creada', Core.formatearFecha(c.creado_en))),
      h('div', { class: 'cl-up-acciones', role: 'group', 'aria-label': 'Acciones sobre el usuario' },
        a.editarNombre && S.nombresDisponibles ? boton(Core.nombreCompleto(c) ? 'Editar nombre' : 'Completar nombre', 'secondary', () => pedirNombre(c), { 'data-accion': 'editar-nombre' }) : null,
        a.asociaciones ? boton('Administrar asociaciones', 'secondary', () => toggleAsociaciones()) : null,
        a.restablecer ? boton('Restablecer contraseña', 'secondary', () => pedirRestablecer(c)) : null,
        a.reactivar ? boton('Reactivar', 'primary', () => pedirReactivar(c, false)) : null,
        a.reactivarConPassword ? boton('Reactivar con contraseña nueva', 'secondary', () => pedirReactivar(c, true)) : null,
        a.desactivar ? boton('Desactivar', 'secondary cl-up-peligro', () => pedirDesactivar(c)) : null,
        boton('Consultar historial', 'secondary', () => toggleHistorial())),
      !a.asociaciones && (c.rol === 'medico' || c.rol === 'secretaria') && categoriaPend(c) ? h('p', { class: 'muted cl-up-nota', text: 'Las asociaciones se administran una vez que la cuenta está activa.' }) : null,
      h('section', { id: 'clupAsoc', class: 'cl-up-seccion', hidden: !d.asocAbierta }),
      h('section', { id: 'clupHist', class: 'cl-up-seccion', hidden: !d.histAbierto }));
    agregar(m.pie, boton('Cerrar', 'secondary', () => m.cerrar()));
    if (d.asocAbierta) pintarAsociaciones(); if (d.histAbierto) pintarHistorial();
  }
  const categoriaPend = (c) => Core.categoria(c) === 'pendiente';
  function mensajeDetalle(texto, tipo) { if (!S.detalle) return; S.detalle.mensaje = texto; S.detalle.tipoMensaje = tipo || ''; if (S.detalle.est) ponerEstado(S.detalle.est, texto, tipo); }

  // ---- historial
  async function toggleHistorial() {
    const d = S.detalle; if (!d) return; d.histAbierto = !d.histAbierto; const z = $('clupHist'); if (z) z.hidden = !d.histAbierto;
    if (!d.histAbierto) return; if (d.historial) return pintarHistorial();
    if (z) z.replaceChildren(h('p', { class: 'muted', text: 'Cargando historial…' }));
    try { d.historial = await leer('cardiolink_usuarios_historial_v1', { p_user_id: d.userId, p_limite: 40 }); } catch (e) { d.historial = null; if (z) z.replaceChildren(h('p', { class: 'cl-up-estado', 'data-tipo': 'error', text: e.message })); return; }
    pintarHistorial();
  }
  function pintarHistorial() {
    const d = S.detalle; const z = $('clupHist'); if (!d || !z || !Array.isArray(d.historial)) return; z.replaceChildren(h('h4', { text: 'Historial administrativo' }));
    if (!d.historial.length) { z.append(h('p', { class: 'muted', text: 'Sin movimientos registrados.' })); return; }
    const quienDe = (e) => e.actor_usuario ? '@' + e.actor_usuario : (e.origen === 'sql' ? 'cambio manual en la base' : e.origen === 'usuario' ? 'la propia persona' : 'sistema');
    const linea = (e, etiqueta) => [h('strong', { text: etiqueta || Core.etiquetaAccionHistorial(e.accion) }), h('span', { class: 'muted', text: ' · ' + Core.formatearFecha(e.registrado_en) + ' · por ' + quienDe(e) }), e.motivo ? h('em', { text: ' — ' + e.motivo }) : null];
    const ul = h('ul', { class: 'cl-up-hist' });
    Core.agruparHistorial(d.historial).forEach((e) => {
      if (!e.agrupado) { ul.append(h('li', null, linea(e))); return; }
      ul.append(h('li', { class: 'cl-up-hist-grupo' }, linea(e, 'Contraseña temporal emitida'),
        h('details', { class: 'cl-up-hist-det' }, h('summary', { text: 'Incluye ' + e.eventos.length + ' registros del mismo restablecimiento (ver detalle)' }),
          h('ul', null, e.eventos.map((x) => h('li', null, linea(x)))))));
    });
    z.append(ul);
  }

  // ---- asociaciones (reutiliza las RPC existentes; la lógica y las reglas viven en el servidor)
  async function toggleAsociaciones() {
    const d = S.detalle; if (!d) return; d.asocAbierta = !d.asocAbierta; const z = $('clupAsoc'); if (z) z.hidden = !d.asocAbierta;
    if (!d.asocAbierta) return; z && z.replaceChildren(h('p', { class: 'muted', text: 'Cargando asociaciones…' }));
    try { d.asoc = await leer('cardiolink_listar_asociaciones_v1'); } catch (e) { d.asoc = null; z && z.replaceChildren(h('p', { class: 'cl-up-estado', 'data-tipo': 'error', text: e.message })); return; }
    pintarAsociaciones();
  }
  function pintarAsociaciones() {
    const d = S.detalle; const z = $('clupAsoc'); const c = d && buscar(d.userId); if (!d || !z || !c || !d.asoc) return; z.replaceChildren();
    const esSec = c.rol === 'secretaria'; const usuarios = Array.isArray(d.asoc.usuarios) ? d.asoc.usuarios : []; const aso = Array.isArray(d.asoc.asociaciones) ? d.asoc.asociaciones : [];
    const otros = usuarios.filter((u) => esSec ? (u.rol === 'medico' || u.rol === 'owner') : u.rol === 'secretaria');
    z.append(h('h4', { text: esSec ? 'Profesionales con los que trabaja' : 'Secretarias asociadas' }),
      h('p', { class: 'muted', text: esSec ? 'Una secretaria sin asociaciones no obtiene permisos adicionales. Marcá los profesionales para los que trabaja.' : 'Un médico puede trabajar sin secretaria. Marcá las secretarias que lo asisten.' }));
    if (!otros.length) { z.append(h('p', { class: 'muted', text: esSec ? 'No hay profesionales activos para asociar.' : 'No hay secretarias activas para asociar.' })); return; }
    const marcados = (otro) => aso.some((x) => x.activo && (esSec ? (x.secretaria_user_id === c.user_id && x.medico_user_id === otro.user_id) : (x.medico_user_id === c.user_id && x.secretaria_user_id === otro.user_id)));
    const checks = otros.map((u) => { const cb = h('input', { type: 'checkbox', 'data-otro': u.user_id }); cb.checked = marcados(u); cb.dataset.antes = cb.checked ? '1' : '0'; return { u, cb }; });
    const ul = h('ul', { class: 'cl-up-checks' });
    checks.forEach(({ u, cb }) => {   // nombre real (del listado de cuentas) y usuario como dato secundario; sin identificadores técnicos
      const o = buscar(u.user_id); const nombre = o ? Core.nombreVisible(o) : Core.usuarioCorto(u.usuario); const sec = o ? Core.usuarioSecundario(o) : '';
      ul.append(h('li', null, h('label', null, cb, ' ', h('strong', { text: nombre }), sec ? h('span', { class: 'muted', text: ' ' + sec }) : null)));
    });
    const est = zonaEstado(); if (d.asocMsg) ponerEstado(est, d.asocMsg.t, d.asocMsg.tipo);
    const hayCambios = () => checks.some(({ cb }) => (cb.checked ? '1' : '0') !== cb.dataset.antes);
    const guardar = boton('Guardar asociaciones', 'primary', async () => {
      const cambios = checks.filter(({ cb }) => (cb.checked ? '1' : '0') !== cb.dataset.antes); if (!cambios.length) return;
      guardar.disabled = true; checks.forEach(({ cb }) => { cb.disabled = true; }); ponerEstado(est, 'Guardando asociaciones…'); let ok = true;
      try {
        for (const { u, cb } of cambios) {
          const r = await cliente().rpc('cardiolink_asociar_secretaria_medico_v1', { p_secretaria_user_id: esSec ? c.user_id : u.user_id, p_medico_user_id: esSec ? u.user_id : c.user_id, p_activo: cb.checked });
          if (r.error || !r.data || r.data.ok !== true) throw new Error('El servidor no confirmó un cambio.');
        }
      } catch (_e) { ok = false; }
      d.asocMsg = ok ? { t: 'Asociaciones guardadas.', tipo: 'ok' } : { t: 'No se completaron todos los cambios. Se recargó el estado real del servidor: revisá y reintentá.', tipo: 'error' };
      try { d.asoc = await leer('cardiolink_listar_asociaciones_v1'); } catch (_e) { /* se conserva el estado anterior */ }
      await cargar({ silencioso: true }); if (S.detalle === d) pintarAsociaciones();   // listado y detalle se actualizan con lo que confirma el servidor
    });
    guardar.disabled = true;
    checks.forEach(({ cb }) => cb.addEventListener('change', () => { d.asocMsg = null; ponerEstado(est, ''); guardar.disabled = !hayCambios(); }));
    z.append(ul, est, guardar);
  }

  // ---------------------------------------------------------------- CONFIRMACIONES de acciones administrativas
  // ejecutar(motivo) -> clasificación. alExito(r) hace lo propio de cada acción.
  function confirmar({ titulo, parrafos, pedirMotivo, ok, peligro, ejecutar, alExito }) {
    const m = abrirModal({ titulo, ancho: 520 }); const est = zonaEstado(); let motivo = null;
    agregar(m.cuerpo, ...parrafos.map((p) => h('p', { text: p })));
    if (pedirMotivo) { const id = uid('motivo'); motivo = h('textarea', { id, rows: '2', maxlength: '200', placeholder: 'Motivo (opcional, queda en el historial)' }); agregar(m.cuerpo, h('label', { for: id, text: 'Motivo' }), motivo); }
    agregar(m.cuerpo, est);
    const okBtn = boton(ok, (peligro ? 'primary cl-up-peligro-solido' : 'primary'), async () => {
      m.ocupar(true); ponerEstado(est, 'Procesando…');
      let r = await ejecutar(motivo ? motivo.value.trim().slice(0, 200) : '');
      m.ocupar(false);
      if (r.ok) { m.cerrar(true); await alExito(r); return; }
      if (r.tipo === 'revision') { m.cerrar(true); mensajeDetalle(r.mensaje, 'error'); await cargar({ silencioso: true }); return; }
      ponerEstado(est, r.mensaje + (r.tipo === 'incierto' ? ' Antes de reintentar, actualizá el listado para ver el estado real.' : ''), 'error');
      if (r.tipo === 'incierto') cargar({ silencioso: true });
    });
    agregar(m.pie, boton('Cancelar', 'secondary', () => m.cerrar()), okBtn);
    return m;
  }
  const textoMotivo = (motivo) => (motivo ? { motivo } : {});
  // Nombre y apellido de una secretaria (sólo para mostrar; no cambia permisos). La revisión que se envía es la del listado: si otra persona cambió la cuenta, el servidor responde 409 y se pide recargar.
  function pedirNombre(c) {
    const m = abrirModal({ titulo: Core.nombreCompleto(c) ? 'Editar nombre' : 'Completar nombre', subtitulo: 'Cuenta @' + Core.usuarioCorto(c.usuario || c.email) + ' · sólo se usa para mostrar a la persona en CardioLink.', ancho: 480, onCerrar: () => { if (m.ocupado) return false; return true; } });
    const est = zonaEstado(); const idN = uid('nom'); const idA = uid('ape');
    const inN = h('input', { id: idN, type: 'text', autocomplete: 'off', maxlength: '60', value: c.nombre || '' }); const inA = h('input', { id: idA, type: 'text', autocomplete: 'off', maxlength: '60', value: c.apellido || '' });
    const ayuda = h('p', { class: 'muted cl-up-ayuda', role: 'status', 'aria-live': 'polite' });
    const ok = boton('Guardar nombre', 'primary cl-up-primary', () => guardar());
    function validar() {
      const n = Core.validarNombrePersona(inN.value, 'El nombre'), a = Core.validarNombrePersona(inA.value, 'El apellido'); const sucio = inN.value !== '' || inA.value !== '';
      ayuda.textContent = sucio && !n.ok ? n.mensaje : sucio && !a.ok ? a.mensaje : ''; ayuda.dataset.tipo = ayuda.textContent ? 'error' : '';
      const igual = n.ok && a.ok && n.valor === (c.nombre || '') && a.valor === (c.apellido || ''); ok.disabled = !(n.ok && a.ok) || igual || m.ocupado; return n.ok && a.ok ? { nombre: n.valor, apellido: a.valor } : null;
    }
    inN.addEventListener('input', validar); inA.addEventListener('input', validar);
    agregar(m.cuerpo, h('div', { class: 'cl-up-campo' }, h('label', { for: idN, text: 'Nombre' }), inN), h('div', { class: 'cl-up-campo' }, h('label', { for: idA, text: 'Apellido' }), inA), ayuda, est);
    agregar(m.pie, boton('Cancelar', 'secondary', () => m.cerrar()), ok); validar();
    async function guardar() {
      const v = validar(); if (!v) return;
      m.ocupar(true); ok.textContent = 'Guardando…'; ponerEstado(est, 'Guardando…');
      const r = await invocar({ accion: 'editar_nombre', user_id: c.user_id, nombre: v.nombre, apellido: v.apellido, revision: c.revision });
      m.ocupar(false); ok.textContent = 'Guardar nombre';
      if (r.ok) { m.cerrar(true); await cargar({ silencioso: true }); mensajeDetalle(r.body.cambio === false ? 'El nombre ya estaba guardado.' : 'Nombre guardado.', 'ok'); return; }
      validar(); ponerEstado(est, r.mensaje, 'error'); if (r.body && r.body.codigo === 'REVISION') cargar({ silencioso: true });
    }
  }
  function pedirDesactivar(c) {
    const nombre = Core.nombreVisible(c);
    confirmar({ titulo: 'Desactivar usuario', parrafos: [nombre + ' pierde el acceso a CardioLink de inmediato.', 'Se conservan sus datos y sus asociaciones. Podés reactivarlo cuando quieras.'], pedirMotivo: true, ok: 'Desactivar', peligro: true,
      ejecutar: (motivo) => invocar(Object.assign({ accion: 'cambiar_estado', user_id: c.user_id, activo: false, revision: c.revision }, textoMotivo(motivo))),
      alExito: async (r) => { await cargar({ silencioso: true }); mensajeDetalle(r.body.parcial ? ((r.body.mensaje || 'Falta bloquear el ingreso.') + ' Reintentá desactivar para completarlo.') : 'Usuario desactivado.', r.body.parcial ? 'aviso' : 'ok'); } });
  }
  function pedirReactivar(c, conPassword) {
    const nombre = Core.nombreVisible(c);
    confirmar({ titulo: conPassword ? 'Reactivar con contraseña nueva' : 'Reactivar usuario',
      parrafos: conPassword ? [nombre + ' recupera la cuenta con una contraseña temporal nueva.', 'No tendrá acceso hasta completar el cambio obligatorio de contraseña. Se cierran todas sus sesiones.']
        : [nombre + ' vuelve a tener acceso con su contraseña actual.', 'Si tenía un cambio de contraseña pendiente, el servidor lo mantiene.'], pedirMotivo: true, ok: conPassword ? 'Reactivar con contraseña nueva' : 'Reactivar',
      ejecutar: (motivo) => invocar(Object.assign({ accion: 'cambiar_estado', user_id: c.user_id, activo: true, revision: c.revision }, conPassword ? { restablecer: true } : {}, textoMotivo(motivo))),
      alExito: async (r) => {
        await cargar({ silencioso: true });
        if (r.body.password_temporal) { const p = r.body.password_temporal; r.body.password_temporal = null; mensajeDetalle('Usuario reactivado: entregá la contraseña temporal.', 'ok'); mostrarCredenciales({ titulo: 'Usuario reactivado con contraseña nueva', usuario: Core.usuarioCorto(c.usuario || c.email), password: p, vence: r.body.expira_en }); }
        else mensajeDetalle(r.body.estado && r.body.estado !== 'activa' ? 'Usuario reactivado. Estado: ' + Core.estadoInfo(r.body.estado).etiqueta + '.' : 'Usuario reactivado.', 'ok');
      } });
  }
  function pedirRestablecer(c) {
    const nombre = Core.nombreVisible(c);
    confirmar({ titulo: 'Restablecer contraseña', parrafos: [nombre + ' pierde el acceso hasta completar el cambio obligatorio de contraseña.', 'Se genera una contraseña temporal nueva (se muestra una sola vez) y se cierran todas sus sesiones.'], pedirMotivo: true, ok: 'Restablecer contraseña', peligro: true,
      ejecutar: (motivo) => invocar(Object.assign({ accion: 'restablecer_password', user_id: c.user_id, revision: c.revision }, textoMotivo(motivo))),
      alExito: async (r) => {
        await cargar({ silencioso: true });
        const p = r.body.password_temporal; r.body.password_temporal = null;
        if (p) { mensajeDetalle('Contraseña restablecida: entregá la contraseña temporal.', 'ok'); mostrarCredenciales({ titulo: 'Contraseña temporal emitida', usuario: Core.usuarioCorto(c.usuario || c.email), password: p, vence: r.body.expira_en }); }
        else mensajeDetalle('Contraseña restablecida.', 'ok');
      } });
  }

  // ---------------------------------------------------------------- ENTREGA DE CREDENCIALES (la contraseña sólo vive en la memoria de este modal)
  function mostrarCredenciales({ titulo, usuario, password, vence, aviso }) {
    let secreto = password; let visible = false; let copiada = false; let temporizador = 0;
    const m = abrirModal({ titulo, subtitulo: 'Cambio obligatorio de contraseña en el primer ingreso.', ancho: 560,
      onCerrar: (forzar) => {
        if (!forzar && secreto && !copiada) { confirmarCierreSinCopiar(() => m.cerrar(true)); return false; }
        clearTimeout(temporizador); secreto = null; valor.textContent = ''; return true;
      } });
    const estado = zonaEstado(); const valor = h('code', { class: 'cl-up-secreto', 'aria-label': 'Contraseña temporal (oculta)' });
    const pintar = () => { valor.textContent = secreto ? (visible ? secreto : '••••••••••••••••') : ''; valor.setAttribute('aria-label', visible ? 'Contraseña temporal' : 'Contraseña temporal (oculta)'); };
    const verBtn = boton('Mostrar', 'secondary cl-up-small', () => { visible = !visible; verBtn.textContent = visible ? 'Ocultar' : 'Mostrar'; verBtn.setAttribute('aria-pressed', visible ? 'true' : 'false'); pintar(); clearTimeout(temporizador); if (visible) temporizador = setTimeout(() => { visible = false; verBtn.textContent = 'Mostrar'; verBtn.setAttribute('aria-pressed', 'false'); pintar(); }, 45000); }, { 'aria-pressed': 'false' });
    const copiar = async (texto, que, esSecreto) => {
      try { await copiarAlPortapapeles(texto); if (esSecreto) copiada = true; ponerEstado(estado, que, 'ok'); } catch (_e) { ponerEstado(estado, 'No se pudo copiar automáticamente. Mostrá la contraseña y copiala a mano.', 'error'); }
    };
    agregar(m.cuerpo, 
      aviso ? h('p', { class: 'cl-up-aviso', role: 'note', text: aviso }) : null,
      h('p', { class: 'cl-up-aviso', role: 'note', text: 'Esta contraseña temporal se muestra UNA sola vez: copiala ahora y entregala a la persona por un canal seguro. CardioLink no la envía por email ni por WhatsApp.' }),
      h('dl', { class: 'cl-up-kvs' },
        h('div', { class: 'cl-up-kv' }, h('dt', { text: 'Usuario' }), h('dd', null, h('code', { text: usuario }), ' ', boton('Copiar usuario', 'secondary cl-up-small', () => copiar(usuario, 'Usuario copiado.', false)))),
        h('div', { class: 'cl-up-kv' }, h('dt', { text: 'Contraseña temporal' }), h('dd', null, valor, ' ', verBtn, ' ', boton('Copiar contraseña', 'secondary cl-up-small', () => copiar(secreto || '', 'Contraseña copiada.', true)))),
        h('div', { class: 'cl-up-kv' }, h('dt', { text: 'Vence' }), h('dd', { text: Core.formatearFecha(vence) })),
        h('div', { class: 'cl-up-kv' }, h('dt', { text: 'Primer ingreso' }), h('dd', { text: 'Tiene que elegir una contraseña nueva antes de usar el sistema.' }))),
      estado);
    pintar(); ponerEstado(estado, '');
    agregar(m.pie, boton('Copiar instrucciones de acceso', 'secondary', () => copiar(Core.textoInstrucciones({ usuario, password: secreto || '', vence, url: urlApp() }), 'Instrucciones copiadas.', true)), boton('Cerrar', 'primary cl-up-primary', () => m.cerrar()));
    password = null;
  }
  // Advertencia propia de CardioLink (no el cuadro nativo del navegador): la contraseña temporal no puede volver a mostrarse.
  function confirmarCierreSinCopiar(alAceptar) {
    const c = abrirModal({ titulo: '¿Cerrar sin copiar la contraseña?', ancho: 460 });
    agregar(c.cuerpo, h('p', { text: 'Todavía no copiaste la contraseña temporal y no se puede volver a mostrar.' }), h('p', { class: 'muted', text: 'Si cerrás ahora, vas a tener que restablecer la contraseña para generar otra.' }));
    agregar(c.pie, boton('Cerrar sin copiar', 'secondary cl-up-peligro', () => { c.cerrar(true); alAceptar(); }), boton('Volver', 'primary cl-up-primary', () => c.cerrar()));
  }
  const urlApp = () => { try { return location.origin + location.pathname; } catch (_e) { return ''; } };
  async function copiarAlPortapapeles(texto) {
    if (navigator.clipboard && navigator.clipboard.writeText) { await navigator.clipboard.writeText(texto); return; }
    const t = h('textarea', { 'aria-hidden': 'true', style: 'position:fixed;left:-9999px;top:0;opacity:0' }); t.value = texto; document.body.appendChild(t); t.select();
    try { if (!document.execCommand('copy')) throw new Error('copy'); } finally { t.value = ''; t.remove(); }
  }

  // ---------------------------------------------------------------- NUEVO USUARIO
  async function abrirNuevoUsuario() {
    const form = { rol: 'medico', usuario: '', prof: '', nombre: '', apellido: '' }; const sol = { id: null, firma: '' }; let bloqueado = false; let profesionales = null; let ultimaSugerencia = '';   // sugerencia de usuario: nunca pisa lo escrito a mano
    const m = abrirModal({ titulo: 'Nuevo usuario', subtitulo: 'Crear una cuenta nueva con acceso a CardioLink.', ancho: 560,
      onCerrar: () => { if (m.ocupado) return false; return true; } });
    const est = zonaEstado(); const aviso = h('div', { class: 'cl-up-incierto', hidden: true, role: 'alert' });
    const idUsu = uid('usu'); const idProf = uid('prof');
    const segMed = h('button', { type: 'button', 'aria-pressed': 'true', class: 'cl-up-seg is-on', 'data-rol': 'medico' }, 'Médico');
    const segSec = h('button', { type: 'button', 'aria-pressed': 'false', class: 'cl-up-seg', 'data-rol': 'secretaria' }, 'Secretaría');
    const selProf = h('select', { id: idProf, 'aria-describedby': idProf + '-ayuda' }); const ayudaProf = h('p', { id: idProf + '-ayuda', class: 'muted cl-up-ayuda' });
    const filaProf = h('div', { class: 'cl-up-campo' }, h('label', { for: idProf, text: 'Profesional' }), selProf, ayudaProf,
      boton('Ir a Profesionales y equipo', 'secondary cl-up-small', () => { m.cerrar(true); document.querySelector('[data-config-v1-section="profesionales"]')?.click(); }, { 'data-ir-profesionales': '1' }));
    const inUsu = h('input', { id: idUsu, type: 'text', autocomplete: 'off', autocapitalize: 'none', spellcheck: 'false', maxlength: '32', placeholder: 'Ej: juan.perez', 'aria-describedby': idUsu + '-ayuda' });
    const ayudaUsu = h('p', { id: idUsu + '-ayuda', class: 'muted cl-up-ayuda', text: 'Inicia sesión con este nombre de usuario (3 a 32 caracteres).' });
    const idNom = uid('nom'); const idApe = uid('ape');
    const inNom = h('input', { id: idNom, type: 'text', autocomplete: 'off', maxlength: '60', placeholder: 'Ej: Ana' }); const inApe = h('input', { id: idApe, type: 'text', autocomplete: 'off', maxlength: '60', placeholder: 'Ej: Pérez' });
    const ayudaNom = h('p', { class: 'muted cl-up-ayuda', role: 'status', 'aria-live': 'polite', text: 'Opcional. Se muestra en la lista de usuarios; podés completarlo después.' });
    const filaNom = h('div', { class: 'cl-up-campo', 'data-campo': 'nombre-secretaria', hidden: true }, h('label', { for: idNom, text: 'Nombre' }), inNom, h('label', { for: idApe, text: 'Apellido' }), inApe, ayudaNom);
    const crearBtn = boton('Crear usuario', 'primary cl-up-primary', () => enviar());
    const campos = [segMed, segSec, selProf, inUsu, inNom, inApe];
    const bloquear = (v) => { bloqueado = v; campos.forEach((c) => { c.disabled = v; }); };
    function pintarRol() { segMed.classList.toggle('is-on', form.rol === 'medico'); segSec.classList.toggle('is-on', form.rol === 'secretaria'); segMed.setAttribute('aria-pressed', String(form.rol === 'medico')); segSec.setAttribute('aria-pressed', String(form.rol === 'secretaria')); filaProf.hidden = form.rol !== 'medico'; filaNom.hidden = !(form.rol === 'secretaria' && S.nombresDisponibles); validar(); }
    const ponerUsuario = (v) => { inUsu.value = v; form.usuario = v; };
    segMed.onclick = () => { if (!bloqueado) { form.rol = 'medico'; pintarRol(); sugerir(); } }; segSec.onclick = () => { if (!bloqueado) { form.rol = 'secretaria'; if (ultimaSugerencia && form.usuario === ultimaSugerencia) { ponerUsuario(''); ultimaSugerencia = ''; } pintarRol(); } };
    function sugerir() {   // al elegir un profesional se propone un usuario nombre.apellido; si la persona ya lo editó, no se toca
      if (form.rol !== 'medico') return; const prof = (profesionales || []).find((x) => x.id === form.prof); if (!prof) return;
      if (form.usuario !== '' && form.usuario !== ultimaSugerencia) return;
      const sug = Core.sugerirUsuario(prof); ultimaSugerencia = sug; ponerUsuario(sug); validar();
    }
    function validar() {
      const v = Core.validarUsuario(form.usuario); const dirty = form.usuario.length > 0;
      ayudaUsu.textContent = !dirty ? 'Inicia sesión con este nombre de usuario (3 a 32 caracteres).' : v.ok ? 'Inicia sesión como ' + v.valor + '.' : v.mensaje;
      ayudaUsu.dataset.tipo = dirty && !v.ok ? 'error' : ''; inUsu.setAttribute('aria-invalid', String(dirty && !v.ok));
      const profOk = form.rol !== 'medico' || !!form.prof;
      const conNombre = form.rol === 'secretaria' && S.nombresDisponibles && (form.nombre.trim() !== '' || form.apellido.trim() !== '');
      const nv = conNombre ? Core.validarNombrePersona(form.nombre, 'El nombre') : { ok: true }; const av = conNombre ? Core.validarNombrePersona(form.apellido, 'El apellido') : { ok: true };
      ayudaNom.textContent = conNombre && !nv.ok ? nv.mensaje : conNombre && !av.ok ? av.mensaje : 'Opcional. Se muestra en la lista de usuarios; podés completarlo después.'; ayudaNom.dataset.tipo = conNombre && !(nv.ok && av.ok) ? 'error' : '';
      crearBtn.disabled = !(v.ok && profOk && nv.ok && av.ok) || m.ocupado;
    }
    function sugerirDeNombre() {   // al escribir nombre y apellido de una secretaria se propone un usuario nombre.apellido; nunca pisa lo que la persona escribió a mano
      if (form.rol !== 'secretaria') return; if (form.usuario !== '' && ultimaSugerencia !== form.usuario) return;   // lo escrito a mano no se pisa
      const sug = Core.sugerirUsuario({ nombre: (form.nombre + ' ' + form.apellido).trim() }); if (sug && sug !== form.usuario) { ultimaSugerencia = sug; ponerUsuario(sug); }
    }
    inNom.addEventListener('input', () => { form.nombre = inNom.value; sugerirDeNombre(); validar(); }); inApe.addEventListener('input', () => { form.apellido = inApe.value; sugerirDeNombre(); validar(); });
    inUsu.addEventListener('input', () => { form.usuario = inUsu.value; validar(); }); selProf.addEventListener('change', () => { form.prof = selProf.value; sugerir(); validar(); });
    agregar(m.cuerpo, h('div', { class: 'cl-up-campo' }, h('span', { class: 'cl-up-etq', id: idUsu + '-tipo', text: 'Tipo de usuario' }), h('div', { class: 'cl-up-segs', role: 'group', 'aria-labelledby': idUsu + '-tipo' }, segMed, segSec)),
      filaProf, h('div', { class: 'cl-up-campo' }, h('label', { for: idUsu, text: 'Nombre de usuario' }), inUsu, ayudaUsu), filaNom,
      h('p', { class: 'muted cl-up-ayuda', text: 'La contraseña temporal la genera el servidor y se muestra una sola vez. Las asociaciones se administran después de activar la cuenta.' }), aviso, est);
    agregar(m.pie, boton('Cancelar', 'secondary', () => m.cerrar()), crearBtn);
    // profesionales disponibles (sólo los que no tienen cuenta ni alta en curso)
    selProf.replaceChildren(h('option', { value: '', text: 'Cargando profesionales…' })); selProf.disabled = true;
    (async () => {
      try { const d = await leer('cardiolink_usuarios_profesionales_disponibles_v1'); profesionales = Array.isArray(d.profesionales) ? d.profesionales : []; }
      catch (e) { profesionales = []; ponerEstado(est, e.message, 'error'); }
      selProf.replaceChildren(h('option', { value: '', text: profesionales.length ? 'Elegí un profesional…' : 'No hay profesionales disponibles' }), ...profesionales.map((p) => h('option', { value: p.id, text: Core.etiquetaProfesional(p, profesionales) })));
      selProf.disabled = bloqueado; ayudaProf.textContent = profesionales.length ? 'Sólo se listan profesionales activos que todavía no tienen una cuenta.' : 'Todos los profesionales activos ya tienen cuenta, o todavía no cargaste ninguno. Agregalo en Configuración › Profesionales y equipo.';
      validar();
    })();
    async function enviar() {
      const v = Core.validarUsuario(form.usuario); if (!v.ok || (form.rol === 'medico' && !form.prof)) return validar();
      const conNombre = form.rol === 'secretaria' && S.nombresDisponibles && (form.nombre.trim() !== '' || form.apellido.trim() !== '');
      const nv = conNombre ? Core.validarNombrePersona(form.nombre, 'El nombre') : null; const av = conNombre ? Core.validarNombrePersona(form.apellido, 'El apellido') : null; if (conNombre && !(nv.ok && av.ok)) return validar();
      const firma = [form.rol, v.valor, form.rol === 'medico' ? form.prof : '', conNombre ? nv.valor + '/' + av.valor : ''].join('|');
      if (!sol.id || sol.firma !== firma) { sol.id = Core.nuevaSolicitudId(); sol.firma = firma; }   // se conserva mientras no cambien los datos ni haya un rechazo definitivo
      m.ocupar(true); ponerEstado(est, 'Creando usuario…'); aviso.hidden = true; crearBtn.textContent = 'Creando…';
      const r = await invocar({ accion: 'crear_usuario', solicitud_id: sol.id, usuario: v.valor, rol: form.rol, ...(form.rol === 'medico' ? { professional_id: form.prof } : {}), ...(conNombre ? { nombre: nv.valor, apellido: av.valor } : {}) });
      m.ocupar(false); crearBtn.textContent = 'Crear usuario'; validar();
      if (r.ok) {
        const pw = r.body.password_temporal; r.body.password_temporal = null;
        cargar({ silencioso: true });
        if (pw) { m.cerrar(true); mostrarCredenciales({ titulo: 'Usuario creado correctamente', usuario: r.body.usuario || v.valor, password: pw, vence: r.body.expira_en, aviso: r.body.nombre_pendiente ? 'El usuario se creó, pero no se pudo guardar el nombre y apellido. Completalo desde el detalle con "Completar nombre".' : '' }); return; }
        mostrarYaExiste(m, r.body, v.valor); return;                              // 200 sin contraseña: la cuenta ya existe; no se reconstruye ninguna credencial
      }
      if (r.tipo === 'incierto' || r.tipo === 'alta_en_curso') {                   // conserva solicitud_id y bloquea los datos hasta resolver
        bloquear(true); ponerEstado(est, '');
        aviso.hidden = false; aviso.replaceChildren(h('p', { text: r.mensaje }),
          h('div', { class: 'cl-up-fila-botones' },
            boton('Reintentar con los mismos datos', 'primary', () => { aviso.hidden = true; enviar(); }, { 'data-reintentar': '1' }),
            boton('Consultar estado', 'secondary', async () => { await cargar({ silencioso: true }); const c = S.cuentas.find((x) => Core.usuarioCorto(x.usuario || x.email) === v.valor); ponerEstado(est, c ? 'La cuenta @' + v.valor + ' ya figura en el listado (' + Core.estadoInfo(c.estado).etiqueta + '). Si no tenés la contraseña temporal, restablecela desde el detalle.' : 'Todavía no figura en el listado. Podés reintentar con los mismos datos.', c ? 'ok' : ''); }),
            boton('Descartar solicitud', 'secondary', async () => { m.ocupar(true); const x = await invocar({ accion: 'cancelar_alta', solicitud_id: sol.id }); m.ocupar(false); if (x.ok || x.tipo === 'definitivo') { sol.id = null; bloquear(false); aviso.hidden = true; ponerEstado(est, x.ok ? 'Solicitud descartada: podés empezar de nuevo.' : (x.mensaje + ' Actualizá el listado: la cuenta puede haberse creado.'), x.ok ? 'ok' : 'error'); if (!x.ok) cargar({ silencioso: true }); validar(); } else ponerEstado(est, x.mensaje, 'error'); })));
        return;
      }
      sol.id = null;                                                              // rechazo definitivo: la próxima vez, solicitud nueva
      ponerEstado(est, r.mensaje, 'error');
    }
    pintarRol();
  }
  function mostrarYaExiste(m, body, usuario) {
    m.cuerpo.replaceChildren(h('p', { class: 'cl-up-aviso', text: 'La cuenta @' + usuario + ' ya existe. La contraseña temporal no puede mostrarse otra vez.' }),
      h('p', { text: 'Si la persona todavía no puede ingresar, restablecé su contraseña para generar una nueva temporal.' }));
    m.pie.replaceChildren(boton('Cerrar', 'secondary', () => m.cerrar()), boton('Ver y restablecer contraseña', 'primary', async () => {
      await cargar({ silencioso: true }); const c = S.cuentas.find((x) => (body && body.user_id && x.user_id === body.user_id) || Core.usuarioCorto(x.usuario || x.email) === usuario); m.cerrar(true);
      if (c) abrirDetalle(c.user_id); }));
  }

  // ---------------------------------------------------------------- CUENTAS SIN VINCULAR / INCORPORAR
  async function abrirSinVincular() {
    const m = abrirModal({ titulo: 'Cuentas sin vincular', subtitulo: 'Cuentas de acceso que existen pero todavía no tienen rol en CardioLink.', ancho: 760, onCerrar: () => { S.recargarSinVincular = null; } });
    const est = zonaEstado(); const lista = h('ul', { class: 'cl-up-lista cl-up-sv' });
    agregar(m.cuerpo, h('p', { class: 'cl-up-aviso', text: 'Esto NO crea una cuenta: incorpora una cuenta que ya existe. Para una persona nueva usá "+ Nuevo usuario". No se incorpora nada automáticamente.' }), est, lista);
    agregar(m.pie, boton('Cerrar', 'secondary', () => m.cerrar()));
    async function cargarLista() {
    ponerEstado(est, 'Consultando cuentas…'); lista.replaceChildren();
    let d; try { d = await leer('cardiolink_usuarios_cuentas_sin_rol_v1'); } catch (e) { ponerEstado(est, e.message, 'error'); return; }
    const cuentas = Array.isArray(d.cuentas) ? d.cuentas : []; ponerEstado(est, cuentas.length ? cuentas.length + (cuentas.length === 1 ? ' cuenta sin vincular' : ' cuentas sin vincular') : 'No hay cuentas sin vincular.');
    cuentas.forEach((c) => {
      const motivos = []; if (c.es_sso) motivos.push('acceso SSO'); if (c.es_anonima) motivos.push('anónima'); if (c.eliminada) motivos.push('eliminada'); if (c.bloqueada) motivos.push('bloqueada'); if (c.en_alta_en_curso) motivos.push('alta en curso');
      const legacy = Array.isArray(c.coincidencias_legacy) ? c.coincidencias_legacy : [];
      lista.append(h('li', { class: 'cl-up-row cl-up-sv-row' }, h('div', { class: 'cl-up-id' }, h('strong', { text: c.email || '(sin correo)' }), h('span', { class: 'muted', text: 'Creada ' + Core.formatearFecha(c.creada_en) + ' · último ingreso ' + (c.ultimo_ingreso ? Core.formatearFecha(c.ultimo_ingreso) : 'nunca') })),
        h('span', { class: 'cl-up-est' }, h('span', { class: 'cl-up-badge ' + (c.incorporable ? 'cl-up-pend' : 'cl-up-off'), text: c.incorporable ? 'Se puede incorporar' : 'No incorporable' + (motivos.length ? ': ' + motivos.join(', ') : '') })),
        h('span', { class: 'cl-up-aso', text: legacy.length ? 'Coincide con un usuario existente: ' + legacy.map((x) => x.id + (x.rol ? ' (' + x.rol + ')' : '')).join(', ') : '' }),
        c.incorporable ? boton('Incorporar…', 'secondary cl-up-abrir', () => abrirIncorporar(c, legacy)) : h('span')));
    });
    }
    S.recargarSinVincular = cargarLista; await cargarLista();
  }
  async function abrirIncorporar(cuenta, legacy) {
    const habilitada = S.incorporar === true; const sol = { id: null };
    const m = abrirModal({ titulo: 'Incorporar cuenta existente', subtitulo: 'No crea una cuenta nueva: le asigna un rol a una cuenta que ya existe.', ancho: 580 });
    const est = zonaEstado(); const f = { rol: 'secretaria', prof: '', correo: '', forzar: false };
    const idRol = uid('rol'); const idProf = uid('prof'); const idCorreo = uid('correo'); const idForzar = uid('forzar');
    const selRol = h('select', { id: idRol }, h('option', { value: 'secretaria', text: 'Secretaría' }), h('option', { value: 'medico', text: 'Médico' }));
    const selProf = h('select', { id: idProf }, h('option', { value: '', text: 'Cargando profesionales…' })); const filaProf = h('div', { class: 'cl-up-campo', hidden: true }, h('label', { for: idProf, text: 'Profesional' }), selProf);
    const inCorreo = h('input', { id: idCorreo, type: 'text', autocomplete: 'off', spellcheck: 'false', placeholder: cuenta.email || '' });
    const cbForzar = h('input', { id: idForzar, type: 'checkbox' });
    const okBtn = boton('Incorporar cuenta', 'primary cl-up-primary', () => enviar());
    const validar = () => { const prof = f.rol !== 'medico' || !!f.prof; okBtn.disabled = !(habilitada && prof && f.correo.trim().toLowerCase() === String(cuenta.email || '').toLowerCase()) || m.ocupado; };
    selRol.addEventListener('change', () => { f.rol = selRol.value; filaProf.hidden = f.rol !== 'medico'; validar(); }); selProf.addEventListener('change', () => { f.prof = selProf.value; validar(); });
    inCorreo.addEventListener('input', () => { f.correo = inCorreo.value; validar(); }); cbForzar.addEventListener('change', () => { f.forzar = cbForzar.checked; });
    agregar(m.cuerpo, 
      h('p', { class: 'cl-up-aviso', text: 'Vas a incorporar la cuenta ' + (cuenta.email || '') + '. Es una cuenta que ya existe: confirmá que corresponde a la persona correcta.' }),
      legacy.length ? h('p', { class: 'cl-up-aviso', text: 'Esta cuenta coincide con un usuario de la configuración anterior (' + legacy.map((x) => x.id).join(', ') + '). Incorporala con el MISMO rol y profesional.' }) : null,
      !habilitada ? h('p', { class: 'cl-up-incierto', text: 'La incorporación de cuentas existentes está deshabilitada hasta que se apruebe su uso. Esta pantalla sólo muestra el flujo.' }) : null,
      h('div', { class: 'cl-up-campo' }, h('label', { for: idRol, text: 'Rol' }), selRol), filaProf,
      h('div', { class: 'cl-up-campo' }, h('label', { for: idCorreo, text: 'Para confirmar, escribí el correo completo de la cuenta' }), inCorreo),
      h('div', { class: 'cl-up-campo' }, h('label', { class: 'cl-up-check', for: idForzar }, cbForzar, ' Pedir cambio de contraseña en el próximo ingreso (se genera una contraseña temporal nueva)'), h('p', { class: 'muted cl-up-ayuda', text: 'Si no lo marcás, la persona conserva su contraseña actual y la cuenta queda activa.' })), est);
    agregar(m.pie, boton('Cancelar', 'secondary', () => m.cerrar()), okBtn); validar();
    (async () => { let ps = []; try { const d = await leer('cardiolink_usuarios_profesionales_disponibles_v1'); ps = Array.isArray(d.profesionales) ? d.profesionales : []; } catch (e) { ponerEstado(est, e.message, 'error'); }
      selProf.replaceChildren(h('option', { value: '', text: ps.length ? 'Elegí un profesional…' : 'No hay profesionales disponibles' }), ...ps.map((p) => h('option', { value: p.id, text: Core.etiquetaProfesional(p, ps) })));
      const sug = legacy.length ? legacy[0] : null; if (sug) { if (sug.rol === 'medico' || sug.rol === 'secretaria') { selRol.value = sug.rol; f.rol = sug.rol; filaProf.hidden = f.rol !== 'medico'; } if (sug.profesionalId && ps.some((p) => p.id === sug.profesionalId)) { selProf.value = sug.profesionalId; f.prof = sug.profesionalId; } }
      validar(); })();
    async function enviar() {
      if (!habilitada) return;
      if (!sol.id) sol.id = Core.nuevaSolicitudId();
      m.ocupar(true); ponerEstado(est, 'Incorporando…');
      const r = await invocar({ accion: 'incorporar_cuenta', solicitud_id: sol.id, user_id: cuenta.user_id, email_confirmado: f.correo.trim(), rol: f.rol, ...(f.rol === 'medico' ? { professional_id: f.prof } : {}), forzar_cambio: f.forzar });
      m.ocupar(false); validar();
      if (r.ok) { const pw = r.body.password_temporal; r.body.password_temporal = null; cargar({ silencioso: true }); if (S.recargarSinVincular) S.recargarSinVincular(); m.cerrar(true); if (pw) mostrarCredenciales({ titulo: 'Cuenta incorporada', usuario: Core.usuarioCorto(cuenta.email), password: pw, vence: r.body.expira_en }); return; }
      if (r.tipo === 'definitivo' || r.tipo === 'revision') sol.id = null;
      ponerEstado(est, r.mensaje, 'error');
    }
  }

  // ---------------------------------------------------------------- CONTRASEÑA (primer ingreso y "Mi perfil"); la integración con el login es del Bloque 4
  // Cambio de contraseña PROPIO (Mi perfil · todos los roles). Usa admin-users (cambiar_password_propia): el servidor reautentica con la actual, aplica los requisitos
  // reales y cierra las otras sesiones. El primer ingreso obligatorio NO pasa por acá: lo resuelve cardiolink-primer-ingreso-v1.js antes de cargar la aplicación.
  function abrirCambioPassword() {
    const m = abrirModal({ titulo: 'Cambiar contraseña', subtitulo: 'Elegí una contraseña nueva para tu cuenta.', ancho: 480, onCerrar: () => { if (m.ocupado) return false; limpiar(); return true; } });
    const est = zonaEstado(); const ids = { act: uid('act'), nue: uid('nue'), rep: uid('rep') };
    const mk = (id, ac) => h('input', { id, type: 'password', autocomplete: ac, spellcheck: 'false' });
    const inAct = mk(ids.act, 'current-password'); const inNue = mk(ids.nue, 'new-password'); const inRep = mk(ids.rep, 'new-password');
    const ver = h('input', { type: 'checkbox', id: uid('ver') }); const lista = h('ul', { class: 'cl-up-req', 'aria-label': 'Requisitos de la contraseña' }); const coincide = h('p', { class: 'muted cl-up-ayuda', role: 'status', 'aria-live': 'polite' });
    const guardar = boton('Guardar contraseña', 'primary cl-up-primary', () => enviar());
    const limpiar = () => { [inAct, inNue, inRep].forEach((i) => { i.value = ''; }); };
    let usuarioRef = ''; try { usuarioRef = String((usuarioSupabase && usuarioSupabase.email) || '').split('@')[0]; } catch (_e) { /* sin sesión */ }
    function validar() {
      const req = Core.requisitosPassword(inNue.value, { usuario: usuarioRef }); lista.replaceChildren(...req.map((r) => h('li', { class: r.ok ? 'is-ok' : '' }, (r.ok ? '✓ ' : '• ') + r.texto)),
        h('li', { class: 'muted', text: 'El servidor también rechaza contraseñas demasiado comunes.' }));
      const iguales = inNue.value.length > 0 && inNue.value === inRep.value; coincide.textContent = inRep.value ? (iguales ? 'Las contraseñas coinciden.' : 'Las contraseñas no coinciden.') : '';
      guardar.disabled = !(req.every((r) => r.ok) && iguales && inAct.value.length > 0) || m.ocupado;
    }
    [inAct, inNue, inRep].forEach((i) => i.addEventListener('input', validar));
    ver.addEventListener('change', () => { [inAct, inNue, inRep].forEach((i) => { i.type = ver.checked ? 'text' : 'password'; }); });
    const campo = (et, i) => h('div', { class: 'cl-up-campo' }, h('label', { for: i.id, text: et }), i);
    agregar(m.cuerpo, h('p', { class: 'muted cl-up-ayuda', text: 'Tus otras sesiones se cierran por seguridad. Si tenés cambios sin sincronizar, esperá a que terminen de sincronizarse antes de cambiar la contraseña.' }),
      campo('Contraseña actual', inAct), campo('Nueva contraseña', inNue), campo('Confirmar contraseña', inRep), coincide, h('label', { class: 'cl-up-check' }, ver, ' Mostrar contraseñas'), lista, est);
    agregar(m.pie, boton('Cancelar', 'secondary', () => m.cerrar()), guardar); validar();
    const salirYReingresar = async () => { try { await supabaseClient.auth.signOut({ scope: 'local' }); } catch (_e) { /* sesión ya cerrada */ } location.reload(); };
    function resultado(texto, tipo, conReingreso) {
      limpiar(); agregar(m.cuerpo.replaceChildren() || m.cuerpo, h('p', { class: 'cl-up-aviso', text: texto }));
      m.pie.replaceChildren(conReingreso ? boton('Ingresar de nuevo', 'primary cl-up-primary', salirYReingresar) : boton('Cerrar', 'primary cl-up-primary', () => m.cerrar(true)));
    }
    async function enviar() {
      m.ocupar(true); ponerEstado(est, 'Guardando…'); const nueva = inNue.value;
      const r = await invocar({ accion: 'cambiar_password_propia', password_actual: inAct.value, password_nueva: nueva });
      m.ocupar(false); validar();
      if (!r.ok) {
        if (r.status === 401 || /SESION_INVALIDA|SIN_SESION/.test(r.codigo || '')) { resultado('Tu sesión ya no es válida. Ingresá de nuevo.', 'error', true); return; }
        ponerEstado(est, r.mensaje + (r.tipo === 'incierto' ? ' No sabemos si la contraseña cambió: si después no podés ingresar con la nueva, probá con la anterior o pedí un restablecimiento.' : ''), 'error'); return;
      }
      // el servidor confirmó: se verifica que la sesión siga vigente (o se renueva si el servidor lo pide) antes de dar el cambio por completo
      let sesionOk = false;
      try {
        if (r.body.requiere_reingreso === true) { const mail = usuarioSupabase && usuarioSupabase.email; const x = await supabaseClient.auth.signInWithPassword({ email: mail, password: nueva }); sesionOk = !!x && !x.error; }
        else { const u = await supabaseClient.auth.getUser(); sesionOk = !!u && !u.error && !!(u.data && u.data.user); }
      } catch (_e) { sesionOk = false; }
      if (sesionOk) { try { await window.cardiolinkSeguridadLocalV1?.recordarPassword(nueva); } catch (_e) { /* sin sellado en esta sesión */ } }   // sólo la clave derivada, en memoria
      if (sesionOk) resultado('Contraseña actualizada. Tus otras sesiones se cerraron por seguridad.', 'ok', false);
      else resultado('Tu contraseña se cambió, pero tu sesión ya no es válida. Ingresá de nuevo con la contraseña nueva.', 'aviso', true);
    }
    return m;
  }
  function montarBotonPassword() {
    const caja = $('usuarioActivoBox'); if (!caja || $('clupCambiarPass')) return;
    const b = h('button', { type: 'button', id: 'clupCambiarPass', class: 'cl-up-link', hidden: !sesionActiva(), onclick: () => { if (!sesionActiva()) return; abrirCambioPassword(); } }, 'Cambiar contraseña');
    caja.insertAdjacentElement('afterend', b);
  }

  // ---------------------------------------------------------------- LEGADO: sólo lectura, plegado y sin altas (el alta heredada también está neutralizada en su punto de entrada, en app.js)
  const OCULTAR_ASOCIACIONES_LEGADO = true;   // las asociaciones nuevas pasaron el QA real en STAGING (Bloque 4): el panel heredado deja de mostrarse. Para volver a verlo basta poner false; el código y la RPC no se tocan
  function neutralizarLegado() {
    const card = $('cfgUsuariosSistemaV1A'); if (!card) return;
    let det = card.querySelector(':scope > details.cl-up-legado');
    if (!det) {
      det = h('details', { class: 'cl-up-legado' }, h('summary', { text: 'Compatibilidad: configuración heredada de usuarios (sólo lectura)' }),
        h('p', { id: 'legadoUsuariosAvisoV1', class: 'cl-up-aviso', text: 'El alta y la edición de usuarios se hacen en Usuarios y permisos (arriba). Esta lista heredada se conserva sólo como referencia del perfil local y no concede permisos.' }));
      [...card.childNodes].forEach((n) => { if (!(n.classList && n.classList.contains('config-v1a-editor-kind'))) det.append(n); });   // el rótulo "Compatibilidad" de la configuración queda fuera
      card.append(det);
    }
    ['usrNombre', 'usrUsuario', 'usrRol', 'usrProfesionalId', 'usrEspecialidad', 'btnAddUsuarioSistema', 'btnNuevoUsuario3101'].forEach((id) => { const el = $(id); if (el && !el.disabled) { el.disabled = true; el.setAttribute('aria-disabled', 'true'); } });
    card.querySelectorAll('button[onclick*="limpiarUsuariosDuplicados"], .user-edit-row-3101').forEach((b) => { if (!b.disabled) { b.disabled = true; b.setAttribute('aria-disabled', 'true'); } });
    const asoc = $('cfgAsociacionesSecretariaV1');
    if (asoc && !asoc.querySelector('.cl-up-legado-nota')) asoc.prepend(h('p', { class: 'cl-up-aviso cl-up-legado-nota', text: 'Las asociaciones se administran ahora desde el detalle de cada médico o secretaria en Usuarios y permisos. Este panel heredado se ocultará cuando se verifique en STAGING.' }));
    if (asoc) asoc.hidden = OCULTAR_ASOCIACIONES_LEGADO;
  }
  function vigilar() {   // el botón de Mi perfil sigue a la sesión; el legado se mantiene de sólo lectura aunque la pantalla se vuelva a dibujar
    const b = $('clupCambiarPass'); if (b) b.hidden = !sesionActiva();
    try { neutralizarLegado(); } catch (_e) { /* la tarjeta heredada todavía no existe */ }
  }

  // ---------------------------------------------------------------- arranque
  function arrancar() {
    montar(); montarBotonPassword(); vigilar(); setInterval(vigilar, 1500);
    let n = 0; const t = setInterval(() => { montar(); if (S.cargadoUnaVez || ++n > 40) clearInterval(t); }, 1500);
    document.addEventListener('click', (e) => { if (e.target.closest && (e.target.closest('[data-config-v1-section]') || e.target.closest('.nav[data-section="config"]'))) setTimeout(() => { montar(); intentarCargar(); vigilar(); }, 220); });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', arrancar, { once: true }); else arrancar();

  window.CardioLinkUsuariosV1 = Object.freeze({
    recargar: () => cargar(), abrirCambioPassword,
    habilitarIncorporacion: (v) => { S.incorporar = v !== false; },     // deshabilitada por defecto: se activa sólo para QA con cuentas sintéticas, tras aprobación
    abrirNuevoUsuario, abrirSinVincular,
    _estado: () => ({ cuentas: S.cuentas.length, filtro: S.filtro, texto: S.texto, cargando: S.cargando, incorporar: S.incorporar })   // sólo para pruebas: sin datos sensibles
  });
})();
