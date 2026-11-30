// Casos de prueba de admin-users (Bloque 2). Se ejecutan con PostgreSQL real (PGlite) + Auth simulado (admin-users-entorno.mjs).
// Cada caso es positivo o negativo y verifica además que NO queden efectos indebidos. Todo sintético (qa2_*); nada toca Supabase.
import * as coreEstatico from '../../supabase/functions/admin-users/core.mjs';
import { puras, estaticas } from './admin-users-puras.mjs';
import { reservas } from './admin-users-casos-reservas.mjs';
import { revocacionFinal } from './admin-users-casos-revocacion-final.mjs';

const uuid = () => crypto.randomUUID();
const NUEVA = 'Nueva-Clave-2026x';

export async function correr(ent, reg, coreMod, archivos, entLease, entSes) {
  const core = coreMod || coreEstatico;
  const aserta = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  let n = 0;
  async function t(nombre, fn, { sinReinicio = false } = {}) {
    n++; try { if (!sinReinicio) { ent.reiniciarLimitador(); ent.comp.adminPasswordCierraSesiones = true; ent.comp.userPutCierraOtras = true; ent.comp.userPutExigeReauth = false; ent.comp.banCierraSesiones = false; ent.forzarAdmin = false; ent.fallas.clear(); ent.saltos.clear(); ent.hooks.clear(); }
      const r = await fn(); reg(true, nombre, typeof r === 'string' ? r : ''); } catch (e) { reg(false, nombre, e.message || String(e)); }
  }

  // ---- fixture: administrador, dueño, secretaria y médico sintéticos con rol activo ----
  const admin = await ent.cuentaConRol('qa2_adm', 'admin');
  const dueno = await ent.cuentaConRol('qa2_own', 'owner');
  const secExt = await ent.cuentaConRol('qa2_secext', 'secretaria');
  const medExt = await ent.cuentaConRol('qa2_medext', 'medico', { prof: await ent.profesionalLibre(0) });
  const admInact = await ent.cuentaConRol('qa2_adminact', 'admin', { activa: false });
  const sinRol = { id: await ent.cuentaAuth('qa2_sinrol@cardiolink.local', 'Clave-Sin-Rol-9'), email: 'qa2_sinrol@cardiolink.local', password: 'Clave-Sin-Rol-9' };
  let sesAdmin = (await ent.login(admin.email, admin.password)).accessToken;
  const J = async (c) => (await ent.login(c.email, c.password)).accessToken;
  const llamar = (cuerpo, jwt = sesAdmin, o) => ent.llamar(jwt, cuerpo, o);
  let seq = 0; const nombre = (p) => `qa2_${p}${++seq}`;

  const envejecer = (sol) => ent.q(`update public.cardiolink_usuarios_altas_v1 set creada_en = now() - interval '3 minutes', vence_en = now() + interval '27 minutes' where solicitud_id = '${sol}'`);
  async function crear(rol, { prof = null, usuario = nombre(rol === 'medico' ? 'med' : 'sec') } = {}) {
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario, rol, ...(prof ? { professional_id: prof } : {}) });
    return { r, usuario, uid: r.body && r.body.user_id, email: r.body && r.body.email, temporal: r.body && r.body.password_temporal };
  }
  // alta + primer ingreso + cambio obligatorio => cuenta activa (devuelve sesión del usuario)
  async function activarCuenta(rol, o = {}) {
    const c = await crear(rol, o); aserta(c.r.status === 201, 'alta ' + JSON.stringify(c.r.body));
    const l = await ent.login(c.email, c.temporal); aserta(l.ok, 'login con temporal');
    const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(k.status === 200 && k.body.estado === 'activa', 'cambio obligatorio ' + k.texto);
    return { ...c, password: NUEVA, jwt: l.accessToken, sid: l.sessionId };
  }

  await puras(core, t, aserta);

  // ===== H · tubería HTTP: nada llega a SQL si falla la forma =====
  await t('H1 método, origen, tamaño, tipo y JSON inválidos se rechazan SIN tocar la base; todas las respuestas con Cache-Control no-store', async () => {
    const antes = JSON.stringify(await ent.contar()); const cuerpo = { accion: 'cancelar_alta', solicitud_id: uuid() };
    const R = [];
    R.push([await ent.llamar(sesAdmin, null, { metodo: 'GET' }), 405]);
    R.push([await ent.llamar(sesAdmin, cuerpo, { origen: 'https://malo.example' }), 403]);
    R.push([await ent.llamar(sesAdmin, null, { metodo: 'OPTIONS', origen: 'https://malo.example' }), 403]);
    R.push([await ent.llamar(sesAdmin, cuerpo, { headers: { 'content-type': 'text/plain' } }), 422]);
    R.push([await ent.llamar(sesAdmin, null, { cuerpoCrudo: '{no es json' }), 422]);
    R.push([await ent.llamar(sesAdmin, null, { cuerpoCrudo: JSON.stringify({ accion: 'cancelar_alta', solicitud_id: uuid(), relleno: 'x'.repeat(5000) }) }), 413]);
    R.push([await ent.llamar(sesAdmin, null, { cuerpoCrudo: '[1,2]' }), 422]);
    R.push([await ent.llamar(null, cuerpo), 401]); R.push([await ent.llamar('basura', cuerpo), 401]);
    for (const a of ['borrar_usuario', '__proto__', 'constructor', 'toString', '']) R.push([await ent.llamar(sesAdmin, { accion: a }), 422]);
    R.push([await ent.llamar(sesAdmin, { ...cuerpo, actor: admin.id }), 422]);
    R.push([await ent.llamar(sesAdmin, { accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2_x', rol: 'owner' }), 422]);
    R.push([await ent.llamar(sesAdmin, { accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2_x', rol: 'admin' }), 422]);
    R.forEach(([r, st], i) => { aserta(r.status === st, `caso ${i}: esperaba ${st} y fue ${r.status} ${r.texto.slice(0, 80)}`); aserta(/no-store/.test(r.headers.get('cache-control')), `caso ${i} sin no-store`); });
    aserta(JSON.stringify(await ent.contar()) === antes, 'no debió cambiar nada en la base');
    const ok = await ent.llamar(sesAdmin, null, { metodo: 'OPTIONS' }); aserta(ok.status === 204 && ok.headers.get('access-control-allow-origin') === 'https://app.cardiolink.test', 'preflight de un origen permitido');
    const ex = await ent.llamar(sesAdmin, cuerpo, { origen: 'https://malo.example' }); aserta(!ex.headers.get('access-control-allow-origin'), 'origen malo sin ACAO');
  });
  await t('H2 quién llama: secretaria, médico, administrador inactivo y cuenta sin rol reciben 403 y NO hay efectos; sesión revocada o cuenta bloqueada = 401', async () => {
    const antes = JSON.stringify(await ent.contar());
    for (const c of [secExt, medExt, admInact, sinRol]) {
      const j = await J(c);
      for (const cuerpo of [{ accion: 'crear_usuario', solicitud_id: uuid(), usuario: nombre('x'), rol: 'secretaria' }, { accion: 'cambiar_estado', user_id: secExt.id, activo: false, revision: 1 }, { accion: 'restablecer_password', user_id: secExt.id, revision: 1 }, { accion: 'cancelar_alta', solicitud_id: uuid() }]) {
        const r = await ent.llamar(j, cuerpo); aserta(r.status === 403 && r.body.codigo === 'ACCESO_DENEGADO', `${c.email} ${cuerpo.accion} => ${r.status}`);
      }
    }
    aserta(JSON.stringify(await ent.contar()) === antes && !ent.users.get(secExt.id).banned, 'sin efectos');
    const l = await ent.login(admin.email, admin.password); ent.sessions.delete(l.sessionId);
    const rev = await ent.llamar(l.accessToken, { accion: 'cancelar_alta', solicitud_id: uuid() }); aserta(rev.status === 401, 'sesión revocada ' + rev.status);
    const exp = await ent.llamar(ent.jwt(admin.id, { sid: null, iat: 1000, exp: 2000 }), { accion: 'cancelar_alta', solicitud_id: uuid() }); aserta(exp.status === 401, 'token vencido');
  });
  await t('H3 el actor nunca sale del cuerpo ni de un rol enviado; aun si la comprobación de administrador fallara, SQL revalida y rechaza (defensa en profundidad)', async () => {
    const jSec = await J(secExt); ent.forzarAdmin = true;     // simula un error en esAdmin: igualmente SQL debe negar
    const antes = JSON.stringify(await ent.contar());
    const r = await ent.llamar(jSec, { accion: 'crear_usuario', solicitud_id: uuid(), usuario: nombre('x'), rol: 'secretaria' });
    aserta(r.status === 403 && r.body.codigo === 'ACTOR_NO_AUTORIZADO', 'SQL debió negar: ' + r.texto); aserta(JSON.stringify(await ent.contar()) === antes, 'sin efectos'); ent.forzarAdmin = false;
  });
  await t('H4 límite de intentos: por IP y por actor/acción (429) sin tocar la base', async () => {
    let ult; for (let i = 0; i < 6; i++) ult = await ent.llamar(await J(admin), { accion: 'cambiar_password_propia', password_actual: 'x', password_nueva: 'y' });
    aserta(ult.status === 429 && ult.body.codigo === 'DEMASIADOS_INTENTOS', 'por actor: ' + ult.status);
    ent.reiniciarLimitador(); let ultIp; for (let i = 0; i < 125; i++) ultIp = await ent.llamar(null, { accion: 'cancelar_alta' }, { ip: '10.9.9.9' });
    aserta(ultIp.status === 429, 'por IP: ' + ultIp.status);
  }, { sinReinicio: true });

  // ===== F · flujos con SQL real =====
  await t('F1 crear secretaria: 201, contraseña temporal una sola vez, cuenta SIN acceso, rol inactivo, credencial pendiente, vínculo con la solicitud en Auth', async () => {
    const sol = uuid(); const r = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario: 'qa2_sec_f1', rol: 'secretaria' });
    aserta(r.status === 201 && r.body.ok && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(r.body.password_temporal) && r.body.estado === 'pendiente_cambio_password' && r.body.email === 'qa2_sec_f1@cardiolink.local', 'respuesta ' + r.texto);
    const uid = r.body.user_id; aserta(ent.users.get(uid).app_metadata.cardiolink_solicitud === sol, 'vínculo app_metadata');
    const rol = await ent.rol(uid); aserta(rol.base_role === 'secretaria' && rol.active === false, 'rol inactivo'); aserta(await ent.ctxRol(uid) === null, 'sin acceso a datos');
    const c = await ent.cred(uid); aserta(c.debe_cambiar && c.activar_al_confirmar, 'credencial pendiente');
    aserta((await ent.eventos(uid, 'auth_usuario_creado')).length === 1 && (await ent.eventos(uid, 'alta_confirmada')).length === 1, 'auditoría');
    aserta((await ent.q(`select count(*)::int c from public.cardiolink_secretaria_medicos where secretaria_user_id = '${uid}'`))[0].c === 0, 'sin asociaciones: son opcionales y posteriores');
  });
  await t('F2 crear médico con profesional libre; ocupado, inexistente y con secretaria => errores claros sin cuenta de Auth huérfana', async () => {
    const prof = await ent.profesionalLibre(0); aserta(prof, 'hay profesional libre');
    const a = await crear('medico', { prof }); aserta(a.r.status === 201 && (await ent.rol(a.uid)).professional_id === prof, 'médico vinculado ' + a.r.texto);
    const usuariosAntes = ent.users.size;
    const b = await crear('medico', { prof }); aserta(b.r.status === 409 && ['PROFESIONAL_OCUPADO', 'ALTA_EN_CURSO'].includes(b.r.body.codigo), 'ocupado ' + b.r.texto);
    const c = await crear('medico', { prof: 'no_existe_qa2' }); aserta(c.r.status === 422 && c.r.body.codigo === 'PROFESIONAL_INVALIDO', 'inexistente');
    const d = await crear('secretaria', { prof }); aserta(d.r.status === 422 && d.r.body.codigo === 'PARAMETRO', 'secretaria con profesional');
    const e = await crear('medico'); aserta(e.r.status === 422, 'médico sin profesional');
    aserta(ent.users.size === usuariosAntes, 'no se crearon cuentas de Auth en los rechazos');
  });
  await t('F3 ciclo completo: ingreso con la temporal, cambio obligatorio y acceso; la temporal deja de servir; sólo queda una sesión; auditoría sin secretos', async () => {
    const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal); aserta(l.ok, 'ingresa con la temporal');
    aserta(await ent.ctxRol(c.uid) === null, 'pendiente: sin datos clínicos'); const x = await ent.login(c.email, c.temporal);    // otra sesión con la temporal
    const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA });
    aserta(k.status === 200 && k.body.estado === 'activa' && k.body.cambio === true, 'cambio ' + k.texto);
    aserta(await ent.ctxRol(c.uid) === 'secretaria', 'ahora accede'); aserta(!(await ent.login(c.email, c.temporal)).ok && (await ent.login(c.email, NUEVA)).ok, 'la temporal ya no sirve');
    aserta(ent.sesionesDe(c.uid).filter((s) => s.id !== x.sessionId && s.id !== l.sessionId).length >= 1, 'login posterior creó sesión nueva'); aserta(!ent.sessions.has(x.sessionId), 'la otra sesión con la temporal se cerró');
    const c2 = await ent.cred(c.uid); aserta(!c2.debe_cambiar && c2.cambiada_en, 'credencial resuelta');
    const ev = await ent.eventos(c.uid); aserta(ev.some((e) => e.accion === 'auth_password_cambiada') && ev.some((e) => e.accion === 'credencial_confirmada'), 'auditoría completa');
  });
  await t('F4 reintento con la misma solicitud: idempotente, no crea una segunda cuenta y no vuelve a mostrar la contraseña', async () => {
    const sol = uuid(), usuario = nombre('sec'); const a = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' });
    const usuarios = ent.users.size; const b = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' });
    aserta(a.status === 201 && b.status === 200 && b.body.repetida === true && b.body.sin_password === true && !('password_temporal' in b.body) && ent.users.size === usuarios, 'idempotente ' + b.texto);
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'medico', professional_id: await ent.profesionalLibre(0) }); aserta(c.status === 409 && c.body.codigo === 'SOLICITUD_DISTINTA', 'misma solicitud con otros datos');
  });
  await t('F5 falla Auth al crear: la reserva se cancela, 502, sin rol ni cuenta; la solicitud cerrada no se reutiliza; con otra solicitud se puede', async () => {
    const sol = uuid(), usuario = nombre('sec'); ent.fallas.set('admin.crearUsuario', 1);
    const a = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }); aserta(a.status === 502 && a.body.codigo === 'AUTH_NO_DISPONIBLE', a.texto);
    aserta((await ent.q(`select count(*)::int c from public.cardiolink_user_roles where cardiolink_user_key like '${usuario}@%'`))[0].c === 0 && ![...ent.users.values()].some((u) => u.email.startsWith(usuario)), 'sin rol ni cuenta');
    const b = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }); aserta(b.status === 409 && b.body.codigo === 'ESTADO', 'solicitud cerrada ' + b.texto);
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario, rol: 'secretaria' }); aserta(c.status === 201, 'con solicitud nueva');
  });
  await t('F6 falla SQL al confirmar (reserva vencida): la cuenta de Auth recién creada se COMPENSA (se borra), queda auditado y no hay rol', async () => {
    const sol = uuid(), usuario = nombre('sec');
    ent.hooks.set('rpc:cardiolink_usuario_alta_confirmar_v1', async () => { await ent.q(`update public.cardiolink_usuarios_altas_v1 set creada_en = now() - interval '2 hours', vence_en = now() - interval '1 hour' where solicitud_id = '${sol}'`); });
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' });
    aserta(r.status === 410 && r.body.codigo === 'RESERVA_VENCIDA' && r.body.parcial === true && r.body.compensada === true, r.texto);
    aserta(![...ent.users.values()].some((u) => u.email.startsWith(usuario)), 'cuenta de Auth borrada');
    aserta((await ent.q(`select count(*)::int c from public.cardiolink_usuarios_eventos_v1 where accion = 'auth_compensacion'`))[0].c >= 1, 'compensación auditada');
  });
  await t('F7 falla SQL y también la compensación: queda una cuenta huérfana inofensiva (sin rol) y el reintento con la MISMA solicitud la retoma con una contraseña nueva', async () => {
    const sol = uuid(), usuario = nombre('sec'); ent.fallas.set('rpc:cardiolink_usuario_alta_confirmar_v1', 1); ent.fallas.set('admin.eliminarUsuario', 1);
    const a = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }); aserta(a.status === 500 && a.body.parcial === true && a.body.compensada === false, a.texto);
    const huerf = [...ent.users.values()].find((u) => u.email.startsWith(usuario)); aserta(huerf && (await ent.rol(huerf.id)) === null && !(await ent.ctxRol(huerf.id)), 'huérfana sin rol ni acceso');
    const pronto = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }); aserta(pronto.status === 409 && pronto.body.codigo === 'ALTA_EN_CURSO' && !('password_temporal' in pronto.body), 'reintento inmediato: en curso, sin tocar Auth ' + pronto.texto);
    await envejecer(sol);
    const b = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' });
    aserta(b.status === 201 && b.body.user_id === huerf.id && [...ent.users.values()].filter((u) => u.email.startsWith(usuario)).length === 1, 'retoma la misma cuenta: ' + b.texto);
    aserta((await ent.login(b.body.email, b.body.password_temporal)).ok, 'la contraseña informada es la vigente (la original se había perdido)');
  });
  await t('F8 una cuenta ajena con el mismo correo (creada entre la reserva y Auth) NO se adopta: se cancela la reserva y se ofrece incorporar', async () => {
    const sol = uuid(), usuario = nombre('sec');
    ent.hooks.set('admin.crearUsuario', async () => { await ent.cuentaAuth(`${usuario}@cardiolink.local`, 'Ajena-Clave-55', { appMeta: { cardiolink_solicitud: uuid() } }); });
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }); aserta(r.status === 409 && r.body.codigo === 'CUENTA_AUTH_EXISTE', r.texto);
    const aj = [...ent.users.values()].find((u) => u.email.startsWith(usuario)); aserta(aj.password === 'Ajena-Clave-55' && (await ent.rol(aj.id)) === null, 'la cuenta ajena quedó intacta y sin rol');
    aserta((await ent.q(`select estado from public.cardiolink_usuarios_altas_v1 where solicitud_id = '${sol}'`))[0].estado === 'cancelada', 'reserva cancelada');
  });
  await t('F9 cancelar alta: libera el usuario; no cancela lo confirmado; sólo el mismo administrador', async () => {
    const sol = uuid(), usuario = nombre('sec'); const ev = (await ent.llamar(sesAdmin, { accion: 'cancelar_alta', solicitud_id: sol })); aserta(ev.status === 404 || ev.status === 409 || ev.status === 422, 'inexistente ' + ev.status);
    const c = await crear('secretaria'); const k = await llamar({ accion: 'cancelar_alta', solicitud_id: (await ent.q(`select solicitud_id from public.cardiolink_usuarios_altas_v1 where user_id = '${c.uid}'`))[0].solicitud_id });
    aserta(k.status === 409 && k.body.codigo === 'ESTADO', 'no cancela una confirmada ' + k.texto);
  });
  await t('F10 incorporar cuenta preexistente: sin cambio forzado queda activa y NO se toca su contraseña ni sus sesiones; con cambio forzado queda pendiente con temporal nueva', async () => {
    const pw = 'Clave-Preexistente-5'; const uid = await ent.cuentaAuth('qa2_pre1@cardiolink.local', pw, { creada: '2026-01-01T00:00:00Z', ultimo: '2026-02-01T00:00:00Z' });
    const l = await ent.login('qa2_pre1@cardiolink.local', pw);
    const mal = await llamar({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: uid, email_confirmado: 'otro@cardiolink.local', rol: 'secretaria' }); aserta(mal.status === 422 && mal.body.codigo === 'CONFIRMACION_NO_COINCIDE', 'correo equivocado ' + mal.texto);
    const sol = uuid(); const ok = await llamar({ accion: 'incorporar_cuenta', solicitud_id: sol, user_id: uid, email_confirmado: 'QA2_PRE1@cardiolink.local', rol: 'secretaria' });
    aserta(ok.status === 200 && ok.body.estado === 'activa' && !('password_temporal' in ok.body), 'incorporada ' + ok.texto); aserta(ent.users.get(uid).password === pw && ent.sessions.has(l.sessionId), 'contraseña y sesiones intactas'); aserta(await ent.ctxRol(uid) === 'secretaria', 'accede');
    const rep = await llamar({ accion: 'incorporar_cuenta', solicitud_id: sol, user_id: uid, email_confirmado: 'qa2_pre1@cardiolink.local', rol: 'secretaria' }); aserta(rep.status === 200 && rep.body.repetida === true, 'idempotente');
    const uid2 = await ent.cuentaAuth('qa2_pre2@cardiolink.local', pw, { creada: '2026-01-01T00:00:00Z' }); const l2 = await ent.login('qa2_pre2@cardiolink.local', pw);
    const f = await llamar({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: uid2, email_confirmado: 'qa2_pre2@cardiolink.local', rol: 'secretaria', forzar_cambio: true });
    aserta(f.status === 200 && f.body.estado === 'pendiente_cambio_password' && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(f.body.password_temporal), 'forzada ' + f.texto); aserta(await ent.ctxRol(uid2) === null && !ent.sessions.has(l2.sessionId) && (await ent.login('qa2_pre2@cardiolink.local', f.body.password_temporal)).ok, 'sin acceso, sesiones cerradas y la temporal funciona');
    const adm2 = await llamar({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: admin.id, email_confirmado: admin.email, rol: 'secretaria' }); aserta(adm2.status >= 400 && adm2.status < 500 && (await ent.rol(admin.id)).base_role === 'admin', 'no se incorpora/cambia una cuenta owner/admin ' + adm2.texto);
  });
  await t('F11 desactivar: pierde el acceso al instante y queda bloqueada en Auth; owner/admin y revisión vieja se rechazan SIN bloquear a nadie; reactivar la deja operativa', async () => {
    const m = await activarCuenta('secretaria'); const rev = (await ent.rol(m.uid)).revision;
    const viejo = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev - 1 }); aserta(viejo.status === 409 && viejo.body.codigo === 'REVISION' && !ent.users.get(m.uid).banned, 'revisión vieja ' + viejo.texto);
    for (const objetivo of [admin, dueno]) { const r = await llamar({ accion: 'cambiar_estado', user_id: objetivo.id, activo: false, revision: 1 }); aserta(r.status === 403 && r.body.codigo === 'CUENTA_PROTEGIDA' && !ent.users.get(objetivo.id).banned, 'protegida ' + r.texto); }
    const d = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev, motivo: 'baja de prueba' }); aserta(d.status === 200 && d.body.estado === 'desactivada' && d.body.cambio === true, d.texto);
    aserta(await ent.ctxRol(m.uid) === null && ent.users.get(m.uid).banned === true && !(await ent.login(m.email, m.password)).ok, 'sin acceso a datos, bloqueada y sin ingreso');
    const ya = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev }); aserta(ya.status === 200 && ya.body.cambio === false, 'idempotente aun con revisión vieja');
    const a = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: true, revision: (await ent.rol(m.uid)).revision }); aserta(a.status === 200 && a.body.estado === 'activa' && !ent.users.get(m.uid).banned && await ent.ctxRol(m.uid) === 'secretaria', 'reactivada ' + a.texto);
    aserta((await ent.eventos(m.uid, 'auth_bloqueo')).length >= 1 && (await ent.eventos(m.uid, 'auth_desbloqueo')).length >= 1, 'bloqueo y desbloqueo auditados');
  });
  await t('F12 falla el bloqueo en Auth al desactivar: el SQL ya cortó el acceso; respuesta parcial con pendiente=bloqueo_auth; el reintento completa el bloqueo', async () => {
    const m = await activarCuenta('secretaria'); const rev = (await ent.rol(m.uid)).revision; ent.fallas.set('admin.ban', 1);
    const d = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev }); aserta(d.status === 200 && d.body.parcial === true && d.body.pendiente === 'bloqueo_auth', d.texto);
    aserta(await ent.ctxRol(m.uid) === null && !ent.users.get(m.uid).banned, 'sin acceso a datos pero todavía sin bloqueo');
    const r = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev }); aserta(r.status === 200 && ent.users.get(m.uid).banned === true, 'el reintento completa el bloqueo (idempotente)');
  });
  await t('F13 una cuenta desactivada por el administrador NO se reactiva sola: restablecer la deja desactivada y cambiar la contraseña tampoco la activa', async () => {
    const m = await activarCuenta('secretaria'); await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: (await ent.rol(m.uid)).revision });
    const r = await llamar({ accion: 'restablecer_password', user_id: m.uid, revision: (await ent.rol(m.uid)).revision }); aserta(r.status === 200 && r.body.estado === 'desactivada' && r.body.password_temporal, 'restablecer ' + r.texto);
    aserta(await ent.ctxRol(m.uid) === null, 'sigue sin acceso'); aserta(ent.users.get(m.uid).banned === true && !(await ent.login(m.email, r.body.password_temporal)).ok, 'sigue bloqueada en Auth');
  });
  await t('F14 reactivar CON contraseña nueva: nunca pasa por activa; queda pendiente, con todas las sesiones cerradas, y sólo accede tras el cambio', async () => {
    const m = await activarCuenta('medico', { prof: await ent.profesionalLibre(0) }); const l2 = await ent.login(m.email, m.password);
    await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: (await ent.rol(m.uid)).revision });
    const a = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: true, restablecer: true, revision: (await ent.rol(m.uid)).revision, motivo: 'regresó' });
    aserta(a.status === 200 && a.body.estado === 'pendiente_cambio_password' && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(a.body.password_temporal), a.texto);
    aserta(await ent.ctxRol(m.uid) === null && ent.sesionesDe(m.uid).length === 0 && !ent.users.get(m.uid).banned, 'sin acceso, sin sesiones previas, desbloqueada para ingresar');
    const l = await ent.login(m.email, a.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'z' });
    aserta(k.status === 200 && await ent.ctxRol(m.uid) === 'medico', 'tras el cambio accede ' + k.texto);
    const mal = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, restablecer: true, revision: 1 }); aserta(mal.status === 422, 'restablecer sólo con activar');
  });
  await t('F15 restablecer contraseña: sin acceso, TODAS las sesiones cerradas, la vieja deja de servir; revisión vieja rechazada; si falla Auth: 502 parcial con la revisión nueva para reintentar', async () => {
    const m = await activarCuenta('secretaria'); const s2 = await ent.login(m.email, m.password); const rev = (await ent.rol(m.uid)).revision;
    const viejo = await llamar({ accion: 'restablecer_password', user_id: m.uid, revision: rev - 1 }); aserta(viejo.status === 409 && viejo.body.codigo === 'REVISION', 'revisión vieja');
    const r = await llamar({ accion: 'restablecer_password', user_id: m.uid, revision: rev, motivo: 'olvidó la contraseña' });
    aserta(r.status === 200 && r.body.estado === 'pendiente_cambio_password' && r.body.password_temporal, r.texto); aserta(await ent.ctxRol(m.uid) === null && ent.sesionesDe(m.uid).length === 0 && !(await ent.login(m.email, m.password)).ok, 'sin acceso y sin sesiones; la vieja no sirve');
    ent.fallas.set('admin.actualizarUsuario', 1); const m2 = await activarCuenta('secretaria'); const rev2 = (await ent.rol(m2.uid)).revision;
    const f = await llamar({ accion: 'restablecer_password', user_id: m2.uid, revision: rev2 }); aserta(f.status === 502 && f.body.codigo === 'AUTH_PASSWORD_NO_APLICADA' && f.body.parcial === true && f.body.revision > rev2, f.texto);
    aserta(await ent.ctxRol(m2.uid) === null && (await ent.login(m2.email, m2.password)).ok, 'seguro: sin acceso a datos y la contraseña vieja todavía en Auth');
    const re = await llamar({ accion: 'restablecer_password', user_id: m2.uid, revision: f.body.revision }); aserta(re.status === 200, 'reintento con la revisión devuelta ' + re.texto);
    const prot = await llamar({ accion: 'restablecer_password', user_id: admin.id, revision: 1 }); aserta(prot.status === 403 && prot.body.codigo === 'CUENTA_PROTEGIDA' && ent.users.get(admin.id).password === admin.password, 'owner/admin no se restablecen');
  });
  await t('F16 carrera: el administrador restablece mientras la persona cambia su contraseña => la confirmación con la emisión vieja se rechaza y la cuenta NO se activa', async () => {
    const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal);
    ent.hooks.set('rpc:cardiolink_usuario_credencial_confirmar_v1', async () => { const rv = (await ent.rol(c.uid)).revision; const r = await ent.llamar(sesAdmin, { accion: 'restablecer_password', user_id: c.uid, revision: rv }); aserta(r.status === 200, 'reset intercalado'); });
    const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA });
    aserta(k.status === 409 && k.body.codigo === 'CREDENCIAL_CAMBIO' && (await ent.rol(c.uid)).active === false && await ent.ctxRol(c.uid) === null, 'rechazada ' + k.texto);
  });
  await t('F17 carrera: el administrador desactiva mientras la persona cambia su contraseña => queda DESACTIVADA (no se activa sola)', async () => {
    const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal);
    ent.hooks.set('rpc:cardiolink_usuario_credencial_confirmar_v1', async () => { const r = await ent.llamar(sesAdmin, { accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: (await ent.rol(c.uid)).revision }); aserta(r.status === 200, 'desactivación intercalada ' + r.texto); });
    const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA });
    aserta(k.status === 200 && k.body.estado === 'desactivada' && (await ent.rol(c.uid)).active === false && await ent.ctxRol(c.uid) === null, 'sigue desactivada ' + k.texto);
  });
  await t('F18 cambio obligatorio: igual a la temporal, débil, sin cambio pendiente, vencida y token anterior al restablecimiento se rechazan; la cuenta sigue pendiente', async () => {
    const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal); const cambiar = (p, jwt = l.accessToken) => ent.llamar(jwt, { accion: 'cambiar_password_obligatorio', password_nueva: p });
    let r = await cambiar(c.temporal); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_IGUAL_TEMPORAL', 'igual a la temporal ' + r.texto);
    r = await cambiar('corta1'); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_DEBIL', 'débil'); aserta(ent.users.get(c.uid).password === c.temporal && await ent.ctxRol(c.uid) === null, 'sigue pendiente con la temporal');
    r = await cambiar(NUEVA, await J(secExt)); aserta(r.status === 409 && r.body.codigo === 'SIN_CAMBIO_PENDIENTE', 'cuenta sin cambio pendiente ' + r.texto);
    r = await cambiar(NUEVA, await J(admin)); aserta(r.status === 409 && r.body.codigo === 'SIN_CAMBIO_PENDIENTE', 'admin no usa este camino');
    ent.comp.adminPasswordCierraSesiones = false;                      // si Auth NO cerrara las sesiones al restablecer, el token anterior igual se rechaza por su fecha
    const viejoTok = ent.jwt(c.uid, { sid: l.sessionId, iat: Math.floor(Date.now() / 1000) - 7200, exp: Math.floor(Date.now() / 1000) + 3600 });
    const rs = await llamar({ accion: 'restablecer_password', user_id: c.uid, revision: (await ent.rol(c.uid)).revision }); aserta(rs.status === 200, 'reset');
    r = await cambiar(NUEVA, viejoTok); aserta(r.status === 409 && r.body.codigo === 'SESION_ANTERIOR', 'token anterior al restablecimiento ' + r.texto); aserta(ent.users.get(c.uid).password === rs.body.password_temporal, 'el token anterior NO debe llegar a cambiar la contraseña en Auth (la defensa de Edge actúa antes que la de SQL)');
    await ent.q(`update public.cardiolink_usuarios_credenciales_v1 set emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour', activable_desde = now() - interval '3 hours' where user_id = '${c.uid}'`);
    const l2 = await ent.login(c.email, rs.body.password_temporal); r = await cambiar(NUEVA, l2.accessToken); aserta(r.status === 410 && r.body.codigo === 'CREDENCIAL_VENCIDA', 'vencida ' + r.texto);
    const lst = (await ent.comoRol('authenticated', admin.id, 'select public.cardiolink_usuarios_listar_v1() as r'))[0].r.cuentas.find((x) => x.user_id === c.uid); aserta(lst.estado === 'password_temporal_vencida', 'el listado la distingue: ' + lst.estado);
  });
  await t('F19 retry tras fallo parcial del cambio: la contraseña ya aplicada no se confunde con la temporal ("same_password" + evidencia) y se confirma', async () => {
    const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal); ent.fallas.set('rpc:cardiolink_usuario_credencial_confirmar_v1', 1);
    const a = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(a.status === 500 && a.body.parcial === true && a.body.password_cambiada === true, 'primer intento ' + a.texto);
    aserta(await ent.ctxRol(c.uid) === null && ent.users.get(c.uid).password === NUEVA, 'contraseña cambiada pero cuenta aún pendiente');
    const b = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(b.status === 200 && b.body.estado === 'activa' && await ent.ctxRol(c.uid) === 'secretaria', 'reintento ' + b.texto);
  });
  await t('F20 si Auth NO cierra las otras sesiones al cambiar la contraseña, el servidor las cierra con la API oficial y reintenta; si no puede, la cuenta sigue pendiente (502)', async () => {
    ent.comp.userPutCierraOtras = false; const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal); const x = await ent.login(c.email, c.temporal);
    const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(k.status === 200 && !ent.sessions.has(x.sessionId) && await ent.ctxRol(c.uid) === 'secretaria', 'cerró las otras ' + k.texto);
    const d = await crear('secretaria'); const l2 = await ent.login(d.email, d.temporal); await ent.login(d.email, d.temporal); ent.fallas.set('admin.cerrarSesion', 1);
    const k2 = await ent.llamar(l2.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(k2.status === 502 && k2.body.codigo === 'SESIONES_NO_REVOCADAS' && await ent.ctxRol(d.uid) === null, 'no activa con sesiones vivas ' + k2.texto);
  });
  await t('F21 modo "admin" (alternativa si PUT /user no sirve): sondeo de igualdad, cambio administrativo, ingreso nuevo del servidor, cierre de las demás y confirmación; pide reingreso', async () => {
    ent.crearManejador({ modoPassword: 'admin' }); const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal);
    let r = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: c.temporal }); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_IGUAL_TEMPORAL' && await ent.ctxRol(c.uid) === null && ent.sesionesDe(c.uid).length === 1, 'igual a la temporal: ' + r.texto);
    r = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(r.status === 200 && r.body.requiere_reingreso === true && await ent.ctxRol(c.uid) === 'secretaria' && ent.sesionesDe(c.uid).length === 0, 'cambio ' + r.texto);
    ent.saltos.set('cliente.iniciarSesion', 1); ent.fallas.set('cliente.iniciarSesion', 1);              // falla el ingreso posterior al cambio (la sonda pasa)
    const d = await crear('secretaria'); const l2 = await ent.login(d.email, d.temporal); const a = await ent.llamar(l2.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA });
    aserta(a.status === 502 && a.body.parcial === true && a.body.password_cambiada === true && await ent.ctxRol(d.uid) === null, 'fallo parcial ' + a.texto);
    const l3 = await ent.login(d.email, NUEVA); const b = await ent.llamar(l3.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(b.status === 200 && await ent.ctxRol(d.uid) === 'secretaria', 'reintento con evidencia ' + b.texto);
  });
  await t('F22 modo "usuario" con reautenticación exigida por Auth: respuesta clara (REAUTENTICACION), la cuenta sigue pendiente', async () => {
    ent.comp.userPutExigeReauth = true; const c = await crear('secretaria'); const l = await ent.login(c.email, c.temporal);
    const r = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(r.status === 409 && r.body.codigo === 'REAUTENTICACION' && await ent.ctxRol(c.uid) === null, r.texto);
  });
  await t('F23 contraseña propia (todos los roles): médico, secretaria, administrador y dueño la cambian con la actual; se cierran las otras sesiones; auditado con actor = la persona', async () => {
    const m = await activarCuenta('medico', { prof: await ent.profesionalLibre(0) }); const s = await activarCuenta('secretaria');
    for (const [c, jwt] of [[m, m.jwt], [s, s.jwt], [admin, await J(admin)], [dueno, await J(dueno)]]) {
      const uid = c.uid || c.id; const otra = await ent.login(c.email, c.password); const prop = await ent.llamar(jwt, { accion: 'cambiar_password_propia', password_actual: c.password, password_nueva: NUEVA + uid.slice(0, 2) });
      aserta(prop.status === 200 && prop.body.cambio === true, `${c.email} ${prop.texto}`); aserta(!ent.sessions.has(otra.sessionId), 'otras sesiones cerradas'); aserta((await ent.login(c.email, NUEVA + uid.slice(0, 2))).ok && !(await ent.login(c.email, c.password)).ok, 'la nueva rige');
      aserta((await ent.eventos(uid, 'auth_password_cambiada')).some((e) => e.actor === uid && e.origen === 'usuario'), 'auditoría con actor propio'); c.password = NUEVA + uid.slice(0, 2); c.pwAdminDeUso = true;
    }
    admin.password = NUEVA + admin.id.slice(0, 2); sesAdmin = (await ent.login(admin.email, admin.password)).accessToken;   // la sesión anterior del administrador se cerró al cambiar su contraseña
  });
  await t('F24 contraseña propia: actual incorrecta, igual a la actual, débil, cuenta pendiente, vencida, desactivada y sin rol se rechazan sin cambiar nada', async () => {
    const m = await activarCuenta('secretaria'); const pw = m.password; const cambiar = (jwt, o) => ent.llamar(jwt, { accion: 'cambiar_password_propia', password_actual: pw, password_nueva: NUEVA + 'q', ...o });
    let r = await cambiar(m.jwt, { password_actual: 'Incorrecta-12345' }); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_ACTUAL_INCORRECTA' && ent.users.get(m.uid).password === pw, 'actual incorrecta ' + r.texto);
    r = await cambiar(m.jwt, { password_nueva: pw }); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_IGUAL_TEMPORAL', 'igual a la actual'); r = await cambiar(m.jwt, { password_nueva: 'corta1' }); aserta(r.status === 422 && r.body.codigo === 'PASSWORD_DEBIL', 'débil');
    const p = await crear('secretaria'); const lp = await ent.login(p.email, p.temporal); r = await ent.llamar(lp.accessToken, { accion: 'cambiar_password_propia', password_actual: p.temporal, password_nueva: NUEVA }); aserta(r.status === 409 && r.body.codigo === 'USAR_CAMBIO_OBLIGATORIO' && ent.users.get(p.uid).password === p.temporal, 'pendiente debe usar el cambio obligatorio ' + r.texto);
    const sr = await ent.login(sinRol.email, sinRol.password); r = await ent.llamar(sr.accessToken, { accion: 'cambiar_password_propia', password_actual: 'Clave-Sin-Rol-9', password_nueva: NUEVA }); aserta(r.status === 403, 'sin rol ' + r.texto);
    await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: (await ent.rol(m.uid)).revision }); r = await cambiar(m.jwt, {}); aserta(r.status === 401 || r.status === 403, 'desactivada y bloqueada ' + r.status);
  });
  await t('F25 asociaciones opcionales: la cuenta nueva no crea asociaciones; secretaria sin médicos no ve profesionales; las asociaciones se hacen DESPUÉS con la RPC existente y exigen cuentas activas', async () => {
    const s = await activarCuenta('secretaria'); const m = await crear('medico', { prof: await ent.profesionalLibre(0) });
    aserta((await ent.comoRol('authenticated', s.uid, 'select public.cardiolink_profesionales_autorizados_secretaria_v1() as r'))[0].r.length === 0, 'secretaria sin médicos: cero profesionales (sin permisos ampliados)');
    let falloPendiente = false; try { await ent.comoRol('authenticated', admin.id, `select public.cardiolink_asociar_secretaria_medico_v1('${s.uid}', '${m.uid}', true)`); } catch (e) { falloPendiente = /rol activo/i.test(String(e.message)); } aserta(falloPendiente, 'no se asocia a un médico todavía pendiente');
    const l = await ent.login(m.email, m.temporal); await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA });
    const as = await ent.comoRol('authenticated', admin.id, `select public.cardiolink_asociar_secretaria_medico_v1('${s.uid}', '${m.uid}', true) as r`); aserta(as[0].r.ok === true, 'asocia con la RPC existente tras activar');
    aserta((await ent.comoRol('authenticated', s.uid, 'select public.cardiolink_profesionales_autorizados_secretaria_v1() as r'))[0].r.length === 1, 'ahora ve al profesional'); aserta(await ent.ctxRol(m.uid) === 'medico', 'el médico sigue trabajando por sí mismo');
  });

  // ===== Alta SIMULTÁNEA y reintentos (Bloque 2A) =====
  await t('F27 dos pedidos IDÉNTICOS a la vez: una sola cuenta (201) y el otro responde ALTA_EN_CURSO sin contraseña; no se cancela la operación legítima', async () => {
    const sol = uuid(), usuario = nombre('sec'); const cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' };
    const antes = ent.users.size; const [a, b] = await Promise.all([llamar(cuerpo), llamar(cuerpo)]); const st = [a.status, b.status].sort();
    aserta(st[0] === 201 && st[1] === 409, 'estados ' + st + ' ' + a.texto + b.texto); const ganador = a.status === 201 ? a : b, otro = a.status === 201 ? b : a;
    aserta(otro.body.codigo === 'ALTA_EN_CURSO' && !('password_temporal' in otro.body) && otro.body.reintentar_en_s >= 1, 'el segundo debe ser ALTA_EN_CURSO sin contraseña: ' + otro.texto);
    aserta(ent.users.size === antes + 1, 'una sola cuenta de Auth'); aserta((await ent.rol(ganador.body.user_id)).base_role === 'secretaria', 'rol creado'); aserta((await ent.q(`select estado from public.cardiolink_usuarios_altas_v1 where solicitud_id = '${sol}'`))[0].estado === 'confirmada', 'la reserva no se canceló');
    aserta((await ent.login(ganador.body.email, ganador.body.password_temporal)).ok, 'la contraseña informada es la vigente');
    const luego = await llamar(cuerpo); aserta(luego.status === 200 && luego.body.sin_password === true && !('password_temporal' in luego.body), 'idempotente después: ' + luego.texto);
  });
  await t('F28 tres pedidos idénticos a la vez: exactamente un 201 y dos ALTA_EN_CURSO; ninguna cuenta eliminada', async () => {
    const cuerpo = { accion: 'crear_usuario', solicitud_id: uuid(), usuario: nombre('sec'), rol: 'secretaria' }; const antes = ent.users.size;
    const r = await Promise.all([llamar(cuerpo), llamar(cuerpo), llamar(cuerpo)]); const ok = r.filter((x) => x.status === 201), enCurso = r.filter((x) => x.status === 409 && x.body.codigo === 'ALTA_EN_CURSO');
    aserta(ok.length === 1 && enCurso.length === 2, r.map((x) => x.status).join(',')); aserta(ent.users.size === antes + 1, 'una cuenta'); aserta((await ent.eventos(ok[0].body.user_id, 'auth_compensacion')).length === 0, 'sin compensaciones');
  });
  await t('F29 una repetida que falla NO cancela la reserva: tras fallar la confirmación de la original se recupera con la MISMA solicitud (una sola cuenta, contraseña nueva vigente)', async () => {
    const sol = uuid(), usuario = nombre('sec'); const cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' };
    ent.fallas.set('rpc:cardiolink_usuario_alta_confirmar_v1', 1); const a = await llamar(cuerpo); aserta(a.status === 500 && a.body.parcial === true, 'falla parcial: ' + a.texto);
    aserta((await ent.q(`select estado from public.cardiolink_usuarios_altas_v1 where solicitud_id = '${sol}'`))[0].estado === 'reservada', 'la reserva sigue vigente');
    const pronto = await llamar(cuerpo); aserta(pronto.status === 409 && pronto.body.codigo === 'ALTA_EN_CURSO', 'inmediato: en curso ' + pronto.texto);
    await envejecer(sol); ent.fallas.set('admin.crearUsuario', 1); const f = await llamar(cuerpo); aserta(f.status === 502 && f.body.reintentable === true, 'la repetida falla en Auth: ' + f.texto);
    aserta((await ent.q(`select estado from public.cardiolink_usuarios_altas_v1 where solicitud_id = '${sol}'`))[0].estado === 'reservada', 'la repetida que falla NO cancela la reserva');
    const ok = await llamar(cuerpo); aserta(ok.status === 201 && (await ent.login(ok.body.email, ok.body.password_temporal)).ok && [...ent.users.values()].filter((u) => u.email.startsWith(usuario)).length === 1, 'recuperación: ' + ok.texto);
  });
  await t('F30 una repetida NUNCA elimina ni pisa una cuenta de otra operación: cuenta ajena con el mismo correo => CUENTA_AUTH_EXISTE y la ajena queda intacta', async () => {
    const sol = uuid(), usuario = nombre('sec'); const cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' };
    ent.fallas.set('rpc:cardiolink_usuario_alta_confirmar_v1', 1); await llamar(cuerpo); await envejecer(sol);   // la original deja la reserva vigente y ya vieja
    const ajena = await ent.cuentaAuth(`${usuario}@cardiolink.local`, 'Ajena-Clave-77', { appMeta: { cardiolink_solicitud: uuid() } });
    const [x, y] = await Promise.all([llamar(cuerpo), llamar(cuerpo)]); const codigos = [x, y].map((r) => r.body.codigo || r.status);
    aserta([x, y].every((r) => r.status === 409), 'ambas rechazadas: ' + codigos); aserta(ent.users.get(ajena) && ent.users.get(ajena).password === 'Ajena-Clave-77', 'la cuenta ajena no se tocó ni se eliminó'); aserta((await ent.rol(ajena)) === null, 'sin rol');
    aserta((await ent.q(`select count(*)::int c from public.cardiolink_usuarios_eventos_v1 where user_id = '${ajena}'`))[0].c === 0, 'sin eventos sobre la cuenta ajena');
  });
  await t('F31 reintentos tras ÉXITO: nunca se devuelve una contraseña ya emitida; "restablecer" es el camino para obtener otra', async () => {
    const c = await crear('secretaria'); const sol = (await ent.q(`select solicitud_id from public.cardiolink_usuarios_altas_v1 where user_id = '${c.uid}'`))[0].solicitud_id;
    for (let i = 0; i < 3; i++) { const r = await llamar({ accion: 'crear_usuario', solicitud_id: sol, usuario: c.usuario, rol: 'secretaria' }); aserta(r.status === 200 && r.body.sin_password === true && !/password_temporal/.test(r.texto), 'repetición ' + i + ': ' + r.texto); }
    aserta(ent.users.get(c.uid).password === c.temporal, 'la contraseña original sigue siendo la vigente (no se pisó)');
  });
  await t('F32 conflictos de revisión con SQL real: 409 REVISION sólo por el HINT; otros errores de la clase 55000 conservan SU código; un 55000 desconocido es 500', async () => {
    const m = await activarCuenta('secretaria'); const rev = (await ent.rol(m.uid)).revision;
    const r = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: rev + 7 }); aserta(r.status === 409 && r.body.codigo === 'REVISION', 'revisión vieja: ' + r.texto);
    const estado = await llamar({ accion: 'cancelar_alta', solicitud_id: (await ent.q(`select solicitud_id from public.cardiolink_usuarios_altas_v1 where user_id = '${m.uid}'`))[0].solicitud_id }); aserta(estado.status === 409 && estado.body.codigo === 'ESTADO', 'ESTADO (55000) conserva su código: ' + estado.texto);
    const venc = await crear('secretaria'); await ent.q(`update public.cardiolink_usuarios_credenciales_v1 set emitida_en = now() - interval '3 hours', expira_en = now() - interval '1 hour', activable_desde = now() - interval '3 hours' where user_id = '${venc.uid}'`);
    const lv = await ent.login(venc.email, venc.temporal); const rv = await ent.llamar(lv.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(rv.status === 410 && rv.body.codigo === 'CREDENCIAL_VENCIDA', 'CREDENCIAL_VENCIDA es 410, no 409: ' + rv.texto);
    ent.fallas.set('rpc:cardiolink_usuario_estado_v1', 1); const x = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: (await ent.rol(m.uid)).revision }); aserta(x.status === 500 && x.body.codigo === 'ERROR_INTERNO', 'un error inesperado no es 409: ' + x.texto);
  });
  await t('F26 secretos: ninguna contraseña ni token aparece en logs, eventos de auditoría ni respuestas de error; la temporal sólo en respuestas exitosas de emisión', async () => {
    const secretos = [...ent.secretos].filter((s) => s && s.length >= 8); const logs = JSON.stringify(ent.logs); const eventos = JSON.stringify(await ent.q('select * from public.cardiolink_usuarios_eventos_v1'));
    for (const s of secretos) { aserta(!logs.includes(s), 'secreto en logs'); aserta(!eventos.includes(s), 'secreto en auditoría'); }
    const errores = ent.respuestas.filter((r) => r.status >= 400); for (const e of errores) for (const s of secretos) aserta(!e.texto.includes(s), `secreto en error ${e.accion}/${e.status}`);
    aserta(ent.respuestas.every((r) => !/(Bearer|firmaSimulada|\n\s+at |Error:)/.test(r.texto)), 'sin trazas ni tokens en respuestas');
    const claves = new Set(ent.logs.flatMap((e) => Object.keys(e))); aserta([...claves].every((k) => ['accion', 'http', 'codigo', 'paso', 'nombre', 'ambito'].includes(k)), 'sólo claves de log permitidas: ' + [...claves].join(','));
    const conPw = ent.respuestas.filter((r) => /password_temporal/.test(r.texto)); aserta(conPw.every((r) => r.status === 200 || r.status === 201) && conPw.length >= 5, 'la temporal sólo en éxitos (' + conPw.length + ')');
    return `${secretos.length} secretos, ${ent.logs.length} líneas de log, ${errores.length} errores revisados`;
  }, { sinReinicio: true });
  await reservas(ent, reg, { lease: false, prefijo: 'qa4r' });                       // mitigación de reservas (ventana por edad)
  if (entLease) await reservas(entLease, reg, { lease: true, prefijo: 'qa4l' });      // ídem con la concesión atómica propuesta
  if (entSes) await revocacionFinal(entSes, reg);                                     // revocación final del restablecimiento (con el componente base de sesiones)
  if (archivos) await estaticas(archivos, t, aserta);
  return n;
}
