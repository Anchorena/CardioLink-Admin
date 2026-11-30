'use strict';

// tests/perfil-medico-professional-id-v1.js
// perfilUsuarioActual(): un médico con identidad de backend (cardiolink_identidad_pendientes_v1) se resuelve por su professional_id aunque su login no
// coincida con ningún alias local; la comparación ignora mayúsculas/espacios; sólo vale un usuario MÉDICO ACTIVO vinculado a ese professional_id; sin
// coincidencia queda el perfil de respaldo (fail-closed). Los permisos no cambian. Ejecuta el código REAL de app.js (sin Supabase, sin red).

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const app = fs.readFileSync(path.join(root, 'app.js'), 'utf8');
const PI = require('../cardiolink-primer-ingreso-v1.js');   // Bloque 4: perfil reconocible desde el servidor para cuentas gestionadas sin entrada heredada (se usa DESPUÉS del perfil heredado y con los mismos candados)

function tramo(desde, hasta) {
  const i = app.indexOf(desde), j = app.indexOf(hasta, i + 1);
  assert.ok(i >= 0 && j > i, 'no se encontró el tramo: ' + desde);
  return app.slice(i, j);
}
const CODIGO = [
  tramo('function normalizarUsuarioTexto', '/* ===== Rol backend autoritativo'),   // usuarios, alias, perfilUsuarioActual
  tramo('function esMedicoBackendV1', '// Fail-closed: sólo owner/admin'),            // esMedicoBackendV1 + nombreVisibleBackendV1
  tramo('function esMatiasDuenio()', 'function puedeVerFacturaRogelio')                 // esMatiasDuenio, rolBaseUsuarioActual, esSecretaria/Admin/Medico
].join('\n');

function sesion(email, ident, opc) {
  opc = opc || {};
  const data = { usuarios: opc.usuarios || [], roles: [], profesionales: opc.profesionales || [{ id: 'rogelio', nombre: 'Dr. Rogelio Anchorena' }, { id: 'matias', nombre: 'Dr. Matías Anchorena' }] };
  const f = new Function('env',
    'let usuarioPerfilActual=null;' +
    'const usuarioSupabase=env.email===null?null:{id:"u1",email:env.email};' +
    'const data=env.data;' +
    'const backendPendientesIdentidadV1=env.ident;' +
    'const backendRolCargado=true;' +
    'const backendEsAdminOwner=env.adminOwner===true;' +
    'const backendTieneAccesoTurnos=env.secretaria===true;' +
    'const backendMensajeriaV1={login:"login_backend"};' +
    'const directorioMensajesV1=[];' +
    'const window={CardioLinkPrimerIngresoV1:env.PI};' +
    CODIGO +
    '\nreturn {perfil:perfilUsuarioActual,rolBase:rolBaseUsuarioActual,esMatiasDuenio,esMedico,esSecretaria,esAdminComun};');
  return f({ email, ident, data, adminOwner: opc.adminOwner, secretaria: opc.secretaria, PI });
}
const medico = p => ({ role: 'medico', professional_id: p });

const casos = [];
function caso(n, f) { casos.push([n, f]); }

