// Pruebas de la lógica PURA de admin-users y revisión estática de los archivos de la función. Sin base de datos ni red: corren igual en el navegador
// (admin-users-qa.html) y en Node >= 18 (tests/admin-users-v1.js, previsto para la corrida de CI con Node 22).
const uuid = () => crypto.randomUUID();
const NUEVA = 'Nueva-Clave-2026x';

export async function puras(core, t, aserta) {
  await t('U1 contraseña temporal: 16 caracteres, sin ambiguos, con mayúscula/minúscula/dígito, distinta cada vez; CSPRNG con muestreo por rechazo', async () => {
    const vistos = new Set();
    for (let i = 0; i < 300; i++) { const p = core.generarPassword((k) => crypto.getRandomValues(new Uint8Array(k))); aserta(p.length === 16 && /^[A-HJ-NP-Za-km-z2-9]+$/.test(p) && /[A-Z]/.test(p) && /[a-z]/.test(p) && /[0-9]/.test(p), 'forma ' + p.length); vistos.add(p); }
    aserta(vistos.size === 300, 'repetidas');
    const bytes = [255, 254, 253, 252, 251, 250, 249, 248, 0, 1, 2, 3, 4, 5, 6, 7]; let usados = 0;     // los bytes >= 224 se rechazan (56 * 4)
    const p = core.generarPassword((k) => { const o = new Uint8Array(k); for (let i = 0; i < k; i++) o[i] = i < 8 ? bytes[i] : (usados++ * 13 + 7) % 224; return o; });
    aserta(p.length === 16, 'con sesgo forzado'); aserta(!/[^A-Za-z0-9]/.test(p), 'alfabeto');
    let lanzo = false; try { core.generarPassword(() => new Uint8Array(32).fill(255)); } catch (_e) { lanzo = true; } aserta(lanzo, 'azar roto debe fallar, no devolver una contraseña débil');
  });
  await t('U2 política de contraseña nueva: rechaza cortas, sin dígito/letra, repetidas, comunes, con el usuario o el correo; acepta una buena', async () => {
    const v = (p, o) => core.validarPasswordNueva(p, { usuario: 'maria.perez', email: 'maria.perez@cardiolink.local', ...o });
    for (const mala of ['corta1', 'sololetrasaaaa', '1234567890123', 'aaaaaaaaaaaa', 'MiPassword2026', 'xmaria.perez99x', 'contraseña2026x', 'a'.repeat(80) + '1']) aserta(v(mala) === 'PASSWORD_DEBIL', 'debía rechazar ' + mala.slice(0, 12));
    aserta(v(NUEVA) === null, 'buena'); aserta(v(5) === 'PASSWORD_DEBIL', 'no texto');
    aserta(v('Temporal-2026x', { temporalReciente: 'Temporal-2026x' }) === 'PASSWORD_IGUAL_TEMPORAL', 'igual a la temporal');
  });
  await t('U3 esquema cerrado: claves desconocidas, tipos y rol owner/admin rechazados; todas las acciones definidas', async () => {
    const ok = (a, c) => core.validarCuerpo(a, { accion: a, ...c }).ok;
    aserta(ok('crear_usuario', { solicitud_id: uuid(), usuario: 'x', rol: 'medico' }), 'válido');
    for (const rol of ['owner', 'admin', 'superusuario', '', null, 5]) aserta(!ok('crear_usuario', { solicitud_id: uuid(), usuario: 'x', rol }), 'rol ' + rol);
    aserta(!ok('crear_usuario', { solicitud_id: 'no-uuid', usuario: 'x', rol: 'medico' }), 'uuid'); aserta(!ok('crear_usuario', { solicitud_id: uuid(), usuario: 'x', rol: 'medico', actor: uuid() }), 'actor en el cuerpo');
    aserta(!ok('cambiar_estado', { user_id: uuid(), activo: 'true', revision: 1 }), 'bool como texto'); aserta(!ok('cambiar_estado', { user_id: uuid(), activo: true, revision: -1 }), 'revisión negativa'); aserta(!ok('cambiar_estado', { user_id: uuid(), activo: true, revision: 1.5 }), 'revisión decimal');
    aserta(!ok('cambiar_password_propia', { password_actual: 'x' }), 'faltan campos'); aserta(!core.validarCuerpo('__proto__', {}).ok && !core.validarCuerpo('constructor', {}).ok, 'acciones heredadas');
    aserta(Object.keys(core.ACCIONES).length === 8 && core.ACCIONES.editar_nombre && core.ACCIONES.editar_nombre.admin === true, '8 acciones (v8 agrega editar_nombre, sólo administradores)'); aserta(!Object.isExtensible(core.ACCIONES) || Object.isFrozen(core.ACCIONES), 'acciones inmutables');
  });
  await t('U4 mapa de errores: hints SQL a código estable; 40001 y 42501 por SQLSTATE; desconocidos a ERROR_INTERNO sin detalles', async () => {
    const m = core.mapearErrorSql;
    aserta(m({ hint: 'CUENTA_PROTEGIDA' }) === 'CUENTA_PROTEGIDA' && m({ code: '42501' }) === 'ACTOR_NO_AUTORIZADO' && m({ hint: 'SESION_INVALIDA' }) === 'SESION_INVALIDA_SQL' && m({ code: 'TIMEOUT' }) === 'TIEMPO_AGOTADO', 'mapeos');
    // El conflicto de revisión se identifica SÓLO por el HINT, con el SQLSTATE actual (55000) o el anterior (40001); un 55000/40001 sin HINT conocido NO es un 409
    aserta(m({ code: '55000', hint: 'REVISION' }) === 'REVISION' && m({ code: '40001', hint: 'REVISION' }) === 'REVISION' && m({ code: '55000', hint: 'CREDENCIAL_CAMBIO' }) === 'CREDENCIAL_CAMBIO', 'REVISION por HINT');
    for (const c of ['55000', '40001', '40P01', 'P0001']) aserta(m({ code: c, hint: null }) === 'ERROR_INTERNO' && m({ code: c, hint: 'INVENTADO' }) === 'ERROR_INTERNO', 'sin HINT conocido no se mapea a un conflicto: ' + c);
    aserta(core.ERRORES.REVISION[0] === 409 && core.ERRORES.CREDENCIAL_CAMBIO[0] === 409 && core.ERRORES.ERROR_INTERNO[0] === 500 && core.ERRORES.TIEMPO_AGOTADO[0] === 504, 'HTTP de los conflictos');
    // cada HINT de la clase 55000 conserva SU propio código HTTP (no todos son 409)
    const de55000 = { ESTADO: 409, RESERVA_VENCIDA: 410, CREDENCIAL_VENCIDA: 410, SESION_ANTERIOR: 409, SESIONES_ANTERIORES: 409, ENFRIAMIENTO: 409, CREDENCIAL_CAMBIO: 409, REVISION: 409, ALTA_EN_CURSO: 409 };
    for (const [h, st] of Object.entries(de55000)) aserta(core.ERRORES[m({ code: '55000', hint: h })][0] === st, 'HTTP de ' + h);
    aserta(m({ code: 'XX000', message: 'secreto interno' }) === 'ERROR_INTERNO' && m(null) === 'ERROR_INTERNO', 'desconocido');
    for (const k of Object.keys(core.ERRORES)) aserta(core.ERRORES[k][0] >= 400 && core.ERRORES[k][1].length > 5, 'entrada ' + k);
  });
  await t('U5 límite de intentos por ventana y ámbito único del servidor (consultorio actual)', async () => {
    let ahora = 0; const l = core.crearLimitador(() => ahora);
    aserta([1, 2, 3].every(() => l.permitir('k', 3, 1000)) && !l.permitir('k', 3, 1000) && l.permitir('otra', 3, 1000), 'tope'); ahora = 1500; aserta(l.permitir('k', 3, 1000), 'la ventana se libera');
    aserta(core.resolverAmbito(uuid()).id === 'consultorio_actual' && Object.isFrozen(core.resolverAmbito(null)), 'ámbito único');
  });

}

