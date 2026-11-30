// QA REAL de admin-users contra STAGING (Bloque 2). SOLO para STAGING y SOLO con cuentas sintéticas qa2r_*.
// No contiene claves: la página que lo carga (fuera del repositorio) le pasa { url, anon } (clave PUBLICABLE) y el dueño de STAGING inicia sesión él mismo.
// Reglas: nunca imprime contraseñas ni tokens; los resultados son códigos de estado y banderas. Las cuentas reales sólo se usan para iniciar sesión (dueño) y NUNCA son objetivo.
export function crearQA(cfg) {
  const base = cfg.url, anon = cfg.anon;
  const S = { cuentas: {}, owner: null, res: [] };
  const hdr = (jwt, extra = {}) => ({ apikey: anon, Authorization: 'Bearer ' + (jwt || anon), 'Content-Type': 'application/json', ...extra });
  const J = async (r) => { const texto = await r.text(); let body = null; try { body = texto ? JSON.parse(texto) : null; } catch (_e) { /* no JSON */ } return { status: r.status, body, texto: texto.slice(0, 300), headers: r.headers }; };
  const claims = (t) => { try { return JSON.parse(atob(t.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))); } catch (_e) { return {}; } };
  const dormir = (ms) => new Promise((r) => setTimeout(r, ms));
  const uuid = () => crypto.randomUUID();
  const rec = (id, ok, detalle) => { const r = { id, ok: !!ok, detalle: detalle === undefined ? '' : String(detalle).slice(0, 220) }; S.res.push(r); return r; };

  // ---- Auth (con el rol de la persona; clave publicable) ----
  const A = {
    signIn: (email, password) => fetch(`${base}/auth/v1/token?grant_type=password`, { method: 'POST', headers: hdr(), body: JSON.stringify({ email, password }) }).then(J),
    refresh: (rt) => fetch(`${base}/auth/v1/token?grant_type=refresh_token`, { method: 'POST', headers: hdr(), body: JSON.stringify({ refresh_token: rt }) }).then(J),
    user: (jwt) => fetch(`${base}/auth/v1/user`, { headers: hdr(jwt) }).then(J),
    put: (jwt, body) => fetch(`${base}/auth/v1/user`, { method: 'PUT', headers: hdr(jwt), body: JSON.stringify(body) }).then(J),
    logout: (jwt, scope) => fetch(`${base}/auth/v1/logout?scope=${scope}`, { method: 'POST', headers: hdr(jwt) }).then(J)
  };
  const fn = (jwt, cuerpo, extra) => fetch(`${base}/functions/v1/admin-users`, { method: 'POST', headers: hdr(jwt, extra), body: typeof cuerpo === 'string' ? cuerpo : JSON.stringify(cuerpo) }).then(J);
  const rpc = (jwt, nombre, args) => fetch(`${base}/rest/v1/rpc/${nombre}`, { method: 'POST', headers: hdr(jwt), body: JSON.stringify(args || {}) }).then(J);
  const rest = (jwt, path) => fetch(`${base}/rest/v1/${path}`, { headers: hdr(jwt) }).then(J);
  const stor = (jwt, ruta, init = {}) => fetch(`${base}/storage/v1/${ruta}`, { headers: hdr(jwt), ...init }).then(async (r) => ({ status: r.status, headers: r.headers, texto: (await r.text()).slice(0, 200) }));

  async function login(email, pw) {
    const r = await A.signIn(email, pw);
    if (r.status !== 200 || !r.body || !r.body.access_token) return { ok: false, status: r.status, codigo: r.body && (r.body.error_code || r.body.code), body: r.body };
    const c = claims(r.body.access_token);
    return { ok: true, status: 200, at: r.body.access_token, rt: r.body.refresh_token, sid: c.session_id, iat: c.iat, exp: c.exp, sub: c.sub };
  }
  // Renueva el token del dueño antes de que venza (la sesión del dueño es la que escribió su contraseña en la página).
  async function jwtDueno() {
    const o = S.owner; if (!o) throw new Error('El dueño no inició sesión'); const c = claims(o.at);
    if (c.exp - Math.floor(Date.now() / 1000) < 120) { const r = await A.refresh(o.rt); if (r.status === 200) { o.at = r.body.access_token; o.rt = r.body.refresh_token; try { sessionStorage.setItem('qa_owner', JSON.stringify({ at: o.at, rt: o.rt })); } catch (_e) { /* sin sessionStorage */ } } else throw new Error('No se pudo renovar la sesión del dueño'); }
    return o.at;
  }
  const admin = async (cuerpo) => fn(await jwtDueno(), cuerpo);
  const PW_NUEVA = (n) => 'Qa2r-Clave-' + n + '-Xz9';
  const estadoDe = async (uid) => { const r = await rpc(await jwtDueno(), 'cardiolink_usuarios_listar_v1'); const c = r.body && r.body.cuentas ? r.body.cuentas.find((x) => x.user_id === uid) : null; return c ? { estado: c.estado, activo: c.activo, revision: c.revision, auth: c.auth, credencial: c.credencial, asociaciones: c.asociaciones } : null; };
  const revDe = async (uid) => (await estadoDe(uid)).revision;
  const ctx = async (jwt) => { const r = await rpc(jwt, 'cardiolink_ctx_rol_v1'); return { status: r.status, rol: r.body === null ? null : r.body }; };
  // Alta completa de una cuenta sintética: crea (función real), ingresa con la temporal, cambia la contraseña obligatoria -> activa.
  async function altaActiva(nombre, rol, prof) {
    const cuerpo = { accion: 'crear_usuario', solicitud_id: uuid(), usuario: nombre, rol, ...(prof ? { professional_id: prof } : {}) };
    const a = await admin(cuerpo); if (a.status !== 201) return { ok: false, paso: 'alta', a };
    const temp = a.body.password_temporal; const l = await login(a.body.email, temp); if (!l.ok) return { ok: false, paso: 'login', l };
    const k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA(nombre.split('_').pop()) });
    const cta = { nombre, email: a.body.email, uid: a.body.user_id, pw: PW_NUEVA(nombre.split('_').pop()), rol, solicitud: cuerpo.solicitud_id };
    S.cuentas[nombre] = cta; return { ok: k.status === 200 && k.body && k.body.estado === 'activa', paso: 'cambio', k, cta, l };
  }

  const fases = {};
  // ======================= B · tubería real: JWT, origen, esquema, límites (sin cuentas nuevas) =======================
  fases.B = async () => {
    const dueno = await jwtDueno(); const sol = uuid();
    let r = await fn(dueno, { accion: 'cancelar_alta', solicitud_id: sol }); rec('B1 el JWT real del dueño es aceptado (error de NEGOCIO, no de sesión)', [404, 409, 422].includes(r.status) && !['SIN_SESION', 'SESION_INVALIDA', 'ACCESO_DENEGADO'].includes(r.body && r.body.codigo), `${r.status} ${r.body && r.body.codigo}`);
    r = await fetch(`${base}/functions/v1/admin-users`, { method: 'POST', headers: { apikey: anon, 'Content-Type': 'application/json' }, body: '{}' }).then(J); rec('D1 sin JWT → 401 SIN_SESION', r.status === 401 && r.body.codigo === 'SIN_SESION', `${r.status} ${r.body && r.body.codigo}`);
    r = await fn('aaa.bbb.ccc-0123456789012345', { accion: 'cancelar_alta', solicitud_id: sol }); rec('D2 JWT inválido → 401', r.status === 401 && r.body.codigo === 'SESION_INVALIDA', `${r.status}`);
    r = await fn(anon, { accion: 'cancelar_alta', solicitud_id: sol }); rec('D2 la clave publicable como JWT de usuario → 401', r.status === 401, `${r.status}`);
    const falso = dueno.split('.').slice(0, 2).join('.') + '.firmaFalsa123'; r = await fn(falso, { accion: 'cancelar_alta', solicitud_id: sol }); rec('D2 JWT del dueño con la firma alterada → 401', r.status === 401, `${r.status}`);
    r = await fetch(`${base}/functions/v1/admin-users`, { method: 'GET', headers: hdr(dueno) }).then(J); rec('D14 método GET → 405', r.status === 405, `${r.status}`);
    for (const [nom, cuerpo] of [['acción inventada', { accion: 'borrar_usuario' }], ['acción heredada __proto__', { accion: '__proto__' }], ['actor en el cuerpo', { accion: 'cancelar_alta', solicitud_id: sol, actor: sol }], ['rol owner', { accion: 'crear_usuario', solicitud_id: sol, usuario: 'qa2r_x', rol: 'owner' }],
      ['rol admin', { accion: 'crear_usuario', solicitud_id: sol, usuario: 'qa2r_x', rol: 'admin' }], ['uuid inválido', { accion: 'cancelar_alta', solicitud_id: 'no-uuid' }], ['activo como texto', { accion: 'cambiar_estado', user_id: sol, activo: 'true', revision: 1 }], ['revisión negativa', { accion: 'cambiar_estado', user_id: sol, activo: false, revision: -1 }],
      ['faltan campos', { accion: 'crear_usuario', solicitud_id: sol }], ['restablecer sin activar', { accion: 'cambiar_estado', user_id: sol, activo: false, revision: 1, restablecer: true }]]) {
      r = await fn(dueno, cuerpo); rec('D14 esquema: ' + nom, r.status === 422, `${r.status} ${r.body && r.body.codigo}`);
    }
    r = await fn(dueno, '{no json'); rec('D14 JSON inválido → 422', r.status === 422, `${r.status}`);
    r = await fn(dueno, JSON.stringify({ accion: 'cancelar_alta', solicitud_id: sol, relleno: 'x'.repeat(5000) })); rec('D14 cuerpo > 4 KB → 413', r.status === 413, `${r.status}`);
    r = await fetch(`${base}/functions/v1/admin-users`, { method: 'POST', headers: { ...hdr(dueno), 'Content-Type': 'text/plain' }, body: '{}' }).then(J); rec('D14 Content-Type inválido → 422', r.status === 422, `${r.status}`);
    r = await fn(dueno, { accion: 'cancelar_alta', solicitud_id: sol }); rec('H cabeceras de respuesta: Cache-Control no-store', /no-store/.test(r.headers.get('cache-control') || ''), r.headers.get('cache-control'));
    return S.res;
  };

  // ======================= C · funcional con Auth real =======================
  fases.C = async () => {
    const PROF = cfg.profMedico;                      // profesional libre del catálogo para el médico sintético (NO humberto_drago)
    // C1 alta de médico SIN secretaria
    const sol1 = uuid(); let a = await admin({ accion: 'crear_usuario', solicitud_id: sol1, usuario: 'qa2r_med1', rol: 'medico', professional_id: PROF });
    rec('C1 alta de médico: 201 con contraseña temporal una vez, estado pendiente', a.status === 201 && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(a.body.password_temporal || '') && a.body.estado === 'pendiente_cambio_password', `${a.status} ${a.body && a.body.codigo}`);
    if (a.status !== 201) return S.res;
    const med = { nombre: 'qa2r_med1', email: a.body.email, uid: a.body.user_id, temp: a.body.password_temporal, rol: 'medico', solicitud: sol1 }; S.cuentas.qa2r_med1 = med;
    // C3 alta duplicada (misma solicitud; mismo usuario con otra solicitud; mismo profesional con otro usuario)
    let d = await admin({ accion: 'crear_usuario', solicitud_id: sol1, usuario: 'qa2r_med1', rol: 'medico', professional_id: PROF }); rec('C3 reintento de la MISMA solicitud: idempotente y sin contraseña', d.status === 200 && d.body.repetida === true && d.body.sin_password === true && !('password_temporal' in d.body), `${d.status}`);
    d = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_med1', rol: 'medico', professional_id: PROF }); rec('C3 mismo usuario con otra solicitud → 409', d.status === 409, `${d.status} ${d.body.codigo}`);
    d = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_med1b', rol: 'medico', professional_id: PROF }); rec('D duplicar profesional → 409 (ocupado/alta en curso)', d.status === 409 && ['PROFESIONAL_OCUPADO', 'ALTA_EN_CURSO'].includes(d.body.codigo), `${d.status} ${d.body.codigo}`);
    d = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_sec_con_prof', rol: 'secretaria', professional_id: PROF }); rec('D secretaria con profesional → 422', d.status === 422, `${d.status} ${d.body.codigo}`);
    d = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_med_sin_prof', rol: 'medico' }); rec('D médico sin profesional → 422', d.status === 422, `${d.status} ${d.body.codigo}`);
    // C5/C6/C7 la temporal, la cuenta pendiente sin datos clínicos y el cambio obligatorio
    const l = await login(med.email, med.temp); rec('C5 ingreso con la contraseña temporal', l.ok, l.status);
    const c0 = await ctx(l.at); rec('C6 cuenta PENDIENTE: sin rol efectivo (no accede a datos clínicos)', c0.rol === null, JSON.stringify(c0));
    const p0 = await rest(l.at, 'cardiolink_pacientes?select=id&limit=1'); rec('C6 pendiente: lectura del padrón sin filas', p0.status === 200 ? Array.isArray(p0.body) && p0.body.length === 0 : [401, 403].includes(p0.status), `${p0.status} filas=${Array.isArray(p0.body) ? p0.body.length : '-'}`);
    let k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: med.temp }); rec('C7 contraseña igual a la temporal → 422 PASSWORD_IGUAL_TEMPORAL', k.status === 422 && k.body.codigo === 'PASSWORD_IGUAL_TEMPORAL', `${k.status} ${k.body.codigo}`);
    k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: 'corta1' }); rec('C7 contraseña débil → 422', k.status === 422 && k.body.codigo === 'PASSWORD_DEBIL', `${k.status} ${k.body.codigo}`);
    rec('C7 tras los rechazos la cuenta sigue pendiente', (await ctx(l.at)).rol === null, '');
    k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('med1') }); rec('C6 cambio obligatorio → 200 estado activa', k.status === 200 && k.body.estado === 'activa', `${k.status} ${k.body.codigo || k.body.estado}`);
    med.pw = PW_NUEVA('med1');
    rec('C8 ACTIVA: el médico trabaja SIN secretaria (rol efectivo medico)', (await ctx(l.at)).rol === 'medico', '');
    rec('C6 la temporal ya no ingresa y la nueva sí', !(await login(med.email, med.temp)).ok && (await login(med.email, med.pw)).ok, '');
    // C2 alta de secretaria sin médicos asociados
    const s1 = await altaActiva('qa2r_sec1', 'secretaria'); rec('C2 alta + cambio de secretaria → activa', s1.ok, s1.paso);
    if (s1.ok) { const ls = await login(s1.cta.email, s1.cta.pw); const aut = await rpc(ls.at, 'cardiolink_profesionales_autorizados_secretaria_v1'); rec('C2 secretaria SIN médicos asociados: cero profesionales autorizados (sin permisos ampliados)', aut.status === 200 && Array.isArray(aut.body) && aut.body.length === 0, `${aut.status} ${JSON.stringify(aut.body).slice(0, 60)}`); }
    // C14 asociar DESPUÉS de activar (RPC existente) y C15 conservar al desactivar
    if (s1.ok) {
      const dueno = await jwtDueno(); const asoc = await rpc(dueno, 'cardiolink_asociar_secretaria_medico_v1', { p_secretaria_user_id: s1.cta.uid, p_medico_user_id: med.uid, p_activo: true });
      rec('C14 asociar con la RPC existente tras activar', asoc.status === 200, `${asoc.status} ${asoc.texto.slice(0, 80)}`);
      const ls = await login(s1.cta.email, s1.cta.pw); const aut = await rpc(ls.at, 'cardiolink_profesionales_autorizados_secretaria_v1'); rec('C14 ahora la secretaria ve al profesional del médico', aut.status === 200 && Array.isArray(aut.body) && aut.body.includes(PROF), JSON.stringify(aut.body));
      const lst0 = await rpc(dueno, 'cardiolink_listar_asociaciones_v1'); const n0 = JSON.stringify(lst0.body).length;
      // C9/C10 desactivar y C15 asociaciones conservadas
      const rv = await revDe(s1.cta.uid); const des = await admin({ accion: 'cambiar_estado', user_id: s1.cta.uid, activo: false, revision: rv, motivo: 'QA desactivación' });
      rec('C9 desactivar → 200 desactivada', des.status === 200 && des.body.estado === 'desactivada', `${des.status} ${des.body.codigo || des.body.estado}`);
      const lst1 = await rpc(dueno, 'cardiolink_listar_asociaciones_v1'); rec('C15 las asociaciones se conservan al desactivar', JSON.stringify(lst1.body).length === n0 && lst1.status === 200, `${lst1.status}`);
      rec('C9 desactivada: ya no ingresa (bloqueada en Auth)', !(await login(s1.cta.email, s1.cta.pw)).ok, '');
      const rv2 = await revDe(s1.cta.uid); const rea = await admin({ accion: 'cambiar_estado', user_id: s1.cta.uid, activo: true, revision: rv2 });
      rec('C10 reactivar → 200 activa (sin cambio de contraseña)', rea.status === 200 && rea.body.estado === 'activa', `${rea.status} ${rea.body.codigo || rea.body.estado}`);
      const l2 = await login(s1.cta.email, s1.cta.pw); rec('C10 reactivada: ingresa y recupera el acceso y sus asociaciones', l2.ok && (await ctx(l2.at)).rol === 'secretaria' && (await rpc(l2.at, 'cardiolink_profesionales_autorizados_secretaria_v1')).body.includes(PROF), '');
      // C11 restablecimiento
      const rv3 = await revDe(s1.cta.uid); const rs = await admin({ accion: 'restablecer_password', user_id: s1.cta.uid, revision: rv3, motivo: 'QA restablecimiento' });
      rec('C11 restablecer → 200 pendiente con contraseña temporal', rs.status === 200 && rs.body.estado === 'pendiente_cambio_password' && !!rs.body.password_temporal, `${rs.status} ${rs.body.codigo || ''}`);
      rec('C11 la sesión previa se cerró y la contraseña vieja no ingresa', !(await login(s1.cta.email, s1.cta.pw)).ok && (await A.refresh(l2.rt)).status >= 400, '');
      const l3 = await login(s1.cta.email, rs.body.password_temporal); rec('C11 ingresa con la temporal; sin acceso hasta cambiarla', l3.ok && (await ctx(l3.at)).rol === null, '');
      const k2 = await fn(l3.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('sec1b') }); rec('C11 cambio obligatorio tras restablecer → activa', k2.status === 200 && k2.body.estado === 'activa', `${k2.status} ${k2.body.codigo || ''}`); s1.cta.pw = PW_NUEVA('sec1b');
      // C12 contraseña propia
      const l4 = await login(s1.cta.email, s1.cta.pw); const l4b = await login(s1.cta.email, s1.cta.pw);
      let p = await fn(l4.at, { accion: 'cambiar_password_propia', password_actual: 'Incorrecta-123456', password_nueva: PW_NUEVA('sec1c') }); rec('C12 contraseña actual incorrecta → 422', p.status === 422 && p.body.codigo === 'PASSWORD_ACTUAL_INCORRECTA', `${p.status} ${p.body.codigo}`);
      p = await fn(l4.at, { accion: 'cambiar_password_propia', password_actual: s1.cta.pw, password_nueva: s1.cta.pw }); rec('C12 igual a la actual → 422', p.status === 422, `${p.status} ${p.body.codigo}`);
      p = await fn(l4.at, { accion: 'cambiar_password_propia', password_actual: s1.cta.pw, password_nueva: PW_NUEVA('sec1c') }); rec('C12 cambio propio → 200', p.status === 200 && p.body.cambio === true, `${p.status} ${p.body.codigo || ''}`); s1.cta.pw = PW_NUEVA('sec1c');
      rec('C12 la contraseña nueva rige; las otras sesiones se cerraron; la sesión actual conserva acceso', (await login(s1.cta.email, s1.cta.pw)).ok && (await A.refresh(l4b.rt)).status >= 400 && (await ctx(l4.at)).rol === 'secretaria', '');
    }
    return S.res;
  };

  // ======================= I0/I · incorporación de cuentas Auth PREEXISTENTES (sintéticas) =======================
  // I0 crea tres cuentas con la función y las deja en Auth; luego un SQL de datos (sobre filas sintéticas) les quita rol/credencial/alta para simularlas "preexistentes sin rol".
  fases.I0 = async () => {
    const out = {};
    for (const n of ['qa2r_orf1', 'qa2r_orf2', 'qa2r_orf3']) {
      const a = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: n, rol: 'secretaria' }); if (a.status !== 201) { rec('I0 alta ' + n, false, a.status); continue; }
      const l = await login(a.body.email, a.body.password_temporal); S.cuentas[n] = { nombre: n, email: a.body.email, uid: a.body.user_id, pw: a.body.password_temporal, at: l.at, rt: l.rt, sid: l.sid };
      out[n] = l.ok; await dormir(300);
    }
    return out;
  };
  fases.I = async () => {
    const o1 = S.cuentas.qa2r_orf1, o2 = S.cuentas.qa2r_orf2, o3 = S.cuentas.qa2r_orf3;
    const lst = await rpc(await jwtDueno(), 'cardiolink_usuarios_cuentas_sin_rol_v1'); const ids = lst.body && lst.body.cuentas ? lst.body.cuentas.map((c) => c.user_id) : [];
    rec('C4 el listado de cuentas de Auth SIN rol incluye las preexistentes (y sólo incorporables)', [o1, o2, o3].every((o) => ids.includes(o.uid)), `${lst.status} n=${ids.length}`);
    const sol = uuid(); let r = await admin({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: o1.uid, email_confirmado: 'otro@cardiolink.local', rol: 'secretaria' }); rec('C4 correo de confirmación equivocado → 422', r.status === 422 && r.body.codigo === 'CONFIRMACION_NO_COINCIDE', `${r.status} ${r.body.codigo}`);
    r = await admin({ accion: 'incorporar_cuenta', solicitud_id: sol, user_id: o1.uid, email_confirmado: o1.email.toUpperCase(), rol: 'secretaria' });
    rec('C4 incorporar SIN cambio forzado → 200 activa, sin tocar la contraseña', r.status === 200 && r.body.estado === 'activa' && !('password_temporal' in r.body), `${r.status} ${r.body.codigo || r.body.estado}`);
    rec('C4 la sesión y la contraseña previas siguen vigentes y ahora acceden como secretaria', (await ctx(o1.at)).rol === 'secretaria' && (await login(o1.email, o1.pw)).ok && (await A.refresh(o1.rt)).status === 200, '');
    r = await admin({ accion: 'incorporar_cuenta', solicitud_id: sol, user_id: o1.uid, email_confirmado: o1.email, rol: 'secretaria' }); rec('C4 repetir la misma solicitud es idempotente', r.status === 200 && r.body.repetida === true, `${r.status}`);
    r = await admin({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: o1.uid, email_confirmado: o1.email, rol: 'secretaria' }); rec('C4 incorporar una cuenta que ya tiene rol → 4xx sin cambios', r.status >= 400 && r.status < 500, `${r.status} ${r.body.codigo}`);
    r = await admin({ accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: o2.uid, email_confirmado: o2.email, rol: 'secretaria', forzar_cambio: true });
    rec('C4 incorporar CON cambio forzado → 200 pendiente y contraseña temporal nueva', r.status === 200 && r.body.estado === 'pendiente_cambio_password' && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(r.body.password_temporal || ''), `${r.status} ${r.body.codigo || r.body.estado}`);
    if (r.status === 200) {
      const tmp = r.body.password_temporal;
      rec('C4 forzado: sesiones previas cerradas, contraseña anterior inválida, sin acceso hasta cambiar', (await A.refresh(o2.rt)).status >= 400 && !(await login(o2.email, o2.pw)).ok, '');
      const l = await login(o2.email, tmp); rec('C4 forzado: ingresa con la temporal; sin acceso', l.ok && (await ctx(l.at)).rol === null, '');
      const k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('orf2') }); rec('C4 forzado: cambio obligatorio → activa', k.status === 200 && k.body.estado === 'activa', `${k.status} ${k.body.codigo || ''}`);
    }
    return S.res;
  };

  // ======================= J · cancelar alta (reserva creada por SQL del módulo, cancelada por la función) =======================
  fases.J = async (solicitudReservada) => {
    let r = await admin({ accion: 'cancelar_alta', solicitud_id: solicitudReservada }); rec('C13 cancelar una reserva vigente → 200 cancelada', r.status === 200 && r.body.estado === 'cancelada' && r.body.cambio === true, `${r.status} ${r.body.codigo || r.body.estado}`);
    r = await admin({ accion: 'cancelar_alta', solicitud_id: solicitudReservada }); rec('C13 cancelar de nuevo es idempotente', r.status === 200 && r.body.cambio === false, `${r.status}`);
    const c = S.cuentas.qa2r_med1; r = await admin({ accion: 'cancelar_alta', solicitud_id: c.solicitud }); rec('C13 una alta ya CONFIRMADA no se cancela → 409', r.status === 409 && r.body.codigo === 'ESTADO', `${r.status} ${r.body.codigo}`);
    r = await admin({ accion: 'crear_usuario', solicitud_id: solicitudReservada, usuario: 'qa2r_cancelada', rol: 'secretaria' }); rec('C13 una solicitud cancelada no se reutiliza → 409', r.status === 409, `${r.status} ${r.body.codigo}`);
    return S.res;
  };

  // ======================= D · seguridad con cuentas reales sintéticas =======================
  fases.D0 = async () => {   // cuentas para los negativos; D0b (SQL de datos) promueve adm1/own1 a admin/owner SINTÉTICOS
    const out = {};
    for (const [n, rol] of [['qa2r_adm1', 'secretaria'], ['qa2r_own1', 'secretaria'], ['qa2r_sec2', 'secretaria']]) { const a = await altaActiva(n, rol); out[n] = a.ok; }
    const p3 = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_pend1', rol: 'secretaria' }); const lp = await login(p3.body.email, p3.body.password_temporal);
    S.cuentas.qa2r_pend1 = { nombre: 'qa2r_pend1', email: p3.body.email, uid: p3.body.user_id, temp: p3.body.password_temporal, at: lp.at }; out.pend1 = lp.ok;
    const p4 = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_venc1', rol: 'secretaria' });
    S.cuentas.qa2r_venc1 = { nombre: 'qa2r_venc1', email: p4.body.email, uid: p4.body.user_id, temp: p4.body.password_temporal }; out.venc1 = p4.status === 201;
    return out;
  };
  const accionesAdmin = (objetivo, rev) => [{ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_nunca', rol: 'secretaria' }, { accion: 'cambiar_estado', user_id: objetivo, activo: false, revision: rev || 1 }, { accion: 'restablecer_password', user_id: objetivo, revision: rev || 1 }, { accion: 'cancelar_alta', solicitud_id: uuid() },
    { accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: objetivo, email_confirmado: 'x@cardiolink.local', rol: 'secretaria' }];
  fases.D = async () => {
    const med = S.cuentas.qa2r_med1, sec = S.cuentas.qa2r_sec1, orf3 = S.cuentas.qa2r_orf3, sec2 = S.cuentas.qa2r_sec2, adm = S.cuentas.qa2r_adm1, own = S.cuentas.qa2r_own1, pend = S.cuentas.qa2r_pend1, venc = S.cuentas.qa2r_venc1;
    const antes = JSON.stringify((await rpc(await jwtDueno(), 'cardiolink_usuarios_listar_v1')).body.cuentas.map((c) => [c.user_id, c.estado, c.activo, c.revision]));
    const bloque = async (nom, jwt, esp, codEsp) => { for (const c of accionesAdmin(sec.uid)) { const r = await fn(jwt, c); rec(`D ${nom} → ${c.accion}`, r.status === esp && (!codEsp || codEsp.includes(r.body.codigo)), `${r.status} ${r.body.codigo}`); } };
    await bloque('médico', (await login(med.email, med.pw)).at, 403, ['ACCESO_DENEGADO']);
    await bloque('secretaria', (await login(sec.email, sec.pw)).at, 403, ['ACCESO_DENEGADO']);
    await bloque('cuenta SIN rol', (await login(orf3.email, orf3.pw)).at, 403, ['ACCESO_DENEGADO']);
    await bloque('cuenta PENDIENTE de cambio', pend.at, 403, ['ACCESO_DENEGADO']);
    rec('D pendiente: cambiar_password_propia → 409 USAR_CAMBIO_OBLIGATORIO', (await fn(pend.at, { accion: 'cambiar_password_propia', password_actual: pend.temp, password_nueva: PW_NUEVA('xx') })).body.codigo === 'USAR_CAMBIO_OBLIGATORIO', '');
    let r = await fn((await login(orf3.email, orf3.pw)).at, { accion: 'cambiar_password_propia', password_actual: orf3.pw, password_nueva: PW_NUEVA('yy') }); rec('D cuenta sin rol: cambiar_password_propia → 403', r.status === 403, `${r.status} ${r.body.codigo}`);
    r = await fn((await login(orf3.email, orf3.pw)).at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('yy') }); rec('D cuenta sin rol: cambio obligatorio → 409 sin cambio pendiente', r.status === 409 && r.body.codigo === 'SIN_CAMBIO_PENDIENTE', `${r.status} ${r.body.codigo}`);
    // cuenta DESACTIVADA
    const t2 = (await login(sec2.email, sec2.pw)).at; const des = await admin({ accion: 'cambiar_estado', user_id: sec2.uid, activo: false, revision: await revDe(sec2.uid) }); rec('D desactivar sec2', des.status === 200, des.status);
    r = await fn(t2, accionesAdmin(sec.uid)[3]); rec('D cuenta DESACTIVADA con token vigente → la función lo rechaza (401)', r.status === 401, `${r.status} ${r.body.codigo}`);
    r = await fn(t2, { accion: 'cambiar_password_propia', password_actual: sec2.pw, password_nueva: PW_NUEVA('zz') }); rec('D desactivada: cambiar_password_propia → 401/403', [401, 403].includes(r.status), `${r.status}`);
    // temporal VENCIDA (SQL de datos la vence antes: D1 marca)
    const lv = await login(venc.email, venc.temp); r = await fn(lv.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('vv') }); rec('D contraseña temporal VENCIDA → 410 CREDENCIAL_VENCIDA', r.status === 410 && r.body.codigo === 'CREDENCIAL_VENCIDA', `${r.status} ${r.body.codigo}`);
    const e = await estadoDe(venc.uid); rec('D el listado distingue "contraseña temporal vencida"', e && e.estado === 'password_temporal_vencida', e && e.estado);
    r = await fn(lv.at, { accion: 'cambiar_password_propia', password_actual: venc.temp, password_nueva: PW_NUEVA('vv') }); rec('D vencida: cambiar_password_propia → 410', r.status === 410, `${r.status} ${r.body.codigo}`);
    // cuentas PROTEGIDAS (administrador y dueño SINTÉTICOS) y revisión desactualizada
    for (const [nom, c] of [['administrador', adm], ['dueño', own]]) {
      for (const cu of [{ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: await revDe(c.uid) }, { accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }, { accion: 'incorporar_cuenta', solicitud_id: uuid(), user_id: c.uid, email_confirmado: c.email, rol: 'secretaria' }, { accion: 'cambiar_estado', user_id: c.uid, activo: true, revision: await revDe(c.uid) }]) {
        const x = await admin(cu); rec(`D ${nom} sintético protegido → ${cu.accion}${cu.activo === true ? ' (activar)' : ''}`, x.status >= 400 && x.status < 500 && x.status !== 404, `${x.status} ${x.body.codigo}`); }
      rec(`D el ${nom} sintético sigue operativo (contraseña y sesión intactas)`, (await login(c.email, c.pw)).ok, '');
    }
    const ladm = await login(adm.email, adm.pw); r = await fn(ladm.at, { accion: 'cambiar_estado', user_id: adm.uid, activo: false, revision: await revDe(adm.uid) }); rec('D un administrador no se desactiva a sí mismo → 403', r.status === 403 && r.body.codigo === 'CUENTA_PROTEGIDA', `${r.status} ${r.body.codigo}`);
    r = await fn(ladm.at, { accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_porAdm', rol: 'secretaria' }); rec('D un administrador (sintético) SÍ puede administrar usuarios', r.status === 201, `${r.status} ${r.body.codigo}`);
    const rv = await revDe(sec.uid); r = await admin({ accion: 'cambiar_estado', user_id: sec.uid, activo: false, revision: rv - 1 }); rec('D revisión desactualizada → 409 REVISION y NO bloquea', r.status === 409 && r.body.codigo === 'REVISION' && (await login(sec.email, sec.pw)).ok, `${r.status} ${r.body.codigo}`);
    r = await admin({ accion: 'restablecer_password', user_id: sec.uid, revision: rv - 1 }); rec('D restablecer con revisión desactualizada → 409 y la contraseña no cambia', r.status === 409 && (await login(sec.email, sec.pw)).ok, `${r.status} ${r.body.codigo}`);
    r = await admin({ accion: 'cambiar_estado', user_id: uuid(), activo: false, revision: 1 }); rec('D objetivo inexistente → 404', r.status === 404, `${r.status} ${r.body.codigo}`);
    rec('D ninguna de las acciones rechazadas modificó cuentas (estado, activo, revisión)', JSON.stringify((await rpc(await jwtDueno(), 'cardiolink_usuarios_listar_v1')).body.cuentas.filter((c) => JSON.parse(antes).some((x) => x[0] === c.user_id && c.user_id !== sec2.uid)).map((c) => [c.user_id, c.estado, c.activo, c.revision])) === JSON.stringify(JSON.parse(antes).filter((x) => x[0] !== sec2.uid)), '');
    return S.res;
  };
  fases.Dlimite = async () => {   // límite de intentos real (por actor y acción; en memoria por instancia)
    const c = S.cuentas.qa2r_sec1; const l = await login(c.email, c.pw); const codigos = [];
    for (let i = 0; i < 14; i++) { const r = await fn(l.at, { accion: 'cambiar_password_propia', password_actual: 'Incorrecta-123456', password_nueva: PW_NUEVA('lim') }); codigos.push(r.status); }
    rec('D límite de intentos: llegan 429 tras varios intentos fallidos', codigos.includes(429), codigos.join(','));
    return S.res;
  };

  // ======================= E · validaciones empíricas de Auth (cuentas sintéticas) =======================
  const cod = (r) => `${r.status}${r.body && (r.body.error_code || r.body.code || r.body.codigo || r.body.msg) ? ' ' + (r.body.error_code || r.body.code || r.body.codigo || String(r.body.msg).slice(0, 40)) : ''}`;
  fases.E1a = async () => { const a = await altaActiva('qa2r_e1', 'secretaria'); const l = await login(a.cta.email, a.cta.pw); S.cuentas.qa2r_e1.sid = l.sid; S.cuentas.qa2r_e1.rt = l.rt; S.cuentas.qa2r_e1.at = l.at; rec('E1 (a) sesión creada para medir refreshed_at', l.ok, 'jwt_expiry observado = ' + (l.exp - l.iat) + ' s'); return { sid: l.sid, vida_token_s: l.exp - l.iat }; };
  fases.E1b = async () => { const c = S.cuentas.qa2r_e1; const r = await A.refresh(c.rt); const cl = r.body && r.body.access_token ? claims(r.body.access_token) : {}; if (r.status === 200) { c.rt = r.body.refresh_token; c.at = r.body.access_token; } rec('E1 (b) renovación del access token con el refresh token', r.status === 200 && cl.session_id === c.sid, `${r.status} misma sesión=${cl.session_id === c.sid}`); return { sid: c.sid }; };
  fases.E2 = async () => {
    const a = await altaActiva('qa2r_e2', 'secretaria'); const c = a.cta; const l1 = await login(c.email, c.pw); const l1b = await login(c.email, c.pw);
    const des = await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: await revDe(c.uid) }); rec('E2 desactivar (SQL + ban en Auth)', des.status === 200 && des.body.estado === 'desactivada' && !des.body.parcial, `${des.status} ${des.body.codigo || ''} parcial=${des.body.parcial}`);
    const si = await A.signIn(c.email, c.pw); rec('E2 BAN: un ingreso nuevo se rechaza', si.status >= 400, cod(si));
    const rf = await A.refresh(l1.rt); rec('E2 BAN: la RENOVACIÓN con el refresh token de una sesión viva se rechaza', rf.status >= 400, cod(rf));
    const gu = await A.user(l1.at); rec('E2 BAN: GET /user con el access token vigente se rechaza (403 user_banned)', gu.status === 403, cod(gu));
    const pg = await rpc(l1.at, 'cardiolink_mi_credencial_v1'); rec('E2 INFO: PostgREST con el access token de la cuenta bloqueada', true, `${pg.status} estado=${pg.body && pg.body.estado}   (observado: ${pg.status === 200 ? 'PostgREST ACEPTA el token; la barrera es el rol activo del SQL' : 'rechazado'})`);
    rec('E2 el SQL corta el acceso aun con un token que PostgREST acepta', (await ctx(l1.at)).rol === null, '');
    const fx = await fn(l1.at, { accion: 'cancelar_alta', solicitud_id: uuid() }); rec('E2 Edge Function con el token de la cuenta bloqueada → 401', fx.status === 401, cod(fx));
    const act = await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: true, revision: await revDe(c.uid) }); rec('E3 desbloqueo soportado (ban_duration none) y reactivación', act.status === 200 && act.body.estado === 'activa', `${act.status} ${act.body.codigo || act.body.estado}`);
    const s2 = await A.signIn(c.email, c.pw); rec('E3 tras desbloquear, ingresa', s2.status === 200, cod(s2));
    const rf2 = await A.refresh(l1.rt); rec('E3 INFO: la sesión vieja (ban no la cerró) puede renovar tras el desbloqueo', true, `${cod(rf2)}   (observado: ${rf2.status === 200 ? 'las sesiones SOBREVIVEN al ban/desbloqueo' : 'la sesión se cerró con el ban'})`);
    const gu2 = await A.user(l1.at); rec('E3 INFO: GET /user con el access token anterior al ban', true, cod(gu2));
    return S.res;
  };
  fases.E4 = async () => {
    const a = await altaActiva('qa2r_e4', 'secretaria'); const c = a.cta; const A1 = await login(c.email, c.pw); const B1 = await login(c.email, c.pw);
    const lo = await A.logout(A1.at, 'others'); rec('E4 signOut scope=others con el JWT de la sesión A', lo.status === 204, cod(lo));
    const rb = await A.refresh(B1.rt); rec('E4 la sesión B no puede renovar (refresh token revocado)', rb.status >= 400, cod(rb));
    const ub = await A.user(B1.at); rec('E4 GET /user con el access token de B (sesión revocada) → 403 session_not_found', ub.status === 403, cod(ub));
    const ua = await A.user(A1.at); rec('E4 la sesión A sigue viva', ua.status === 200, cod(ua));
    const pg = await ctx(B1.at); rec('E6 INFO: PostgREST con el access token de una sesión REVOCADA (cuenta activa)', true, `rol=${pg.rol}   (observado: ${pg.rol ? 'PostgREST ACEPTA el token de una sesión cerrada' : 'rechazado'})`);
    const ef = await fn(B1.at, { accion: 'cancelar_alta', solicitud_id: uuid() }); rec('E10 getUser en la Edge Function rechaza el token de una sesión revocada (401)', ef.status === 401, cod(ef));
    return S.res;
  };
  fases.E5 = async () => {
    const a = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_e5', rol: 'secretaria' }); const c = { email: a.body.email, uid: a.body.user_id, temp: a.body.password_temporal }; S.cuentas.qa2r_e5 = { nombre: 'qa2r_e5', ...c };
    const l = await login(c.email, c.temp); const same = await A.put(l.at, { password: c.temp }); rec('E5 PUT /user con la MISMA contraseña → 422 same_password', same.status === 422 && /same_password/.test(JSON.stringify(same.body)), cod(same));
    const weak = await A.put(l.at, { password: 'abc' }); rec('E5 PUT /user con contraseña débil → 422 weak_password', weak.status === 422, cod(weak));
    const reauth = await A.put(l.at, { password: PW_NUEVA('e5x') }); rec('E5 INFO: PUT /user con una contraseña nueva válida (¿pide reautenticación?)', true, `${cod(reauth)}   (observado: ${reauth.status === 200 ? 'se aplica sin reautenticación' : 'respuesta ' + reauth.status})`);
    return S.res;
  };
  fases.E8 = async () => {
    const a = await altaActiva('qa2r_e8', 'secretaria'); const c = a.cta; const A1 = await login(c.email, c.pw); const B1 = await login(c.email, c.pw);
    const rs = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); rec('E8 restablecer (actualización administrativa de contraseña)', rs.status === 200, cod({ status: rs.status, body: rs.body }));
    const ra = await A.refresh(A1.rt), rb = await A.refresh(B1.rt); rec('E8 TODAS las sesiones previas se cerraron (no renuevan)', ra.status >= 400 && rb.status >= 400, `A:${cod(ra)} B:${cod(rb)}`);
    const ua = await A.user(A1.at); rec('E8 GET /user con el token de una sesión cerrada → 403', ua.status === 403, cod(ua));
    const pg = await ctx(A1.at); rec('E7 INFO: PostgREST con el token de una sesión activa al momento del reset (cuenta pendiente → sin rol)', true, `rol=${pg.rol}`);
    return S.res;
  };

  // ======================= F · tokens anteriores y acceso por cada vía =======================
  const vias = async (tok, objeto) => {
    const o = {};
    const r1 = await ctx(tok); o.rpc_ctx = r1.rol;
    const r2 = await rest(tok, 'cardiolink_pacientes?select=id&limit=1'); o.rest_padron = r2.status + (Array.isArray(r2.body) ? ' filas=' + r2.body.length : '');
    const r3 = await rpc(tok, 'cardiolink_profesionales_autorizados_secretaria_v1'); o.rpc_datos = r3.status;
    o.auth_user = (await A.user(tok)).status;
    o.edge_fn = (await fn(tok, { accion: 'cambiar_password_propia', password_actual: 'x', password_nueva: 'y' })).status;
    const st = await stor(tok, 'object/list/patient-documents', { method: 'POST', body: JSON.stringify({ prefix: '', limit: 3 }) }); let n = '-'; try { n = JSON.parse(st.texto).length; } catch (_e) { /* sin lista */ } o.storage_lista = st.status + ' n=' + n;
    if (objeto) { const so = await stor(tok, `object/authenticated/patient-documents/${objeto}`, { headers: { ...hdr(tok), Range: 'bytes=0-0' } }); o.storage_objeto = so.status; }
    return o;
  };
  fases.F1 = async () => {   // token de una sesión cerrada ANTES del reset y de una sesión activa AL reset; cuenta reactivada
    const a = await altaActiva('qa2r_f1', 'secretaria'); const c = a.cta; const X = await login(c.email, c.pw); const Y = await login(c.email, c.pw); const vida = X.exp - X.iat;
    await A.logout(X.at, 'local');                                                    // sesión X cerrada ANTES del reset (su token sigue sin vencer)
    const rs = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); rec('F1 reset del administrador', rs.status === 200, rs.status);
    const Z = await login(c.email, rs.body.password_temporal); const k = await fn(Z.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('f1b') }); rec('F1 la cuenta vuelve a estar ACTIVA', k.status === 200 && k.body.estado === 'activa', `${k.status}`);
    const Z2 = await login(c.email, PW_NUEVA('f1b'));
    const r = { control_token_nuevo: await vias(Z2.at), token_sesion_cerrada_antes_del_reset: await vias(X.at), token_sesion_activa_al_reset: await vias(Y.at) };
    r.vida_token_s = vida; const regain = (v) => v.rpc_ctx === 'secretaria';
    rec('F1 RIESGO: el token de la sesión CERRADA antes del reset recupera acceso por PostgREST con la cuenta reactivada', true, `rpc_ctx=${r.token_sesion_cerrada_antes_del_reset.rpc_ctx} (${regain(r.token_sesion_cerrada_antes_del_reset) ? 'RECUPERA ACCESO' : 'sin acceso'})`);
    rec('F1 RIESGO: el token de la sesión ACTIVA al reset (cerrada por el reset) recupera acceso por PostgREST', true, `rpc_ctx=${r.token_sesion_activa_al_reset.rpc_ctx} (${regain(r.token_sesion_activa_al_reset) ? 'RECUPERA ACCESO' : 'sin acceso'})`);
    rec('F1 vía Auth/Edge: ambos tokens viejos SÍ se rechazan (getUser verifica la sesión)', r.token_sesion_cerrada_antes_del_reset.auth_user === 403 && r.token_sesion_activa_al_reset.auth_user === 403 && r.token_sesion_cerrada_antes_del_reset.edge_fn === 401 && r.token_sesion_activa_al_reset.edge_fn === 401, `auth=${r.token_sesion_cerrada_antes_del_reset.auth_user}/${r.token_sesion_activa_al_reset.auth_user} edge=${r.token_sesion_cerrada_antes_del_reset.edge_fn}/${r.token_sesion_activa_al_reset.edge_fn}`);
    return r;
  };
  fases.F2 = async () => {   // Storage y URL firmadas con un ADMINISTRADOR sintético (ve todos los objetos) y sesión cerrada por logout
    const c = S.cuentas.qa2r_adm1; const t1 = await login(c.email, c.pw); const t2 = await login(c.email, c.pw);
    const docs = await rest(t1.at, 'cardiolink_patient_documents?select=storage_path&limit=1'); const objeto = docs.body && docs.body[0] && docs.body[0].storage_path; rec('F2 el administrador sintético ve un documento de STAGING para la prueba (sólo se pide 1 byte, sin leer contenido)', !!objeto, `${docs.status} filas=${Array.isArray(docs.body) ? docs.body.length : '-'}`);
    if (!objeto) return null;
    const firma = await stor(t1.at, `object/sign/patient-documents/${objeto}`, { method: 'POST', body: JSON.stringify({ expiresIn: 300 }) }); let url = null; try { url = JSON.parse(firma.texto).signedURL; } catch (_e) { /* sin URL */ }
    rec('F2 se emite una URL firmada con el token vigente', firma.status === 200 && !!url, firma.status);
    const antes = await vias(t1.at, objeto); await A.logout(t1.at, 'local');
    const despues = await vias(t1.at, objeto);
    rec('F2 RIESGO: tras CERRAR la sesión, el token anterior sigue accediendo (PostgREST)', true, `rpc_ctx antes=${antes.rpc_ctx} después=${despues.rpc_ctx}; padrón ${despues.rest_padron}`);
    rec('F2 RIESGO: tras cerrar la sesión, el token anterior accede a Storage (lista / objeto autenticado)', true, `lista=${despues.storage_lista} objeto=${despues.storage_objeto} (antes: ${antes.storage_lista} / ${antes.storage_objeto})`);
    let fu = '-'; if (url) { const g = await fetch(`${base}/storage/v1${url}`, { cache: 'no-store', headers: { Range: 'bytes=0-0' } }); fu = g.status; await g.arrayBuffer(); }
    rec('F2 la URL firmada emitida ANTES del cierre sigue válida hasta vencer (comportamiento esperado, distinto del acceso autenticado)', true, `GET URL firmada tras cerrar sesión = ${fu}`);
    await A.logout(t2.at, 'global'); const g2 = await vias(t2.at, objeto);
    rec('F2 RIESGO: tras logout GLOBAL, el token de otra sesión sigue accediendo', true, `rpc_ctx=${g2.rpc_ctx} storage=${g2.storage_lista}`);
    return { antes, despues, tras_global: g2 };
  };
  fases.F3 = async () => {
    const a = await altaActiva('qa2r_f3', 'secretaria'); const c = a.cta; const t = await login(c.email, c.pw);
    await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: await revDe(c.uid) }); const dur = await vias(t.at);
    await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: true, revision: await revDe(c.uid) }); const desp = await vias(t.at); const rf = await A.refresh(t.rt);
    rec('F3 desactivar→reactivar: el token anterior vuelve a funcionar al reactivar (la sesión no se cerró)', true, `durante: ctx=${dur.rpc_ctx} auth=${dur.auth_user} | después: ctx=${desp.rpc_ctx} auth=${desp.auth_user} refresh=${rf.status}`);
    return { dur, desp };
  };

  // ======================= 2A · QA DIRIGIDO (después del incremental 55000 y del redespliegue) =======================
  // Cada fase mide tiempos; las pruebas de conflicto se hacen de a UNA y entre fases se vigila pg_stat_activity desde la base (fuera de esta página).
  const medir = async (f) => { const t0 = Date.now(); const r = await f(); r.ms = Date.now() - t0; return r; };
  const brief = (r) => `${r.status} ${r.body && (r.body.codigo || r.body.estado || '')} ${r.ms}ms`;
  fases.R1 = async () => {   // UN único conflicto de revisión (cambiar_estado)
    const a = await altaActiva('qa2r_r1', 'secretaria'); if (!a.ok) { rec('R1 preparación', false, a.paso); return S.res; }
    const rev = await revDe(a.cta.uid); const r = await medir(() => admin({ accion: 'cambiar_estado', user_id: a.cta.uid, activo: false, revision: rev + 7 }));
    rec('R1 cambiar_estado con revisión DESACTUALIZADA → HTTP 409 REVISION en < 3 s', r.status === 409 && r.body.codigo === 'REVISION' && r.ms < 3000, brief(r));
    rec('R1 la cuenta no cambió (sigue activa, sin bloqueo)', (await estadoDe(a.cta.uid)).estado === 'activa' && (await login(a.cta.email, a.cta.pw)).ok, '');
    return S.res;
  };
  fases.R2 = async () => {
    const c = S.cuentas.qa2r_r1; const rev = await revDe(c.uid);
    const r = await medir(() => admin({ accion: 'restablecer_password', user_id: c.uid, revision: rev + 7 })); rec('R2 restablecer_password con revisión desactualizada → 409 REVISION en < 3 s', r.status === 409 && r.body.codigo === 'REVISION' && r.ms < 3000, brief(r));
    rec('R2 la contraseña no cambió', (await login(c.email, c.pw)).ok, '');
    const n = await medir(() => admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false })); rec('R2 sin revisión → 422 de esquema (no llega al SQL)', n.status === 422, brief(n));
    const est = await medir(() => admin({ accion: 'cancelar_alta', solicitud_id: c.solicitud })); rec('R5 ESTADO (clase 55000) conserva su propio HINT y su 409 (alta ya confirmada)', est.status === 409 && est.body.codigo === 'ESTADO' && est.ms < 3000, brief(est));
    const ok = await medir(() => admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: rev })); rec('R6 con la revisión correcta la operación funciona con normalidad', ok.status === 200 && ok.body.estado === 'desactivada' && ok.ms < 5000, brief(ok));
    await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: true, revision: await revDe(c.uid) });
    return S.res;
  };
  // ---- B/C: concurrencia (de a una; con vigilancia entre fases) ----
  fases.B1 = async () => {   // misma solicitud x2 simultánea
    const sol = uuid(), cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario: 'qa2r_c1', rol: 'secretaria' }; const j = await jwtDueno(); const t0 = Date.now();
    const [a, b] = await Promise.all([fn(j, cuerpo), fn(j, cuerpo)]); const ms = Date.now() - t0; const st = [a.status, b.status].sort(); const gan = a.status === 201 ? a : b, otro = a.status === 201 ? b : a;
    rec('B1 alta simultánea con el MISMO solicitud_id: un 201 y un 409 ALTA_EN_CURSO (sin contraseña), rápido', st[0] === 201 && st[1] === 409 && otro.body.codigo === 'ALTA_EN_CURSO' && !('password_temporal' in otro.body) && ms < 15000, `${a.status}/${b.status} ${a.body.codigo || ''}/${b.body.codigo || ''} ${ms}ms`);
    if (gan.status === 201) { const l = await login(gan.body.email, gan.body.password_temporal); rec('B1 la contraseña informada es la vigente', l.ok, ''); S.cuentas.qa2r_c1 = { nombre: 'qa2r_c1', email: gan.body.email, uid: gan.body.user_id, temp: gan.body.password_temporal, solicitud: sol }; }
    const rep = await medir(() => fn(j, cuerpo)); rec('C reintento de la misma solicitud tras el éxito: 200 repetida SIN contraseña', rep.status === 200 && rep.body.sin_password === true && !('password_temporal' in rep.body), brief(rep));
    return S.res;
  };
  fases.B2 = async () => {   // mismo usuario, solicitudes distintas
    const j = await jwtDueno(); const t0 = Date.now(); const [a, b] = await Promise.all([1, 2].map(() => fn(j, { accion: 'crear_usuario', solicitud_id: uuid(), usuario: 'qa2r_c2', rol: 'secretaria' }))); const ms = Date.now() - t0; const st = [a.status, b.status].sort();
    rec('B2 mismo usuario con solicitudes DISTINTAS simultáneas: una cuenta (201) y un 409 controlado', st[0] === 201 && st[1] === 409 && ms < 15000, `${a.status} ${a.body.codigo || ''} / ${b.status} ${b.body.codigo || ''} ${ms}ms`);
    const gan = a.status === 201 ? a : b; if (gan.status === 201) S.cuentas.qa2r_c2 = { nombre: 'qa2r_c2', email: gan.body.email, uid: gan.body.user_id, temp: gan.body.password_temporal }; return S.res;
  };
  fases.B3 = async () => {   // incorporación simultánea (cuenta preexistente simulada por fixture SQL previo: qa2r_orf9)
    const o = S.cuentas.qa2r_orf9; const j = await jwtDueno(); const sol = uuid(); const ib = { accion: 'incorporar_cuenta', solicitud_id: sol, user_id: o.uid, email_confirmado: o.email, rol: 'secretaria' };
    const t0 = Date.now(); const [a, b] = await Promise.all([fn(j, ib), fn(j, ib)]); const ms = Date.now() - t0;
    rec('B3 incorporación simultánea con la misma solicitud: una incorporación (la otra idempotente o en conflicto controlado), sin duplicados', [a.status, b.status].every((x) => x === 200 || x === 409) && [a, b].some((x) => x.status === 200) && ms < 15000, `${a.status} ${a.body.codigo || a.body.repetida} / ${b.status} ${b.body.codigo || b.body.repetida} ${ms}ms`);
    return S.res;
  };
  const cuentaPendiente = async (n) => { const a = await admin({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: n, rol: 'secretaria' }); const l = await login(a.body.email, a.body.password_temporal); S.cuentas[n] = { nombre: n, email: a.body.email, uid: a.body.user_id, temp: a.body.password_temporal, at: l.at }; return S.cuentas[n]; };
  fases.B4 = async () => {   // reset del administrador contra cambio de contraseña de la persona
    const c = await cuentaPendiente('qa2r_c4'); const rev = await revDe(c.uid); const j = await jwtDueno(); const t0 = Date.now();
    const [reset, cambio] = await Promise.all([fn(j, { accion: 'restablecer_password', user_id: c.uid, revision: rev }), fn(c.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('c4x') })]); const ms = Date.now() - t0;
    rec('B4 reset vs cambio simultáneos: ambos responden rápido y con un código de negocio (200/409/401), sin 500 ni cuelgues', ms < 15000 && [reset, cambio].every((r) => [200, 401, 409].includes(r.status)), `reset ${reset.status} ${reset.body.codigo || reset.body.estado} / cambio ${cambio.status} ${cambio.body.codigo || cambio.body.estado} ${ms}ms`);
    const e = await estadoDe(c.uid); rec('B4 estado final coherente (activa si el cambio ganó y el reset llegó tarde, o pendiente si el reset ganó; nunca activa con la contraseña vieja del reset)', ['activa', 'pendiente_cambio_password'].includes(e.estado), e.estado);
    return S.res;
  };
  fases.B5 = async () => {   // desactivar contra restablecer, misma revisión
    const a = await altaActiva('qa2r_c5', 'secretaria'); const rev = await revDe(a.cta.uid); const j = await jwtDueno(); const t0 = Date.now();
    const [d, r] = await Promise.all([fn(j, { accion: 'cambiar_estado', user_id: a.cta.uid, activo: false, revision: rev }), fn(j, { accion: 'restablecer_password', user_id: a.cta.uid, revision: rev })]); const ms = Date.now() - t0; const st = [d.status, r.status].sort();
    rec('B5 desactivar vs restablecer con la MISMA revisión: uno 200 y el otro 409 REVISION, rápido', st[0] === 200 && st[1] === 409 && [d, r].find((x) => x.status === 409).body.codigo === 'REVISION' && ms < 15000, `desactivar ${brief({ ...d, ms })} / restablecer ${brief({ ...r, ms })}`);
    const e = await estadoDe(a.cta.uid); rec('B5 estado final coherente con el ganador', (d.status === 200 && e.estado === 'desactivada') || (r.status === 200 && e.estado === 'pendiente_cambio_password'), e.estado);
    return S.res;
  };
  fases.B6 = async () => {   // dos restablecimientos simultáneos con la misma revisión
    const a = await altaActiva('qa2r_c6', 'secretaria'); const rev = await revDe(a.cta.uid); const j = await jwtDueno(); const t0 = Date.now();
    const [x, y] = await Promise.all([1, 2].map(() => fn(j, { accion: 'restablecer_password', user_id: a.cta.uid, revision: rev }))); const ms = Date.now() - t0; const st = [x.status, y.status].sort();
    rec('B6 dos restablecimientos simultáneos con la misma revisión: uno 200 y otro 409 REVISION, rápido', st[0] === 200 && st[1] === 409 && ms < 15000, `${x.status} ${x.body.codigo || ''} / ${y.status} ${y.body.codigo || ''} ${ms}ms`);
    const ganador = x.status === 200 ? x : y; rec('B6 la contraseña temporal del ganador es la vigente (una sola emisión)', ganador.status === 200 && (await login(a.cta.email, ganador.body.password_temporal)).ok, '');
    return S.res;
  };
  fases.C2 = async (solicitudJoven, solicitudVieja) => {   // reservas creadas por SQL (fixture): una joven y una vieja
    const jj = await jwtDueno();
    const joven = await medir(() => fn(jj, { accion: 'crear_usuario', solicitud_id: solicitudJoven, usuario: 'qa2r_rj', rol: 'secretaria' }));
    rec('C ALTA_EN_CURSO: solicitud repetida con reserva JOVEN (< 60 s) → 409 sin tocar Auth, con reintentar_en_s', joven.status === 409 && joven.body.codigo === 'ALTA_EN_CURSO' && joven.body.reintentar_en_s >= 1 && !('password_temporal' in joven.body), brief(joven) + ' en_s=' + joven.body.reintentar_en_s);
    const vieja = await medir(() => fn(jj, { accion: 'crear_usuario', solicitud_id: solicitudVieja, usuario: 'qa2r_rv', rol: 'secretaria' }));
    rec('C recuperación: solicitud repetida con reserva VIEJA (> 60 s) → 201 con contraseña vigente, sin duplicados', vieja.status === 201 && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(vieja.body.password_temporal || ''), brief(vieja));
    if (vieja.status === 201) { S.cuentas.qa2r_rv = { nombre: 'qa2r_rv', email: vieja.body.email, uid: vieja.body.user_id }; rec('C recuperación: la contraseña informada ingresa', (await login(vieja.body.email, vieja.body.password_temporal)).ok, ''); }
    return S.res;
  };
  fases.T1 = async (uidBloqueada) => {   // timeout de 20 s: la fila está bloqueada por una sesión de la base abierta desde fuera
    const c = S.cuentas.qa2r_t1; const rev = await revDe(c.uid); const t0 = Date.now(); const r = await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: rev }); r.ms = Date.now() - t0;
    rec('T1 con la fila bloqueada, la función responde 504 TIEMPO_AGOTADO a los ~20 s (no cuelga 2 minutos)', r.status === 504 && r.body.codigo === 'TIEMPO_AGOTADO' && r.ms >= 18000 && r.ms < 40000, brief(r));
    return { rev, ms: r.ms };
  };
  // ======================= L · mitigación de reservas con la concesión atómica (Vía A, 2A cierre) =======================
  const temporales = [];                                   // sólo en memoria, para comprobar que NINGUNA contraseña temporal se repite (nunca se imprimen)
  fases.L1 = async () => {   // alta normal + reintento posterior + activación
    const sol = uuid(), cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario: 'qa5l_n1', rol: 'secretaria' };
    const a = await admin(cuerpo); rec('L1 alta normal: 201, contraseña temporal una vez, estado pendiente', a.status === 201 && /^[A-HJ-NP-Za-km-z2-9]{16}$/.test(a.body.password_temporal || '') && a.body.estado === 'pendiente_cambio_password', `${a.status} ${a.body && a.body.codigo}`);
    if (a.status !== 201) return S.res; temporales.push(a.body.password_temporal);
    const r = await admin(cuerpo); rec('L1 reintento tras el éxito: 200 repetida SIN contraseña', r.status === 200 && r.body.sin_password === true && !('password_temporal' in r.body), `${r.status}`);
    const l = await login(a.body.email, a.body.password_temporal); rec('L1 la temporal informada es la vigente (el reintento no la cambió)', l.ok, '');
    const k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('n1') }); rec('L1 cambio obligatorio → activa', k.status === 200 && k.body.estado === 'activa', `${k.status}`);
    const r2 = await admin(cuerpo); rec('L1 reintento con la cuenta ACTIVA: 200 sin contraseña', r2.status === 200 && r2.body.sin_password === true && !('password_temporal' in r2.body), `${r2.status}`);
    rec('L1 la contraseña elegida por la persona sigue vigente tras el reintento (credenciales de una cuenta activa intactas)', (await login(a.body.email, PW_NUEVA('n1'))).ok && !(await login(a.body.email, a.body.password_temporal)).ok, '');
    S.cuentas.qa5l_n1 = { nombre: 'qa5l_n1', email: a.body.email, uid: a.body.user_id, pw: PW_NUEVA('n1'), solicitud: sol }; return S.res;
  };
  fases.L2 = async (usuario = 'qa5l_s1') => {   // alta simultánea con la misma solicitud
    const sol = uuid(), cuerpo = { accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' }; const j = await jwtDueno(); const t0 = Date.now();
    const [a, b] = await Promise.all([fn(j, cuerpo), fn(j, cuerpo)]); const ms = Date.now() - t0; const gan = a.status === 201 ? a : b, otro = a.status === 201 ? b : a;
    rec('L2 alta simultánea (misma solicitud): exactamente un 201; la otra, 409 ALTA_EN_CURSO o 200 ya creada, sin contraseña, rápido', [a, b].filter((x) => x.status === 201).length === 1 && ((otro.status === 409 && otro.body.codigo === 'ALTA_EN_CURSO') || (otro.status === 200 && otro.body.sin_password === true)) && !('password_temporal' in otro.body) && ms < 15000, `${a.status}/${b.status} ${a.body.codigo || ''}/${b.body.codigo || ''} ${ms}ms`);
    if (gan.status === 201) { temporales.push(gan.body.password_temporal); rec('L2 la contraseña informada es la vigente', (await login(gan.body.email, gan.body.password_temporal)).ok, ''); S.cuentas[usuario] = { nombre: usuario, email: gan.body.email, uid: gan.body.user_id, solicitud: sol }; }
    return S.res;
  };
  fases.L3 = async (solVieja, usuario) => {   // dos RECUPERACIONES simultáneas de una reserva vieja (la reserva y su envejecimiento los prepara el SQL externo; no hay cuenta en Auth: Auth "no respondió")
    const cuerpo = { accion: 'crear_usuario', solicitud_id: solVieja, usuario, rol: 'secretaria' }; const j = await jwtDueno(); const t0 = Date.now();
    const [a, b] = await Promise.all([fn(j, cuerpo), fn(j, cuerpo)]); const ms = Date.now() - t0; const ok = [a, b].filter((x) => x.status === 201);
    const otra = [a, b].find((x) => x.status !== 201) || {}; rec('L3 dos recuperaciones simultáneas: EXACTAMENTE un 201; la otra 409 ALTA_EN_CURSO o 200 ya creada (si la primera ya completó), sin contraseña, rápido', ok.length === 1 && !('password_temporal' in (otra.body || {})) && ((otra.status === 409 && otra.body.codigo === 'ALTA_EN_CURSO') || (otra.status === 200 && otra.body.sin_password === true)) && ms < 20000, `${a.status} ${a.body.codigo || ''} / ${b.status} ${b.body.codigo || ''} ${ms}ms`);
    if (ok.length !== 1) return S.res; const g = ok[0]; temporales.push(g.body.password_temporal);
    rec('L3 la contraseña informada es la única vigente', (await login(g.body.email, g.body.password_temporal)).ok, '');
    const l = await login(g.body.email, g.body.password_temporal); const k = await fn(l.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('r1') }); rec('L3 la cuenta recuperada se activa con el cambio obligatorio', k.status === 200 && k.body.estado === 'activa', `${k.status}`);
    S.cuentas[usuario] = { nombre: usuario, email: g.body.email, uid: g.body.user_id, pw: PW_NUEVA('r1'), solicitud: solVieja };
    // L4 reintento después de la recuperación y con la cuenta ya ACTIVA: no cambia credenciales ni vuelve a conceder
    const r = await fn(j, cuerpo); rec('L4 reintento tras la recuperación (cuenta activa): 200 repetida sin contraseña', r.status === 200 && r.body.sin_password === true && !('password_temporal' in r.body), `${r.status} ${r.body.codigo || ''}`);
    rec('L4 la contraseña de la persona sigue vigente (la operación posterior no modificó credenciales de la cuenta activada)', (await login(g.body.email, PW_NUEVA('r1'))).ok, '');
    return S.res;
  };
  fases.L5 = async () => {   // ninguna contraseña temporal repetida entre las emitidas en esta tanda
    rec('L5 ausencia de contraseñas temporales repetidas (' + temporales.length + ' emitidas)', new Set(temporales).size === temporales.length && temporales.length >= 3, `únicas=${new Set(temporales).size}`); return S.res;
  };
  // ======================= S0 · medición del desfase de reloj (PREPARADA para la etapa de sesiones; NO ejecutada) =======================
  // Se usa junto con docs/propuestas/pending_review_usuarios_v1_sesiones_S0_medicion_reloj.sql, que sondea auth.sessions desde la base mientras esta fase inicia sesión n veces.
  fases.S0 = async (n = 20, cada = 3000) => {
    let c = S.cuentas.qa6s_s0; if (!c) { const a = await altaActiva('qa6s_s0', 'secretaria'); rec('S0 cuenta sintética activa', a.ok, a.paso); if (!a.ok) return S.res; c = a.cta; }
    let ok = 0; const sids = [];
    for (let i = 0; i < n; i++) { const l = await login(c.email, c.pw); if (l.ok) { ok++; sids.push(l.sid); } await dormir(cada); }
    rec('S0 ingresos realizados (' + n + ' pedidos, uno cada ' + cada + ' ms)', ok === n && new Set(sids).size === n, `${ok}/${n} sesiones distintas=${new Set(sids).size}`); return S.res;
  };

  // ======================= H · seguridad de sesiones por PostgREST y RPC (Bloque 2B, fases 2-3; cuentas sintéticas qa7h_*) =======================
  // Se corre ANTES (H0: cuentas + línea base) y DESPUÉS (H1) de activar el gancho db-pre-request; H2 (desactivar/reactivar) y H3 (restablecer) con el gancho activo.
  const pg = async (tok) => {   // acceso por PostgREST (tabla) y RPC: estado HTTP y código de error
    const a = await rest(tok, 'cardiolink_pacientes?select=id&limit=1'); const b = await rpc(tok, 'cardiolink_ctx_rol_v1');
    const cod = (x) => (x.body && !Array.isArray(x.body) && typeof x.body === 'object' ? (x.body.code || '') + (x.body.hint ? '/' + x.body.hint : '') : '');
    return { rest: a.status, rest_cod: cod(a), rpc: b.status, rpc_cod: cod(b), rol: b.status === 200 ? b.body : null };
  };
  const pct = (xs, p) => { const o = [...xs].sort((x, y) => x - y); return Math.round(o[Math.min(o.length - 1, Math.floor(p * o.length))]); };
  const medirRend = async (tok, n = 50) => {
    const t1 = [], t2 = []; let errores = 0;
    for (let i = 0; i < n; i++) {
      let t = performance.now(); const a = await rest(tok, 'cardiolink_pacientes?select=id&limit=1'); t1.push(performance.now() - t); if (a.status !== 200) errores++;
      t = performance.now(); const b = await rpc(tok, 'cardiolink_ctx_rol_v1'); t2.push(performance.now() - t); if (b.status !== 200) errores++;
    }
    return { n, errores, rest_p50: pct(t1, 0.5), rest_p95: pct(t1, 0.95), rpc_p50: pct(t2, 0.5), rpc_p95: pct(t2, 0.95) };
  };
  const publicos = async () => {   // anon (clave publicable) por PostgREST/RPC y el portal público (Edge Function sin JWT de usuario)
    const a = await rest(null, 'cardiolink_pacientes?select=id&limit=1'); const b = await rpc(null, 'cardiolink_ctx_rol_v1');
    const v = await fetch(`${base}/functions/v1/document-verify`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ codigo: 'qa-inexistente' }) }); await v.text();
    return { anon_rest: a.status, anon_rpc: b.status, portal_document_verify: v.status };
  };
  fases.H0 = async () => {   // cuentas + línea base (ANTES del gancho)
    for (const n of ['qa7h_a', 'qa7h_b', 'qa7h_c']) { if (S.cuentas[n]) continue; const a = await altaActiva(n, 'secretaria'); rec('H0 cuenta ' + n + ' activa', a.ok, a.paso); if (!a.ok) return S.res; }
    const c = S.cuentas.qa7h_a; const t = await login(c.email, c.pw); c.tok = t.at; c.sid = t.sid;
    const antes = await medirRend(t.at); const pub = await publicos(); const ctl = await pg(t.at);
    S.base = { antes, pub }; rec('H0 línea base: cuenta legítima accede (sin gancho)', ctl.rest === 200 && ctl.rpc === 200 && antes.errores === 0, JSON.stringify({ ctl: ctl.rest + '/' + ctl.rpc, ...antes }));
    rec('H0 línea base pública (anon / portal)', true, JSON.stringify(pub)); return { antes, pub };
  };
  fases.H1 = async () => {   // DESPUÉS del gancho: cuenta sin revocación, anon, service_role (vía admin-users) y rendimiento
    const c = S.cuentas.qa7h_a; const viejo = await pg(c.tok); const t = await login(c.email, c.pw); const nuevo = await pg(t.at);
    rec('H1 cuenta legítima sin revocaciones: token anterior y sesión nueva acceden por PostgREST y RPC', viejo.rest === 200 && viejo.rpc === 200 && nuevo.rest === 200 && nuevo.rpc === 200, `${viejo.rest}/${viejo.rpc} ${nuevo.rest}/${nuevo.rpc}`);
    const despues = await medirRend(t.at); const base = S.base ? S.base.antes : null;
    rec('H1 rendimiento: sin errores y p95 < +30 ms sobre la línea base', despues.errores === 0 && !!base && despues.rest_p95 - base.rest_p95 < 30 && despues.rpc_p95 - base.rpc_p95 < 30, JSON.stringify({ antes: base, despues }));
    const pub = await publicos(); const b = S.base ? S.base.pub : {};
    rec('H1 anon y portal público sin cambios respecto de la línea base', JSON.stringify(pub) === JSON.stringify(b), JSON.stringify({ antes: b, despues: pub }));
    const l = await rpc(await jwtDueno(), 'cardiolink_usuarios_listar_v1'); rec('H1 el dueño (authenticated sin revocaciones) sigue operando', l.status === 200, l.status);
    const adm = await admin({ accion: 'cambiar_password_propia', password_actual: 'x', password_nueva: 'y' }); rec('H1 la Edge Function admin-users (service_role hacia la base) sigue respondiendo', adm.status > 0 && adm.status < 500, adm.status);
    return { viejo, nuevo, despues, pub };
  };
  fases.H2 = async () => {   // desactivar con sesiones abiertas, reactivar, renovar la sesión anterior e ingreso nuevo
    const b = S.cuentas.qa7h_b; const s1 = await login(b.email, b.pw); const s2 = await login(b.email, b.pw);
    const pre = [await pg(s1.at), await pg(s2.at)]; rec('H2 antes de desactivar: las dos sesiones acceden', pre.every((x) => x.rest === 200 && x.rpc === 200), pre.map((x) => x.rest + '/' + x.rpc).join(' '));
    const d = await admin({ accion: 'cambiar_estado', user_id: b.uid, activo: false, revision: await revDe(b.uid) }); rec('H2 desactivar la cuenta', d.status === 200, d.status);
    const dur = [await pg(s1.at), await pg(s2.at)]; const rechaza = (x) => x.rest === 401 && x.rpc === 401 && /TOKEN_REVOCADO/.test(x.rest_cod) && /TOKEN_REVOCADO/.test(x.rpc_cod);
    rec('H2 desactivada: ambos tokens anteriores rechazados 401 TOKEN_REVOCADO (PostgREST y RPC)', dur.every(rechaza), dur.map((x) => `${x.rest}/${x.rpc} ${x.rpc_cod}`).join(' | '));
    const rfBan = await A.refresh(s2.rt); await dormir(3500);
    const r = await admin({ accion: 'cambiar_estado', user_id: b.uid, activo: true, revision: await revDe(b.uid) }); rec('H2 reactivar la cuenta', r.status === 200, r.status);
    const tras = [await pg(s1.at), await pg(s2.at)]; rec('H2 cuenta ACTIVA de nuevo: los tokens anteriores siguen rechazados', tras.every(rechaza), tras.map((x) => `${x.rest}/${x.rpc}`).join(' '));
    const rf = await A.refresh(s1.rt); const nuevoTok = rf.status === 200 && rf.body && rf.body.access_token; const rfAcc = nuevoTok ? await pg(nuevoTok) : null;
    rec('H2 renovar la sesión anterior (refresh) no devuelve el acceso', !nuevoTok || (rfAcc.rest === 401 && rfAcc.rpc === 401), `refresh=${rf.status} (durante la desactivación: ${rfBan.status}) token renovado: ${rfAcc ? rfAcc.rest + '/' + rfAcc.rpc : 'no se emitió'}`);
    const n = await login(b.email, b.pw); const acc = n.ok ? await pg(n.at) : null; rec('H2 ingreso NUEVO tras reactivar: accede de inmediato', n.ok && acc.rest === 200 && acc.rpc === 200, n.ok ? `${acc.rest}/${acc.rpc}` : 'login ' + n.status);
    return { pre, dur, tras, rf: rf.status };
  };
  fases.H3 = async () => {   // restablecer contraseña: sesión cerrada antes, sesión activa al reset, ingreso con la temporal, margen de tiempo
    const c = S.cuentas.qa7h_c; const c1 = await login(c.email, c.pw); const c2 = await login(c.email, c.pw);
    await A.logout(c1.at, 'local'); const sinReset = await pg(c1.at);
    rec('H3 (informativo) sin revocación, el token de una sesión cerrada por logout sigue válido hasta vencer', true, `${sinReset.rest}/${sinReset.rpc}`);
    const rs = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); rec('H3 restablecer contraseña', rs.status === 200 && !!rs.body.password_temporal, rs.status);
    const rechaza = (x) => x.rest === 401 && x.rpc === 401; const t1 = [await pg(c1.at), await pg(c2.at)];
    rec('H3 tras restablecer: el token de la sesión cerrada antes y el de la sesión activa son rechazados', t1.every(rechaza), t1.map((x) => `${x.rest}/${x.rpc}`).join(' '));
    await dormir(3500); const z = await login(c.email, rs.body.password_temporal); const az = z.ok ? await pg(z.at) : null;
    rec('H3 ingreso con la temporal (3,5 s después): accede por PostgREST y RPC sin esperar', z.ok && az.rest === 200 && az.rpc === 200, z.ok ? `${az.rest}/${az.rpc}` : 'login ' + z.status);
    const k = await fn(z.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('h3b') }); rec('H3 la cuenta vuelve a estar ACTIVA', k.status === 200 && k.body && k.body.estado === 'activa', k.status);
    const z2 = await login(c.email, PW_NUEVA('h3b')); const a2 = z2.ok ? await pg(z2.at) : null; const viejos = [await pg(c1.at), await pg(c2.at)];
    rec('H3 con la cuenta activa: la sesión nueva accede y los tokens anteriores siguen rechazados', z2.ok && a2.rest === 200 && a2.rpc === 200 && viejos.every(rechaza), `${a2 ? a2.rest + '/' + a2.rpc : '-'} viejos ${viejos.map((x) => x.rest + '/' + x.rpc).join(' ')}`);
    // margen: segundo restablecimiento con ingreso INMEDIATO y luego tras 3,5 s
    const rs2 = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); const t0 = performance.now();
    const zi = await login(c.email, rs2.body.password_temporal); const ai = zi.ok ? await pg(zi.at) : null; const ms = Math.round(performance.now() - t0);
    await dormir(3500); const zj = await login(c.email, rs2.body.password_temporal); const aj = zj.ok ? await pg(zj.at) : null;
    rec('H3 margen: ingreso inmediato tras el reset (informativo) y a los 3,5 s (debe acceder)', zj.ok && aj.rest === 200 && aj.rpc === 200, `inmediato (${ms} ms): ${ai ? ai.rest + '/' + ai.rpc : 'login ' + zi.status}; a los 3,5 s: ${aj ? aj.rest + '/' + aj.rpc : 'login ' + zj.status}`);
    return { t1, viejos };
  };

  // ======================= ST · Storage API con la política restrictiva de sesiones (Bloque 2B fase 5; cuentas y objetos SINTÉTICOS qa8s_*) =======================
  // ST0 = ANTES de aplicar la política (línea base + demostración del hueco); ST1/ST2 = DESPUÉS; ST3 = limpieza de objetos. Nunca se leen ni modifican objetos reales (sólo se cuentan los del prefijo qa8s).
  const sto = async (tok, ruta, init = {}) => { const r = await fetch(`${base}/storage/v1/${ruta}`, { headers: hdr(tok), cache: 'no-store', ...init }); const t = await r.text(); return { status: r.status, texto: t }; };
  const nombresDe = (r) => { try { return JSON.parse(r.texto).map((x) => x.name); } catch (_e) { return []; } };
  const subirPdf = async (tok, nombre) => sto(tok, `object/patient-documents/${nombre}`, { method: 'POST', headers: { ...hdr(tok), 'Content-Type': 'application/pdf' }, body: new Blob(['%PDF-1.4 qa-sintetico'], { type: 'application/pdf' }) });
  const stMatriz = async (tok, objs) => {   // objs: { clave: 'qa8s/<uuid>.pdf' }
    const m = {}; const l = await sto(tok, 'object/list/patient-documents', { method: 'POST', body: JSON.stringify({ prefix: 'qa8s', limit: 100 }) }); const ns = nombresDe(l);
    m.lista = `${l.status} n=${ns.length}`; m.ve = Object.entries(objs).map(([k, n]) => k + '=' + ns.includes(n.split('/')[1])).join(',');
    for (const [k, n] of Object.entries(objs)) {
      const g = await sto(tok, `object/authenticated/patient-documents/${n}?qa=${uuid()}`, { headers: { ...hdr(tok), Range: 'bytes=0-0' } }); m['leer_' + k] = g.status < 300 ? 'ok' : 'denegado';
      const f = await sto(tok, `object/sign/patient-documents/${n}`, { method: 'POST', body: JSON.stringify({ expiresIn: 60 }) }); m['firmar_' + k] = f.status < 300 ? 'ok' : 'denegado';
      const u = await sto(tok, `object/patient-documents/${n}`, { method: 'PUT', headers: { ...hdr(tok), 'Content-Type': 'application/pdf' }, body: new Blob(['%PDF-1.4 modificado'], { type: 'application/pdf' }) }); m['modificar_' + k] = u.status < 300 ? 'ok' : 'denegado';
    }
    const b = await sto(tok, 'object/list/billing-copies', { method: 'POST', body: JSON.stringify({ prefix: '', limit: 5 }) }); m.billing = `${b.status} n=${nombresDe(b).length}`;
    return m;
  };
  const stPublicos = async () => {   // portal y funciones públicas: sólo estados (sin datos)
    const o = {}; for (const f of ['document-verify', 'portal-gateway']) { try { const r = await fetch(`${base}/functions/v1/${f}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ codigo: 'qa-inexistente' }) }); await r.text(); o[f] = r.status; } catch (_e) { o[f] = 'CORS'; } }
    return o;
  };
  const stOwner = async () => { const j = await jwtDueno(); const l = await sto(j, 'object/list/patient-documents', { method: 'POST', body: JSON.stringify({ prefix: 'qa8s', limit: 100 }) }); return { token: j, nombres: nombresDe(l), status: l.status }; };
  fases.ST0 = async () => {
    const crear = { qa8s_med: ['medico', cfg.profMedico], qa8s_sec: ['secretaria'], qa8s_a1: ['secretaria'], qa8s_a2: ['secretaria'], qa8s_rst: ['secretaria'] };
    for (const [n, [rol, prof]] of Object.entries(crear)) { if (S.cuentas[n]) continue; const a = await altaActiva(n, rol, prof); rec('ST0 cuenta ' + n + ' activa', a.ok, a.paso); if (!a.ok) return S.res; }
    const med = S.cuentas.qa8s_med, sec = S.cuentas.qa8s_sec; const tm = await login(med.email, med.pw), ts = await login(sec.email, sec.pw);
    const o = { M1: `qa8s/${uuid()}.pdf`, M2: `qa8s/${uuid()}.pdf`, S1: `qa8s/${uuid()}.pdf` };
    const u = [await subirPdf(tm.at, o.M1), await subirPdf(tm.at, o.M2), await subirPdf(ts.at, o.S1)];
    rec('ST0 subida con médico y secretaria sintéticos (documentos sintéticos)', u.every((x) => x.status < 300), u.map((x) => x.status).join('/'));
    S.st = { o, tm: tm.at, ts: ts.at }; const ow = await stOwner(); S.st.base = { med: await stMatriz(tm.at, o), sec: await stMatriz(ts.at, o), anon: await stMatriz(null, o), owner_ve: ['M1', 'M2', 'S1'].map((k) => k + '=' + ow.nombres.includes(o[k].split('/')[1])).join(',') };
    rec('ST0 línea base: médico ve y lee lo suyo; secretaria sin asociación no ve lo del médico; anon nada', S.st.base.med.ve.startsWith('M1=true,M2=true,S1=false') && S.st.base.sec.ve === 'M1=false,M2=false,S1=true' && S.st.base.anon.lista.endsWith('n=0'), JSON.stringify({ med: S.st.base.med.ve, sec: S.st.base.sec.ve, anon: S.st.base.anon.lista, owner: S.st.base.owner_ve }));
    S.st.base.publicos = await stPublicos();
    // eliminación según permisos (línea base): el médico borra su objeto; la secretaria NO puede borrar el suyo
    const o3 = { M3: `qa8s/${uuid()}.pdf`, S2: `qa8s/${uuid()}.pdf` }; await subirPdf(tm.at, o3.M3); await subirPdf(ts.at, o3.S2);
    const dM = await sto(tm.at, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: [o3.M3] }) }); const dS = await sto(ts.at, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: [o3.S2] }) });
    const ow2 = await stOwner(); S.st.base.del = { medico_borra_lo_suyo: dM.status + (ow2.nombres.includes(o3.M3.split('/')[1]) ? ' sigue' : ' borrado'), secretaria_borra_lo_suyo: dS.status + (ow2.nombres.includes(o3.S2.split('/')[1]) ? ' sigue' : ' borrado') };
    rec('ST0 eliminación (línea base)', true, JSON.stringify(S.st.base.del));
    // el hueco ANTES de la política: cuenta a1, desactivar y reactivar; el token anterior, ¿vuelve a acceder a Storage?
    const a1 = S.cuentas.qa8s_a1; const s1 = await login(a1.email, a1.pw); const A1 = `qa8s/${uuid()}.pdf`; await subirPdf(s1.at, A1);
    await admin({ accion: 'cambiar_estado', user_id: a1.uid, activo: false, revision: await revDe(a1.uid) }); await dormir(3500);
    await admin({ accion: 'cambiar_estado', user_id: a1.uid, activo: true, revision: await revDe(a1.uid) });
    const hueco = await stMatriz(s1.at, { A1 }); S.st.hueco_previo = hueco;
    rec('ST0 (informativo) SIN la política, el token anterior de una cuenta desactivada y reactivada vuelve a acceder a Storage (hueco)', true, `lista ${hueco.lista}; leer=${hueco.leer_A1}; firmar=${hueco.firmar_A1}`);
    guardar(); return { base: S.st.base, hueco };
  };
  const igual = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  fases.ST1 = async (cuentaRA = 'qa8s_a2', soloRA = false) => {   // DESPUÉS de aplicar la política
    const { o, base } = S.st; const med = S.cuentas.qa8s_med, sec = S.cuentas.qa8s_sec; if (soloRA) return fases.ST1RA(cuentaRA, o);
    const tm2 = await login(med.email, med.pw), ts2 = await login(sec.email, sec.pw); const d = {};
    d.med_token_anterior = await stMatriz(S.st.tm, o); d.med_sesion_nueva = await stMatriz(tm2.at, o); d.sec_token_anterior = await stMatriz(S.st.ts, o); d.sec_sesion_nueva = await stMatriz(ts2.at, o); d.anon = await stMatriz(null, o);
    rec('ST1 cuentas SIN revocación: el médico (token anterior y sesión nueva) obtiene exactamente lo mismo que antes de la política', igual(d.med_token_anterior, base.med) && igual(d.med_sesion_nueva, base.med), JSON.stringify(d.med_sesion_nueva));
    const sinLista = (m) => { const c = { ...m }; delete c.lista; return c; };   // la secretaria subió otro objeto propio (S2) entre la línea base y esta medición: se compara por objeto, no por cantidad
    rec('ST1 la secretaria sin asociación obtiene exactamente lo mismo (no amplía ni reduce permisos)', igual(sinLista(d.sec_token_anterior), sinLista(base.sec)) && igual(sinLista(d.sec_sesion_nueva), sinLista(base.sec)), JSON.stringify(d.sec_sesion_nueva.ve));
    rec('ST1 anon obtiene lo mismo (nada)', igual(d.anon, base.anon), d.anon.lista);
    const ow = await stOwner(); rec('ST1 el dueño (sin revocación) sigue viendo los objetos sintéticos', ['M1', 'M2', 'S1'].every((k) => ow.nombres.includes(o[k].split('/')[1])), ow.status);
    const pub = await stPublicos(); rec('ST1 portal y funciones públicas sin cambios', igual(pub, base.publicos), JSON.stringify({ antes: base.publicos, despues: pub }));
    // eliminación según permisos, igual que la línea base
    const o4 = { M3: `qa8s/${uuid()}.pdf`, S2: `qa8s/${uuid()}.pdf` }; await subirPdf(tm2.at, o4.M3); await subirPdf(ts2.at, o4.S2);
    const dM = await sto(tm2.at, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: [o4.M3] }) }); const dS = await sto(ts2.at, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: [o4.S2] }) });
    const ow2 = await stOwner(); const del = { medico_borra_lo_suyo: dM.status + (ow2.nombres.includes(o4.M3.split('/')[1]) ? ' sigue' : ' borrado'), secretaria_borra_lo_suyo: dS.status + (ow2.nombres.includes(o4.S2.split('/')[1]) ? ' sigue' : ' borrado') };
    rec('ST1 eliminación según permisos: igual que antes de la política', igual(del, base.del), JSON.stringify({ antes: base.del, despues: del }));
    guardar(); return { d, del };
  };
  fases.ST1RA = async (cuentaRA, o) => {
    const a2 = S.cuentas[cuentaRA];
    const s1 = await login(a2.email, a2.pw); const s2 = await login(a2.email, a2.pw); const A2 = `qa8s/${uuid()}.pdf`; const up = await subirPdf(s1.at, A2); const ob = { A2 };
    const f0 = await sto(s1.at, `object/sign/patient-documents/${A2}`, { method: 'POST', body: JSON.stringify({ expiresIn: 300 }) }); let url = null; try { url = JSON.parse(f0.texto).signedURL; } catch (_e) { /* sin URL */ }
    const leerIgual = async (tok) => { const r = await fetch(`${base}/storage/v1/object/authenticated/patient-documents/${A2}`, { cache: 'no-store', headers: { ...hdr(tok), Range: 'bytes=0-0' } }); await r.arrayBuffer(); return r.status; }; const igual0 = await leerIgual(s1.at);
    const pre = await stMatriz(s1.at, ob); rec('ST1 R-A antes de desactivar: sesión activa sube, lista, lee y firma', up.status < 300 && pre.leer_A2 === 'ok' && pre.firmar_A2 === 'ok' && !!url, `${up.status} ${pre.lista}`);
    const dx = await admin({ accion: 'cambiar_estado', user_id: a2.uid, activo: false, revision: await revDe(a2.uid) }); const dur = await stMatriz(s1.at, ob);
    rec('ST1 R-A desactivada: token anterior sin acceso a Storage (lista, leer, firmar, modificar)', dx.status === 200 && dur.lista.endsWith('n=0') && dur.leer_A2 === 'denegado' && dur.firmar_A2 === 'denegado', JSON.stringify(dur));
    await dormir(3500); await admin({ accion: 'cambiar_estado', user_id: a2.uid, activo: true, revision: await revDe(a2.uid) });
    const tras = await stMatriz(s1.at, ob), tras2 = await stMatriz(s2.at, ob); const sub = await subirPdf(s1.at, `qa8s/${uuid()}.pdf`); const del2 = await sto(s1.at, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: [A2] }) }); const ow3 = await stOwner();
    rec('ST1 R-A cuenta ACTIVA de nuevo: los tokens anteriores (s1 y s2) siguen sin acceso a Storage: lista, leer, firmar, SUBIR y ELIMINAR (el hueco se cerró)', tras.lista.endsWith('n=0') && tras.leer_A2 === 'denegado' && tras.firmar_A2 === 'denegado' && tras2.lista.endsWith('n=0') && tras2.leer_A2 === 'denegado' && sub.status >= 400 && ow3.nombres.includes(A2.split('/')[1]), JSON.stringify({ s1: tras.lista + ' ' + tras.leer_A2 + ' ' + tras.firmar_A2, s2: tras2.lista, subir: sub.status, eliminar: del2.status + ' objeto sigue=' + ow3.nombres.includes(A2.split('/')[1]) }));
    const rf = await A.refresh(s1.rt); let rfm = null; if (rf.status === 200 && rf.body && rf.body.access_token) rfm = await stMatriz(rf.body.access_token, ob);
    rec('ST1 R-A renovar la sesión anterior (refresh) no devuelve el acceso a Storage', !rfm || (rfm.lista.endsWith('n=0') && rfm.leer_A2 === 'denegado'), rfm ? rfm.lista + ' ' + rfm.leer_A2 : 'refresh ' + rf.status);
    const n3 = await login(a2.email, a2.pw); const nueva = await stMatriz(n3.at, ob); const cl = claims(n3.at);
    rec('ST1 R-A ingreso NUEVO tras reactivar: accede de inmediato (lista, lee, firma) y el token trae session_id', nueva.leer_A2 === 'ok' && nueva.firmar_A2 === 'ok' && !nueva.lista.endsWith('n=0') && !!cl.session_id, `${nueva.lista} ${nueva.leer_A2} ${nueva.firmar_A2} session_id=${!!cl.session_id}`);
    const nf = await sto(s1.at, `object/sign/patient-documents/${A2}`, { method: 'POST', body: JSON.stringify({ expiresIn: 60 }) });
    rec('ST1 R-A URL firmada NUEVA con el token revocado: denegada', nf.status >= 400, nf.status);
    let ant = '-'; if (url) { const g = await fetch(`${base}/storage/v1${url}`, { cache: 'no-store', headers: { Range: 'bytes=0-0' } }); ant = g.status; await g.arrayBuffer(); }
    rec('ST1 (documentado aparte) la URL firmada emitida ANTES de la revocación sigue valiendo hasta vencer (300 s)', true, `GET = ${ant} (esperado 200 mientras no venza; no es revocable)`);
    const igual1 = await leerIgual(s1.at); const otraUrl = await sto(s1.at, `object/authenticated/patient-documents/${A2}?otra=${uuid()}`, { headers: { ...hdr(s1.at), Range: 'bytes=0-0' } });
    rec('ST1 (documentado aparte) la MISMA lectura (misma URL y mismo token) ya realizada antes de la revocación puede repetirse desde la caché de borde; cualquier otra URL o recurso con ese token se deniega', true, `lectura idéntica: antes ${igual0} / después ${igual1}; misma ruta con otro parámetro: ${otraUrl.status}`);
    S.st.a2 = { A2, nueva: n3.at }; guardar(); return { dur, tras, tras2, nueva };
  };
  fases.ST2 = async () => {   // R-B: restablecer contraseña (cuenta qa8s_rst)
    const c = S.cuentas.qa8s_rst; const c1 = await login(c.email, c.pw), c2 = await login(c.email, c.pw); const R = `qa8s/${uuid()}.pdf`; const up = await subirPdf(c2.at, R); const ob = { R };
    const antes = await stMatriz(c1.at, ob); rec('ST2 antes del reset: acceso normal', up.status < 300 && antes.leer_R === 'ok', `${up.status} ${antes.lista} ${antes.leer_R}`);
    await A.logout(c1.at, 'local'); const rs = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); rec('ST2 restablecer', rs.status === 200 && !!rs.body.password_temporal, rs.status);
    await dormir(3500); const z = await login(c.email, rs.body.password_temporal); const k = await fn(z.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('st2b') }); rec('ST2 cambio obligatorio: la cuenta vuelve a estar ACTIVA', k.status === 200 && k.body && k.body.estado === 'activa', k.status);
    const v1 = await stMatriz(c1.at, ob), v2 = await stMatriz(c2.at, ob);
    rec('ST2 tras el reset y con la cuenta activa: el token de la sesión cerrada antes y el de la sesión activa al reset NO acceden a Storage', [v1, v2].every((v) => v.lista.endsWith('n=0') && v.leer_R === 'denegado' && v.firmar_R === 'denegado'), `${v1.lista}/${v1.leer_R} ${v2.lista}/${v2.leer_R}`);
    const z2 = await login(c.email, PW_NUEVA('st2b')); const nz = await stMatriz(z2.at, ob); rec('ST2 sesión nueva legítima tras el cambio: accede de inmediato', nz.leer_R === 'ok' && nz.firmar_R === 'ok' && !nz.lista.endsWith('n=0'), `${nz.lista} ${nz.leer_R}`);
    S.st.rst = { R }; guardar(); return { v1, v2, nz };
  };
  fases.ST3 = async () => {   // limpieza de objetos sintéticos con el dueño (sólo nombres del prefijo qa8s)
    const ow = await stOwner(); const nombres = ow.nombres.map((n) => 'qa8s/' + n); let borrados = 0;
    for (let i = 0; i < nombres.length; i += 20) { const r = await sto(ow.token, 'object/patient-documents', { method: 'DELETE', body: JSON.stringify({ prefixes: nombres.slice(i, i + 20) }) }); try { borrados += JSON.parse(r.texto).length; } catch (_e) { /* sin lista */ } }
    const ow2 = await stOwner(); rec('ST3 objetos sintéticos eliminados', ow2.nombres.length === 0, `antes ${nombres.length}, borrados ${borrados}, quedan ${ow2.nombres.length}`); return S.res;
  };

  // ======================= RF · revocación final del restablecimiento (Bloque 2B fase 6), contra STAGING con admin-users redesplegada; cuentas qa9f_* =======================
  fases.RF1 = async () => {   // restablecer con ingresos CONCURRENTES con la contraseña anterior; confirmación; tokens previos
    const n = 'qa9f_a'; if (!S.cuentas[n]) { const a = await altaActiva(n, 'secretaria'); rec('RF1 cuenta ' + n + ' activa', a.ok, a.paso); if (!a.ok) return S.res; }
    const c = S.cuentas[n]; const previo = await login(c.email, c.pw); const tokens = []; let seguir = true;
    const carrera = (async () => { for (let i = 0; i < 8 && seguir; i++) { const l = await login(c.email, c.pw); if (l.ok) tokens.push(l.at); await dormir(60); } })();
    const t0 = performance.now(); const rs = await admin({ accion: 'restablecer_password', user_id: c.uid, revision: await revDe(c.uid) }); const ms = Math.round(performance.now() - t0); seguir = false; await carrera;
    rec('RF1 restablecer (con ingresos concurrentes con la contraseña anterior): 200, pendiente y con temporal', rs.status === 200 && !!rs.body.password_temporal && rs.body.estado === 'pendiente_cambio_password', `${rs.status} ${rs.body && rs.body.estado} en ${ms} ms; ingresos concurrentes que lograron entrar: ${tokens.length}`);
    const todos = [previo.at, ...tokens]; const tras = []; for (const tk of todos) tras.push(await pg(tk));
    rec('RF1 tras el restablecimiento NINGUNA sesión previa ni del intervalo accede (PostgREST y RPC)', tras.every((x) => x.rest === 401 && x.rpc === 401), tras.map((x) => x.rest + '/' + x.rpc).join(' '));
    const vieja = await login(c.email, c.pw); rec('RF1 la contraseña anterior ya no ingresa', !vieja.ok, vieja.status);
    const z = await login(c.email, rs.body.password_temporal); const az = z.ok ? await pg(z.at) : null; rec('RF1 la persona ingresa con la temporal (cuenta aún sin acceso a datos)', z.ok, z.ok ? `${az.rest}/${az.rpc}` : 'login ' + z.status);
    const k = await fn(z.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('rf1b') }); rec('RF1 cambio obligatorio: la cuenta queda ACTIVA', k.status === 200 && k.body && k.body.estado === 'activa', k.status);
    const post = []; for (const tk of todos) post.push(await pg(tk)); const z2 = await login(c.email, PW_NUEVA('rf1b')); const a2 = await pg(z2.at);
    rec('RF1 con la cuenta ACTIVA: las sesiones previas y del intervalo siguen rechazadas y la sesión nueva accede', post.every((x) => x.rest === 401 && x.rpc === 401) && a2.rest === 200 && a2.rpc === 200, `previas ${post.map((x) => x.rest).join(',')} nueva ${a2.rest}/${a2.rpc}`);
    S.rf = { uid: c.uid, email: c.email }; guardar(); return S.res;
  };
  fases.RF2 = async () => {   // reactivar CON contraseña nueva (cambiar_estado + restablecer)
    const n = 'qa9f_b'; if (!S.cuentas[n]) { const a = await altaActiva(n, 'secretaria'); rec('RF2 cuenta ' + n + ' activa', a.ok, a.paso); if (!a.ok) return S.res; }
    const c = S.cuentas[n]; const s1 = await login(c.email, c.pw);
    const d = await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: false, revision: await revDe(c.uid) }); await dormir(3500);
    const a = await admin({ accion: 'cambiar_estado', user_id: c.uid, activo: true, restablecer: true, revision: await revDe(c.uid), motivo: 'regresó (QA)' });
    rec('RF2 reactivar con restablecimiento: 200, pendiente (nunca activa de golpe) y con temporal', d.status === 200 && a.status === 200 && a.body.estado === 'pendiente_cambio_password' && !!a.body.password_temporal, `${d.status}/${a.status} ${a.body && a.body.estado}`);
    const t = await pg(s1.at); rec('RF2 el token anterior sigue rechazado', t.rest === 401 && t.rpc === 401, `${t.rest}/${t.rpc}`);
    const z = await login(c.email, a.body.password_temporal); const k = await fn(z.at, { accion: 'cambiar_password_obligatorio', password_nueva: PW_NUEVA('rf2b') }); rec('RF2 cambio obligatorio: queda ACTIVA', k.status === 200 && k.body && k.body.estado === 'activa', k.status);
    const z2 = await login(c.email, PW_NUEVA('rf2b')); const a2 = await pg(z2.at); const t2 = await pg(s1.at); rec('RF2 sesión nueva accede; token anterior sigue rechazado', a2.rest === 200 && a2.rpc === 200 && t2.rest === 401, `${a2.rest}/${a2.rpc} anterior ${t2.rest}`);
    S.rf2 = { uid: c.uid }; guardar(); return S.res;
  };
  return { pg, medirRend, publicos, S, A, fn, rpc, rest, stor, login, claims, dormir, uuid, rec, fases, admin, estadoDe, revDe, ctx, altaActiva, PW_NUEVA, jwtDueno, setOwner: (o) => { S.owner = o; } };
}
