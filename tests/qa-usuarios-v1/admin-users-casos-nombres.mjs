// QA local dirigido de admin-users v8: nombre y apellido de secretarias. PostgreSQL real (PGlite) con el SQL maestro + el incremental de nombres + Auth SIMULADO.
// `ent` = entorno CON el incremental; `entSin` = entorno SIN el incremental (compatibilidad: admin-users v8 desplegado antes que el SQL no debe romper nada de lo anterior).
const uuid = () => crypto.randomUUID();
const NUEVA = 'Nueva-Clave-2026x';

export async function nombres(ent, reg, entSin, { prefijo = 'qa8n' } = {}) {
  const aserta = (c, m) => { if (!c) throw new Error('FALLA ' + m); };
  async function t(nombre, fn, e0 = ent) { try { e0.fallas.clear(); e0.reiniciarLimitador(); const r = await fn(); reg(true, 'NM ' + nombre, typeof r === 'string' ? r : ''); } catch (e) { reg(false, 'NM ' + nombre, e.message || String(e)); } }
  const admin = await ent.cuentaConRol(prefijo + '_adm', 'admin'); const sesAdmin = (await ent.login(admin.email, admin.password)).accessToken;
  const llamar = (cuerpo) => ent.llamar(sesAdmin, cuerpo);
  let seq = 0; const usr = () => `${prefijo}_${++seq}`;
  const datosNombre = async (uid) => (await ent.q(`select nombre, apellido, revision, active, base_role from public.cardiolink_user_roles where user_id = '${uid}'`))[0];

  await t('1 crear secretaria con nombre y apellido: 201, el nombre se persiste en el servidor con evento cambio_nombre del administrador; la cuenta sigue pendiente y sin acceso (sin cambio de permisos)', async () => {
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: '  Ana   María ', apellido: ' Pérez ' });
    aserta(r.status === 201 && r.body.nombre === 'Ana María' && r.body.apellido === 'Pérez' && !r.body.nombre_pendiente && r.body.password_temporal && r.body.estado === 'pendiente_cambio_password', r.texto);
    const d = await datosNombre(r.body.user_id); aserta(d.nombre === 'Ana María' && d.apellido === 'Pérez' && d.active === false && d.base_role === 'secretaria', JSON.stringify(d));
    const e = await ent.eventos(r.body.user_id, 'cambio_nombre'); aserta(e.length === 1 && e[0].actor === admin.id && e[0].origen === 'servicio', 'evento');
  });
  await t('2 crear secretaria SIN nombre (cuentas y clientes anteriores): 201 igual que antes, sin campos de nombre ni evento', async () => {
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria' });
    aserta(r.status === 201 && !('nombre' in r.body) && !('nombre_pendiente' in r.body), r.texto); aserta((await ent.eventos(r.body.user_id, 'cambio_nombre')).length === 0, 'evento'); aserta((await datosNombre(r.body.user_id)).nombre === null, 'nombre');
  });
  await t('3 crear médico con nombre: 422 ROL_NO_APLICA ANTES de reservar nada (ni alta ni cuenta en Auth); el nombre del médico sigue saliendo del catálogo', async () => {
    const antes = await ent.contar(); const n0 = ent.users.size;
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'medico', nombre: 'Ana', apellido: 'Pérez' });
    aserta(r.status === 422 && r.body.codigo === 'ROL_NO_APLICA', r.texto); aserta(JSON.stringify(await ent.contar()) === JSON.stringify(antes) && ent.users.size === n0, 'dejó rastro');
  });
  await t('4 nombre inválido al crear: sólo nombre, sólo apellido, vacío o espacios, con < >, con control, 61 caracteres, clave desconocida: 422 y no se crea nada', async () => {
    const antes = await ent.contar(); const n0 = ent.users.size;
    const casos = [{ nombre: 'Ana' }, { apellido: 'Pérez' }, { nombre: '   ', apellido: 'Pérez' }, { nombre: '<b>Ana</b>', apellido: 'Pérez' }, { nombre: 'An\u0007a', apellido: 'Pérez' }, { nombre: 'x'.repeat(61), apellido: 'Pérez' }, { nombre: 'Ana', apellido: 'Pérez', clave_inventada: 1 }];
    for (const c of casos) {
      const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', ...c });
      aserta(r.status === 422 && ['NOMBRE_INVALIDO', 'CUERPO_INVALIDO'].includes(r.body.codigo), JSON.stringify(c) + ' => ' + r.texto);
    }
    aserta(JSON.stringify(await ent.contar()) === JSON.stringify(antes) && ent.users.size === n0, 'dejó rastro');
  });
  await t('5 editar_nombre con la revisión vigente: 200, revisión +1, evento con antes/después; no cambia rol, estado ni credencial; repetirlo es idempotente', async () => {
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria' }); const uid = c.body.user_id; const d0 = await datosNombre(uid); const cred0 = JSON.stringify(await ent.cred(uid));
    const r = await llamar({ accion: 'editar_nombre', user_id: uid, nombre: 'Lucía', apellido: 'Gómez', revision: d0.revision });
    aserta(r.status === 200 && r.body.cambio === true && r.body.revision === d0.revision + 1 && r.body.nombre === 'Lucía' && r.body.apellido === 'Gómez', r.texto);
    const d1 = await datosNombre(uid); aserta(d1.base_role === 'secretaria' && d1.active === d0.active && JSON.stringify(await ent.cred(uid)) === cred0, 'cambió algo más que el nombre');
    const e = await ent.eventos(uid, 'cambio_nombre'); aserta(e.length === 1 && e[0].antes.nombre === null && e[0].despues.nombre === 'Lucía' && e[0].actor === admin.id, 'evento');
    const again = await llamar({ accion: 'editar_nombre', user_id: uid, nombre: 'Lucía', apellido: 'Gómez', revision: d1.revision }); aserta(again.status === 200 && again.body.cambio === false && again.body.revision === d1.revision, again.texto);
  });
  await t('6 editar_nombre con revisión vieja: 409 REVISION y no escribe (revisión optimista)', async () => {
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: 'Ana', apellido: 'Pérez' }); const uid = c.body.user_id; const rev = (await datosNombre(uid)).revision;
    const ok = await llamar({ accion: 'editar_nombre', user_id: uid, nombre: 'Ana', apellido: 'Gómez', revision: rev }); aserta(ok.status === 200, ok.texto);
    const viejo = await llamar({ accion: 'editar_nombre', user_id: uid, nombre: 'Pisada', apellido: 'Pisada', revision: rev }); aserta(viejo.status === 409 && viejo.body.codigo === 'REVISION', viejo.texto); aserta((await datosNombre(uid)).apellido === 'Gómez', 'pisó');
  });
  await t('7 completar el nombre de una cuenta EXISTENTE sin nombre (cuenta antigua) funciona con su revisión actual', async () => {
    const sec = await ent.cuentaConRol(usr(), 'secretaria'); const d = await datosNombre(sec.id); aserta(d.nombre === null, 'partida');
    const r = await llamar({ accion: 'editar_nombre', user_id: sec.id, nombre: 'Marta', apellido: 'Díaz', revision: d.revision }); aserta(r.status === 200 && r.body.cambio === true, r.texto);
  });
  await t('8 editar_nombre sobre médico o administrador: 422 ROL_NO_APLICA y no cambia nada', async () => {
    const med = await ent.cuentaConRol(usr(), 'medico', { prof: await ent.profesionalLibre(0) }); const adm2 = await ent.cuentaConRol(usr(), 'admin');
    for (const u of [med, adm2]) {
      const d = await datosNombre(u.id); const r = await llamar({ accion: 'editar_nombre', user_id: u.id, nombre: 'Ana', apellido: 'Pérez', revision: d.revision });
      aserta(r.status === 422 && r.body.codigo === 'ROL_NO_APLICA', r.texto); aserta((await datosNombre(u.id)).nombre === null, 'escribió');
    }
  });
  await t('9 sólo administradores: una secretaria NO puede editar nombres (403 ACCESO_DENEGADO), sin sesión 401, y el actor no se acepta en el cuerpo', async () => {
    const sec = await ent.cuentaConRol(usr(), 'secretaria'); const s2 = (await ent.login(sec.email, sec.password)).accessToken; const d = await datosNombre(sec.id);
    const r = await ent.llamar(s2, { accion: 'editar_nombre', user_id: sec.id, nombre: 'Yo', apellido: 'Mismo', revision: d.revision }); aserta(r.status === 403 && r.body.codigo === 'ACCESO_DENEGADO', r.texto);
    const sin = await ent.llamar(null, { accion: 'editar_nombre', user_id: sec.id, nombre: 'Yo', apellido: 'Mismo', revision: d.revision }); aserta(sin.status === 401, sin.texto);
    const conActor = await llamar({ accion: 'editar_nombre', user_id: sec.id, nombre: 'Yo', apellido: 'Mismo', revision: d.revision, actor: sec.id }); aserta(conActor.status === 422 && conActor.body.codigo === 'CUERPO_INVALIDO', conActor.texto);
    aserta((await datosNombre(sec.id)).nombre === null, 'escribió');
  });
  await t('10 cuerpo estricto: sin revisión, user_id no UUID, sin apellido, clave desconocida, revisión negativa: 422; nombre de espacios: NOMBRE_INVALIDO', async () => {
    const sec = await ent.cuentaConRol(usr(), 'secretaria'); const d = await datosNombre(sec.id);
    for (const c of [{ user_id: sec.id, nombre: 'A', apellido: 'B' }, { user_id: 'x', nombre: 'A', apellido: 'B', revision: 1 }, { user_id: sec.id, nombre: 'A', revision: d.revision }, { user_id: sec.id, nombre: 'A', apellido: 'B', revision: d.revision, rol: 'admin' }, { user_id: sec.id, nombre: 'A', apellido: 'B', revision: -1 }]) {
      const r = await llamar({ accion: 'editar_nombre', ...c }); aserta(r.status === 422 && r.body.codigo === 'CUERPO_INVALIDO', JSON.stringify(c) + ' => ' + r.texto);
    }
    const vacio = await llamar({ accion: 'editar_nombre', user_id: sec.id, nombre: '   ', apellido: 'B', revision: d.revision }); aserta(vacio.status === 422 && vacio.body.codigo === 'NOMBRE_INVALIDO', vacio.texto);
  });
  await t('11 el nombre NO aparece en los registros del servidor ni en respuestas de error', async () => {
    const marca = 'Zzxqwy'; const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: marca, apellido: marca + 'Ap' }); aserta(c.status === 201, c.texto);
    const rev = (await datosNombre(c.body.user_id)).revision; await llamar({ accion: 'editar_nombre', user_id: c.body.user_id, nombre: marca + '2', apellido: 'Ap', revision: rev + 9 });
    const logs = JSON.stringify(ent.logs); aserta(!logs.includes(marca), 'el log contiene el nombre'); aserta(!JSON.stringify(ent.respuestas.filter((x) => x.status >= 400)).includes(marca), 'un error contiene el nombre');
  });
  await t('12 la carga del nombre tras el alta falla: el alta NO se deshace, la contraseña temporal se entrega y se informa nombre_pendiente; después se completa con editar_nombre', async () => {
    ent.fallas.set('rpc:cardiolink_usuario_nombre_v1', 1);
    const r = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: 'Ana', apellido: 'Pérez' });
    aserta(r.status === 201 && r.body.nombre_pendiente === true && r.body.password_temporal && !('nombre' in r.body), r.texto); aserta((await datosNombre(r.body.user_id)).nombre === null, 'quedó nombre');
    const d = await datosNombre(r.body.user_id); const e = await llamar({ accion: 'editar_nombre', user_id: r.body.user_id, nombre: 'Ana', apellido: 'Pérez', revision: d.revision }); aserta(e.status === 200 && e.body.cambio, 'completar: ' + e.texto);
  });
  await t('13 el nombre no interviene en permisos: la secretaria con nombre completa su primer ingreso igual y queda activa con el mismo rol; el nombre persiste', async () => {
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: 'Ana', apellido: 'Pérez' });
    const l = await ent.login(c.body.email, c.body.password_temporal); const k = await ent.llamar(l.accessToken, { accion: 'cambiar_password_obligatorio', password_nueva: NUEVA }); aserta(k.status === 200 && k.body.estado === 'activa', k.texto);
    const d = await datosNombre(c.body.user_id); aserta(d.active === true && d.base_role === 'secretaria' && d.nombre === 'Ana', JSON.stringify(d));
  });
  await t('14 un restablecimiento o una desactivación no pierde el nombre ni lo reescribe (sin eventos cambio_nombre extra)', async () => {
    const c = await llamar({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: usr(), rol: 'secretaria', nombre: 'Ana', apellido: 'Pérez' }); const uid = c.body.user_id;
    const rev = (await datosNombre(uid)).revision; const r = await llamar({ accion: 'restablecer_password', user_id: uid, revision: rev }); aserta(r.status === 200, r.texto);
    const rev2 = (await datosNombre(uid)).revision; const d = await llamar({ accion: 'cambiar_estado', user_id: uid, activo: false, revision: rev2 }); aserta(d.status === 200, d.texto);
    const f = await datosNombre(uid); aserta(f.nombre === 'Ana' && f.apellido === 'Pérez', 'perdió el nombre'); aserta((await ent.eventos(uid, 'cambio_nombre')).length === 1, 'eventos extra');
  });
  if (entSin) {
    const adm = await entSin.cuentaConRol(prefijo + '_adm0', 'admin'); const s0 = (await entSin.login(adm.email, adm.password)).accessToken; const l0 = (c) => entSin.llamar(s0, c);
    await t('15 COMPATIBILIDAD: con admin-users v8 y SIN el SQL de nombres, el alta sin nombre funciona igual que en v7', async () => {
      const r = await l0({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: prefijo + '_c1', rol: 'secretaria' }); aserta(r.status === 201 && r.body.password_temporal && !('nombre_pendiente' in r.body), r.texto);
    }, entSin);
    await t('16 COMPATIBILIDAD: sin el SQL, el alta CON nombre no se rompe (201 con nombre_pendiente) y editar_nombre falla de forma controlada (sin detalles internos), sin tocar la cuenta', async () => {
      const r = await l0({ accion: 'crear_usuario', solicitud_id: uuid(), usuario: prefijo + '_c2', rol: 'secretaria', nombre: 'Ana', apellido: 'Pérez' }); aserta(r.status === 201 && r.body.nombre_pendiente === true, r.texto);
      const rol = await entSin.rol(r.body.user_id); const e = await l0({ accion: 'editar_nombre', user_id: r.body.user_id, nombre: 'Ana', apellido: 'Pérez', revision: rol.revision });
      aserta(e.status === 500 && e.body.codigo === 'ERROR_INTERNO' && !/cardiolink_usuario_nombre/.test(e.texto), e.texto);
    }, entSin);
  }
}