// Revisión estática de los archivos (texto): complementa las pruebas dinámicas; no las reemplaza.
export async function estaticas({ index, core, config }, t, aserta) {
  await t('E1 index.ts: service_role sólo desde el entorno del servidor; sin valores incrustados; no se devuelve ni se registra', async () => {
    aserta(/Deno\.env\.get/.test(index) && /SUPABASE_SERVICE_ROLE_KEY/.test(index), 'service_role desde el entorno');
    aserta(!/eyJ[A-Za-z0-9_-]{20,}/.test(index) && !/sb_(secret|publishable)_/.test(index), 'sin claves ni JWT incrustados');
    aserta(!/console\.(log|error|warn|info)\([^)]*(SERVICIO|SERVICE_ROLE|password|jwt|Authorization)/i.test(index), 'sin registrar secretos');
    aserta((index.match(/console\./g) || []).length === 1, 'único registro (los eventos ya llegan saneados por core)');
  });
  await t('E2 index.ts: sin SQL directo sobre auth.*; sólo la API de administración y las funciones del módulo', async () => {
    aserta(!/auth\.sessions|auth\.users|refresh_tokens|encrypted_password/i.test(index + core), 'no menciona tablas de Auth');
    aserta(!/\.from\(['"](?!cardiolink_usuarios_(credenciales|eventos)_v1)/.test(index), 'sólo lee las dos tablas del módulo con service_role');
    aserta(!/\.(insert|update|upsert|delete)\(/.test(index), 'ninguna escritura directa de tablas desde la función (todo por funciones SQL)');
    aserta(/getUser\(jwt\)/.test(index) && /cardiolink_es_admin_u_owner/.test(index), 'identidad por getUser y administrador por SQL');
  });
  await t('E3 config.toml: verify_jwt=false para admin-users (la verificación real es interna)', async () => {
    aserta(/\[functions\.admin-users\]\s*\nverify_jwt = false/.test(config), 'admin-users registrada');
  });
  await t('E4 core.mjs: sin dependencias de Deno/Node/Supabase ni acceso a entorno o red; el ámbito se resuelve en un único punto', async () => {
    const sinComentarios = core.replace(/\/\/.*$/gm, '');
    aserta(!/\b(Deno|process|require)\b|createClient|fetch\(|Deno\.env/.test(sinComentarios), 'núcleo puro');
    aserta(!/console\./.test(sinComentarios), 'el núcleo no escribe en consola');
    aserta((sinComentarios.match(/resolverAmbito\(/g) || []).length === 2, 'ámbito: definición + una única llamada');
  });
}
