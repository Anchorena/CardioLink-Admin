// Gestión de usuarios V1 · Bloque 4 · integración del PRIMER INGRESO con el login real (análisis del código de app.js, index.html y sw.js).
// El comportamiento del módulo se prueba en tests/qa-usuarios-v1/primer-ingreso-qa.html; acá se verifica que app.js lo use en los lugares correctos
// y que el alta heredada de usuarios (config.usuarios) siga neutralizada en su punto de entrada.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.join(__dirname, '..');
const app = fs.readFileSync(path.join(root, 'app.js'), 'utf8');
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8');
const sw = fs.readFileSync(path.join(root, 'sw.js'), 'utf8');
const modulo = fs.readFileSync(path.join(root, 'cardiolink-primer-ingreso-v1.js'), 'utf8');
let ok = 0;
function test(nombre, fn) { try { fn(); ok++; console.log('✓ ' + nombre); } catch (e) { console.error('✗ ' + nombre); throw e; } }
const cuerpo = (nombre) => { const i = app.indexOf(nombre); assert.notEqual(i, -1, 'no está ' + nombre); let n = app.indexOf('{', i), d = 0, j = n; for (; j < app.length; j++) { if (app[j] === '{') d++; else if (app[j] === '}') { d--; if (!d) break; } } return app.slice(i, j + 1); };