caso('1. email SIN alias de Rogelio + professional_id rogelio: se resuelve por el backend (antes caía en usr_sin_config)', () => {
  for (const email of ['rga@gmail.com', 'otro.nombre@gmail.com', 'r.anchorena@hospital.org']) {
    const s = sesion(email, medico('rogelio'));
    const u = s.perfil();
    assert.equal(u.id, 'rogelio', email);
    assert.equal(u.rol, 'medico');
    assert.equal(u.profesionalId, 'rogelio');
    assert.equal(s.rolBase(), 'medico');
    assert.equal(s.esMedico(), true);
  }
});
caso('1b. con alias correcto sigue resolviéndose igual (sin regresión)', () => {
  const u = sesion('rogelio.anchorena@cardiolink.local', medico('rogelio')).perfil();
  assert.equal(u.id, 'rogelio'); assert.equal(u.rol, 'medico');
});
caso('2. professional_id con mayúsculas y espacios: se normaliza', () => {
  for (const p of ['Rogelio', 'ROGELIO', ' rogelio ', 'Rogelio  ']) {
    const u = sesion('rga@gmail.com', medico(p)).perfil();
    assert.equal(u.id, 'rogelio', JSON.stringify(p));
    assert.equal(u.profesionalId, 'rogelio', 'conserva el id local canónico');
  }
});
caso('3. médico sin vínculo válido: fail-closed (perfil de respaldo, sin permisos nuevos)', () => {
  const inexistente = sesion('rga@gmail.com', medico('medico_inexistente')).perfil();
  assert.equal(inexistente.id, 'usr_sin_config'); assert.equal(inexistente.rol, 'sin_configurar');
  for (const p of ['', '   ', null, undefined]) {
    const u = sesion('rga@gmail.com', medico(p)).perfil();
    assert.equal(u.id, 'usr_sin_config', 'professional_id vacío: ' + JSON.stringify(p));
  }
  // vinculado pero INACTIVO
  const inactivo = sesion('x@gmail.com', medico('p_inactivo'), { usuarios: [{ id: 'm_x', usuario: 'm_x', nombre: 'Dr. X', rol: 'medico', profesionalId: 'p_inactivo', activo: false }] }).perfil();
  assert.equal(inactivo.id, 'usr_sin_config');
  // vinculado pero con rol que NO es médico
  const noMedico = sesion('x@gmail.com', medico('p_sec'), { usuarios: [{ id: 's_x', usuario: 's_x', nombre: 'Sec X', rol: 'secretaria', profesionalId: 'p_sec', activo: true }] }).perfil();
  assert.equal(noMedico.id, 'usr_sin_config');
  // vinculado, médico y activo => sí
  const ok = sesion('x@gmail.com', medico('P_ok'), { usuarios: [{ id: 'm_ok', usuario: 'm_ok', nombre: 'Dr. OK', rol: 'medico', profesionalId: 'p_ok', activo: true }] }).perfil();
  assert.equal(ok.id, 'm_ok');
});
caso('4. no hay escalada de privilegios', () => {
  // un médico del backend con professional_id "matias" NO obtiene el perfil de dueño
  const a = sesion('rga@gmail.com', medico('matias'));
  assert.ok(a.perfil().rol !== 'duenio'); assert.equal(a.perfil().id, 'usr_sin_config');
  assert.equal(a.esMatiasDuenio(), false); assert.equal(a.rolBase(), 'medico');
  // un alias de dueño en el email no sobreescribe la identidad médica del servidor
  const b = sesion('matias@cardiolink.local', medico('rogelio'));
  assert.equal(b.perfil().id, 'rogelio'); assert.equal(b.esMatiasDuenio(), false); assert.equal(b.rolBase(), 'medico');
  // médico: nunca admin ni secretaría, con cualquier perfil resuelto
  const c = sesion('rga@gmail.com', medico('rogelio'));
  assert.equal(c.esAdminComun(), false); assert.equal(c.esSecretaria(), false); assert.equal(c.esMatiasDuenio(), false);
});
caso('4b. otros roles sin cambios: secretaría y owner/admin siguen por su camino', () => {
  const sec = sesion('geraldine@cardiolink.local', null, { secretaria: true });
  assert.equal(sec.perfil().id, 'geraldine'); assert.equal(sec.rolBase(), 'secretaria');
  const duenio = sesion('matias@cardiolink.local', { role: 'owner', professional_id: 'matias' }, { adminOwner: true });
  assert.equal(duenio.perfil().id, 'matias'); assert.equal(duenio.esMatiasDuenio(), true);
  const sinBackend = sesion('rga@gmail.com', null);
  assert.equal(sinBackend.perfil().id, 'usr_sin_config');
});
caso('6. Bloque 4 · médico NUEVO (profesional del catálogo, sin entrada heredada): perfil reconocido desde el servidor, SIN "Perfil no configurado" y sin cambiar permisos', () => {
  const prof = [{ id: 'ana_perez', nombre: 'Dra. Ana Pérez', area: 'Cardiología' }, { id: 'matias', nombre: 'Dr. Matías Anchorena' }];
  const s = sesion('ana.perez@cardiolink.local', medico('ana_perez'), { profesionales: prof }); const u = s.perfil();
  assert.equal(u.id, 'backend_medico_ana_perez'); assert.equal(u.rol, 'medico'); assert.equal(u.profesionalId, 'ana_perez'); assert.notEqual(u.especialidad, 'Perfil no configurado'); assert.equal(u.perfilServidor, true);
  assert.equal(s.rolBase(), 'medico'); assert.equal(s.esMedico(), true); assert.equal(s.esMatiasDuenio(), false); assert.equal(s.esAdminComun(), false); assert.equal(s.esSecretaria(), false);
  assert.equal(sesion('x@cardiolink.local', medico(' ANA_Perez '), { profesionales: prof }).perfil().profesionalId, 'ana_perez', 'id canónico del catálogo');
});
caso('6b. Bloque 4 · el perfil del servidor NO pisa a la configuración heredada: con una entrada heredada del profesional (activa, inactiva o de otro rol) manda la heredada o el perfil mínimo', () => {
  const prof = [{ id: 'ana_perez', nombre: 'Dra. Ana Pérez' }];
  const activo = sesion('x@cardiolink.local', medico('ana_perez'), { profesionales: prof, usuarios: [{ id: 'm_ana', usuario: 'ana', nombre: 'Dra. Ana', rol: 'medico', profesionalId: 'ana_perez', activo: true }] }).perfil(); assert.equal(activo.id, 'm_ana');
  const inactivo = sesion('x@cardiolink.local', medico('ana_perez'), { profesionales: prof, usuarios: [{ id: 'm_ana', usuario: 'ana', nombre: 'Dra. Ana', rol: 'medico', profesionalId: 'ana_perez', activo: false }] }).perfil(); assert.equal(inactivo.id, 'usr_sin_config', 'desactivado localmente: fail-closed');
  const otroRol = sesion('x@cardiolink.local', medico('ana_perez'), { profesionales: prof, usuarios: [{ id: 's_ana', usuario: 'ana', nombre: 'Ana', rol: 'secretaria', profesionalId: 'ana_perez', activo: true }] }).perfil(); assert.equal(otroRol.id, 'usr_sin_config');
  assert.equal(sesion('x@cardiolink.local', medico('no_existe'), { profesionales: prof }).perfil().id, 'usr_sin_config', 'profesional ausente del catálogo');
  assert.equal(sesion('x@cardiolink.local', medico('matias'), { profesionales: prof }).perfil().id, 'usr_sin_config', 'el profesional del dueño nunca se asigna por esta vía');
  assert.equal(sesion('x@cardiolink.local', null).perfil().id, 'usr_sin_config', 'sin identidad de backend: perfil mínimo, como siempre');
});
caso('6c. Bloque 4 · administrador sin entrada heredada ni professional_id: perfil de administrador del servidor; los permisos no cambian (ya resolvían a admin)', () => {
  const s = sesion('adm@cardiolink.local', { role: 'admin', professional_id: '' }, { adminOwner: true }); const u = s.perfil();
  assert.equal(u.rol, 'admin'); assert.equal(u.perfilServidor, true); assert.equal(s.rolBase(), 'admin'); assert.equal(s.esMatiasDuenio(), false);
});
caso('estático: la corrección está en perfilUsuarioActual y usa helpers de normalización', () => {
  assert.ok(app.includes('function normalizarProfesionalIdV1'));
  assert.ok(app.includes('if(!vinculado(u)) u=(data.usuarios||[]).find(vinculado)||null;'));
  assert.ok(!app.includes("if(u && String(u.profesionalId||'')!==P)"), 'la guarda vieja (u &&) ya no debe existir');
});

(async () => {
  let fallos = 0;
  for (const [n, f] of casos) {
    try { await f(); console.log('PASS ' + n); } catch (e) { fallos++; console.log('FAIL ' + n + '\n     ' + (e && e.message)); }
  }
  console.log(`\n${casos.length - fallos}/${casos.length} PASS`);
  if (fallos) process.exit(1);
})();
