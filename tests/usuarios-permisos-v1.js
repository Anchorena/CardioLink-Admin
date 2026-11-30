'use strict';
// Gestión de usuarios V1 · Bloque 3 · "Usuarios y permisos": núcleo puro + pruebas estáticas del módulo de interfaz. Sólo Node; sin red, sin Supabase.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const leer = (f) => fs.readFileSync(path.join(root, f), 'utf8');
const Core = require(path.join(root, 'cardiolink-usuarios-permisos-core-v1.js'));
const UI = leer('cardiolink-usuarios-permisos-v1.js');
const CORE_SRC = leer('cardiolink-usuarios-permisos-core-v1.js');
const CSS = leer('cardiolink-usuarios-permisos-v1.css');
const INDEX = leer('index.html');
const SW = leer('sw.js');
const CONFIG = leer('cardiolink-config-v1.js');
const PI_SRC = leer('cardiolink-primer-ingreso-v1.js');
const APP = leer('app.js');
const PI = require(path.join(root, 'cardiolink-primer-ingreso-v1.js'));

let ok = 0; let mal = 0;
function prueba(nombre, fn) { try { fn(); ok++; console.log('✓ ' + nombre); } catch (e) { mal++; console.error('✗ ' + nombre + ' :: ' + (e && e.message)); } }

const cta = (o) => Object.assign({ user_id: 'u' + Math.random(), usuario: 'x@cardiolink.local', rol: 'secretaria', activo: true, estado: 'activa', protegida: false, profesional_nombre: null, asociaciones: 0, revision: 1 }, o);
const CUENTAS = [
  cta({ user_id: 'own', usuario: 'matias@cardiolink.local', rol: 'owner', estado: 'protegida', protegida: true, asociaciones: null }),
  cta({ user_id: 'adm', usuario: 'adm@cardiolink.local', rol: 'admin', estado: 'protegida', protegida: true, asociaciones: null, activo: false }),
  cta({ user_id: 'med', usuario: 'humberto@cardiolink.local', rol: 'medico', profesional_nombre: 'Dr. Fernández Drago', asociaciones: 2 }),
  cta({ user_id: 's1', usuario: 'xime@cardiolink.local', asociaciones: 1 }),
  cta({ user_id: 's2', usuario: 'ana@cardiolink.local', estado: 'pendiente_cambio_password', activo: false, asociaciones: 0 }),
  cta({ user_id: 's3', usuario: 'luz@cardiolink.local', estado: 'password_temporal_vencida', activo: false }),
  cta({ user_id: 's4', usuario: 'zoe@cardiolink.local', estado: 'desactivada', activo: false })
];