test('index.html carga el núcleo y el módulo de primer ingreso ANTES de app.js (y una sola vez)', () => {
  const orden = [...html.matchAll(/<script[^>]*src="([^"?]+)[^"]*"/g)].map((m) => m[1]);
  const iNucleo = orden.indexOf('cardiolink-usuarios-permisos-core-v1.js'); const iPrimer = orden.indexOf('cardiolink-primer-ingreso-v1.js'); const iApp = orden.indexOf('app.js'); const iUi = orden.indexOf('cardiolink-usuarios-permisos-v1.js');
  assert.ok(iNucleo >= 0 && iPrimer > iNucleo && iApp > iPrimer && iUi > iApp, 'orden núcleo → primer ingreso → app.js → interfaz: ' + [iNucleo, iPrimer, iApp, iUi]);
  assert.equal(orden.filter((x) => x === 'cardiolink-primer-ingreso-v1.js').length, 1); assert.equal(orden.filter((x) => x === 'cardiolink-usuarios-permisos-core-v1.js').length, 1, 'el núcleo se carga una vez');
});
test('el Service Worker usa la misma versión de app.js que index.html (caché renovada)', () => {
  const v = html.match(/<script src="app\.js\?v=([^"]+)"/)[1]; assert.ok(sw.includes('./app.js?v=' + v), 'sw.js debe precachear app.js?v=' + v); assert.match(sw, /const CACHE='cardiolink-v[\d.]+-usuarios-v1-b4'/);
});
test('loginSupabase: al REANUDAR una sesión guardada el servidor verifica la cuenta ANTES de asignar usuarioSupabase y de devolver true', () => {
  const f = cuerpo('async function loginSupabase()'); const iV = f.indexOf('await verificarPrimerIngresoV1('); const iAsig = f.indexOf('usuarioSupabase = usuarioSesion'); const iTrue = f.indexOf('return true;');
  assert.ok(iV > -1 && iAsig > iV && iTrue > iAsig, 'verifica → asigna → habilita'); assert.match(f, /if \(verif\.ok\)/, 'sólo habilita con verif.ok'); assert.doesNotMatch(f.slice(0, iV), /usuarioSupabase = /, 'nada asigna la sesión antes de verificar');
  assert.match(f, /signOut\(\{ scope: 'local' \}\)[\s\S]*mostrarPantallaLogin\(\)/, 'si no verifica: sesión local cerrada y vuelta al ingreso');
  assert.doesNotMatch(f.slice(f.indexOf('verif.ok'), f.indexOf('verif.ok') + 400), /cargarPermisoBackendRoles|cargarAtencionesDesdeSupabase/, 'no carga nada clínico antes de verificar');
});
test('intentarLogin: verifica con el servidor después de autenticar y ANTES de asignar usuarioSupabase (la carga clínica automática la espera), sellar la clave local o habilitar la aplicación', () => {
  const i = app.indexOf('const { data, error } = await supabaseClient.auth.signInWithPassword'); assert.notEqual(i, -1); const f = app.slice(i, i + 2600);
  const iV = f.indexOf('await verificarPrimerIngresoV1('); const iFalla = f.indexOf('if (!verif.ok)'); const iAsig = f.indexOf('usuarioSupabase = data.user'); const iRec = f.indexOf('recordarPassword(');
  assert.ok(iV > -1 && iFalla > iV && iAsig > iFalla && iRec > iAsig, 'orden: verificar → rechazar → asignar → sellar'); assert.doesNotMatch(f.slice(0, iAsig), /usuarioSupabase = data\.user/, 'no se asigna antes');
  assert.match(f, /if \(!verif\.ok\) \{[\s\S]*signOut\(\{ scope: 'local' \}\)[\s\S]*loginPassword"\)\.value = ""[\s\S]*return;/, 'si falla: cierra la sesión, vacía la contraseña y no sigue');
  assert.match(f, /recordarPassword\(verif\.password \|\| password\)/, 'tras un primer ingreso se sella con la contraseña NUEVA');
});
test('la carga clínica automática depende de usuarioSupabase (por eso no puede asignarse antes de verificar)', () => {
  assert.match(app, /function listo410\(\)\{\s*try\{return !!\(supabaseClient && usuarioSupabase && data\);\}/);
});
test('verificarPrimerIngresoV1 falla cerrado ante un error y sólo omite la verificación si el módulo no está cargado (compatibilidad)', () => {
  const f = cuerpo('async function verificarPrimerIngresoV1(email)'); assert.match(f, /catch \(e\) \{ return \{ ok: false/, 'error: no habilita'); assert.match(f, /omitido: true/, 'módulo ausente: comportamiento anterior (RLS sigue bloqueando a la cuenta pendiente)');
});
test('perfil: se reconoce desde el servidor ANTES del perfil "no configurado" y sin escribir config.usuarios', () => {
  const f = cuerpo('function perfilUsuarioActual()'); const iS = f.indexOf('perfilDesdeServidorV1(user)'); const iF = f.indexOf("id:'usr_sin_config'"); assert.ok(iS > -1 && iF > iS, 'primero el servidor, después el perfil mínimo');
  const g = cuerpo('function perfilDesdeServidorV1(user)'); assert.doesNotMatch(g, /data\.usuarios\s*(=|\.push)|saveConfig|\.usuarios\.push/, 'no escribe config.usuarios'); assert.match(g, /backendRolCargado!==true\) return null/, 'sin rol confirmado por el servidor: perfil mínimo');
});
test('el perfil del servidor NO decide permisos: no toca rolBaseUsuarioActual ni puedeGestionarUsuariosPermisos', () => {
  const g = cuerpo('function perfilDesdeServidorV1(user)'); assert.doesNotMatch(g, /puedeGestionarUsuariosPermisos|backendEsAdminOwner\s*=(?!=)|backendRolActual\s*=(?!=)/); assert.doesNotMatch(modulo, /localStorage|sessionStorage|indexedDB|document\.cookie/, 'el módulo no usa almacenamiento');
});
test('alta heredada neutralizada en TODOS sus puntos de entrada (no sólo con CSS); el código original queda para reversión', () => {
  assert.match(app, /const ALTA_USUARIO_LEGACY_HABILITADA=false;/);
  for (const fn of ['function agregarUsuarioSistema()', 'function limpiarUsuariosDuplicados()', 'function loadUserForm3101(id)']) { const f = cuerpo(fn); assert.match(f.slice(0, 400), /if\(!ALTA_USUARIO_LEGACY_HABILITADA\)\{ avisarAltaLegacyNeutralizadaV1\(\); return; \}/, fn + ' guardada'); }
});
test('la lectura heredada sigue intacta: data.usuarios / config.usuarios se siguen leyendo (compatibilidad)', () => {
  assert.match(app, /function asegurarUsuariosConfig\(\)/); assert.match(app, /data\.usuarios/); assert.match(cuerpo('function perfilUsuarioActual()'), /data\.usuarios|usuarios\.find|\.usuarios/);
});
test('el módulo de primer ingreso sólo escribe por admin-users y sólo con cambiar_password_obligatorio; sin claves de servicio', () => {
  assert.match(modulo, /functions\.invoke\('admin-users'/); assert.deepEqual([...new Set([...modulo.matchAll(/accion: '([a-z_]+)'/g)].map((m) => m[1]))], ['cambiar_password_obligatorio']); assert.doesNotMatch(modulo, /service_role|apikey|SUPABASE_SERVICE/i);
  assert.match(modulo, /cardiolink_mi_credencial_v1/, 'el estado de la cuenta se lee del servidor');
});
test('el panel de primer ingreso no tiene salida que habilite la aplicación sin verificación (sin Escape, sin clic afuera)', () => {
  assert.doesNotMatch(modulo, /key\s*===?\s*['"]Escape['"]/, 'no hay atajo de cierre'); assert.doesNotMatch(modulo, /fondo\.addEventListener\('click'/, 'clic fuera no cierra');
});
console.log('\n' + ok + ' pruebas OK');
