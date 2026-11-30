// QA local dirigido de la MITIGACIÓN de reservas (Bloque 2B-1): tope de 15 s en Auth, ventana de recuperación de 120 s, presupuesto por solicitud, verificaciones antes de recuperar
// y control mínimo adicional (concesión atómica del intento, SQL propuesto). Se ejecuta SIN el SQL de concesión (ventana por edad) y CON él (lease). Todo en memoria.
// "El tope de espera NO cancela la operación remota": el Auth simulado completa la llamada DESPUÉS del tope (efecto 'despues') o nunca (efecto 'ninguno').
const uuid = () => crypto.randomUUID();
const esperar = (ms) => new Promise((r) => setTimeout(r, ms));

export async function reservas(ent, reg, { lease = false, prefijo = 'qa4r' } = {}) {
  const aserta = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  const etq = lease ? ' [con concesión atómica]' : ' [ventana por edad]';
  let n = 0;
  const cfgT = (extra = {}) => ent.crearManejador({ topeAuthMs: 40, ventanaAltaMs: 120000, usarLease: lease, ...extra });
  async function t(nombre, fn) {
    n++; try { ent.reiniciarLimitador(); ent.fallas.clear(); ent.saltos.clear(); ent.hooks.clear(); ent.hooksN.clear(); ent.demoras.clear(); ent.reloj.offset = 0; cfgT();
      const r = await fn(); reg(true, nombre + etq, typeof r === 'string' ? r : ''); } catch (e) { reg(false, nombre + etq, e.message || String(e)); }
  }
  const admin = await ent.cuentaConRol(prefijo + '_adm', 'admin'); let sesAdmin = (await ent.login(admin.email, admin.password)).accessToken;
  const llamar = (cuerpo) => ent.llamar(sesAdmin, cuerpo);
  let seq = 0; const nombre = () => `${prefijo}_${++seq}`;
  const envejecer = (sol) => ent.q(`update public.cardiolink_usuarios_altas_v1 set creada_en = now() - interval '3 minutes', vence_en = now() + interval '27 minutes'${lease ? ', intento_en = NULL' : ''} where solicitud_id = '${sol}'`);
  const estadoReserva = async (sol) => (await ent.q(`select estado from public.cardiolink_usuarios_altas_v1 where solicitud_id = '${sol}'`))[0].estado;
  const cuentas = (usuario) => [...ent.users.values()].filter((u) => u.email.startsWith(usuario + '@'));
  const cuerpoAlta = (usuario, sol = uuid()) => ({ accion: 'crear_usuario', solicitud_id: sol, usuario, rol: 'secretaria' });
  // deja una cuenta de Auth ya creada "tarde" (con el vínculo a la solicitud) y la reserva vieja: estado típico tras un timeout de createUser
  async function cuentaTardia(usuario) {
    const sol = uuid(); const cuerpo = cuerpoAlta(usuario, sol);
    ent.demoras.set('admin.crearUsuario', { ms: 150, efecto: 'despues' }); const a = await llamar(cuerpo);
    aserta(a.status === 504 && a.body.codigo === 'AUTH_TIEMPO_AGOTADO', 'timeout de createUser: ' + a.texto); await esperar(260);
    aserta(cuentas(usuario).length === 1, 'la cuenta se creó DESPUÉS del tope'); await envejecer(sol); ent.demoras.clear();
    return { sol, cuerpo, uid: cuentas(usuario)[0].id };
  }

  await t('RS1 Auth responde normalmente: alta y reintento posterior (200 repetida, sin contraseña, contraseña original vigente)', async () => {
    const u = nombre(); const sol = uuid(); const a = await llamar(cuerpoAlta(u, sol)); aserta(a.status === 201 && a.body.password_temporal, a.texto);
    const b = await llamar(cuerpoAlta(u, sol)); aserta(b.status === 200 && b.body.sin_password === true && !('password_temporal' in b.body), 'repetida: ' + b.texto);
    aserta((await ent.login(a.body.email, a.body.password_temporal)).ok && cuentas(u).length === 1, 'contraseña vigente y una sola cuenta');
  });
  await t('RS2 Auth NO responde dentro del tope y no completa: 504 sin contraseña, reserva intacta, sin cuenta; recuperable después de la ventana (una sola cuenta)', async () => {
    const u = nombre(); const sol = uuid(); const cuerpo = cuerpoAlta(u, sol); ent.demoras.set('admin.crearUsuario', { ms: 150, efecto: 'ninguno' });
    const a = await llamar(cuerpo); aserta(a.status === 504 && a.body.codigo === 'AUTH_TIEMPO_AGOTADO' && a.body.parcial === true && !('password_temporal' in a.body) && a.body.reintentar_en_s === 120, a.texto);
    await esperar(260); aserta(cuentas(u).length === 0 && (await estadoReserva(sol)) === 'reservada', 'sin cuenta y con la reserva vigente (no se canceló)');
    const pronto = await llamar(cuerpo); aserta(pronto.status === 409 && pronto.body.codigo === 'ALTA_EN_CURSO', 'dentro de la ventana: en curso ' + pronto.texto);
    await envejecer(sol); const ok = await llamar(cuerpo); aserta(ok.status === 201 && (await ent.login(ok.body.email, ok.body.password_temporal)).ok && cuentas(u).length === 1, 'recuperación: ' + ok.texto);
  });
  await t('RS3 Auth COMPLETA la creación DESPUÉS del tope: la primera no devuelve contraseña; la recuperación verifica la cuenta (vínculo, nunca usada, sin credencial), emite UNA contraseña nueva y no duplica', async () => {
    const u = nombre(); const x = await cuentaTardia(u);
    aserta((await ent.rol(x.uid)) === null && (await estadoReserva(x.sol)) === 'reservada', 'cuenta tardía sin rol y reserva vigente');
    const ok = await llamar(x.cuerpo); aserta(ok.status === 201 && ok.body.user_id === x.uid && (await ent.login(ok.body.email, ok.body.password_temporal)).ok, 'recuperación: ' + ok.texto);
    aserta(cuentas(u).length === 1 && (await ent.rol(x.uid)).base_role === 'secretaria' && (await ent.eventos(x.uid, 'alta_confirmada')).length === 1, 'una cuenta, un rol, una confirmación');
  });
  await t('RS4 antes de recuperar se verifica el ESTADO REAL: cuenta ya usada → CUENTA_PREEXISTENTE sin tocar la contraseña; anterior a la reserva → idem; vínculo ajeno → CUENTA_AUTH_EXISTE sin tocarla', async () => {
    const u1 = nombre(); const a = await cuentaTardia(u1); const pw = ent.users.get(a.uid).password; await ent.q(`update auth.users set last_sign_in_at = now() where id = '${a.uid}'`);
    const r1 = await llamar(a.cuerpo); aserta(r1.status === 409 && r1.body.codigo === 'CUENTA_PREEXISTENTE' && ent.users.get(a.uid).password === pw && !('password_temporal' in r1.body), 'ya usada: ' + r1.texto);
    const u2 = nombre(); const b = await cuentaTardia(u2); const pw2 = ent.users.get(b.uid).password; await ent.q(`update auth.users set created_at = now() - interval '1 day' where id = '${b.uid}'`);
    const r2 = await llamar(b.cuerpo); aserta(r2.status === 409 && r2.body.codigo === 'CUENTA_PREEXISTENTE' && ent.users.get(b.uid).password === pw2, 'anterior a la reserva: ' + r2.texto);
    const u3 = nombre(); const c = await cuentaTardia(u3); const pw3 = ent.users.get(c.uid).password; ent.users.get(c.uid).app_metadata = { cardiolink_solicitud: uuid() };
    const r3 = await llamar(c.cuerpo); aserta(r3.status === 409 && r3.body.codigo === 'CUENTA_AUTH_EXISTE' && ent.users.get(c.uid) && ent.users.get(c.uid).password === pw3, 'vínculo ajeno: ' + r3.texto);
  });
  await t('RS5 otra operación confirma el alta ENTRE la lectura y la escritura de la contraseña: la recuperación NO pisa la credencial vigente y no devuelve contraseña', async () => {
    const u = nombre(); const x = await cuentaTardia(u); const pw = ent.users.get(x.uid).password;
    ent.hooksN.set('rpc:cardiolink_usuario_alta_reservar_v1', { n: 2, fn: async () => { const k = await ent.deps.rpc('cardiolink_usuario_alta_confirmar_v1', { p_actor: admin.id, p_solicitud: x.sol, p_user_id: x.uid, p_vence_horas: 72 }); aserta(!k.error, 'confirmación intercalada ' + JSON.stringify(k.error)); } });
    const r = await llamar(x.cuerpo); aserta(r.status === 200 && r.body.sin_password === true && !('password_temporal' in r.body), 'debe responder "ya confirmada": ' + r.texto);
    aserta(ent.users.get(x.uid).password === pw, 'la contraseña de la otra operación no se tocó'); aserta((await ent.eventos(x.uid, 'alta_confirmada')).length === 1, 'una sola confirmación');
  });
  await t('RS6 dos RECUPERACIONES simultáneas: ninguna cuenta duplicada ni rol doble' + (lease ? '; con la concesión atómica exactamente UNA procede (201) y la otra recibe ALTA_EN_CURSO' : ' (informativo: sin la concesión pueden proceder las dos)'), async () => {
    const u = nombre(); const x = await cuentaTardia(u); const [a, b] = await Promise.all([llamar(x.cuerpo), llamar(x.cuerpo)]); const ok = [a, b].filter((r) => r.status === 201);
    aserta(cuentas(u).length === 1 && (await ent.q(`select count(*)::int c from public.cardiolink_user_roles where user_id = '${x.uid}'`))[0].c === 1, 'una cuenta y un rol');
    if (lease) { aserta(ok.length === 1 && [a, b].filter((r) => r.status === 409 && r.body.codigo === 'ALTA_EN_CURSO').length === 1, 'un 201 y un ALTA_EN_CURSO: ' + a.status + '/' + b.status + ' ' + a.texto + b.texto); aserta((await ent.login(ok[0].body.email, ok[0].body.password_temporal)).ok, 'la contraseña informada es la vigente'); }
    return lease ? '' : `respuestas ${a.status}/${b.status}; 201 recibidos: ${ok.length}`;
  });
  await t('RS7 intento anterior que Auth completa TARDE no pisa una recuperación posterior' + (lease ? ' (la concesión bloquea el segundo intento hasta que pase la ventana)' : ' (informativo: sin la concesión el segundo intento puede ser pisado)'), async () => {
    const u = nombre(); const x = await cuentaTardia(u);
    ent.demoras.set('admin.actualizarUsuario', { ms: 150, efecto: 'despues' }); const b = await llamar(x.cuerpo);        // B: la actualización de la contraseña supera el tope y Auth la aplica después
    aserta(b.status === 504 && b.body.codigo === 'AUTH_TIEMPO_AGOTADO' && !('password_temporal' in b.body), 'B: ' + b.texto);
    const c = await llamar(x.cuerpo);                                                                                      // C llega mientras la actualización tardía de B sigue pendiente
    if (lease) { aserta(c.status === 409 && c.body.codigo === 'ALTA_EN_CURSO', 'C debe esperar: ' + c.texto); await esperar(260); await envejecer(x.sol); const d = await llamar(x.cuerpo); aserta(d.status === 201 && (await ent.login(d.body.email, d.body.password_temporal)).ok, 'tras la ventana la recuperación procede y su contraseña rige: ' + d.texto); return ''; }
    await esperar(260); const vigente = c.status === 201 ? (await ent.login(c.body.email, c.body.password_temporal)).ok : null; return `sin concesión: C=${c.status}; su contraseña sigue vigente tras el efecto tardío de B: ${vigente}`;
  });
  await t('RS8 presupuesto por solicitud: si se agota entre pasos, 504 TIEMPO_AGOTADO, sin contraseña, sin eliminar la cuenta creada; recuperable después', async () => {
    const u = nombre(); const sol = uuid(); const cuerpo = cuerpoAlta(u, sol);
    ent.hooks.set('rpc:cardiolink_usuario_evento_auth_v1', async () => { ent.reloj.offset = 200000; });                   // el reloj salta 200 s después de crear la cuenta
    const a = await llamar(cuerpo); aserta(a.status === 504 && a.body.codigo === 'TIEMPO_AGOTADO' && !('password_temporal' in a.body), a.texto); ent.reloj.offset = 0;
    aserta(cuentas(u).length === 1 && (await estadoReserva(sol)) === 'reservada' && (await ent.eventos(cuentas(u)[0].id, 'auth_compensacion')).length === 0, 'la cuenta creada NO se elimina y la reserva sigue vigente');
    await envejecer(sol); const r = await llamar(cuerpo); aserta(r.status === 201 && cuentas(u).length === 1 && (await ent.login(r.body.email, r.body.password_temporal)).ok, 'recuperación: ' + r.texto);
  });
  await t('RS9 otros flujos con Auth lento: restablecer → 504 AUTH_TIEMPO_AGOTADO parcial con la revisión para reintentar; activar → 504 sin activar', async () => {
    const m = await ent.cuentaConRol(nombre(), 'secretaria'); let rev = (await ent.rol(m.id)).revision; ent.demoras.set('admin.actualizarUsuario', { ms: 150, efecto: 'despues' });
    const r = await llamar({ accion: 'restablecer_password', user_id: m.id, revision: rev }); aserta(r.status === 504 && r.body.codigo === 'AUTH_TIEMPO_AGOTADO' && r.body.parcial === true && r.body.revision > rev && !('password_temporal' in r.body), r.texto);
    aserta((await ent.rol(m.id)).active === false, 'sin acceso (seguro)'); await esperar(260);
    const otra = await ent.cuentaConRol(nombre(), 'secretaria'); await llamar({ accion: 'cambiar_estado', user_id: otra.id, activo: false, revision: (await ent.rol(otra.id)).revision });
    ent.demoras.set('admin.actualizarUsuario', { ms: 150, efecto: 'despues' }); const a = await llamar({ accion: 'cambiar_estado', user_id: otra.id, activo: true, revision: (await ent.rol(otra.id)).revision });
    aserta(a.status === 504 && a.body.codigo === 'AUTH_TIEMPO_AGOTADO' && (await ent.rol(otra.id)).active === false, 'activar no se completa: ' + a.texto); await esperar(260);
  });
  if (lease) {
    await t('RS11 una ejecución que PIERDE la concesión antes de tocar Auth no modifica Auth ni confirma: devuelve ALTA_EN_CURSO (o ya creada si la otra ya confirmó) y la contraseña de la otra ejecución sigue vigente', async () => {
      const u = nombre(); const x = await cuentaTardia(u); let b = null;
      ent.hooks.set('rpc:cardiolink_usuario_alta_intento_vigente_v1', async () => { await envejecer(x.sol); b = await llamar(x.cuerpo); });   // justo antes de la verificación de A, pasa la ventana y B toma la concesión y completa
      const a = await llamar(x.cuerpo);
      aserta(b && b.status === 201 && b.body.password_temporal, 'B debía completar: ' + (b && b.texto)); aserta(!('password_temporal' in a.body) && ((a.status === 409 && a.body.codigo === 'ALTA_EN_CURSO') || (a.status === 200 && a.body.sin_password === true)), 'A debía perder sin contraseña (ALTA_EN_CURSO o ya creada): ' + a.texto);
      aserta((await ent.login(b.body.email, b.body.password_temporal)).ok, 'la contraseña de B sigue vigente (A no la pisó)'); aserta(cuentas(u).length === 1, 'una sola cuenta');
    });
    await t('RS12 propiedad e idempotencia de la concesión: otro intento_id, otro administrador, reserva cerrada o solicitud inexistente nunca resultan vigentes; la concesión no se libera ni se puede conceder dos veces dentro de la ventana', async () => {
      const u = nombre(); const x = await cuentaTardia(u); const J = (r) => (typeof r === 'string' ? JSON.parse(r) : r);
      const l1 = J((await ent.q(`select public.cardiolink_usuario_alta_intentar_v1('${admin.id}', '${x.sol}', 120) r`))[0].r); aserta(l1.puede === true && l1.intento_id, 'primera concesión');
      const l2 = J((await ent.q(`select public.cardiolink_usuario_alta_intentar_v1('${admin.id}', '${x.sol}', 120) r`))[0].r); aserta(l2.puede === false && !l2.intento_id && l2.espera_s > 0, 'segunda dentro de la ventana: no se concede ni se devuelve identificador');
      const v = async (sol, intento, actor = admin.id) => J((await ent.q(`select public.cardiolink_usuario_alta_intento_vigente_v1('${actor}', '${sol}', '${intento}') r`))[0].r).vigente;
      aserta((await v(x.sol, l1.intento_id)) === true, 'el titular es vigente'); aserta((await v(x.sol, uuid())) === false, 'otro intento_id no es vigente'); aserta((await v(uuid(), l1.intento_id)) === false, 'solicitud inexistente no es vigente');
      const otro = await ent.cuentaConRol(nombre(), 'secretaria'); let e = null; try { await ent.q(`select public.cardiolink_usuario_alta_intento_vigente_v1('${otro.id}', '${x.sol}', '${l1.intento_id}')`); } catch (er) { e = er; } aserta(e && e.hint === 'ACTOR_NO_AUTORIZADO', 'una cuenta sin permiso de gestión no puede consultar');
      await envejecer(x.sol); const l3 = J((await ent.q(`select public.cardiolink_usuario_alta_intentar_v1('${admin.id}', '${x.sol}', 120) r`))[0].r); aserta(l3.puede === true && l3.intento_id !== l1.intento_id, 'tras la ventana se concede uno NUEVO'); aserta((await v(x.sol, l1.intento_id)) === false && (await v(x.sol, l3.intento_id)) === true, 'el anterior deja de ser vigente (se reemplaza, no se libera)');
      const r = await llamar(x.cuerpo); aserta(r.status === 409, 'dentro de la ventana de l3 la repetida espera: ' + r.texto); await envejecer(x.sol); const f = await llamar(x.cuerpo); aserta(f.status === 201, 'recupera: ' + f.texto);
      aserta((await v(x.sol, l3.intento_id)) === false, 'con la reserva confirmada ningún intento es vigente'); let e2 = null; try { await ent.q(`select public.cardiolink_usuario_alta_intentar_v1('${admin.id}', '${x.sol}', 120)`); } catch (er) { e2 = er; } aserta(e2 && e2.code === '55000', 'no se concede sobre una reserva cerrada');
    });
  }
  if (lease) {
    await t('RS13 una repetida cuya concesión se evalúa DESPUÉS de que otra ejecución completó el alta (hallazgo real de STAGING) devuelve 200 sin contraseña, no un 409 ESTADO', async () => {
      const u = nombre(); const sol = uuid(); const cuerpo = cuerpoAlta(u, sol); const r0 = await ent.q(`select public.cardiolink_usuario_alta_reservar_v1('${admin.id}', '${sol}', '${u}', 'secretaria') r`); aserta(r0.length === 1, 'reserva'); await envejecer(sol);
      let c = null; ent.hooks.set('rpc:cardiolink_usuario_alta_intentar_v1', async () => { c = await llamar(cuerpo); });
      const b = await llamar(cuerpo); aserta(c && c.status === 201 && c.body.password_temporal, 'C debía completar: ' + (c && c.texto)); aserta(b.status === 200 && b.body.sin_password === true && !('password_temporal' in b.body), 'B: ' + b.texto);
      aserta((await ent.login(c.body.email, c.body.password_temporal)).ok && cuentas(u).length === 1, 'la contraseña de C rige y hay una sola cuenta');
    });
  }
  await t('RS14 RIESGO RESIDUAL medido: una actualización de contraseña de un intento anterior que Auth aplica DESPUÉS de que la cuenta ya fue activada: nunca expone una contraseña; el efecto es bloqueo de la persona (no compromiso) y se recupera con "restablecer"', async () => {
    const u = nombre(); const x = await cuentaTardia(u); ent.demoras.set('admin.actualizarUsuario', { ms: 700, efecto: 'despues' });
    const b = await llamar(x.cuerpo); ent.demoras.clear(); aserta(b.status === 504 && !('password_temporal' in b.body), 'B: ' + b.texto);                  // B: Auth queda con su actualización pendiente
    await envejecer(x.sol); const d = await llamar(x.cuerpo); aserta(d.status === 201 && d.body.password_temporal, 'D recupera: ' + d.texto);                // D: nueva ejecución tras la ventana
    const l = await ent.login(d.body.email, d.body.password_temporal); aserta(l.ok, 'D: la temporal rige'); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: 'Persona-Eligio-2026x' }); aserta(k.status === 200 && k.body.estado === 'activa', 'activada: ' + k.texto);
    await esperar(900);                                                                                                                                          // el efecto tardío de B llega ahora
    const sigue = (await ent.login(d.body.email, 'Persona-Eligio-2026x')).ok; const act = (await ent.rol(x.uid)).active;
    const rs = await llamar({ accion: 'restablecer_password', user_id: x.uid, revision: (await ent.rol(x.uid)).revision }); aserta(rs.status === 200 && rs.body.password_temporal, 'recuperación por restablecer: ' + rs.texto);
    aserta((await ent.login(d.body.email, rs.body.password_temporal)).ok, 'la temporal del restablecimiento rige');
    return `tras el efecto tardío: la contraseña elegida por la persona ${sigue ? 'SIGUE vigente' : 'ya NO rige (bloqueo; la contraseña aplicada por el intento anterior nunca fue expuesta)'}; cuenta activa=${act}; recuperación con restablecer OK`;
  });
  await t('RS10 invariantes finales: ninguna cuenta duplicada, ninguna reserva confirmada sin rol, ninguna compensación indebida', async () => {
    const emails = [...ent.users.values()].filter((u) => u.email.startsWith(prefijo + '_')).map((u) => u.email.toLowerCase()); aserta(new Set(emails).size === emails.length, 'correos duplicados');
    const sinRol = await ent.q(`select count(*)::int c from public.cardiolink_usuarios_altas_v1 a where a.email like '${prefijo}\\_%' and a.estado = 'confirmada' and not exists (select 1 from public.cardiolink_user_roles r where r.user_id = a.user_id)`); aserta(sinRol[0].c === 0, 'altas confirmadas sin rol');
    const multi = await ent.q(`select count(*)::int c from (select user_id from public.cardiolink_usuarios_altas_v1 where email like '${prefijo}\\_%' and estado = 'confirmada' group by 1 having count(*) > 1) z`); aserta(multi[0].c === 0, 'más de una confirmación por cuenta');
  });
  return n;
}