prueba('usa SÓLO los estados reales del servidor y los diferencia visualmente', () => {
  assert.deepEqual(Object.keys(Core.ESTADOS).sort(), ['activa', 'desactivada', 'password_temporal_vencida', 'pendiente_cambio_password', 'protegida']);
  const clases = new Set(Object.values(Core.ESTADOS).map((e) => e.clase)); assert.equal(clases.size, 5);
  assert.equal(Core.estadoInfo('inventado').etiqueta, 'inventado');
  for (const c of ['ok', 'pend', 'venc', 'off', 'prot']) assert.ok(CSS.includes('.cl-up-' + c + '{'), 'clase CSS ' + c);
});
prueba('contadores: activos / pendientes / desactivados (protegida cuenta según su bandera)', () => {
  assert.deepEqual(Core.resumen(CUENTAS), { activos: 3, pendientes: 2, desactivados: 2, total: 7 });
  assert.deepEqual(Core.resumen(null), { activos: 0, pendientes: 0, desactivados: 0, total: 0 });
});
prueba('filtros del contrato: todos, médicos, secretaría, activos, pendientes, desactivados, credencial vencida', () => {
  assert.deepEqual(Core.FILTROS.map((f) => f.id), ['todos', 'medicos', 'secretaria', 'activos', 'pendientes', 'desactivados', 'vencidas']);
  const ids = (f) => Core.filtrar(CUENTAS, { filtro: f }).map((c) => c.user_id).sort();
  assert.equal(ids('todos').length, 7); assert.deepEqual(ids('medicos'), ['med']); assert.deepEqual(ids('secretaria'), ['s1', 's2', 's3', 's4']);
  assert.deepEqual(ids('activos'), ['med', 'own', 's1']); assert.deepEqual(ids('pendientes'), ['s2', 's3']); assert.deepEqual(ids('desactivados'), ['adm', 's4']); assert.deepEqual(ids('vencidas'), ['s3']);
});
prueba('buscador por nombre y usuario, sin distinguir tildes ni mayúsculas', () => {
  assert.deepEqual(Core.filtrar(CUENTAS, { texto: 'FERNANDEZ' }).map((c) => c.user_id), ['med']);
  assert.deepEqual(Core.filtrar(CUENTAS, { texto: 'humb' }).map((c) => c.user_id), ['med']);
  assert.deepEqual(Core.filtrar(CUENTAS, { texto: 'xim', filtro: 'secretaria' }).map((c) => c.user_id), ['s1']);
  assert.equal(Core.filtrar(CUENTAS, { texto: 'zzz' }).length, 0);
  assert.equal(Core.nombreVisible(CUENTAS[2]), 'Dr. Fernández Drago'); assert.equal(Core.nombreVisible(CUENTAS[3]), 'xime');
});
prueba('asociaciones: texto según rol y estado, sin inventar para cuentas protegidas o pendientes', () => {
  assert.equal(Core.textoAsociaciones(CUENTAS[0]), '—'); assert.equal(Core.textoAsociaciones(CUENTAS[2]), '2 secretarias'); assert.equal(Core.textoAsociaciones(CUENTAS[3]), '1 profesional');
  assert.equal(Core.textoAsociaciones(cta({ asociaciones: 0 })), 'Sin profesionales asociados'); assert.equal(Core.textoAsociaciones(cta({ rol: 'medico', asociaciones: 0 })), 'Sin secretaria asignada');
  assert.equal(Core.textoAsociaciones(cta({ asociaciones: 3 })), '3 profesionales'); assert.equal(Core.textoAsociaciones(CUENTAS[4]), 'Al activarse'); assert.equal(Core.textoAsociaciones(CUENTAS[6]), '—');
});
prueba('acciones ofrecidas según estado; protegidas sin acciones (el servidor igualmente las rechaza)', () => {
  const a = (c) => Core.accionesDisponibles(c);
  assert.deepEqual(a(CUENTAS[0]), { desactivar: false, reactivar: false, reactivarConPassword: false, restablecer: false, asociaciones: false, editarNombre: false, historial: true });
  assert.deepEqual(a(CUENTAS[3]), { desactivar: true, reactivar: false, reactivarConPassword: false, restablecer: true, asociaciones: true, editarNombre: CUENTAS[3].rol === 'secretaria', historial: true });
  assert.equal(a(CUENTAS[4]).asociaciones, false); assert.equal(a(CUENTAS[4]).restablecer, true); assert.equal(a(CUENTAS[5]).restablecer, true);
  assert.deepEqual(a(CUENTAS[6]), { desactivar: false, reactivar: true, reactivarConPassword: true, restablecer: false, asociaciones: false, editarNombre: CUENTAS[6].rol === 'secretaria', historial: true });
});
prueba('nombre de usuario: misma convención que el servidor (3-32, minúsculas, sin @)', () => {
  for (const v of ['humberto', 'xime', 'ana.lopez', 'a_b-c', 'abc', '  Rogelio ']) assert.equal(Core.validarUsuario(v).ok, true, v);
  for (const v of ['', 'ab', 'x'.repeat(33), '-abc', 'con espacio', 'ñandú', 'a@cardiolink.local']) assert.equal(Core.validarUsuario(v).ok, false, v);
  assert.equal(Core.validarUsuario('  Rogelio ').valor, 'rogelio'); assert.equal(Core.loginCompleto('xime'), 'xime@cardiolink.local');
});
prueba('solicitud_id: UUID v4 nuevo cada vez que se pide; el módulo la conserva en reintentos', () => {
  const a = Core.nuevaSolicitudId(); const b = Core.nuevaSolicitudId();
  assert.match(a, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/); assert.notEqual(a, b);
  const sinRandomUUID = { getRandomValues: (u) => { for (let i = 0; i < u.length; i++) u[i] = (i * 37 + 11) & 255; return u; } };
  assert.match(Core.nuevaSolicitudId(sinRandomUUID), /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
  assert.throws(() => Core.nuevaSolicitudId({}), /aleatorio/);
});
prueba('respuestas de admin-users: éxito, REVISION, ALTA_EN_CURSO, red, parcial y rechazos definitivos', () => {
  const c = Core.clasificarRespuesta;
  assert.equal(c({ status: 201, body: { ok: true, password_temporal: 'x' } }).ok, true);
  const rev = c({ status: 409, body: { ok: false, codigo: 'REVISION', mensaje: 'otro' } }); assert.equal(rev.tipo, 'revision'); assert.equal(rev.mensaje, 'Este usuario fue modificado. Actualizá los datos y volvé a intentar.');
  assert.equal(c({ status: 409, body: { ok: false, codigo: 'ALTA_EN_CURSO', mensaje: 'x' } }).tipo, 'alta_en_curso'); assert.match(Core.MENSAJE_ALTA_EN_CURSO, /no se va a duplicar/);
  assert.equal(c({ status: 0, body: null }).tipo, 'incierto'); assert.equal(c({ status: 504, body: { ok: false, codigo: 'AUTH_TIEMPO_AGOTADO', mensaje: 'tarda' } }).tipo, 'incierto');
  assert.equal(c({ status: 502, body: { ok: false, codigo: 'REVOCACION_FINAL_NO_CONFIRMADA', parcial: true, mensaje: 'm' } }).tipo, 'incierto'); assert.equal(c({ status: 500, body: { ok: false, codigo: 'ERROR_INTERNO', mensaje: 'm' } }).tipo, 'incierto');
  for (const [st, cod] of [[422, 'USUARIO_INVALIDO'], [409, 'USUARIO_EXISTE'], [403, 'CUENTA_PROTEGIDA'], [409, 'PROFESIONAL_OCUPADO']]) { const r = c({ status: st, body: { ok: false, codigo: cod, mensaje: 'texto del servidor' } }); assert.equal(r.tipo, 'definitivo'); assert.equal(r.mensaje, 'texto del servidor'); }
  assert.equal(c({ status: 401, body: null }).mensaje, 'Tu sesión venció. Ingresá de nuevo.');
});
prueba('instrucciones de acceso y requisitos de contraseña (los reales del servidor)', () => {
  const t = Core.textoInstrucciones({ usuario: 'xime', password: 'Abc123xyz9', vence: '2026-11-30T12:00:00Z', url: 'https://app.test/' });
  assert.ok(t.includes('Usuario: xime') && t.includes('Contraseña temporal: Abc123xyz9') && t.includes('https://app.test/') && /nueva/.test(t));
  const r = (p, u) => Core.requisitosPassword(p, { usuario: u }).filter((x) => !x.ok).map((x) => x.id);
  assert.deepEqual(r('Segura-2026x'), []); assert.deepEqual(r('corta1'), ['largo']); assert.deepEqual(r('soloLetrasAbcd'), ['numero']); assert.deepEqual(r('1234567890123'), ['letra']);
  assert.deepEqual(r('aaaaaaaaaaaa'), ['numero', 'repetida']); assert.deepEqual(r('humberto-1234', 'humberto'), ['usuario']);
});
prueba('el historial usa etiquetas conocidas y deja el código tal cual si no lo conoce', () => {
  assert.equal(Core.etiquetaAccionHistorial('desactivar'), 'Desactivada'); assert.equal(Core.etiquetaAccionHistorial('algo_nuevo'), 'algo_nuevo');
});

prueba('fechas en formato argentino DD/MM/AAAA HH:mm (24 horas), hora local', () => {
  const d = new Date(2026, 10, 5, 7, 3); assert.equal(Core.formatearFecha(d.toISOString()), '05/11/2026 07:03');
  assert.equal(Core.formatearFecha(new Date(2026, 11, 31, 23, 59).toISOString()), '31/12/2026 23:59'); assert.equal(Core.formatearFecha(null), '—'); assert.equal(Core.formatearFecha('no es fecha'), '—');
  assert.ok(!/a\. m\.|p\. m\.|AM|PM/i.test(Core.formatearFecha(new Date(2026, 5, 1, 15, 30).toISOString())));
});
prueba('nombre principal y usuario secundario: sin repetir el mismo texto', () => {
  assert.equal(Core.usuarioSecundario(CUENTAS[2]), '@humberto'); assert.equal(Core.usuarioSecundario(CUENTAS[3]), '', 'secretaria sin nombre registrado: sólo el usuario'); assert.equal(Core.usuarioSecundario(cta({ usuario: 'Ana@cardiolink.local', profesional_nombre: 'ana' })), '');
});
prueba('usuario sugerido al elegir un profesional: nombre.apellido válido (3 a 32), editable; sin sugerencia si no hay datos', () => {
  assert.equal(Core.sugerirUsuario({ id: 'lucas_drago', nombre: 'Dr. Drago Lucas' }), 'lucas.drago'); assert.equal(Core.sugerirUsuario({ id: 'rogelio', nombre: 'Dr. Rogelio Anchorena' }), 'rogelio');
  assert.equal(Core.sugerirUsuario({ id: 'Sofía Gómez!!', nombre: 'Dra. Sofía Gómez' }), 'sofia.gomez', 'cuando el id no sirve, sale del nombre sin título ni tildes');
  assert.equal(Core.sugerirUsuario({ id: 'x'.repeat(40), nombre: '' }), ''); assert.equal(Core.sugerirUsuario(null), '');
  for (const p of [{ id: 'humberto_drago', nombre: 'Dr. Fernández Drago Humberto' }, { id: 'a_b', nombre: 'Ana' }]) { const v = Core.sugerirUsuario(p); assert.ok(v === '' || Core.validarUsuario(v).ok, v); }
  assert.ok(!/@/.test(Core.sugerirUsuario({ id: 'a@b', nombre: 'X Y' })));
});
prueba('profesionales sin identificadores técnicos (el id sólo desambigua nombres repetidos)', () => {
  const l = [{ id: 'a1', nombre: 'Dr. Pérez' }, { id: 'a2', nombre: 'Dra. Gómez' }, { id: 'a3', nombre: 'Dr. Pérez' }];
  assert.equal(Core.etiquetaProfesional(l[1], l), 'Dra. Gómez'); assert.equal(Core.etiquetaProfesional(l[0], l), 'Dr. Pérez (a1)');
});
prueba('historial: agrupa SÓLO el restablecimiento fiable y conserva todos los eventos; lo dudoso queda suelto', () => {
  const t0 = new Date('2026-11-26T15:45:30Z').getTime(); const ev = (id, accion, seg, extra) => Object.assign({ id, user_id: 'u1', accion, actor: 'adm', actor_usuario: 'adm', origen: 'servicio', motivo: null, registrado_en: new Date(t0 + seg * 1000).toISOString() }, extra || {});
  const FIN = 'revocación final tras actualizar la contraseña';
  const lista = [ev(5, 'credencial_emitida', 2, { motivo: FIN }), ev(4, 'auth_password_emitida', 1), ev(3, 'credencial_emitida', 0, { motivo: 'olvidó la contraseña' }), ev(2, 'desactivar', -600), ev(1, 'alta_confirmada', -9000)];
  const g = Core.agruparHistorial(lista); assert.equal(g.length, 3); assert.equal(g[0].agrupado, true); assert.equal(g[0].eventos.length, 3); assert.equal(g[0].motivo, 'olvidó la contraseña', 'conserva el motivo del administrador');
  assert.deepEqual(g[0].eventos.map((x) => x.id), [5, 4, 3], 'ningún evento se pierde ni se reordena'); assert.equal(g.flatMap((x) => x.agrupado ? x.eventos : [x]).length, 5);
  assert.equal(Core.agruparHistorial([ev(9, 'credencial_emitida', 2, { motivo: FIN }), ev(8, 'credencial_emitida', 0)]).filter((x) => x.agrupado).length, 1, 'sin el evento de Auth también se agrupa el par');
  const otroActor = [ev(5, 'credencial_emitida', 2, { motivo: FIN }), ev(4, 'auth_password_emitida', 1), ev(3, 'credencial_emitida', 0, { actor: 'otro' })]; assert.equal(Core.agruparHistorial(otroActor).filter((x) => x.agrupado).length, 0, 'distinto actor: no se agrupa');
  const lejos = [ev(5, 'credencial_emitida', 500, { motivo: FIN }), ev(4, 'auth_password_emitida', 499), ev(3, 'credencial_emitida', 0)]; assert.equal(Core.agruparHistorial(lejos).filter((x) => x.agrupado).length, 0, 'más de 120 s: no se agrupa');
  assert.equal(Core.agruparHistorial([ev(2, 'credencial_emitida', 2), ev(1, 'credencial_emitida', 0)]).length, 2, 'dos emisiones comunes no se agrupan'); assert.deepEqual(Core.agruparHistorial(null), []);
  assert.equal(Core.etiquetaAccionHistorial('restablecimiento'), 'Contraseña temporal emitida');
});
prueba('perfil desde el servidor: médico nuevo, administrador, secretaria; sin identidad confirmada no hay perfil (queda el mínimo)', () => {
  const m = PI.perfilServidor({ user: 'sofia.gomez', esMedico: true, professionalId: 'sofia_gomez', nombreProfesional: 'Dra. Sofía Gómez', especialidad: 'Cardiología' });
  assert.deepEqual([m.rol, m.profesionalId, m.nombre, m.especialidad, m.perfilServidor], ['medico', 'sofia_gomez', 'Dra. Sofía Gómez', 'Cardiología', true]);
  assert.equal(PI.perfilServidor({ user: 'x', esMedico: true, professionalId: '' }), null, 'un médico sin professional_id no se reconoce');
  const a = PI.perfilServidor({ user: 'adm', esAdminOwner: true, professionalId: '' }); assert.deepEqual([a.rol, a.nombre, a.perfilServidor], ['admin', 'adm', true]);
  assert.notEqual(a.rol, 'duenio', 'nunca se deriva el dueño heredado: sólo administrador');
  assert.equal(PI.perfilServidor({ user: 'sec', esAdminOwner: false, esMedico: false }), null); assert.equal(PI.perfilServidor(null), null);
});

// ---------------- pruebas estáticas de la interfaz (contratos y seguridad del cliente)
const sinComentarios = UI.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
prueba('seguridad del cliente: sin almacenamiento persistente, sin logs de secretos, sin innerHTML, sin claves de servicio ni escritura directa en tablas', () => {
  for (const [n, re] of [['localStorage', /localStorage/], ['sessionStorage', /sessionStorage/], ['indexedDB', /indexedDB/], ['caches', /\bcaches\b/], ['console.log', /console\.(log|debug|info|dir)/], ['innerHTML', /innerHTML|outerHTML|insertAdjacentHTML/], ['service_role', /service_role/i], ['document.cookie', /document\.cookie/]]) assert.ok(!re.test(sinComentarios), 'el módulo no debe usar ' + n);
  assert.ok(!/\.from\(|\.insert\(|\.update\(|\.upsert\(|\.delete\(/.test(sinComentarios), 'sin escritura directa en tablas');
  assert.ok(!/SUPABASE_SERVICE|eyJ[A-Za-z0-9_-]{20,}/.test(UI + CORE_SRC), 'sin claves');
  assert.ok(!/localStorage|sessionStorage|indexedDB|console\./.test(CORE_SRC.replace(/\/\*[\s\S]*?\*\//g, '')), 'núcleo puro');
});
prueba('lecturas: sólo las 5 RPC aprobadas (+ la de nombres de secretarias y las 2 de asociaciones ya existentes); escrituras: sólo admin-users con las 8 acciones del contrato (v8 agrega editar_nombre)', () => {
  const rpcs = new Set([...sinComentarios.matchAll(/leer\('([a-z0-9_]+)'/g)].map((m) => m[1]).concat([...sinComentarios.matchAll(/\.rpc\('([a-z0-9_]+)'/g)].map((m) => m[1])));
  assert.deepEqual([...rpcs].sort(), ['cardiolink_asociar_secretaria_medico_v1', 'cardiolink_listar_asociaciones_v1', 'cardiolink_usuarios_cuentas_sin_rol_v1', 'cardiolink_usuarios_historial_v1', 'cardiolink_usuarios_listar_v1', 'cardiolink_usuarios_nombres_v1', 'cardiolink_usuarios_profesionales_disponibles_v1']);
  assert.deepEqual([...new Set([...sinComentarios.matchAll(/functions\.invoke\('([a-z-]+)'/g)].map((m) => m[1]))], ['admin-users']);
  const acciones = new Set([...sinComentarios.matchAll(/accion: '([a-z_]+)'/g)].map((m) => m[1]));
  assert.deepEqual([...acciones].sort(), ['cambiar_estado', 'cambiar_password_propia', 'cancelar_alta', 'crear_usuario', 'editar_nombre', 'incorporar_cuenta', 'restablecer_password']);
});
prueba('NOMBRES (5A): nombre visible = catálogo para médicos, "Nombre Apellido" del servidor para secretarias, usuario si no hay; nunca se toma de la configuración heredada ni se aplica a otros roles', () => {
  const sec = { rol: 'secretaria', usuario: 'xime@cardiolink.local', nombre: 'Ximena', apellido: 'Ruiz' };
  assert.equal(Core.nombreVisible(sec), 'Ximena Ruiz'); assert.equal(Core.nombreCompleto(sec), 'Ximena Ruiz');
  assert.equal(Core.nombreVisible({ rol: 'secretaria', usuario: 'xime@cardiolink.local' }), 'xime', 'sin nombre: el usuario');
  assert.equal(Core.nombreVisible({ rol: 'secretaria', usuario: 'xime@cardiolink.local', nombre: 'Ximena' }), 'xime', 'un nombre sin apellido no se muestra a medias');
  assert.equal(Core.nombreVisible({ rol: 'medico', usuario: 'h@cardiolink.local', profesional_nombre: 'Dr. Humberto', nombre: 'Otro', apellido: 'Nombre' }), 'Dr. Humberto', 'el médico siempre usa el catálogo');
  assert.equal(Core.nombreVisible({ rol: 'medico', usuario: 'h@cardiolink.local', nombre: 'Otro', apellido: 'Nombre' }), 'h', 'un médico nunca toma el nombre de la fuente de secretarias');
  assert.equal(Core.nombreCompleto({ rol: 'admin', nombre: 'A', apellido: 'B' }), '');
  assert.equal(Core.filtrar([sec, { rol: 'secretaria', usuario: 'ana@cardiolink.local' }], { texto: 'ruiz' }).length, 1, 'se busca por nombre');
  assert.equal(Core.filtrar([sec], { texto: 'XIMENA' }).length, 1, 'sin distinguir mayúsculas'); assert.equal(Core.filtrar([sec], { texto: 'xime' }).length, 1, 'y por usuario');
  assert.equal(Core.etiquetaAccionHistorial('cambio_nombre'), 'Nombre actualizado');
});
prueba('NOMBRES (5A): validación de nombre y apellido (1 a 60, sin < > ni control, espacios colapsados); sólo las secretarias activas o pendientes pueden editarlo; médicos y protegidas no', () => {
  assert.deepEqual(Core.validarNombrePersona('  Ana   María ', 'El nombre'), { ok: true, valor: 'Ana María', mensaje: '' });
  for (const v of ['', '   ', null, undefined, 'x'.repeat(61), '<b>', 'a>b', 'a\u0007b']) assert.equal(Core.validarNombrePersona(v, 'El nombre').ok, false, JSON.stringify(v));
  assert.equal(Core.validarNombrePersona('x'.repeat(60)).ok, true); assert.equal(Core.validarNombrePersona("O'Neil-Núñez Jr.").ok, true, 'apóstrofe, guion, tildes y punto');
  assert.match(Core.validarNombrePersona('', 'El apellido').mensaje, /apellido/);
  const a = (c) => Core.accionesDisponibles(c);
  assert.equal(a({ rol: 'secretaria', estado: 'activa' }).editarNombre, true); assert.equal(a({ rol: 'secretaria', estado: 'pendiente_cambio_password' }).editarNombre, true); assert.equal(a({ rol: 'secretaria', estado: 'desactivada' }).editarNombre, true);
  assert.equal(a({ rol: 'medico', estado: 'activa' }).editarNombre, false); assert.equal(a({ rol: 'admin', estado: 'protegida' }).editarNombre, false); assert.equal(a({ rol: 'secretaria', estado: 'protegida' }).editarNombre, false);
});
prueba('NOMBRES (5A): la interfaz sólo lee los nombres del servidor (una función aparte, tolerante a que no exista), no escribe config.usuarios ni data.usuarios, y no guarda nombres en el navegador', () => {
  assert.ok(/leer\('cardiolink_usuarios_nombres_v1'\)\.catch\(\(\) => null\)/.test(UI), 'la lectura de nombres no rompe el listado si falta la función');
  assert.ok(/a\.editarNombre && S\.nombresDisponibles/.test(UI), 'sólo se ofrece editar si el servidor tiene la función');
  assert.ok(!/(config|data)\.usuarios|cardiolink_config|localStorage|sessionStorage|indexedDB/.test(sinComentarios), 'sin fuentes de identidad duplicadas ni persistencia local');
  assert.ok(/accion: 'editar_nombre', user_id: c\.user_id, nombre: v\.nombre, apellido: v\.apellido, revision: c\.revision/.test(UI), 'el pedido lleva la revisión del listado');
  assert.ok(/\.\.\.\(conNombre \? \{ nombre: nv\.valor, apellido: av\.valor \} : \{\}\)/.test(UI), 'el alta sólo envía el nombre si se completó (y sólo para secretarías)');
});
prueba('la contraseña temporal no se guarda: se extrae de la respuesta, se descarta y se borra del DOM al cerrar', () => {
  assert.ok(/r\.body\.password_temporal = null/.test(UI), 'se descarta de la respuesta'); assert.ok(/secreto = null; valor\.textContent = ''/.test(UI), 'se borra al cerrar');
  assert.ok(/Todavía no copiaste la contraseña temporal/.test(UI), 'aviso si se cierra sin copiar'); assert.ok(!/password_temporal(?!_vencida)/.test(CORE_SRC), 'el núcleo no maneja contraseñas temporales');
});
prueba('solicitud_id: se genera una vez y se conserva en reintentos inciertos; sólo se renueva ante cambio de datos o rechazo definitivo', () => {
  assert.ok(/if \(!sol\.id \|\| sol\.firma !== firma\)/.test(UI)); assert.ok(/sol\.id = null;\s+\/\/ rechazo definitivo/.test(UI)); assert.equal((UI.match(/nuevaSolicitudId\(\)/g) || []).length, 2, 'alta e incorporación');
  assert.ok(/data-reintentar/.test(UI) && /Reintentar con los mismos datos/.test(UI) && /Descartar solicitud/.test(UI));
});
prueba('REVISION y ALTA_EN_CURSO: mensajes del contrato, recarga de datos y sin reintento automático', () => {
  assert.ok(/r\.tipo === 'revision'\)\s*\{\s*m\.cerrar\(true\); mensajeDetalle\(r\.mensaje, 'error'\); await cargar/.test(UI));
  assert.ok(/alta_en_curso/.test(UI) && !/setTimeout\([^)]*enviar/.test(UI), 'no hay reintentos automáticos');
});
prueba('incorporar cuenta existente: deshabilitada por defecto, exige reescribir el correo y no toca a nadie automáticamente', () => {
  assert.ok(/incorporar: false/.test(UI)); assert.ok(/habilitarIncorporacion/.test(UI)); assert.ok(/f\.correo\.trim\(\)\.toLowerCase\(\) === String\(cuenta\.email/.test(UI)); assert.ok(/if \(!habilitada\) return;/.test(UI));
  assert.ok(/forzar_cambio: f\.forzar/.test(UI) && /cbForzar = h\('input', \{ id: idForzar, type: 'checkbox' \}\)/.test(UI), 'forzar cambio es opcional y desmarcado');
});
prueba('no se pide nada que el contrato no pida: alta con usuario, rol y profesional (médico); sin asociaciones ni contraseña', () => {
  const alta = UI.match(/accion: 'crear_usuario'[^}]*\}[^}]*\}/)[0]; assert.ok(/solicitud_id: sol\.id, usuario: v\.valor, rol: form\.rol/.test(alta)); assert.ok(!/password|asoc/i.test(alta.replace('professional_id', '')));
});
prueba('integración: Configuración › Usuarios y permisos; sin pestaña nueva en el menú; legado conservado y rotulado', () => {
  assert.ok(/id: 'usuarios', title: 'Usuarios y permisos'/.test(CONFIG)); assert.ok(/cfgUsuariosPermisosV1: 'usuarios'/.test(CONFIG)); assert.ok(/cfgUsuariosSistemaV1A: \['Compatibilidad \/ configuración heredada', 'legacy'\]/.test(CONFIG));
  assert.ok(INDEX.includes('data-config-v1-section="usuarios">Usuarios y permisos</button>')); assert.ok(INDEX.includes('id="cfgUsuariosSistemaV1A"') && INDEX.includes('id="btnAddUsuarioSistema"'), 'el formulario legado sigue');
  assert.ok(!/data-section="usuarios/.test(INDEX), 'no hay entrada nueva en el menú principal'); assert.ok(/data-config-access': 'admin'/.test(UI), 'sólo dueño y administrador (además de la validación del servidor)');
  assert.ok(/permitido\(\)/.test(UI) && /puedeGestionarUsuariosPermisos/.test(UI));
});
prueba('orden de carga: núcleo y módulo después de app.js, config-v1 y asociaciones; una sola referencia; hoja de estilos; Service Worker versionado', () => {
  const tag = (f) => INDEX.indexOf('<script src="' + f); const iConfig = tag('cardiolink-config-v1.js'); const iAso = tag('cardiolink-asociaciones-ui-v1.js'); const iCore = tag('cardiolink-usuarios-permisos-core-v1.js'); const iUi = tag('cardiolink-usuarios-permisos-v1.js');
  const iApp = INDEX.indexOf('<script src="app.js'); const iPI = tag('cardiolink-primer-ingreso-v1.js');
  assert.ok(iCore > -1 && iPI > iCore && iApp > iPI, 'núcleo y primer ingreso se cargan ANTES de app.js (el inicio de sesión los usa)'); assert.ok(iApp < iConfig && iConfig < iAso && iAso < iUi);
  for (const f of ['cardiolink-usuarios-permisos-core-v1.js', 'cardiolink-primer-ingreso-v1.js', 'cardiolink-usuarios-permisos-v1.js', 'cardiolink-usuarios-permisos-v1.css']) assert.equal(INDEX.split(f).length - 1, 1, f);
  assert.ok(/cardiolink-v4\.1\.0-usuarios-v1-b4/.test(SW)); assert.ok(/app\.js\?v=40134-usuarios-b4/.test(SW) && /app\.js\?v=40134-usuarios-b4/.test(INDEX), 'versión de app.js subida en el HTML y en el Service Worker');
});
prueba('accesibilidad: diálogos con rol, etiqueta y trampa de foco; regiones vivas; foco visible; oscuro y pantallas chicas', () => {
  assert.ok(/role: 'dialog', 'aria-modal': 'true', 'aria-labelledby'/.test(UI)); assert.ok(/e\.key === 'Escape'/.test(UI) && /e\.key !== 'Tab'/.test(UI)); assert.ok(/aria-live/.test(UI) && /aria-pressed/.test(UI) && /aria-invalid/.test(UI));
  assert.ok(/focus-visible/.test(CSS) && /body\.dark/.test(CSS) && /@media \(max-width:760px\)/.test(CSS) && /prefers-reduced-motion/.test(CSS));
});

const sinComApp = APP;
prueba('app.js: la verificación del servidor ocurre ANTES de habilitar la app, tanto al ingresar como al reanudar la sesión', () => {
  const iLogin = APP.indexOf('async function loginSupabase()'); const iMostrar = APP.indexOf('function mostrarPantallaLogin()'); const reanuda = APP.slice(iLogin, iMostrar);
  assert.ok(reanuda.indexOf('verificarPrimerIngresoV1(') > -1 && reanuda.indexOf('verificarPrimerIngresoV1(') < reanuda.indexOf('usuarioSupabase = usuarioSesion') && reanuda.indexOf('usuarioSupabase = usuarioSesion') < reanuda.indexOf('return true;'), 'reanudación: verifica, recién después asigna usuarioSupabase y devuelve true');
  assert.ok(/if \(!verif\.ok\)[\s\S]{0,400}signOut\(\{ scope: 'local' \}\)/.test(reanuda) || reanuda.includes("signOut({ scope: 'local' })"), 'si falla: se cierra la sesión local, sin tocar datos locales');
  const iIntentar = APP.indexOf('async function intentarLogin()'); const bloque = APP.slice(iIntentar, APP.indexOf('document.getElementById("btnLoginCardioLink").addEventListener', iIntentar));
  const iVerif = bloque.indexOf('verificarPrimerIngresoV1('); assert.ok(iVerif > bloque.indexOf('signInWithPassword') && iVerif < bloque.indexOf('usuarioSupabase = data.user'), 'tras autenticar y ANTES de asignar usuarioSupabase (la carga clínica automática la espera)'); assert.ok(iVerif < bloque.indexOf('recordarPassword('), 'antes de sellar con la contraseña'); assert.ok(iVerif < bloque.indexOf('overlay.remove()'), 'antes de quitar la pantalla de ingreso (la app no se habilita)'); assert.ok(iVerif < bloque.indexOf('resolve(true)'));
  assert.ok(/recordarPassword\(verif\.password \|\| password\)/.test(bloque), 'tras un primer ingreso se usa la contraseña NUEVA para el sellado local (sólo clave derivada, en memoria)');
  const iIniciar = APP.indexOf('async function iniciarCardioLink()'); const ini = APP.slice(iIniciar, iIniciar + 700); assert.ok(ini.indexOf('await loginSupabase()') < ini.indexOf('cargarPermisoBackendRoles()') && ini.indexOf('cargarPermisoBackendRoles()') < ini.indexOf('cargarAtencionesDesdeSupabase()'), 'nada clínico ni de sincronización antes del login verificado');
});
prueba('app.js: el perfil de cuentas nuevas se resuelve desde el servidor sin escribir config.usuarios ni cambiar permisos', () => {
  const f = APP.slice(APP.indexOf('function perfilDesdeServidorV1'), APP.indexOf('function perfilUsuarioActual()')); assert.ok(f.includes('backendRolCargado!==true') && f.includes('backendEsAdminOwner') && f.includes('esMedicoBackendV1()'));
  assert.ok(!/saveConfig|data\.usuarios\s*(\.push|=)|usuariosConfig/.test(f), 'no escribe ni duplica usuarios heredados');
  const perfil = APP.slice(APP.indexOf('function perfilUsuarioActual()'), APP.indexOf('/* ===== Rol backend autoritativo')); assert.ok(perfil.indexOf('perfilDesdeServidorV1(user)') > perfil.indexOf('identidadBackendOwnerAdminV1()') && perfil.indexOf('perfilDesdeServidorV1(user)') < perfil.indexOf("id:'usr_sin_config'"), 'es el último recurso antes del perfil mínimo');
});
prueba('app.js: el alta heredada está neutralizada en su punto de entrada (no sólo oculta) y la lectura de data.usuarios sigue intacta', () => {
  assert.ok(/const ALTA_USUARIO_LEGACY_HABILITADA=false;/.test(APP));
  for (const fn of ['function agregarUsuarioSistema(){', 'function limpiarUsuariosDuplicados(){', 'function loadUserForm3101(id){']) { const i = APP.indexOf(fn); assert.ok(i > -1, fn); assert.ok(/ALTA_USUARIO_LEGACY_HABILITADA\)\{ avisarAltaLegacyNeutralizadaV1\(\); return; \}/.test(APP.slice(i, i + 260)), 'protegida: ' + fn); }
  assert.ok(APP.includes('function perfilUsuarioActual()') && APP.includes("(data.usuarios||[]).find(x=>usuarioCoincide(x,user,email) && x.activo!==false)"), 'la resolución del perfil por data.usuarios no cambió');
  assert.ok(/on\('btnAddUsuarioSistema','click',agregarUsuarioSistema\)/.test(APP), 'el enlace del botón sigue (ahora apunta a la función neutralizada)');
});
prueba('primer ingreso: sin almacenamiento, sin logs, sin claves; sólo admin-users y la RPC de credencial propia', () => {
  const src = PI_SRC.replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');
  for (const [n, re] of [['localStorage', /localStorage/], ['sessionStorage', /sessionStorage/], ['indexedDB', /indexedDB/], ['console', /console\./], ['innerHTML', /innerHTML|outerHTML/], ['service_role', /service_role/i], ['confirm', /\bconfirm\(/], ['alert', /\balert\(/]]) assert.ok(!re.test(src), 'primer ingreso no debe usar ' + n);
  assert.deepEqual([...new Set([...src.matchAll(/rpc\('([a-z0-9_]+)'/g)].map((m) => m[1]))], ['cardiolink_mi_credencial_v1']); assert.deepEqual([...new Set([...src.matchAll(/functions\.invoke\('([a-z-]+)'/g)].map((m) => m[1]))], ['admin-users']);
  assert.deepEqual([...new Set([...src.matchAll(/accion: '([a-z_]+)'/g)].map((m) => m[1]))], ['cambiar_password_obligatorio']);
});
prueba('modales propios de CardioLink: el módulo de la tarjeta no usa confirm()/alert() nativos', () => { assert.ok(!/\bconfirm\(|\balert\(/.test(sinComentarios), 'sin confirm()/alert()'); assert.ok(/confirmarCierreSinCopiar/.test(UI) && /Cerrar sin copiar/.test(UI)); });
prueba('legado: plegado, de sólo lectura, con los controles deshabilitados y sin ocultarlo por CSS; no se borra ningún dato', () => {
  assert.ok(/details', \{ class: 'cl-up-legado' \}/.test(UI) && /summary', \{ text: 'Compatibilidad: configuración heredada de usuarios \(sólo lectura\)'/.test(UI));
  for (const id of ['usrNombre', 'usrUsuario', 'usrRol', 'usrProfesionalId', 'usrEspecialidad', 'btnAddUsuarioSistema']) assert.ok(UI.includes("'" + id + "'"), id);
  assert.ok(/OCULTAR_ASOCIACIONES_LEGADO = true/.test(UI), 'el panel de asociaciones heredado queda oculto tras el QA real del Bloque 4 (una constante reversible)'); assert.ok(!/\.remove\(\)[^;]*cfgUsuariosSistemaV1A|cfgUsuariosSistemaV1A[^;]*\.remove\(\)/.test(UI));
});
prueba('asociaciones: Guardar sólo con cambios; nombres reales; listado y detalle se recargan tras guardar', () => {
  assert.ok(/guardar\.disabled = true;\s*\n\s*checks\.forEach\(\(\{ cb \}\) => cb\.addEventListener\('change'/.test(UI)); assert.ok(/await cargar\(\{ silencioso: true \}\); if \(S\.detalle === d\) pintarAsociaciones\(\)/.test(UI));
  assert.ok(!/profesional_id \? u\.profesional_id/.test(UI), 'sin identificadores técnicos en las asociaciones');
});

console.log(`\n${ok}/${ok + mal} pruebas OK`);
if (mal) process.exit(1);
