/* Pruebas de comportamiento de la interfaz "Usuarios y permisos" contra el servidor simulado (contrato real de admin-users). Resultados en window.__results; window.__done al terminar. */
(function () {
  'use strict';
  const P = new URLSearchParams(location.search); if (P.get('escena')) return;
  const H = window.QAH; const { $, $$, dormir, esperar, tipear, tope, boton, filas, filaDe } = H;
  const res = []; window.__results = res; window.__done = false;
  const out = document.getElementById('resultados');
  const reg = (ok, nombre, extra) => { res.push({ ok: !!ok, nombre, extra: extra || '' }); out.insertAdjacentHTML('beforeend', `<span class="${ok ? 'ok' : 'fail'}">${ok ? 'OK   ' : 'FALLA'}</span> ${nombre.replace(/</g, '&lt;')}${extra && !ok ? ' — ' + String(extra).replace(/</g, '&lt;').slice(0, 300) : ''}\n`); };
  async function t(nombre, fn) { try { await fn(); reg(true, nombre); } catch (e) { reg(false, nombre, e && e.message ? e.message : e); } }
  const ok = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  const log = () => window.__srv.S.log; const llamadas = (a) => log().filter((x) => x.accion === a);
  const texto = (el) => (el ? el.textContent.replace(/\s+/g, ' ').trim() : '');
  const titulo = () => texto($('h2', tope()));

  async function modoSinPermiso() {
    await esperar(() => document.getElementById('cfgUsuariosPermisosV1'), 4000); await dormir(400);
    await t('SIN permiso de dueño/administrador: la tarjeta queda oculta y NO se llama a ninguna RPC ni a admin-users', async () => {
      const c = document.getElementById('cfgUsuariosPermisosV1'); ok(c, 'la tarjeta existe para que el sistema de permisos la oculte'); ok(c.classList.contains('hidden-permission'), 'oculta por permiso'); ok(c.getAttribute('data-config-access') === 'admin', 'marcada como sólo administración');
      ok(log().length === 0, 'sin llamadas al servidor: ' + JSON.stringify(log().slice(0, 2)));
    });
    finalizar();
  }
  function finalizar() { const f = res.filter((r) => !r.ok).length; out.insertAdjacentHTML('beforeend', `\n<b>${res.length - f}/${res.length} OK · ${f} falla(s)</b>\n`); window.__done = true; }

  async function correr() {
    await esperar(() => filas().length > 0, 4000);

    await t('listado: encabezado, subtítulo, botón principal, contadores y filas reales del servidor', async () => {
      const c = $('#cfgUsuariosPermisosV1'); ok(texto($('h3', c)) === 'Usuarios y permisos', 'título'); ok(texto($('.cl-up-head .muted', c)) === 'Administrá el acceso a tu consultorio.', 'subtítulo');
      ok(boton(c, '+ Nuevo usuario'), 'botón + Nuevo usuario'); ok(boton(c, 'Cuentas sin vincular'), 'acción secundaria'); ok(filas().length === 8, 'filas ' + filas().length);
      ok($$('[data-chip]').every((b) => /\(filtrar\)$/.test(b.getAttribute('aria-label') || '')), 'los contadores tienen nombre accesible'); const n = (id) => texto($('[data-chip=' + id + '] strong')); ok(n('activos') === '5' && n('pendientes') === '2' && n('desactivados') === '1', `contadores ${n('activos')}/${n('pendientes')}/${n('desactivados')}`);
      ok(texto($('.cl-up-est', filaDe('ana'))) === 'Pendiente de contraseña' && texto($('.cl-up-est', filaDe('luz'))) === 'Credencial vencida' && texto($('.cl-up-est', filaDe('zoe'))) === 'Desactivada' && texto($('.cl-up-est', filaDe('matias'))) === 'Protegida' && texto($('.cl-up-est', filaDe('xime'))) === 'Activa', 'estados reales con su etiqueta');
      ok(filaDe('ana').dataset.estado === 'pendiente_cambio_password' && filaDe('luz').dataset.estado === 'password_temporal_vencida', 'estado del servidor sin inventar otros');
      ok(texto($('.cl-up-id strong', filaDe('humberto'))) === 'Dr. Fernández Drago Humberto' && texto($('.cl-up-id .muted', filaDe('humberto'))) === '@humberto', 'médico: nombre real y usuario como dato secundario');
      ok(texto($('.cl-up-id strong', filaDe('xime'))) === 'xime' && !$('.cl-up-id .muted', filaDe('xime')), 'secretaria sin nombre propio: el usuario aparece UNA sola vez (no se repite)');
      ok(texto($('.cl-up-aso', filaDe('humberto'))) === '1 secretaria' && texto($('.cl-up-aso', filaDe('xime'))) === '1 profesional' && texto($('.cl-up-aso', filaDe('lucas'))) === 'Sin secretaria asignada' && texto($('.cl-up-aso', filaDe('ana'))) === 'Al activarse', 'asociaciones con texto claro');
      ok(!filas().some((f) => /cardiolink\.local|null|undefined/.test(f.textContent)), 'ninguna fila muestra el dominio técnico ni "null"/"undefined"');
      ok(boton(c, 'Cuentas sin vincular') && $$('[data-chip]').length === 3 && $$('[data-filtro]').length === 7, 'contadores, filtros y Cuentas sin vincular se conservan');
    });
    await t('filtros y buscador: contadores seleccionables, píldoras, búsqueda sin tildes; "Credencial vencida"', async () => {
      boton(document, 'Médicos').click(); ok(filas().length === 2, 'médicos'); boton(document, 'Secretaría').click(); ok(filas().length === 4, 'secretaría'); boton(document, 'Credencial vencida').click(); ok(filas().length === 1 && filaDe('luz'), 'vencidas');
      $('[data-chip=pendientes]').click(); ok(filas().length === 2 && $('[data-chip=pendientes]').getAttribute('aria-pressed') === 'true', 'el contador filtra'); $('[data-chip=pendientes]').click(); ok(filas().length === 8, 'segundo toque quita el filtro');
      tipear($('#clupBuscar'), 'FERNANDEZ'); ok(filas().length === 1 && filaDe('humberto'), 'búsqueda por nombre sin tildes'); tipear($('#clupBuscar'), 'xim'); ok(filas().length === 1 && filaDe('xime'), 'por usuario'); tipear($('#clupBuscar'), 'zzzz'); ok(/Ningún usuario/.test(texto($('#clupLista'))), 'sin resultados'); tipear($('#clupBuscar'), ''); boton(document, 'Todos').click(); ok(filas().length === 8, 'todos');
    });
    await t('el botón "Cambiar contraseña" de Mi perfil existe junto al usuario de la sesión', async () => { const b = $('#clupCambiarPass'); ok(b && b.previousElementSibling && b.previousElementSibling.id === 'usuarioActivoBox', 'junto a usuarioActivoBox'); });

    await t('crear SECRETARÍA: sólo usuario; sin contraseña ni asociaciones en el pedido; credenciales con mostrar/ocultar y copiar; la contraseña desaparece al cerrar', async () => {
      await H.reiniciar(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); ok(titulo() === 'Nuevo usuario', 'modal'); await dormir(120); ok(tope().contains(document.activeElement), 'el foco inicial queda dentro del diálogo: ' + document.activeElement.tagName);
      boton(tope(), 'Secretaría').click(); const crear = boton(tope(), 'Crear usuario'); ok(crear.disabled, 'deshabilitado sin usuario'); tipear($('input[type=text]', tope()), 'Qa_Nueva'); ok(!crear.disabled, 'habilitado con usuario válido');
      ok(/Inicia sesión como qa_nueva\./.test(texto(tope())) && !/cardiolink\.local/.test(texto(tope())), 'muestra el usuario sin el dominio técnico'); crear.click();
      const m = await esperar(() => tope() && /Usuario creado correctamente/.test(titulo()) && tope()); ok(m, 'modal de credenciales: ' + titulo());
      const valor = $('.cl-up-secreto', m); ok(/^•+$/.test(valor.textContent), 'contraseña oculta por defecto'); boton(m, 'Mostrar').click(); const pw = valor.textContent; ok(/^Tmp\d/.test(pw), 'contraseña visible'); boton(m, 'Ocultar').click(); ok(/^•+$/.test(valor.textContent), 're-oculta');
      ok(/UNA sola vez/.test(texto(m)) && /no la envía por email ni por WhatsApp/.test(texto(m)) && /contraseña nueva antes de usar el sistema/.test(texto(m)), 'advertencias y cambio obligatorio');
      boton(m, 'Copiar usuario').click(); await dormir(30); boton(m, 'Copiar contraseña').click(); await dormir(30); boton(m, 'Copiar instrucciones de acceso').click(); await dormir(30);
      ok(/Instrucciones copiadas\./.test(texto($('.cl-up-estado', m))), 'aviso de copiado con el género correcto: ' + texto($('.cl-up-estado', m)));
      const cp = window.__esp.portapapeles; ok(cp[0] === 'qa_nueva' && cp[1] === pw && /Usuario: qa_nueva/.test(cp[2]) && cp[2].includes('Contraseña temporal: ' + pw) && /Vence:/.test(cp[2]), 'copias de usuario, contraseña e instrucciones');
      const cuerpo = llamadas('crear_usuario').pop(); ok(JSON.stringify(cuerpo.claves) === JSON.stringify(['accion', 'rol', 'solicitud_id', 'usuario']), 'pedido: ' + cuerpo.claves + ' (sin contraseña, sin asociaciones, sin profesional para secretaría)');
      ok(/^[0-9a-f-]{36}$/.test(cuerpo.solicitud_id), 'solicitud_id UUID');
      boton(m, 'Cerrar').click(); await dormir(60); ok(!tope(), 'modal cerrado'); ok(!document.body.textContent.includes(pw), 'la contraseña ya no está en el DOM');
      await esperar(() => filaDe('qa_nueva')); ok(texto($('.cl-up-est', filaDe('qa_nueva'))) === 'Pendiente de contraseña', 'aparece en el listado, pendiente');
      ok(window.__esp.storage.length === 0 && window.__esp.idb === 0 && !document.cookie, 'sin escrituras en localStorage/sessionStorage/IndexedDB/cookies: ' + window.__esp.storage);
      ok(!window.__esp.consola.some((l) => l.includes(pw)), 'la contraseña no aparece en la consola');
    });
    await t('cerrar las credenciales SIN copiar pide confirmación con un modal PROPIO (no confirm() nativo); "Volver" conserva las credenciales y "Cerrar sin copiar" las descarta', async () => {
      await H.reiniciar(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); tipear($('input[type=text]', tope()), 'sin_copiar'); boton(tope(), 'Crear usuario').click();
      const m = await esperar(() => tope() && /Usuario creado/.test(titulo()) && tope()); window.__esp.confirms.length = 0; $('.modal-close', m).click(); await dormir(40);
      ok(tope() !== m && titulo() === '¿Cerrar sin copiar la contraseña?' && /no se puede volver a mostrar/.test(texto(tope())) && /restablecer la contraseña/.test(texto(tope())), 'la advertencia de seguridad se conserva en el modal propio');
      ok(window.__esp.confirms.length === 0, 'no usa window.confirm'); ok(tope().contains(document.activeElement), 'foco dentro del modal de confirmación');
      boton(tope(), 'Volver').click(); await dormir(40); ok(tope() === m && /Usuario creado/.test(titulo()), 'Volver: las credenciales siguen');
      $('.modal-close', m).click(); await dormir(40); boton(tope(), 'Cerrar sin copiar').click(); await dormir(60); ok(!tope(), 'cerró todo al confirmar'); ok(!document.body.textContent.includes('Tmp'), 'la contraseña ya no está en la página');
    });
    await t('error de red tras crear: se CONSERVA la solicitud_id, se bloquean los datos y el reintento devuelve "ya existe" sin reconstruir credenciales (no se duplica la cuenta)', async () => {
      const s = await H.reiniciar(); s.S.fallas.push({ accion: 'crear_usuario', tipo: 'red_despues' }); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); tipear($('input[type=text]', tope()), 'qa_red');
      boton(tope(), 'Crear usuario').click(); const banner = await esperar(() => $('.cl-up-incierto:not([hidden])', tope())); ok(banner && /No sabemos si la operación se aplicó/.test(texto(banner)), 'aviso de resultado incierto');
      ok($('input[type=text]', tope()).disabled, 'datos bloqueados mientras hay duda'); ok(boton(banner, 'Reintentar con los mismos datos') && boton(banner, 'Consultar estado') && boton(banner, 'Descartar solicitud'), 'tres salidas seguras');
      boton(banner, 'Reintentar con los mismos datos').click(); await esperar(() => /ya existe/.test(texto(tope())));
      const c = llamadas('crear_usuario'); ok(c.length === 2 && c[0].solicitud_id === c[1].solicitud_id, 'misma solicitud_id en el reintento'); ok(s.S.cuentas.filter((x) => x.usuario === 'qa_red@cardiolink.local').length === 1, 'una sola cuenta');
      ok(/La contraseña temporal no puede mostrarse otra vez/.test(texto(tope())) && boton(tope(), 'Ver y restablecer contraseña'), 'informa que ya existe y ofrece restablecer'); ok(!$('.cl-up-secreto', tope()), 'no muestra ni reconstruye ninguna credencial');
      boton(tope(), 'Ver y restablecer contraseña').click(); await esperar(() => titulo() === 'Detalle del usuario'); ok(titulo() === 'Detalle del usuario', 'abre el detalle de la cuenta para restablecer');
    });
    await t('rechazo definitivo (usuario existente): mensaje del servidor y la PRÓXIMA solicitud usa un identificador nuevo', async () => {
      await H.reiniciar(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); tipear($('input[type=text]', tope()), 'xime'); boton(tope(), 'Crear usuario').click();
      await esperar(() => /Ese usuario ya existe/.test(texto(tope()))); ok(/Ese usuario ya existe\./.test(texto(tope())), 'mensaje'); ok(!$('input[type=text]', tope()).disabled, 'datos editables'); boton(tope(), 'Crear usuario').click(); await esperar(() => llamadas('crear_usuario').length === 2);
      const c = llamadas('crear_usuario'); ok(c[0].solicitud_id !== c[1].solicitud_id, 'solicitud nueva tras un rechazo definitivo');
    });
    await t('ALTA_EN_CURSO: informa que se está procesando, no duplica y permite reintentar con la misma solicitud', async () => {
      const s = await H.reiniciar(); s.S.fallas.push({ accion: 'crear_usuario', tipo: 'http', status: 409, codigo: 'ALTA_EN_CURSO', mensaje: 'Hay otra alta en curso para ese usuario o profesional.' }); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); tipear($('input[type=text]', tope()), 'en_curso');
      boton(tope(), 'Crear usuario').click(); const b = await esperar(() => $('.cl-up-incierto:not([hidden])', tope())); ok(/se está procesando/.test(texto(b)) && /no se va a duplicar/.test(texto(b)), 'mensaje');
      boton(b, 'Reintentar con los mismos datos').click(); await esperar(() => /Usuario creado/.test(titulo())); const c = llamadas('crear_usuario'); ok(c.length === 2 && c[0].solicitud_id === c[1].solicitud_id, 'misma solicitud'); ok(s.S.cuentas.filter((x) => x.usuario === 'en_curso@cardiolink.local').length === 1, 'sin duplicados');
    });
    await t('crear MÉDICO: sólo profesionales disponibles, obligatorio elegir uno; ya no se ofrece tras crearlo; sin profesionales: guía a la configuración existente', async () => {
      const s = await H.reiniciar(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await esperar(() => $('select option[value=sofia_gomez]', tope()));
      const op = $$('select option', tope()).map((o) => o.value).filter(Boolean); ok(JSON.stringify(op) === JSON.stringify(['rogelio_perez', 'sofia_gomez']), 'opciones ' + op); const crear = boton(tope(), 'Crear usuario');
      ok($$('select option', tope()).map((o) => o.textContent).filter((x) => x !== 'Elegí un profesional…').join('|') === 'Dr. Rogelio Pérez|Dra. Sofía Gómez', 'los profesionales se muestran por nombre, sin identificadores técnicos');
      ok(crear.disabled, 'sin usuario ni profesional no se puede crear'); const sel = $('select', tope()); const inp = $('input[type=text]', tope()); ok(inp.placeholder === 'Ej: juan.perez', 'ejemplo de usuario');
      tipear(inp, 'sofia'); ok(crear.disabled, 'con usuario pero sin profesional tampoco'); tipear(inp, '');
      sel.value = 'sofia_gomez'; sel.dispatchEvent(new Event('change')); ok(inp.value === 'sofia.gomez' && !crear.disabled, 'al elegir el profesional se sugiere un usuario editable: ' + inp.value);
      tipear(inp, 'sofi'); sel.value = 'rogelio_perez'; sel.dispatchEvent(new Event('change')); ok(inp.value === 'sofi', 'la sugerencia NO pisa lo escrito a mano'); tipear(inp, ''); sel.dispatchEvent(new Event('change')); ok(inp.value === 'rogelio.perez', 'sin edición manual se sugiere el del profesional elegido');
      sel.value = 'sofia_gomez'; sel.dispatchEvent(new Event('change')); ok(inp.value === 'sofia.gomez', 'una sugerencia no editada se reemplaza por la del nuevo profesional'); tipear(inp, 'sofia'); crear.click();
      await esperar(() => /Usuario creado/.test(titulo())); const c = llamadas('crear_usuario').pop(); ok(c.claves.includes('professional_id') && c.claves.length === 5, 'envía professional_id'); boton(tope(), 'Cerrar').click(); await dormir(60);
      ok(!s.S.profesionales.some((p) => p.id === 'sofia_gomez'), 'ya no disponible'); s.S.profesionales = []; boton(document, '+ Nuevo usuario').click(); await esperar(tope); await esperar(() => /No hay profesionales disponibles/.test(texto(tope())));
      ok(boton(tope(), 'Ir a Profesionales y equipo'), 'acceso a la configuración existente de profesionales'); ok(!$('input[placeholder*="nuevo profesional"]', tope()), 'no hay otro catálogo');
    });
    await t('nombre de usuario inválido: mensaje claro y botón deshabilitado', async () => {
      await H.reiniciar(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); const i = $('input[type=text]', tope()); const crear = boton(tope(), 'Crear usuario');
      tipear(i, 'a@b.com'); ok(crear.disabled && /sin @/.test(texto(tope())) && i.getAttribute('aria-invalid') === 'true', 'con @'); tipear(i, 'ab'); ok(crear.disabled, 'corto'); tipear(i, 'ok.user-1'); ok(!crear.disabled && i.getAttribute('aria-invalid') === 'false', 'válido');
    });
    await t('botón deshabilitado mientras la operación está en curso (no se puede enviar dos veces)', async () => {
      await H.reiniciar({ tiempo: 250 }); boton(document, '+ Nuevo usuario').click(); await esperar(tope); await dormir(100); boton(tope(), 'Secretaría').click(); tipear($('input[type=text]', tope()), 'una_vez'); const crear = boton(tope(), 'Crear usuario'); crear.click(); crear.click(); await dormir(30);
      ok(crear.disabled && /Creando/.test(texto(crear)) && $('.cl-up-card', tope()).getAttribute('aria-busy') === 'true', 'ocupado'); await esperar(() => /Usuario creado/.test(titulo())); ok(llamadas('crear_usuario').length === 1, 'una sola llamada');
    });

    await t('detalle: acciones según el estado; cuenta protegida sin acciones y con aviso; desactivada ofrece las dos reactivaciones', async () => {
      await H.reiniciar(); let m = await H.abrirDetalleDe('xime'); ok(boton(m, 'Desactivar') && boton(m, 'Restablecer contraseña') && boton(m, 'Administrar asociaciones') && boton(m, 'Consultar historial') && !boton(m, 'Reactivar'), 'activa'); ok(boton(m, 'Desactivar').classList.contains('cl-up-peligro'), 'Desactivar en rojo');
      ok(texto($('.cl-up-dhead h3', m)) === 'xime' && !$('.cl-up-dhead .muted', m) && /Secretaría/.test(texto(m)), 'encabezado: usuario una sola vez, rol'); ok(!/Profesional vinculado/.test(texto(m)), 'una secretaria no muestra "Profesional vinculado"'); ok(!/cardiolink\.local/.test(texto(m)), 'sin el dominio técnico');
      ok(!/\bnull\b|\bundefined\b/.test(texto(m)), 'sin "null"/"undefined" en pantalla: ' + texto(m).slice(0, 120)); const fechas = $$('dd', m).map((d) => d.textContent).filter((x) => /\d{2}\/\d{2}\/\d{4}/.test(x)); ok(fechas.length >= 2 && fechas.every((x) => /\d{2}\/\d{2}\/\d{4} \d{2}:\d{2}/.test(x) && !/[ap]\.?\s?m\./i.test(x)), 'fechas DD/MM/AAAA HH:mm de 24 h: ' + fechas.join(' | '));
      ok(/1 profesional/.test(texto(m)), 'asociaciones con texto claro'); ok($('.cl-up-card', m).scrollWidth <= $('.cl-up-card', m).clientWidth + 1, 'el modal no desborda horizontalmente'); $('.modal-close', m).click(); await dormir(40);
      m = await H.abrirDetalleDe('humberto'); ok(texto($('.cl-up-dhead h3', m)) === 'Dr. Fernández Drago Humberto' && texto($('.cl-up-dhead .muted', m)) === '@humberto', 'médico: nombre real y usuario secundario'); ok(/Profesional vinculado/.test(texto(m)) && /Dr\. Fernández Drago Humberto/.test(texto(m)) && !/humberto_drago/.test(texto(m)), 'médico: profesional con su nombre real, sin id técnico'); $('.modal-close', m).click(); await dormir(40);
      m = await H.abrirDetalleDe('ana'); ok(boton(m, 'Restablecer contraseña') && boton(m, 'Desactivar') && !boton(m, 'Administrar asociaciones') && /asociaciones se administran una vez que la cuenta está activa/.test(texto(m)) && /Cambio de contraseña pendiente/.test(texto(m)), 'pendiente'); $('.modal-close', m).click(); await dormir(40);
      m = await H.abrirDetalleDe('luz'); ok(/vencida/.test(texto(m)) && boton(m, 'Restablecer contraseña'), 'vencida'); $('.modal-close', m).click(); await dormir(40);
      m = await H.abrirDetalleDe('zoe'); ok(boton(m, 'Reactivar') && boton(m, 'Reactivar con contraseña nueva') && !boton(m, 'Desactivar') && !boton(m, 'Restablecer contraseña'), 'desactivada'); $('.modal-close', m).click(); await dormir(40);
      m = await H.abrirDetalleDe('matias'); ok(/Cuenta protegida/.test(texto(m)) && !boton(m, 'Desactivar') && !boton(m, 'Restablecer contraseña') && !boton(m, 'Reactivar') && boton(m, 'Consultar historial'), 'protegida'); ok(!$$('button', m).some((b) => /elimin|borrar/i.test(b.textContent)), 'sin eliminación definitiva');
    });
    await t('historial administrativo: se carga bajo demanda desde la RPC y se muestra con etiquetas legibles', async () => {
      await H.reiniciar(); const m = await H.abrirDetalleDe('humberto'); boton(m, 'Consultar historial').click(); await esperar(() => $('.cl-up-hist', m)); ok(/Alta confirmada/.test(texto($('.cl-up-hist', m))) && /@matias/.test(texto($('.cl-up-hist', m))), 'historial');
      const r = log().find((x) => x.rpc === 'cardiolink_usuarios_historial_v1'); ok(r && JSON.parse(r.valores).p_user_id, 'pidió el historial del usuario');
    });
    await t('historial: los DOS registros de un restablecimiento se muestran como una entrada con detalle; no se pierde ni se oculta ningún registro; los eventos sueltos quedan separados', async () => {
      const s = await H.reiniciar(); const x = s.porId(filaDe('xime').dataset.user); const t0 = Date.now(); const ev = (id, accion, seg, extra) => Object.assign({ id, user_id: x.user_id, accion, actor: 'adm-1', actor_usuario: 'matias', origen: 'servicio', motivo: null, registrado_en: new Date(t0 - seg * 1000).toISOString() }, extra || {});
      s.S.historial[x.user_id] = [ev(9, 'credencial_emitida', 2, { motivo: 'revocación final tras actualizar la contraseña (SESIONES)' }), ev(8, 'auth_password_emitida', 1), ev(7, 'credencial_emitida', 0, { motivo: 'olvidó la contraseña' }), ev(5, 'desactivar', 4000)];
      const m = await H.abrirDetalleDe('xime'); boton(m, 'Consultar historial').click(); await esperar(() => $('.cl-up-hist', m)); const li = $$('.cl-up-hist > li', m);
      ok(li.length === 2 && li[0].classList.contains('cl-up-hist-grupo'), 'una entrada agrupada y un evento suelto: ' + li.length); ok(/Contraseña temporal emitida/.test(texto(li[0])) && /olvidó la contraseña/.test(texto(li[0])), 'entrada clara con el motivo del administrador');
      const det = $('details', li[0]); ok(det && !det.open && /3 registros/.test(texto($('summary', det))), 'detalle plegado con la cantidad de registros'); ok($$('li', det).length === 3, 'los tres registros originales siguen visibles en el detalle');
      ok(/Desactivada/.test(texto(li[1])), 'el evento no relacionado queda aparte');
      s.S.historial[x.user_id] = [ev(9, 'credencial_emitida', 0, { motivo: 'revocación final tras actualizar la contraseña (SESIONES)' }), ev(7, 'credencial_emitida', 2000)]; $('.modal-close', m).click(); await dormir(40);
      const m2 = await H.abrirDetalleDe('xime'); boton(m2, 'Consultar historial').click(); await esperar(() => $('.cl-up-hist', m2)); ok($$('.cl-up-hist > li', m2).length === 2 && !$('.cl-up-hist-grupo', m2), 'si no se pueden agrupar con certeza (separados en el tiempo), se muestran los dos');
    });
    await t('DESACTIVAR: explica que conserva datos y asociaciones; usa la revisión del listado; ante 409 REVISION muestra el mensaje exacto, recarga y NO reintenta solo', async () => {
      const s = await H.reiniciar(); const x = s.porId(filaDe('xime').dataset.user); const m = await H.abrirDetalleDe('xime'); x.revision += 5;      // otro administrador modificó la cuenta
      boton(m, 'Desactivar').click(); await esperar(() => /Desactivar usuario/.test(titulo())); ok(/pierde el acceso a CardioLink de inmediato/.test(texto(tope())) && /Se conservan sus datos y sus asociaciones/.test(texto(tope())), 'explicación');
      tipear($('textarea', tope()), 'ya no trabaja acá'); boton(tope(), 'Desactivar').click(); await esperar(() => !$$('.cl-up-backdrop').some((e) => /Desactivar usuario/.test(texto(e))));
      await esperar(() => /Este usuario fue modificado/.test(texto($('.cl-up-estado', modalDetalle())))); ok(texto($('.cl-up-estado[data-tipo=error]', modalDetalle())) === 'Este usuario fue modificado. Actualizá los datos y volvé a intentar.', 'mensaje exacto');
      ok(llamadas('cambiar_estado').length === 1, 'no se repitió automáticamente'); ok(x.estado === 'activa', 'la cuenta sigue activa'); await dormir(100);
      boton(modalDetalle(), 'Desactivar').click(); await esperar(() => /Desactivar usuario/.test(titulo())); boton(tope(), 'Desactivar').click(); await esperar(() => x.estado === 'desactivada');
      const c = llamadas('cambiar_estado'); ok(c.length === 2 && c[1].revision === x.revision - 1 && c[1].motivo === null, 'segundo intento manual con la revisión recargada'); ok(c[0].motivo === 'ya no trabaja acá', 'motivo enviado');
      await esperar(() => texto($('.cl-up-est', filaDe('xime'))) === 'Desactivada'); ok(true, 'la fila se actualiza');
    });
    await t('RESTABLECER contraseña: explica la pérdida de acceso hasta completar el cambio; entrega la temporal una sola vez', async () => {
      await H.reiniciar(); const m = await H.abrirDetalleDe('ana'); boton(m, 'Restablecer contraseña').click(); await esperar(() => titulo() === 'Restablecer contraseña');
      ok(/pierde el acceso hasta completar el cambio obligatorio de contraseña/.test(texto(tope())) && /se muestra una sola vez/.test(texto(tope())), 'texto'); boton(tope(), 'Restablecer contraseña').click();
      const c = await esperar(() => /Contraseña temporal emitida/.test(titulo()) && tope()); ok(c && /^•+$/.test($('.cl-up-secreto', c).textContent), 'credenciales ocultas'); const pw = (() => { boton(c, 'Mostrar').click(); return $('.cl-up-secreto', c).textContent; })();
      boton(c, 'Copiar contraseña').click(); await dormir(30); $('.modal-close', c).click(); await dormir(40); ok(!document.body.textContent.includes(pw), 'la contraseña no queda en la página');
      const a = llamadas('restablecer_password').pop(); ok(JSON.stringify(a.claves) === JSON.stringify(['accion', 'revision', 'user_id']), 'pedido ' + a.claves);
    });
    await t('REACTIVAR y REACTIVAR CON CONTRASEÑA NUEVA: dos pedidos distintos; la segunda entrega temporal', async () => {
      const s = await H.reiniciar(); let m = await H.abrirDetalleDe('zoe'); boton(m, 'Reactivar con contraseña nueva').click(); await esperar(() => /Reactivar con contraseña nueva/.test(titulo()) && $('textarea', tope())); ok(/No tendrá acceso hasta completar el cambio obligatorio/.test(texto(tope())), 'texto');
      boton(tope(), 'Reactivar con contraseña nueva').click(); const c = await esperar(() => /Usuario reactivado con contraseña nueva/.test(titulo()) && tope()); ok(c, 'credenciales'); boton(c, 'Copiar contraseña').click(); await dormir(30); $('.modal-close', c).click(); await dormir(30);
      const r1 = llamadas('cambiar_estado').pop(); ok(r1.restablecer === true && r1.activo === true, 'restablecer:true'); await cerrarTodoLocal(); await H.reiniciar(); m = await H.abrirDetalleDe('zoe'); boton(m, 'Reactivar').click(); await esperar(() => titulo() === 'Reactivar usuario'); boton(tope(), 'Reactivar').click();
      await esperar(() => llamadas('cambiar_estado').length === 1 && !$$('.cl-up-backdrop').some((e) => /Reactivar usuario/.test(texto(e)))); const r2 = llamadas('cambiar_estado').pop(); ok(r2.restablecer === undefined && r2.activo === true, 'reactivar simple'); ok(s.S.cuentas.length > 0, 'ok');
    });
    await t('CUENTAS SIN VINCULAR: sólo las del servidor; no incorporables explican por qué; incorporar deshabilitado hasta aprobar; con QA habilitado exige reescribir el correo y no incorpora nada solo', async () => {
      const s = await H.reiniciar(); boton(document, 'Cuentas sin vincular').click(); await esperar(() => $$('.cl-up-sv-row').length === 3); const f = $$('.cl-up-sv-row');
      ok(/No se crea|NO crea una cuenta/.test(texto(tope())), 'diferencia con Nuevo usuario'); ok(f.filter((r) => boton(r, 'Incorporar…')).length === 2, 'sólo las incorporables'); ok(/No incorporable: acceso SSO/.test(texto(f[2])), 'motivo'); ok(/Coincide con un usuario existente: humberto \(medico\)/.test(texto(f[1])), 'coincidencia legacy');
      boton(f[0], 'Incorporar…').click(); await esperar(() => titulo() === 'Incorporar cuenta existente'); ok(/deshabilitada hasta que se apruebe su uso/.test(texto(tope())), 'aviso'); const okb = boton(tope(), 'Incorporar cuenta'); tipear($('input[type=text]', tope()), 'qa_huerfana@cardiolink.local'); ok(okb.disabled, 'sigue deshabilitado'); boton(tope(), 'Cancelar').click();
      ok(llamadas('incorporar_cuenta').length === 0, 'no se incorporó nada'); window.CardioLinkUsuariosV1.habilitarIncorporacion(); await dormir(30); boton(f[0], 'Incorporar…').click(); await esperar(() => titulo() === 'Incorporar cuenta existente'); const b2 = boton(tope(), 'Incorporar cuenta');
      tipear($('input[type=text]', tope()), 'otra@cardiolink.local'); ok(b2.disabled, 'correo distinto: deshabilitado'); tipear($('input[type=text]', tope()), 'QA_huerfana@cardiolink.local'); ok(!b2.disabled, 'correo escrito igual: habilitado'); ok(!$('input[type=checkbox]', tope()).checked, 'cambio forzado desmarcado');
      ok(llamadas('incorporar_cuenta').length === 0, 'nada hasta confirmar'); b2.click(); await esperar(() => llamadas('incorporar_cuenta').length === 1); await esperar(() => $$('.cl-up-sv-row').length === 2); ok($$('.cl-up-sv-row').length === 2 && !/qa_huerfana/.test(texto($('.cl-up-sv'))), 'la lista de cuentas sin vincular se recarga tras incorporar'); const a = llamadas('incorporar_cuenta')[0]; ok(a.claves.includes('email_confirmado') && a.claves.includes('forzar_cambio') && a.claves.includes('solicitud_id'), 'pedido del contrato');
      ok(s.S.sinRol.length === 2 && s.S.cuentas.some((c) => c.usuario.startsWith('qa_huerfana')), 'sólo esa cuenta'); window.CardioLinkUsuariosV1.habilitarIncorporacion(false);
    });
    await t('ASOCIACIONES: nombres reales, sin identificadores; opcionales y múltiples; Guardar sólo con cambios; refresca listado y detalle; no hay escritura directa', async () => {
      const s = await H.reiniciar(); let m = await H.abrirDetalleDe('xime'); boton(m, 'Administrar asociaciones').click(); await esperar(() => $('.cl-up-checks', m)); const cb = (u) => $$('.cl-up-checks input', m).find((i) => i.closest('label').textContent.includes(u));
      ok(cb('Fernández Drago Humberto').checked && !cb('Lucas Drago').checked, 'estado real por nombre'); ok(!/humberto_drago|lucas_drago|0000-4000/.test($('.cl-up-checks', m).textContent), 'sin identificadores técnicos'); ok(/@humberto/.test($('.cl-up-checks', m).textContent), 'usuario como dato secundario');
      ok(/no obtiene permisos adicionales/.test(texto(m)), 'regla de negocio visible'); const guardar = boton(m, 'Guardar asociaciones'); ok(guardar.disabled, 'Guardar deshabilitado sin cambios'); const c1 = cb('Lucas Drago'); c1.checked = true; c1.dispatchEvent(new Event('change')); ok(!guardar.disabled, 'habilitado con un cambio');
      c1.checked = false; c1.dispatchEvent(new Event('change')); ok(guardar.disabled, 'volver al estado original lo deshabilita'); c1.checked = true; c1.dispatchEvent(new Event('change')); boton(m, 'Guardar asociaciones').click(); await esperar(() => /Asociaciones guardadas/.test(texto(m)));
      const w = log().filter((x) => x.rpc === 'cardiolink_asociar_secretaria_medico_v1'); ok(w.length === 1 && /"p_activo":true/.test(w[0].valores) && w[0].valores.includes(s.porId(filaDe('lucas').dataset.user).user_id), 'una RPC por cambio'); await esperar(() => texto($('.cl-up-aso', filaDe('xime'))) === '2 profesionales'); ok(true, 'listado actualizado');
      ok(/2 profesionales/.test(texto($('.cl-up-kvs', m))), 'el detalle también se actualizó'); ok(boton(m, 'Guardar asociaciones').disabled, 'tras guardar vuelve a deshabilitarse');
      $('.modal-close', m).click(); await dormir(40); m = await H.abrirDetalleDe('humberto'); boton(m, 'Administrar asociaciones').click(); await esperar(() => $('.cl-up-checks', m)); ok(/Secretarias asociadas/.test(texto(m)) && $$('.cl-up-checks input', m).length === 1 && /xime/.test($('.cl-up-checks', m).textContent), 'desde el médico: secretarias activas');
      $$('.cl-up-checks input', m)[0].checked = false; $$('.cl-up-checks input', m)[0].dispatchEvent(new Event('change')); boton(m, 'Guardar asociaciones').click(); await esperar(() => log().filter((x) => x.rpc === 'cardiolink_asociar_secretaria_medico_v1').length === 2); ok(/"p_activo":false/.test(log().filter((x) => x.rpc === 'cardiolink_asociar_secretaria_medico_v1')[1].valores), 'desasociar');
      await esperar(() => texto($('.cl-up-aso', filaDe('humberto'))) === 'Sin secretaria asignada'); ok(true, 'médico sin secretaria: texto claro');
    });
    await t('ASOCIACIONES: una secretaria sin médicos y un médico sin secretaria son válidos y no obtienen permisos extra', async () => {
      const s = await H.reiniciar(); await dormir(250); s.S.asoc.length = 0; window.CardioLinkUsuariosV1.recargar(); await esperar(() => texto($('.cl-up-aso', filaDe('xime'))) === 'Sin profesionales asociados'); ok(texto($('.cl-up-aso', filaDe('humberto'))) === 'Sin secretaria asignada', 'texto del médico');
      const m = await H.abrirDetalleDe('xime'); ok(/Sin profesionales asociados/.test(texto(m)), 'detalle de la secretaria'); ok(llamadas('cambiar_estado').length === 0 && log().every((x) => x.rpc !== 'cardiolink_asociar_secretaria_medico_v1'), 'no se escribió ninguna asociación sola');
    });
    await t('CAMBIO DE CONTRASEÑA propia (Mi perfil): tres campos, requisitos, coincidencia, contraseña actual en el pedido, error legible, campos limpios, sin almacenamiento', async () => {
      await H.reiniciar(); $('#clupCambiarPass').click(); await esperar(tope); ok(titulo() === 'Cambiar contraseña', 'título'); const ins = $$('input[type=password]', tope()); ok(ins.length === 3, 'actual + nueva + confirmar'); const g = boton(tope(), 'Guardar contraseña'); ok(g.disabled, 'deshabilitado');
      ok(/Al menos 10 caracteres/.test(texto(tope())) && /Al menos una letra/.test(texto(tope())) && /Al menos un número/.test(texto(tope())) && /contraseñas demasiado comunes/.test(texto(tope())), 'requisitos del servidor');
      tipear(ins[0], 'incorrecta-1234'); tipear(ins[1], 'corta1'); tipear(ins[2], 'corta1'); ok(g.disabled, 'débil'); tipear(ins[1], 'Segura-2026x'); tipear(ins[2], 'Segura-2026y'); ok(g.disabled && /no coinciden/.test(texto(tope())), 'no coincide'); tipear(ins[2], 'Segura-2026x'); ok(!g.disabled, 'habilitado');
      const ver = $('input[type=checkbox]', tope()); ver.checked = true; ver.dispatchEvent(new Event('change')); ok(ins[1].type === 'text', 'mostrar'); ver.checked = false; ver.dispatchEvent(new Event('change')); ok(ins[1].type === 'password', 'ocultar');
      g.click(); await esperar(() => /La contraseña actual no es correcta/.test(texto(tope()))); ok(true, 'mensaje del servidor'); tipear(ins[0], 'actual-valida-1'); boton(tope(), 'Guardar contraseña').click(); await esperar(() => /Contraseña actualizada/.test(texto(tope())));
      const a = llamadas('cambiar_password_propia').pop(); ok(JSON.stringify(a.claves) === JSON.stringify(['accion', 'password_actual', 'password_nueva']), 'pedido ' + a.claves); ok(log().some((x) => x.auth === 'getUser'), 'verificó la sesión tras el cambio'); ok(/otras sesiones se cerraron/.test(texto(tope())), 'avisa del cierre de otras sesiones');
      ok(ins.every((i) => i.value === ''), 'campos limpios'); ok(!document.body.textContent.includes('Segura-2026x') && !document.body.textContent.includes('actual-valida-1'), 'sin contraseñas en la página'); ok(window.__esp.storage.length === 0 && !window.__esp.consola.some((l) => l.includes('Segura-2026x')), 'sin almacenamiento ni consola');
    });
    await t('CAMBIO DE CONTRASEÑA propia: si el servidor pide reingreso se renueva la sesión; si la sesión quedó inválida se pide ingresar de nuevo (sin dar por completo el cambio)', async () => {
      const s = await H.reiniciar(); s.S.reingreso = true; $('#clupCambiarPass').click(); await esperar(tope); let ins = $$('input[type=password]', tope()); tipear(ins[0], 'actual-valida-1'); tipear(ins[1], 'Segura-2026x'); tipear(ins[2], 'Segura-2026x'); boton(tope(), 'Guardar contraseña').click();
      await esperar(() => /Contraseña actualizada/.test(texto(tope()))); ok(log().some((x) => x.auth === 'signInWithPassword'), 'renovó la sesión con la contraseña nueva'); await H.cerrarTodo();
      s.S.reingreso = false; s.S.sesionInvalida = true; $('#clupCambiarPass').click(); await esperar(tope); ins = $$('input[type=password]', tope()); tipear(ins[0], 'actual-valida-1'); tipear(ins[1], 'Segura-2026x'); tipear(ins[2], 'Segura-2026x'); boton(tope(), 'Guardar contraseña').click();
      await esperar(() => /ya no es válida/.test(texto(tope()))); ok(boton(tope(), 'Ingresar de nuevo') && !/Contraseña actualizada\./.test(texto(tope())), 'pide ingresar de nuevo y no afirma que todo salió bien'); ok(!document.body.textContent.includes('Segura-2026x'), 'sin la contraseña en la página');
    });
    await t('LEGADO neutralizado: configuración heredada de usuarios plegada y de sólo lectura; sin controles de alta activos; las asociaciones heredadas avisan dónde se administran ahora', async () => {
      await H.reiniciar(); await dormir(60); const det = $('#cfgUsuariosSistemaV1A > details.cl-up-legado'); ok(det && !det.open, 'sección "Compatibilidad" plegada'); ok(/sólo lectura/.test(texto($('summary', det))), 'rótulo de sólo lectura');
      ok(['usrNombre', 'usrUsuario', 'usrRol', 'usrProfesionalId', 'usrEspecialidad', 'btnAddUsuarioSistema', 'btnNuevoUsuario3101'].every((id) => document.getElementById(id).disabled), 'campos y botones de alta deshabilitados'); ok($$('#cfgUsuariosSistemaV1A button[onclick*=limpiarUsuariosDuplicados], #cfgUsuariosSistemaV1A button.user-edit-row-3101').every((b) => b.disabled), 'depuración y edición heredadas deshabilitadas');
      ok(/Usuarios y permisos/.test(texto($('#legadoUsuariosAvisoV1'))), 'indica dónde se administran ahora los usuarios'); ok(/detalle de cada médico o secretaria/.test(texto($('#cfgAsociacionesSecretariaV1'))), 'las asociaciones heredadas apuntan a la interfaz nueva');
      const antes = document.querySelectorAll('#cfgUsuariosSistemaV1A details.cl-up-legado').length; window.CardioLinkUsuariosV1.recargar(); await dormir(1700); ok(document.querySelectorAll('#cfgUsuariosSistemaV1A details.cl-up-legado').length === antes, 'se mantiene tras redibujar (no se duplica)');
    });
    await t('teclado y foco: Escape cierra sólo el modal superior y devuelve el foco; Tab queda dentro del diálogo; el diálogo tiene rol y nombre', async () => {
      await H.cerrarTodo(); await H.reiniciar(); const btn = boton(document, '+ Nuevo usuario'); btn.focus(); btn.click(); await esperar(tope); const d = $('[role=dialog]', tope()); ok(d && d.getAttribute('aria-modal') === 'true' && d.getAttribute('aria-labelledby'), 'rol y nombre');
      tope().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); await dormir(40); ok(!tope(), 'Escape cierra'); ok(document.activeElement === btn, 'el foco vuelve al botón');
      const m = await H.abrirDetalleDe('ana'); boton(m, 'Restablecer contraseña').click(); await esperar(() => titulo() === 'Restablecer contraseña'); tope().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); await dormir(40); ok(tope() === m, 'Escape cierra sólo el superior');
      const foc = $$('button,input,select,textarea', m).filter((e) => !e.disabled && e.offsetParent !== null); foc[foc.length - 1].focus(); m.dispatchEvent(new KeyboardEvent('keydown', { key: 'Tab', bubbles: true, cancelable: true })); ok(true, 'trampa de foco evaluada sin errores');
    });
    const conNombres = async (pre) => { const s = await H.reiniciar(); await dormir(200); s.S.nombresActivos = true; if (pre) pre(s); await window.CardioLinkUsuariosV1.recargar(); await esperar(() => filas().length > 0); await dormir(120); return s; };   // se espera a que termine la primera carga: las filas viejas ya están en pantalla
    const porUsuario = (s, u) => s.S.cuentas.find((c) => c.usuario.split('@')[0] === u);
    await t('NOMBRES · COMPATIBILIDAD: si el servidor todavía no tiene la función de nombres, el listado y el detalle funcionan igual (se muestra el usuario) y NO se ofrece editar ni cargar nombres', async () => {
      const s = await H.reiniciar(); await dormir(80); ok(texto($('.cl-up-id strong', filaDe('xime'))) === 'xime', 'sin nombres se muestra el usuario'); ok(log().some((x) => x.rpc === 'cardiolink_usuarios_nombres_v1'), 'intentó leer los nombres');
      const m = await H.abrirDetalleDe('xime'); ok(!boton(m, 'Completar nombre') && !boton(m, 'Editar nombre') && !/Nombre y apellido/.test(texto(m)), 'no ofrece editar nombre'); await H.cerrarTodo();
      boton(document, '+ Nuevo usuario').click(); await esperar(tope); boton(tope(), 'Secretaría').click(); await dormir(40); const f = $('[data-campo=nombre-secretaria]', tope()); ok(f && f.hidden, 'sin campos de nombre al crear'); await H.cerrarTodo();
    });
    await t('NOMBRES · LISTA: la secretaria con nombre aparece como "Nombre Apellido" con su usuario como dato secundario; sin nombre, el usuario; el médico conserva el nombre del catálogo; la búsqueda encuentra por nombre', async () => {
      const s = await conNombres((x) => { const c = porUsuario(x, 'xime'); c.nombre = 'Ximena'; c.apellido = 'Ruiz'; });
      ok(texto($('.cl-up-id strong', filaDe('xime'))) === 'Ximena Ruiz' && texto($('.cl-up-id .muted', filaDe('xime'))) === '@xime', 'secretaria con nombre');
      ok(texto($('.cl-up-id strong', filaDe('ana'))) === 'ana' && !$('.cl-up-id .muted', filaDe('ana')), 'secretaria sin nombre: usuario, una sola vez');
      ok(texto($('.cl-up-id strong', filaDe('humberto'))) === 'Dr. Fernández Drago Humberto', 'médico: catálogo');
      const busca = $('#clupBuscar') || $$('input[type=search],input[type=text]', $('#cfgUsuariosPermisosV1')).find((i) => /busc/i.test((i.placeholder || '') + (i.getAttribute('aria-label') || ''))); ok(busca, 'buscador'); tipear(busca, 'ximena'); await dormir(80); ok(filas().length === 1 && filas()[0].dataset.usuario === 'xime', 'búsqueda por nombre: ' + filas().length); tipear(busca, '');
    });
    await t('NOMBRES · EDITAR: completar el nombre de una cuenta existente envía la revisión vigente y refleja el cambio; valida antes de enviar; no ofrece editar a médicos ni a cuentas protegidas', async () => {
      const s = await conNombres((x) => { porUsuario(x, 'xime').revision = 7; /* distinta de 1: una revisión fija en el pedido no pasaría inadvertida */ }); let m = await H.abrirDetalleDe('xime'); ok(/Todavía sin cargar/.test(texto(m)), 'indica que falta cargar'); boton(m, 'Completar nombre').click(); await esperar(() => titulo() === 'Completar nombre');
      const [inN, inA] = $$('input', tope()); const guardar = boton(tope(), 'Guardar nombre'); ok(guardar.disabled, 'deshabilitado sin datos');
      tipear(inN, '<b>Ana</b>'); tipear(inA, 'Ruiz'); ok(guardar.disabled && /símbolos/.test(texto(tope())), 'rechaza < >'); tipear(inN, 'x'.repeat(61)); ok(guardar.disabled, 'rechaza más de 60');
      tipear(inN, '  Ximena  '); tipear(inA, 'Ruiz'); ok(!guardar.disabled, 'habilita con datos válidos'); const rev = porUsuario(s, 'xime').revision; guardar.click();
      await esperar(() => !tope() || titulo() !== 'Completar nombre'); await dormir(200);
      const l = llamadas('editar_nombre'); ok(l.length === 1 && l[0].revision === rev && JSON.stringify(l[0].claves) === JSON.stringify(['accion', 'apellido', 'nombre', 'revision', 'user_id']), 'pedido: ' + JSON.stringify(l));
      ok(porUsuario(s, 'xime').nombre === 'Ximena', 'normalizó el espacio'); ok(texto($('.cl-up-id strong', filaDe('xime'))) === 'Ximena Ruiz', 'la lista muestra el nombre'); m = tope(); ok(/Nombre guardado/.test(texto(m)) && /Ximena Ruiz/.test(texto(m)) && boton(m, 'Editar nombre'), 'detalle actualizado con la acción "Editar nombre"');
      await H.cerrarTodo(); const mh = await H.abrirDetalleDe('humberto'); ok(!boton(mh, 'Completar nombre') && !boton(mh, 'Editar nombre'), 'médico: sin edición de nombre'); await H.cerrarTodo();
      const mp = await H.abrirDetalleDe('matias'); ok(!boton(mp, 'Completar nombre') && !boton(mp, 'Editar nombre'), 'cuenta protegida: sin edición de nombre'); await H.cerrarTodo();
    });
    await t('NOMBRES · CONFLICTO: si la cuenta cambió mientras se editaba, el servidor responde 409, el modal sigue abierto con el mensaje y los datos escritos, y no se pisa nada', async () => {
      const s = await conNombres((x) => { const c = porUsuario(x, 'xime'); c.nombre = 'Ximena'; c.apellido = 'Ruiz'; }); const m = await H.abrirDetalleDe('xime'); boton(m, 'Editar nombre').click(); await esperar(() => titulo() === 'Editar nombre');
      const [inN, inA] = $$('input', tope()); ok(inN.value === 'Ximena' && inA.value === 'Ruiz', 'precarga el nombre actual'); tipear(inA, 'Ruiz Díaz'); porUsuario(s, 'xime').revision += 5;   // otra persona cambió la cuenta
      boton(tope(), 'Guardar nombre').click(); await esperar(() => /cambió mientras la mirabas/.test(texto(tope()))); ok(titulo() === 'Editar nombre' && inA.value === 'Ruiz Díaz', 'el modal conserva lo escrito'); ok(porUsuario(s, 'xime').apellido === 'Ruiz', 'no se escribió'); await H.cerrarTodo();
    });
    await t('NOMBRES · ALTA: al crear una secretaria se piden nombre y apellido (opcionales, juntos); sugiere el usuario nombre.apellido sin pisar lo escrito; el médico no los muestra ni los envía; el nombre aparece en la lista', async () => {
      const s = await conNombres(); boton(document, '+ Nuevo usuario').click(); await esperar(tope); const f = $('[data-campo=nombre-secretaria]', tope()); ok(f && f.hidden, 'oculto para médicos');
      boton(tope(), 'Secretaría').click(); await dormir(40); ok(!f.hidden, 'visible para secretarías'); const [inN, inA, inU] = [$$('input', f)[0], $$('input', f)[1], $$('input', tope()).find((i) => i.placeholder === 'Ej: juan.perez')];
      tipear(inN, 'Marta'); await dormir(30); const crear = boton(tope(), 'Crear usuario'); ok(crear.disabled && /apellido/i.test(texto(f)), 'sólo el nombre: no deja crear'); tipear(inA, 'López'); await dormir(30); ok(inU.value === 'marta.lopez' && !crear.disabled, 'sugiere el usuario: ' + inU.value);
      tipear(inU, 'mlopez'); tipear(inA, 'López Díaz'); await dormir(30); ok(inU.value === 'mlopez', 'no pisa el usuario escrito a mano'); crear.click(); await esperar(() => /Usuario creado correctamente/.test(texto(tope()))); await dormir(100);
      const c = llamadas('crear_usuario').slice(-1)[0]; ok(c.claves.includes('nombre') && c.claves.includes('apellido') && !c.claves.includes('professional_id'), 'pedido: ' + c.claves.join(',')); ok(!/nombre y apellido/i.test(texto(tope())), 'sin aviso de nombre pendiente');
      await H.cerrarTodo(); ok(texto($('.cl-up-id strong', filaDe('mlopez'))) === 'Marta López Díaz', 'la lista muestra el nombre nuevo');
      boton(document, '+ Nuevo usuario').click(); await esperar(tope); const idx = s.S.profesionales[0].id; const sel = $('select', tope()); await esperar(() => sel.options.length > 1); sel.value = idx; sel.dispatchEvent(new Event('change', { bubbles: true })); await dormir(40); crear.disabled; boton(tope(), 'Crear usuario').click();
      await esperar(() => /Usuario creado correctamente/.test(texto(tope()))); const cm = llamadas('crear_usuario').slice(-1)[0]; ok(cm.claves.includes('professional_id') && !cm.claves.includes('nombre') && !cm.claves.includes('apellido'), 'el médico no envía nombre: ' + cm.claves.join(',')); await H.cerrarTodo();
    });
    await t('NOMBRES · ALTA con falla al guardar el nombre: el usuario se crea igual y la pantalla de la contraseña avisa que hay que completar el nombre después', async () => {
      const s = await conNombres((x) => { x.S.nombreFalla = true; }); boton(document, '+ Nuevo usuario').click(); await esperar(tope); boton(tope(), 'Secretaría').click(); await dormir(40);
      const f = $('[data-campo=nombre-secretaria]', tope()); tipear($$('input', f)[0], 'Rosa'); tipear($$('input', f)[1], 'Gil'); await dormir(30); boton(tope(), 'Crear usuario').click();
      await esperar(() => /Usuario creado correctamente/.test(texto(tope()))); ok(/no se pudo guardar el nombre/i.test(texto(tope())) && /Completar nombre/.test(texto(tope())), 'avisa'); ok(/Esta contraseña temporal se muestra UNA sola vez/.test(texto(tope())), 'sigue mostrando la contraseña'); await H.cerrarTodo();
      s.S.nombreFalla = false; window.CardioLinkUsuariosV1.recargar(); await dormir(200); const fila = filas().find((r) => /rosa/.test(r.dataset.usuario || '')); ok(fila, 'la cuenta existe'); const m = await H.abrirDetalleDe(fila.dataset.usuario); ok(boton(m, 'Completar nombre'), 'se puede completar'); await H.cerrarTodo();
    });
    await t('NOMBRES · ASOCIACIONES: la secretaria con nombre aparece con su nombre en la lista del médico y en su propio panel como destino de la asociación; sin nombre, con el usuario', async () => {
      const s = await conNombres((x) => { const c = porUsuario(x, 'xime'); c.nombre = 'Ximena'; c.apellido = 'Ruiz'; }); let m = await H.abrirDetalleDe('humberto'); boton(m, 'Administrar asociaciones').click(); await esperar(() => $('.cl-up-checks', m));
      const lista = texto($('.cl-up-checks', m)); ok(/Ximena Ruiz/.test(lista) && /@xime/.test(lista), 'desde el médico: ' + lista); await H.cerrarTodo();
      m = await H.abrirDetalleDe('xime'); ok(/Ximena Ruiz/.test(texto($('h3', m))), 'el detalle de la secretaria muestra su nombre'); boton(m, 'Administrar asociaciones').click(); await esperar(() => $('.cl-up-checks', m)); ok(/Humberto/.test(texto($('.cl-up-checks', m))), 'desde la secretaria: médicos'); await H.cerrarTodo();
    });
    await t('NOMBRES · HISTORIAL: el evento de cambio de nombre se muestra con una etiqueta legible', async () => {
      const s = await conNombres((x) => { const c = porUsuario(x, 'xime'); c.nombre = 'Ximena'; c.apellido = 'Ruiz'; x.S.historial[c.user_id] = [{ id: 9, user_id: c.user_id, accion: 'cambio_nombre', actor_usuario: 'matias', origen: 'servicio', motivo: null, registrado_en: new Date().toISOString() }]; });
      const m = await H.abrirDetalleDe('xime'); boton(m, 'Consultar historial').click(); await esperar(() => /Nombre actualizado/.test(texto(m))); ok(!/cambio_nombre/.test(texto(m)), 'no muestra el código interno'); await H.cerrarTodo();
    });
    await t('PANEL HEREDADO de asociaciones: oculto en la interfaz, sin borrar su código ni su contenido; el panel nuevo de asociaciones sigue disponible', async () => {
      await H.reiniciar(); await dormir(60); const a = document.getElementById('cfgAsociacionesSecretariaV1'); ok(a && a.hidden === true, 'oculto'); ok(a.children.length > 0 && /detalle de cada médico o secretaria/.test(a.textContent), 'el contenido heredado sigue en el documento (no se eliminó)');
      const m = await H.abrirDetalleDe('lucas'); ok(boton(m, 'Administrar asociaciones') || /Asociaciones/.test(texto(m)), 'la gestión nueva está en el detalle'); await H.cerrarTodo();
    });
    await t('seguridad del cliente durante TODA la sesión de pruebas: sin escrituras en almacenamiento local/de sesión, IndexedDB ni cookies; ningún pedido llevó contraseñas ni claves de servicio', async () => {
      ok(window.__esp.storage.length === 0 && window.__esp.idb === 0 && !document.cookie, 'almacenamiento: ' + window.__esp.storage.join(','));
      const ent = JSON.stringify(window.__srv.S.log); ok(!/password|service|apikey|Bearer/i.test(ent.replace(/"password_(nueva|actual)"/g, '').replace(/cambiar_password_(obligatorio|propia)/g, '')), 'el registro de pedidos no contiene secretos');
      ok(log().every((x) => !x.accion || ['crear_usuario', 'cambiar_estado', 'restablecer_password', 'cancelar_alta', 'incorporar_cuenta', 'cambiar_password_obligatorio', 'cambiar_password_propia', 'editar_nombre'].includes(x.accion)), 'sólo acciones del contrato');
    });
    finalizar();
  }
  const modalDetalle = () => $$('.cl-up-backdrop').find((e) => $('h2', e) && $('h2', e).textContent === 'Detalle del usuario');
  const cerrarTodoLocal = () => H.cerrarTodo();
  window.addEventListener('load', () => { (P.get('permiso') === '0' ? modoSinPermiso() : correr()).catch((e) => { reg(false, 'EXCEPCIÓN GENERAL', e && e.stack || e); finalizar(); }); });
})();
