// QA local dirigido de la REVOCACIÓN FINAL del restablecimiento (Bloque 2B, fase 6). PostgreSQL real (PGlite) con el SQL maestro + el componente base de sesiones + Auth SIMULADO.
// Objetivo: una sesión creada con la contraseña ANTERIOR mientras se restablece (entre la primera revocación y la actualización en Auth) no puede valer cuando la cuenta vuelva a estar activa.
// Orden garantizado: (1) cuenta sin acceso + revocación; (2) contraseña en Auth; (3) revocación FINAL confirmada en la base; (4) recién entonces se entrega la temporal; (5) la activación sólo la hace la persona al confirmar.
// Todo sintético y en memoria. Los fallos parciales se inyectan con ent.fallas / ent.saltos / ent.demoras (el tope de espera NO cancela la operación remota).
const uuid = () => crypto.randomUUID();
const esperar = (ms) => new Promise((r) => setTimeout(r, ms));
const NUEVA = 'Nueva-Clave-2026x';

export async function revocacionFinal(ent, reg, { prefijo = 'qa6f' } = {}) {
  const aserta = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  const NOMBRE_EMIT = 'rpc:cardiolink_usuario_credencial_emitir_v1';
  async function t(nombre, fn) {
    try { ent.fallas.clear(); ent.saltos.clear(); ent.hooks.clear(); ent.hooksN.clear(); ent.demoras.clear(); ent.reloj.offset = 0; ent.comp.adminPasswordCierraSesiones = true; ent.comp.userPutCierraOtras = true; ent.reiniciarLimitador();
      const r = await fn(); reg(true, 'RF ' + nombre, typeof r === 'string' ? r : ''); } catch (e) { reg(false, 'RF ' + nombre, e.message || String(e)); }
  }
  const admin = await ent.cuentaConRol(prefijo + '_adm', 'admin'); const sesAdmin = (await ent.login(admin.email, admin.password)).accessToken;
  const llamar = (cuerpo) => ent.llamar(sesAdmin, cuerpo);
  let seq = 0;
  async function activar() {                                          // alta + primer ingreso + cambio obligatorio => cuenta activa
    const usuario = `${prefijo}_${++seq}`; const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario, rol: 'secretaria' }); aserta(c.status === 201, 'alta ' + c.texto);
    const l = await ent.login(c.body.email, c.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(k.status === 200 && k.body.estado === 'activa', 'activación ' + k.texto);
    return { uid: c.body.user_id, email: c.body.email, password: NUEVA };
  }
  const revision = async (uid) => (await ent.rol(uid)).revision;
  const emitidas = async (uid) => (await ent.eventos(uid, 'credencial_emitida')).length;
  const reset = (m, extra = {}) => llamar({ accion: 'restablecer_password', user_id: m.uid, revision: extra.revision, ...(extra.motivo ? { motivo: extra.motivo } : {}) });

  await t('1 restablecer: la temporal se entrega DESPUÉS de la revocación final; hay dos emisiones auditadas (la del administrador y la final); la revisión devuelta es la real; la persona confirma y la cuenta queda activa', async () => {
    const m = await activar(); const n0 = await emitidas(m.uid); const r = await reset(m, { revision: await revision(m.uid), motivo: 'olvidó la contraseña' });
    aserta(r.status === 200 && r.body.estado === 'pendiente_cambio_password' && r.body.password_temporal, r.texto);
    aserta((await emitidas(m.uid)) - n0 === 2, 'dos emisiones auditadas: ' + ((await emitidas(m.uid)) - n0));
    aserta(JSON.stringify((await ent.eventos(m.uid, 'credencial_emitida')).slice(-1)).includes('revocación final'), 'la última emisión es la revocación final');
    aserta(r.body.revision === await revision(m.uid), 'revisión devuelta = revisión real'); aserta(ent.users.get(m.uid).password === r.body.password_temporal, 'la temporal entregada es la vigente en Auth');
    aserta(await ent.ctxRol(m.uid) === null && (await ent.rol(m.uid)).active === false, 'sigue SIN acceso hasta que la persona confirme');
    const l = await ent.login(m.email, r.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'b' });
    aserta(k.status === 200 && k.body.estado === 'activa' && await ent.ctxRol(m.uid) === 'secretaria', 'la persona confirma sin trabas, incluso al instante: ' + k.texto);
  });

  await t('2 INTERVALO: una sesión abierta con la contraseña ANTERIOR 2,6 s después de la primera revocación (Auth lento y sin cerrar sesiones) NO vale tras la revocación final; sin ella (código anterior) sí valía; la confirmación además la cierra', async () => {
    async function caso(conSello) {
      ent.crearManejador({ revocacionFinal: conSello }); ent.comp.adminPasswordCierraSesiones = false;   // peor caso: Auth NO cierra las sesiones existentes al cambiar la contraseña
      const m = await activar(); let X = null;
      ent.hooks.set('admin.actualizarUsuario', async () => { await esperar(2600); X = await ent.login(m.email, m.password); });   // ingreso con la contraseña vieja, más allá del margen de 2 s
      const r = await reset(m, { revision: await revision(m.uid) }); aserta(r.status === 200 && X && X.ok, 'reset ' + r.texto);
      return { m, X, r, vigente: await ent.tokenVigente(m.uid, X.sessionId) };
    }
    const sin = await caso(false); aserta(sin.vigente === true, 'sin revocación final la sesión del intervalo SÍ valía (confirma el hallazgo)');
    const con = await caso(true); aserta(con.vigente === false, 'con revocación final la sesión del intervalo NO vale');
    const l = await ent.login(con.m.email, con.r.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'c' });
    aserta(k.status === 200 && await ent.ctxRol(con.m.uid) === 'secretaria', 'la persona confirma ' + k.texto); aserta(!ent.sessions.has(con.X.sessionId) && (await ent.tokenVigente(con.m.uid, con.X.sessionId)) === false, 'con la cuenta ACTIVA la sesión del intervalo fue cerrada y sigue sin valer');
    ent.crearManejador();
  });

  await t('3 FALLA la revocación final (SQL) tras actualizar Auth: 502 parcial, SIN contraseña entregada, la cuenta sigue sin acceso y la vieja ya no sirve; el reintento completa', async () => {
    const m = await activar(); ent.saltos.set(NOMBRE_EMIT, 1); ent.fallas.set(NOMBRE_EMIT, 1);   // la 1.ª emisión pasa; la 2.ª (final) falla
    const n0 = await emitidas(m.uid); const r = await reset(m, { revision: await revision(m.uid) });
    aserta(r.status === 502 && r.body.codigo === 'REVOCACION_FINAL_NO_CONFIRMADA' && r.body.parcial === true, r.texto);
    const pwAuth = ent.users.get(m.uid).password; aserta(pwAuth !== m.password && !r.texto.includes(pwAuth) && !/password_temporal/.test(r.texto), 'la contraseña aplicada en Auth no se entrega');
    aserta(await ent.ctxRol(m.uid) === null && (await ent.rol(m.uid)).active === false, 'sin acceso a datos'); aserta(!(await ent.login(m.email, m.password)).ok, 'la contraseña anterior ya no ingresa');
    aserta((await emitidas(m.uid)) - n0 === 1, 'sólo la primera emisión quedó registrada');
    const re = await reset(m, { revision: await revision(m.uid) }); aserta(re.status === 200 && re.body.password_temporal, 'reintento ' + re.texto); aserta(ent.users.get(m.uid).password === re.body.password_temporal, 'la entregada es la vigente');
    const l = await ent.login(m.email, re.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'd' }); aserta(k.status === 200 && await ent.ctxRol(m.uid) === 'secretaria', 'la persona confirma tras el reintento');
  });

  await t('4 Timeout de Auth (la operación remota se completa DESPUÉS del tope): 504 sin contraseña, no se intenta la revocación final (no se sabe si Auth cambió), la cuenta sigue sin acceso; el reintento completa', async () => {
    const m = await activar(); ent.crearManejador({ topeAuthMs: 40 }); ent.demoras.set('admin.actualizarUsuario', { ms: 150, efecto: 'despues' }); const n0 = await emitidas(m.uid);
    const r = await reset(m, { revision: await revision(m.uid) }); aserta(r.status === 504 && r.body.codigo === 'AUTH_TIEMPO_AGOTADO' && !/password_temporal/.test(r.texto), r.texto);
    await esperar(300); aserta(ent.users.get(m.uid).password !== m.password, 'la operación tardía de Auth SÍ se aplicó (un timeout no la cancela)'); aserta((await emitidas(m.uid)) - n0 === 1, 'no se intentó la revocación final tras un timeout');
    aserta(await ent.ctxRol(m.uid) === null && !(await ent.login(m.email, m.password)).ok, 'sin acceso y la vieja ya no ingresa');
    ent.crearManejador(); const re = await reset(m, { revision: await revision(m.uid) }); aserta(re.status === 200 && re.body.password_temporal, 'reintento ' + re.texto);
    const l = await ent.login(m.email, re.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'e' }); aserta(k.status === 200 && await ent.ctxRol(m.uid) === 'secretaria', 'confirma tras el reintento');
  });

  await t('5 Auth falla del todo (no aplica la contraseña): 502 sin contraseña y sin revocación final; la vieja sigue en Auth pero la cuenta no tiene acceso; el reintento completa', async () => {
    const m = await activar(); ent.fallas.set('admin.actualizarUsuario', 1); const n0 = await emitidas(m.uid);
    const r = await reset(m, { revision: await revision(m.uid) }); aserta(r.status === 502 && r.body.codigo === 'AUTH_PASSWORD_NO_APLICADA' && !/password_temporal/.test(r.texto), r.texto);
    aserta((await emitidas(m.uid)) - n0 === 1, 'una sola emisión'); aserta(await ent.ctxRol(m.uid) === null && (await ent.login(m.email, m.password)).ok, 'sin acceso a datos aunque la vieja todavía ingresa en Auth');
    const re = await reset(m, { revision: r.body.revision }); aserta(re.status === 200, 'reintento con la revisión devuelta ' + re.texto);
  });

  await t('6 inicio de sesión CONCURRENTE con la contraseña anterior justo antes de la revocación final: Auth ya la cambió, no ingresa; el reset termina bien', async () => {
    const m = await activar(); let L = null; ent.hooksN.set(NOMBRE_EMIT, { n: 2, fn: async () => { L = await ent.login(m.email, m.password); } });   // se ejecuta antes de la 2.ª emisión (la final)
    const r = await reset(m, { revision: await revision(m.uid) }); aserta(r.status === 200 && L && L.ok === false, 'reset ' + r.texto + ' login concurrente ok=' + (L && L.ok));
  });

  await t('7 reactivar CON contraseña nueva: también pasa por la revocación final; queda pendiente (nunca activa de golpe) y sólo accede tras el cambio obligatorio', async () => {
    const m = await activar(); const d = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: await revision(m.uid) }); aserta(d.status === 200, 'desactivar');
    const n0 = await emitidas(m.uid); const a = await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: true, restablecer: true, revision: await revision(m.uid), motivo: 'regresó' });
    aserta(a.status === 200 && a.body.estado === 'pendiente_cambio_password' && a.body.password_temporal, a.texto); aserta((await emitidas(m.uid)) - n0 === 2, 'emisión + revocación final'); aserta(a.body.revision === await revision(m.uid), 'revisión real');
    aserta(await ent.ctxRol(m.uid) === null, 'sin acceso hasta confirmar'); const l = await ent.login(m.email, a.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA + 'f' }); aserta(k.status === 200 && await ent.ctxRol(m.uid) === 'secretaria', 'accede tras el cambio');
  });

  await t('8 cuenta desactivada por el administrador: restablecer no la reactiva (la revocación final conserva activar_al_confirmar=false) y la respuesta sigue diciendo "desactivada"', async () => {
    const m = await activar(); await llamar({ accion: 'cambiar_estado', user_id: m.uid, activo: false, revision: await revision(m.uid) });
    const r = await reset(m, { revision: await revision(m.uid) }); aserta(r.status === 200 && r.body.estado === 'desactivada' && r.body.password_temporal, r.texto);
    aserta((await ent.cred(m.uid)).activar_al_confirmar === false && await ent.ctxRol(m.uid) === null, 'sigue desactivada');
  });

  await t('9 secretos: ninguna contraseña (ni la aplicada en Auth cuando la revocación final falló) aparece en logs, auditoría ni respuestas de error', async () => {
    const secretos = [...ent.secretos].filter((s) => s && s.length >= 8); const logs = JSON.stringify(ent.logs); const eventos = JSON.stringify(await ent.q('select * from public.cardiolink_usuarios_eventos_v1'));
    for (const s of secretos) { aserta(!logs.includes(s), 'secreto en logs'); aserta(!eventos.includes(s), 'secreto en auditoría'); }
    for (const e of ent.respuestas.filter((x) => x.status >= 400)) for (const s of secretos) aserta(!e.texto.includes(s), `secreto en error ${e.accion}/${e.status}`);
    const claves = new Set(ent.logs.flatMap((e) => Object.keys(e))); aserta([...claves].every((k) => ['accion', 'http', 'codigo', 'paso', 'nombre', 'ambito'].includes(k)), 'sólo claves de log permitidas: ' + [...claves].join(','));
    return `${secretos.length} secretos revisados`;
  });
}
