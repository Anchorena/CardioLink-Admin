// CardioLink Admin · Gestión de usuarios V1 · Bloque 2 · Edge Function "admin-users" · LÓGICA PURA
//
// Sin Deno ni Supabase: todo lo externo entra por `deps` (inyección), de modo que el mismo archivo corre en la Edge Function real
// (index.ts), en Node ≥ 18 y en el navegador (tests/qa-usuarios-v1/admin-users-qa.html, con PostgreSQL real vía PGlite).
// NO DESPLEGADA. Contrato: docs/propuestas/pending_review_usuarios_v1_CONTRATO_EDGE.md y pending_review_usuarios_v1_EDGE_OPERACIONES.md.
//
// Principios (obligatorios):
//  - El actor sale SIEMPRE del JWT validado por el servidor de Auth (deps.authUser); jamás del cuerpo.
//  - Cada acción administrativa exige cardiolink_es_admin_u_owner() como el usuario Y cada función SQL revalida al actor (p_actor).
//  - Acciones cerradas, cuerpos con esquema cerrado (claves desconocidas = error), tamaño y origen validados.
//  - Las contraseñas (temporal o nueva) NUNCA se registran, persisten ni se devuelven salvo la temporal, una sola vez, con Cache-Control: no-store.
//  - Un único punto resuelve el ámbito de cada operación (resolverAmbito): V1 = consultorio actual; no hay multicentro.

export const VERSION = 'admin-users-v1';
export const VIGENCIA_TEMPORAL_HORAS = 72;
export const RESERVA_MINUTOS = 30;
export const MAX_BYTES_CUERPO = 4096;
export const ALTA_EN_CURSO_MS = 120000;                 // ventana: una solicitud REPETIDA de alta se considera en curso mientras la reserva (o su último intento) tenga menos de 120 s
export const TOPE_AUTH_MS = 15000;                      // tope de espera por cada llamada a Auth (NO cancela la operación remota: sólo deja de esperarla)
export const PRESUPUESTO_MS = 100000;                   // presupuesto total de una solicitud de alta: ninguna ejecución sigue viva pasada la ventana de 120 s
export const BAN_LARGO = '876000h';                    // 100 años; se levanta con ban_duration 'none'
export const MODOS_PASSWORD = Object.freeze(['usuario', 'admin']);

// ---------- Ámbito (único punto; V1 = consultorio actual) ----------
const AMBITO_V1 = Object.freeze({ id: 'consultorio_actual' });
export function resolverAmbito(_actor) { return AMBITO_V1; }

// ---------- Acciones cerradas y esquemas ----------
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const esUuid = (v) => typeof v === 'string' && UUID_RE.test(v);
const esTexto = (v, max, min = 1) => typeof v === 'string' && v.length >= min && v.length <= max;
const ROLES_ADMINISTRABLES = Object.freeze(['medico', 'secretaria']);

// admin: requiere owner/admin activo. limite: [máximo, ventana en ms] por actor.
export const ACCIONES = Object.freeze({
  crear_usuario:                { admin: true,  limite: [20, 60000],   claves: { solicitud_id: 'uuid', usuario: 'texto64', rol: 'rol', professional_id: 'texto64?', nombre: 'texto60?', apellido: 'texto60?' } },
  incorporar_cuenta:            { admin: true,  limite: [20, 60000],   claves: { solicitud_id: 'uuid', user_id: 'uuid', email_confirmado: 'texto254', rol: 'rol', professional_id: 'texto64?', forzar_cambio: 'bool?' } },
  cambiar_estado:               { admin: true,  limite: [30, 60000],   claves: { user_id: 'uuid', activo: 'bool', revision: 'int', motivo: 'texto200?', restablecer: 'bool?' } },
  restablecer_password:         { admin: true,  limite: [20, 60000],   claves: { user_id: 'uuid', revision: 'int', motivo: 'texto200?' } },
  cancelar_alta:                { admin: true,  limite: [30, 60000],   claves: { solicitud_id: 'uuid' } },
  editar_nombre:                { admin: true,  limite: [30, 60000],   claves: { user_id: 'uuid', nombre: 'texto60', apellido: 'texto60', revision: 'int' } },   // v8: nombre y apellido de una SECRETARÍA (sólo para mostrar)
  cambiar_password_obligatorio: { admin: false, limite: [8, 900000],   claves: { password_nueva: 'password' } },
  cambiar_password_propia:      { admin: false, limite: [5, 900000],   claves: { password_actual: 'password', password_nueva: 'password' } }
});

function validarValor(tipo, v) {
  const opcional = tipo.endsWith('?'); const t = opcional ? tipo.slice(0, -1) : tipo;
  if (v === undefined || v === null) return opcional;
  switch (t) {
    case 'uuid': return esUuid(v);
    case 'rol': return ROLES_ADMINISTRABLES.includes(v);
    case 'bool': return typeof v === 'boolean';
    case 'int': return Number.isInteger(v) && v >= 0 && v <= 2147483647;
    case 'password': return typeof v === 'string' && v.length >= 1 && v.length <= 200;
    default: { const m = /^texto(\d+)$/.exec(t); return !!m && esTexto(v, Number(m[1])); }
  }
}
export function validarCuerpo(accion, cuerpo) {
  if (typeof accion !== 'string' || !Object.prototype.hasOwnProperty.call(ACCIONES, accion)) return { ok: false, campo: 'accion' };   // sin acciones heredadas (__proto__, constructor...)
  const def = ACCIONES[accion];
  for (const k of Object.keys(cuerpo)) if (k !== 'accion' && !(k in def.claves)) return { ok: false, campo: k };
  for (const [k, tipo] of Object.entries(def.claves)) if (!validarValor(tipo, cuerpo[k])) return { ok: false, campo: k };
  return { ok: true };
}

// ---------- Errores (HINT SQL / Auth -> código estable, HTTP y mensaje comprensible) ----------
export const ERRORES = Object.freeze({
  SIN_SESION:                 [401, 'Iniciá sesión para continuar.'],
  SESION_INVALIDA:            [401, 'Tu sesión venció. Ingresá de nuevo.'],
  ACCESO_DENEGADO:            [403, 'No tenés permiso para esta operación.'],
  ORIGEN_NO_PERMITIDO:        [403, 'Origen no permitido.'],
  METODO_NO_PERMITIDO:        [405, 'Método no permitido.'],
  CUERPO_INVALIDO:            [422, 'Los datos enviados no son válidos.'],
  CUERPO_DEMASIADO_GRANDE:    [413, 'La solicitud es demasiado grande.'],
  DEMASIADOS_INTENTOS:        [429, 'Demasiados intentos. Esperá unos minutos y reintentá.'],
  ACTOR_NO_AUTORIZADO:        [403, 'No tenés permiso para administrar usuarios.'],
  CUENTA_PROTEGIDA:           [403, 'Las cuentas de dueño y administrador no se administran desde este módulo.'],
  PARAMETRO:                  [422, 'Algún dato no es válido.'],
  USUARIO_INVALIDO:           [422, 'El nombre de usuario no es válido (3 a 40 letras minúsculas, números, punto, guion o guion bajo).'],
  PROFESIONAL_INVALIDO:       [422, 'El profesional no existe, no está activo o no corresponde a este rol.'],
  CONFIRMACION_NO_COINCIDE:   [422, 'El correo escrito no coincide con el de la cuenta.'],
  CUENTA_AUTH_INVALIDA:       [422, 'La cuenta de acceso no es válida para esta operación.'],
  USUARIO_EXISTE:             [409, 'Ese usuario ya existe.'],
  CUENTA_AUTH_EXISTE:         [409, 'Ya existe una cuenta de acceso con ese correo. Usá "incorporar cuenta existente".'],
  PROFESIONAL_OCUPADO:        [409, 'Ese profesional ya está vinculado a otra cuenta.'],
  ALTA_EN_CURSO:              [409, 'Hay otra alta en curso para ese usuario o profesional.'],
  SOLICITUD_DISTINTA:         [409, 'Esa solicitud ya se usó con otros datos. Reintentá desde cero.'],
  CHOQUE_LEGACY:              [409, 'Ese usuario coincide con uno de la configuración anterior. Revisalo antes de continuar.'],
  REVISION:                   [409, 'La cuenta cambió mientras la mirabas. Recargá y reintentá.'],
  ESTADO:                     [409, 'La operación ya no corresponde al estado actual.'],
  RESERVA_VENCIDA:            [410, 'La reserva venció. Empezá el alta de nuevo.'],
  CUENTA_PREEXISTENTE:        [409, 'La cuenta ya existía: usá "incorporar cuenta existente".'],
  CUENTA_BLOQUEADA:           [409, 'La cuenta está bloqueada.'],
  CUENTA_NO_VINCULADA:        [409, 'La cuenta de acceso no corresponde a esta solicitud.'],
  CREDENCIAL_VENCIDA:         [410, 'La contraseña temporal venció. Pedile al administrador que la restablezca.'],
  CREDENCIAL_CAMBIO:          [409, 'La contraseña temporal fue restablecida mientras tanto. Ingresá con la nueva.'],
  SESION_ANTERIOR:            [409, 'Tu sesión es anterior al restablecimiento. Ingresá de nuevo con la contraseña temporal.'],
  SESION_INVALIDA_SQL:        [409, 'No se pudo validar tu sesión. Ingresá de nuevo.'],
  SESIONES_ANTERIORES:        [409, 'Quedan otras sesiones abiertas de esta cuenta. Reintentá.'],
  ENFRIAMIENTO:               [409, 'La cuenta todavía no puede habilitarse. Reintentá más tarde.'],
  NO_ENCONTRADO:              [404, 'La cuenta no existe.'],
  NOMBRE_INVALIDO:            [422, 'El nombre y el apellido son obligatorios juntos, de hasta 60 caracteres y sin símbolos < >.'],
  ROL_NO_APLICA:              [422, 'El nombre se guarda sólo para secretarías: los médicos usan el nombre de su ficha profesional.'],
  PASSWORD_DEBIL:             [422, 'La contraseña no cumple los requisitos de seguridad.'],
  PASSWORD_IGUAL_TEMPORAL:    [422, 'La contraseña nueva tiene que ser distinta de la actual o temporal.'],
  PASSWORD_ACTUAL_INCORRECTA: [422, 'La contraseña actual no es correcta.'],
  USAR_CAMBIO_OBLIGATORIO:    [409, 'Tu cuenta tiene un cambio de contraseña obligatorio pendiente.'],
  SIN_CAMBIO_PENDIENTE:       [409, 'No hay un cambio de contraseña pendiente.'],
  REAUTENTICACION:            [409, 'Por seguridad tenés que ingresar de nuevo antes de cambiar la contraseña.'],
  AUTH_NO_DISPONIBLE:         [502, 'El servicio de acceso no respondió. Reintentá en unos minutos.'],
  AUTH_PASSWORD_NO_APLICADA:  [502, 'No se pudo aplicar la contraseña en el servicio de acceso. La cuenta quedó sin acceso; reintentá.'],
  SESIONES_NO_REVOCADAS:      [502, 'No se pudieron cerrar las otras sesiones. La cuenta sigue pendiente; reintentá.'],
  REVOCACION_FINAL_NO_CONFIRMADA: [502, 'La contraseña se aplicó pero no se pudo confirmar el cierre final de las sesiones anteriores. No se entrega ninguna contraseña temporal: la cuenta sigue sin acceso; volvé a restablecerla.'],
  AUTH_TIEMPO_AGOTADO:        [504, 'El servicio de acceso no respondió a tiempo. La operación pudo haberse completado: esperá unos minutos, verificá el listado y reintentá con la misma solicitud.'],
  TIEMPO_AGOTADO:             [504, 'La operación tardó demasiado. Verificá el estado de la cuenta en el listado antes de reintentar.'],
  ERROR_INTERNO:              [500, 'Ocurrió un error inesperado. Reintentá; si persiste, avisá al administrador del sistema.']
});
const HINTS_DIRECTOS = new Set(Object.keys(ERRORES));
export function mapearErrorSql(err) {
  const hint = err && err.hint ? String(err.hint) : '';
  const code = err && err.code ? String(err.code) : '';
  if (hint === 'SESION_INVALIDA') return 'SESION_INVALIDA_SQL';
  if (HINTS_DIRECTOS.has(hint) && hint !== 'SESION_INVALIDA') return hint;
  // El conflicto de revisión se identifica SÓLO por su HINT ('REVISION'; SQLSTATE 55000 desde la corrección incremental, 40001 antes): ya no por el SQLSTATE,
  // para que ningún otro error 55000/40001 se convierta por error en un 409 de revisión.
  if (code === 'TIMEOUT') return 'TIEMPO_AGOTADO';
  if (code === '42501') return 'ACTOR_NO_AUTORIZADO';
  return 'ERROR_INTERNO';
}

// ---------- Contraseñas ----------
const MAYUS = 'ABCDEFGHJKLMNPQRSTUVWXYZ', MINUS = 'abcdefghijkmnpqrstuvwxyz', DIGITOS = '23456789';
const ALFABETO = MAYUS + MINUS + DIGITOS;            // 24 + 24 + 8 = 56 símbolos, sin ambiguos (I O l 0 1)
export const LARGO_TEMPORAL = 16;
// CSPRNG con muestreo por rechazo (sin sesgo de módulo). `azar(n)` devuelve n bytes aleatorios criptográficos.
export function generarPassword(azar) {
  const limite = 256 - (256 % ALFABETO.length);
  for (let intento = 0; intento < 50; intento++) {
    let s = ''; let llamadas = 0;
    while (s.length < LARGO_TEMPORAL) {
      if (++llamadas > 200) throw new Error('azar insuficiente');
      const b = azar(32);
      for (let i = 0; i < b.length && s.length < LARGO_TEMPORAL; i++) if (b[i] < limite) s += ALFABETO[b[i] % ALFABETO.length];
    }
    if (/[A-Z]/.test(s) && /[a-z]/.test(s) && /[0-9]/.test(s)) return s;
  }
  throw new Error('azar insuficiente');
}
const COMUNES = ['password', 'contrasena', 'contraseña', '12345678', '123456789', 'qwertyuiop', 'cardiolink', 'medico123'];
export function validarPasswordNueva(p, { usuario = '', email = '', temporalReciente = null } = {}) {
  if (typeof p !== 'string') return 'PASSWORD_DEBIL';
  if (p.length < 10 || new TextEncoder().encode(p).length > 72) return 'PASSWORD_DEBIL';
  if (!/[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]/.test(p) || !/[0-9]/.test(p)) return 'PASSWORD_DEBIL';
  if (/^(.)\1+$/.test(p)) return 'PASSWORD_DEBIL';
  const bajo = p.toLowerCase();
  if (COMUNES.some((c) => bajo.includes(c))) return 'PASSWORD_DEBIL';
  const local = String(email).split('@')[0].toLowerCase();
  for (const u of [String(usuario).toLowerCase(), local]) if (u.length >= 4 && bajo.includes(u)) return 'PASSWORD_DEBIL';
  if (temporalReciente && p === temporalReciente) return 'PASSWORD_IGUAL_TEMPORAL';
  return null;
}

// ---------- Límite de intentos en memoria (por instancia; complemento del límite de la plataforma) ----------
export function crearLimitador(ahora = () => Date.now()) {
  const m = new Map();
  return {
    permitir(clave, max, ventanaMs) {
      const t = ahora(); const lista = (m.get(clave) || []).filter((x) => t - x < ventanaMs);
      if (lista.length >= max) { m.set(clave, lista); return false; }
      lista.push(t); m.set(clave, lista);
      if (m.size > 5000) for (const [k, v] of m) if (!v.length || t - v[v.length - 1] > 3600000) m.delete(k);
      return true;
    }
  };
}

// ---------- JWT: sólo se leen claims DESPUÉS de que Auth validó el token (getUser); no se verifica la firma acá ----------
export function leerClaims(jwt) {
  try {
    const parte = jwt.split('.')[1]; const b64 = parte.replace(/-/g, '+').replace(/_/g, '/');
    const json = decodeURIComponent(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)).split('').map((c) => '%' + c.charCodeAt(0).toString(16).padStart(2, '0')).join(''));
    const c = JSON.parse(json); return c && typeof c === 'object' ? c : null;
  } catch (_e) { return null; }
}

// ---------- Respuestas ----------
const BASE_HEADERS = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store, max-age=0', Pragma: 'no-cache', 'X-Content-Type-Options': 'nosniff' };
function cors(origen, cfg) {
  const h = { Vary: 'Origin, Access-Control-Request-Headers', 'Access-Control-Allow-Methods': 'POST, OPTIONS', 'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type', 'Access-Control-Max-Age': '600' };
  if (origen && origenPermitido(origen, cfg)) h['Access-Control-Allow-Origin'] = origen;
  return h;
}
export function origenPermitido(origen, cfg) {
  if (!origen) return false;
  if ((cfg.origenesPermitidos || []).includes(origen)) return true;
  return cfg.permitirLocal !== false && /^http:\/\/(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/.test(origen);
}
function responder(status, cuerpo, origen, cfg) { return new Response(JSON.stringify(cuerpo), { status, headers: { ...BASE_HEADERS, ...cors(origen, cfg) } }); }
const falla = (codigo, extra = {}) => ({ http: ERRORES[codigo][0], body: { ok: false, codigo, mensaje: ERRORES[codigo][1], ...extra } });
const exito = (cuerpo, http = 200) => ({ http, body: { ok: true, ...cuerpo } });

// ---------- Manejador ----------
export function crearManejador(deps, cfgEntrada = {}) {
  const cfg = { origenesPermitidos: [], permitirLocal: true, modoPassword: 'usuario', maxBytes: MAX_BYTES_CUERPO, topeAuthMs: TOPE_AUTH_MS, presupuestoMs: PRESUPUESTO_MS, ventanaAltaMs: ALTA_EN_CURSO_MS, usarLease: false, ...cfgEntrada };
  if (!MODOS_PASSWORD.includes(cfg.modoPassword)) throw new Error('modoPassword inválido');
  const limitador = deps.limitador || crearLimitador(deps.ahora);
  const ahoraMs = () => (deps.ahora ? deps.ahora() : Date.now());
  // Espera una llamada a Auth como máximo `topeAuthMs`. IMPORTANTE: el tope NO cancela la operación remota (Auth puede completarla después); su resultado tardío se ignora.
  const conTope = (p, vacio, enError = vacio) => { let t; const tope = new Promise((res) => { t = setTimeout(() => res(vacio), cfg.topeAuthMs); }); return Promise.race([Promise.resolve(p).catch(() => enError), tope]).finally(() => clearTimeout(t)); };
  const TO = { error: { code: 'TIMEOUT', status: null } };
  const A = {
    crearUsuario: (a) => conTope(deps.admin.crearUsuario(a), { user: null, error: { code: 'TIMEOUT', status: null } }, { user: null, error: { code: 'EXC', status: null } }),
    buscarPorEmail: (e) => conTope(deps.admin.buscarPorEmail(e), { timeout: true }),
    actualizarUsuario: (id, x) => conTope(deps.admin.actualizarUsuario(id, x), TO, { error: { code: 'EXC', status: null } }),
    eliminarUsuario: (id) => conTope(deps.admin.eliminarUsuario(id), TO, { error: { code: 'EXC', status: null } }),
    cerrarSesion: (j, sc) => conTope(deps.admin.cerrarSesion(j, sc), TO, { error: { code: 'EXC', status: null } }),
    iniciarSesion: (e, pw) => conTope(deps.cliente.iniciarSesion(e, pw), { ok: false, error: { code: 'TIMEOUT', status: null } }, { ok: false, error: { code: 'EXC', status: null } }),
    putUsuario: (j, pw) => conTope(deps.cliente.actualizarPasswordComoUsuario(j, pw), TO, { error: { code: 'EXC', status: null } })
  };
  class TiempoAgotado extends Error {}
  const vigilar = (ctx) => { if (ahoraMs() > ctx.hasta) throw new TiempoAgotado('presupuesto'); };      // ninguna ejecución de alta supera el presupuesto: así no puede seguir viva cuando se abre la ventana de recuperación
  const codAuth = (e) => (e && e.code === 'TIMEOUT' ? 'AUTH_TIEMPO_AGOTADO' : 'AUTH_NO_DISPONIBLE');
  const log = (e) => { try { if (deps.log) deps.log(sanear(e)); } catch (_e) { /* el log nunca rompe la operación */ } };

  // Registra el paso de Auth en la auditoría (sin secretos: sólo codigo/paso/intento). Nunca debe romper la operación.
  async function eventoAuth(actor, userId, accion, ok, detalle) {
    try { await deps.rpc('cardiolink_usuario_evento_auth_v1', { p_actor: actor, p_user_id: userId, p_accion: accion, p_ok: ok, p_detalle: detalle || null }); } catch (_e) { /* se informa por log */ log({ paso: 'evento_auth_fallo', accion }); }
  }
  const rpc = async (nombre, args) => { const r = await deps.rpc(nombre, args); return r || { data: null, error: { code: 'XX000' } }; };

  // ------ acciones administrativas ------
  // Nombre y apellido: texto no vacío tras recortar, sin < > ni caracteres de control (SQL vuelve a validar y es la autoridad). Nunca se registran en el log.
  const nombreOk = (v) => typeof v === 'string' && v.trim().length >= 1 && v.trim().length <= 60 && !/[\u0000-\u001f\u007f<>]/.test(v);
  async function crearUsuario(ctx, b) {
    const { actor } = ctx; const ventanaMs = cfg.ventanaAltaMs;
    const conNombre = b.nombre !== undefined && b.nombre !== null || b.apellido !== undefined && b.apellido !== null;
    if (conNombre) {                                                            // v8: nombre y apellido opcionales, juntos y sólo para secretarías (se valida ANTES de reservar nada)
      if (!nombreOk(b.nombre) || !nombreOk(b.apellido)) return falla('NOMBRE_INVALIDO');
      if (b.rol !== 'secretaria') return falla('ROL_NO_APLICA');
    }
    const reservar = () => rpc('cardiolink_usuario_alta_reservar_v1', { p_actor: actor, p_solicitud: b.solicitud_id, p_usuario: b.usuario, p_rol: b.rol, p_professional_id: b.professional_id ?? null, p_vigencia_min: RESERVA_MINUTOS });
    const yaConfirmada = (email) => exito({ repetida: true, sin_password: true, estado: 'pendiente_cambio_password', email, mensaje: 'La cuenta ya fue creada. La contraseña temporal no puede mostrarse otra vez: usá "restablecer contraseña".' });
    const sigueConcedido = async () => {                                         // la concesión de esta ejecución sigue siendo la vigente (nadie la tomó después)
      if (!intento) return { ok: true };
      const v = await rpc('cardiolink_usuario_alta_intento_vigente_v1', { p_actor: actor, p_solicitud: b.solicitud_id, p_intento: intento });
      if (v.error) return { ok: false, f: falla(mapearErrorSql(v.error)) };
      if (v.data && v.data.estado === 'confirmada') return { ok: false, f: yaConfirmada(res.email) };   // otra ejecución ya completó el alta
      if (!v.data || v.data.vigente !== true) return { ok: false, f: falla('ALTA_EN_CURSO', { solicitud_id: b.solicitud_id, reintentar_en_s: Math.ceil(ventanaMs / 1000) }) };
      return { ok: true };
    };
    const tiempo = () => falla('AUTH_TIEMPO_AGOTADO', { parcial: true, solicitud_id: b.solicitud_id, reintentar_en_s: Math.ceil(ventanaMs / 1000) });
    const r = await reservar();
    if (r.error) return falla(mapearErrorSql(r.error));
    const res = r.data || {};
    let intento = null;                                                         // identificador de la concesión de ESTA ejecución (sólo con usarLease)
    const esReplay = res.repetida === true;                                     // la reserva ya existía: esta ejecución NO es la creadora
    const creadaReserva = new Date(res.vence_en).getTime() - RESERVA_MINUTOS * 60000;
    if (esReplay && res.estado === 'confirmada') return yaConfirmada(res.email);
    if (esReplay && res.estado === 'reservada') {
      // Solicitud repetida mientras la original (o un intento anterior) puede seguir en curso: respuesta controlada, sin tocar Auth ni la reserva.
      if (cfg.usarLease) {                                                      // control mínimo adicional (SQL propuesto): concesión atómica del intento
        const l = await rpc('cardiolink_usuario_alta_intentar_v1', { p_actor: actor, p_solicitud: b.solicitud_id, p_ventana_seg: Math.round(ventanaMs / 1000) });
        if (l.error) {
          if (mapearErrorSql(l.error) === 'ESTADO') {                           // otra ejecución terminó entre la lectura y la concesión: se relee el estado real
            const r3 = await reservar(); if (r3.data && r3.data.estado === 'confirmada') return yaConfirmada(res.email);
          }
          return falla(mapearErrorSql(l.error));
        }
        if (!l.data || l.data.puede !== true || !l.data.intento_id) return falla('ALTA_EN_CURSO', { solicitud_id: b.solicitud_id, reintentar_en_s: Math.max(1, Math.ceil(Number(l.data && l.data.espera_s) || 1)) });
        intento = l.data.intento_id;
      } else {
        const edad = ahoraMs() - creadaReserva;
        if (Number.isFinite(edad) && edad < ventanaMs) return falla('ALTA_EN_CURSO', { solicitud_id: b.solicitud_id, reintentar_en_s: Math.max(1, Math.ceil((ventanaMs - edad) / 1000)) });
      }
    }
    vigilar(ctx);
    const password = generarPassword(deps.azar);
    let usuario = null, creadaAhora = false;
    const c = await A.crearUsuario({ email: res.email, password, email_confirm: true, app_metadata: { cardiolink_solicitud: b.solicitud_id } });
    if (c.error && c.error.code === 'TIMEOUT') return tiempo();                // Auth puede crear la cuenta DESPUÉS: no se cancela la reserva ni se devuelve ninguna contraseña
    if (!c.error && c.user) { usuario = c.user; creadaAhora = true; }
    else if (c.error && c.error.code === 'email_exists') {
      // La cuenta ya existe: reintento tras un fallo parcial (misma solicitud) o cuenta ajena. SÓLO se continúa si fue creada por ESTA solicitud, nunca usada y nadie la confirmó.
      vigilar(ctx);
      const u = await A.buscarPorEmail(res.email);
      if (u && u.timeout) return tiempo();
      if (!u || !u.id) return falla('AUTH_NO_DISPONIBLE', { parcial: true, solicitud_id: b.solicitud_id, reintentable: true });
      if (!u.app_metadata || u.app_metadata.cardiolink_solicitud !== b.solicitud_id) {   // cuenta ajena: no se toca ni se elimina
        await rpc('cardiolink_usuario_alta_cancelar_v1', { p_actor: actor, p_solicitud: b.solicitud_id });
        return falla('CUENTA_AUTH_EXISTE');
      }
      if (u.last_sign_in_at || (u.created_at && new Date(u.created_at).getTime() < creadaReserva - 5000)) {   // estado REAL de Auth: ya se usó o es anterior a la reserva
        await rpc('cardiolink_usuario_alta_cancelar_v1', { p_actor: actor, p_solicitud: b.solicitud_id });
        return falla('CUENTA_PREEXISTENTE');
      }
      if (await deps.leerCredencial(u.id)) return yaConfirmada(res.email);       // otra operación ya emitió la credencial vigente: no se pisa
      vigilar(ctx);
      const r2 = await reservar();                                              // relectura inmediata del estado de la reserva antes de tocar la contraseña
      if (r2.error) return falla(mapearErrorSql(r2.error));
      if (r2.data && r2.data.estado === 'confirmada') return yaConfirmada(res.email);
      if (!r2.data || r2.data.estado !== 'reservada') return falla('ESTADO');
      const g1 = await sigueConcedido(); if (!g1.ok) return g1.f;               // si perdió la concesión, NO toca Auth
      const a = await A.actualizarUsuario(u.id, { password });                  // la contraseña original se perdió: se emite una nueva (cuenta sin uso, validado de nuevo por SQL)
      if (a.error && a.error.code === 'TIMEOUT') return tiempo();               // Auth puede aplicarla DESPUÉS: no se devuelve contraseña y no se permite otro intento antes de la ventana
      if (a.error) return falla('AUTH_NO_DISPONIBLE', { parcial: true, solicitud_id: b.solicitud_id });
      usuario = u;
    } else {
      // Sólo la ejecución que CREÓ la reserva la cancela. Una repetida que falla la deja intacta (puede haber una original en curso) y se recupera después con la misma solicitud.
      if (!esReplay) await rpc('cardiolink_usuario_alta_cancelar_v1', { p_actor: actor, p_solicitud: b.solicitud_id });
      log({ paso: 'crear_auth_fallo', codigo: c.error && c.error.code });
      return falla('AUTH_NO_DISPONIBLE', esReplay ? { solicitud_id: b.solicitud_id, reintentable: true } : {});
    }
    await eventoAuth(actor, usuario.id, 'auth_usuario_creado', true, { paso: creadaAhora ? 'creado' : 'reintento' });
    vigilar(ctx);
    if (!creadaAhora) { const g2 = await sigueConcedido(); if (!g2.ok) return g2.f; }   // la recuperación sólo confirma si conserva la concesión
    const k = await rpc('cardiolink_usuario_alta_confirmar_v1', { p_actor: actor, p_solicitud: b.solicitud_id, p_user_id: usuario.id, p_vence_horas: VIGENCIA_TEMPORAL_HORAS });
    if (k.error) {
      let compensada = false;
      if (creadaAhora) {                                                         // sólo se borra lo creado por ESTA ejecución
        const d = await A.eliminarUsuario(usuario.id);
        compensada = !d.error; await eventoAuth(actor, usuario.id, 'auth_compensacion', compensada, { paso: 'eliminar_cuenta' });
      }
      const cod = mapearErrorSql(k.error); const f = falla(cod, { parcial: true, compensada, solicitud_id: b.solicitud_id });
      return f;
    }
    // v8: el nombre se carga DESPUÉS de confirmar el alta (carga inicial, sin revisión: sólo escribe si todavía está vacío). Si falla, el alta NO se deshace: se informa para completarlo con "editar_nombre".
    let extraNombre = {};
    if (conNombre) {
      const n = await rpc('cardiolink_usuario_nombre_v1', { p_actor: actor, p_user_id: usuario.id, p_nombre: b.nombre, p_apellido: b.apellido, p_revision_esperada: null });
      if (n.error) { log({ paso: 'nombre_alta_fallo', codigo: n.error.hint || n.error.code }); extraNombre = { nombre_pendiente: true }; }
      else extraNombre = { nombre: n.data.nombre, apellido: n.data.apellido };
    }
    return exito({ user_id: usuario.id, usuario: b.usuario, email: res.email, password_temporal: password, expira_en: k.data.expira_en, estado: k.data.estado || 'pendiente_cambio_password', ...extraNombre }, 201);
  }

  async function incorporarCuenta(ctx, b) {
    const { actor } = ctx;
    const r = await rpc('cardiolink_usuario_incorporar_v1', { p_actor: actor, p_solicitud: b.solicitud_id, p_user_id: b.user_id, p_email_confirmado: b.email_confirmado, p_rol: b.rol, p_professional_id: b.professional_id ?? null, p_forzar_cambio: b.forzar_cambio === true, p_vence_horas: VIGENCIA_TEMPORAL_HORAS });
    if (r.error) return falla(mapearErrorSql(r.error));
    const res = r.data || {};
    if (!b.forzar_cambio || res.repetida) return exito({ user_id: b.user_id, estado: res.estado || 'activa', repetida: !!res.repetida, ...(res.repetida && b.forzar_cambio ? { sin_password: true } : {}) });
    const password = generarPassword(deps.azar);
    const a = await A.actualizarUsuario(b.user_id, { password });
    await eventoAuth(actor, b.user_id, 'auth_password_emitida', !a.error);
    if (a.error) return exito({ user_id: b.user_id, estado: res.estado, parcial: true, pendiente: 'password_auth', mensaje: 'La cuenta quedó pendiente y sin acceso con su contraseña anterior. Usá "restablecer contraseña".' });
    return exito({ user_id: b.user_id, estado: res.estado, password_temporal: password, expira_en: res.expira_en });
  }

  async function cambiarEstado(ctx, b) {
    const { actor } = ctx;
    if (b.restablecer === true && b.activo !== true) return falla('PARAMETRO');
    if (b.activo === false) {
      const r = await rpc('cardiolink_usuario_estado_v1', { p_actor: actor, p_user_id: b.user_id, p_activo: false, p_revision_esperada: b.revision, p_motivo: b.motivo ?? null });
      if (r.error) return falla(mapearErrorSql(r.error));
      const ban = await A.actualizarUsuario(b.user_id, { ban_duration: BAN_LARGO });
      await eventoAuth(actor, b.user_id, 'auth_bloqueo', !ban.error);
      if (ban.error) return exito({ estado: r.data.estado, revision: r.data.revision, parcial: true, pendiente: 'bloqueo_auth', mensaje: 'La cuenta ya no tiene acceso a los datos, pero falta bloquear el ingreso. Reintentá.' });
      return exito({ estado: r.data.estado, cambio: r.data.cambio, revision: r.data.revision });
    }
    // activar: primero se desbloquea en Auth y el SQL (que otorga el acceso) va ÚLTIMO
    const des = await A.actualizarUsuario(b.user_id, { ban_duration: 'none' });
    await eventoAuth(actor, b.user_id, 'auth_desbloqueo', !des.error);
    if (des.error) return falla(codAuth(des.error), { pendiente: 'desbloqueo_auth' });
    if (b.restablecer === true) {
      // Reactivar con contraseña nueva: emitir PRIMERO (la cuenta queda desactivada con credencial pendiente), luego activar (=> pendiente, nunca activa de golpe) y recién entonces la contraseña.
      const e = await rpc('cardiolink_usuario_credencial_emitir_v1', { p_actor: actor, p_user_id: b.user_id, p_revision_esperada: b.revision, p_motivo: b.motivo ?? null, p_vence_horas: VIGENCIA_TEMPORAL_HORAS });
      if (e.error) return falla(mapearErrorSql(e.error));
      const a = await rpc('cardiolink_usuario_estado_v1', { p_actor: actor, p_user_id: b.user_id, p_activo: true, p_revision_esperada: e.data.revision, p_motivo: b.motivo ?? null });
      if (a.error) return falla(mapearErrorSql(a.error), { parcial: true });
      return await emitirPasswordTemporal(ctx, b.user_id, { estado: a.data.estado, revision: a.data.revision, expira_en: e.data.expira_en });
    }
    const r = await rpc('cardiolink_usuario_estado_v1', { p_actor: actor, p_user_id: b.user_id, p_activo: true, p_revision_esperada: b.revision, p_motivo: b.motivo ?? null });
    if (r.error) return falla(mapearErrorSql(r.error));
    return exito({ estado: r.data.estado, cambio: r.data.cambio, revision: r.data.revision });
  }

  // ORDEN (cada paso sólo avanza si el anterior quedó confirmado): (1) la cuenta ya está SIN acceso y la base ya revocó las sesiones (emisión de la credencial, por el llamador);
  // (2) se actualiza la contraseña en Auth; (3) REVOCACIÓN FINAL: se vuelve a emitir la credencial, de modo que la fecha de revocación sea POSTERIOR a la actualización de Auth
  // (una sesión abierta con la contraseña ANTERIOR entre (1) y (2) deja de valer aunque la base la haya visto nacer después de la primera revocación); (4) recién ahora se entrega la temporal.
  // Si (2) o (3) fallan no se entrega nada: la cuenta sigue sin acceso (la activación sólo ocurre cuando la persona confirma con la temporal, que nadie conoce) y el administrador vuelve a restablecer.
  async function emitirPasswordTemporal(ctx, userId, extra) {
    const password = generarPassword(deps.azar);
    const a = await A.actualizarUsuario(userId, { password });          // en Auth, una actualización administrativa de contraseña cierra TODAS las sesiones del usuario (a confirmar en STAGING)
    await eventoAuth(ctx.actor, userId, 'auth_password_emitida', !a.error);
    if (a.error) return falla(a.error.code === 'TIMEOUT' ? 'AUTH_TIEMPO_AGOTADO' : 'AUTH_PASSWORD_NO_APLICADA', { parcial: true, revision: extra.revision });
    if (cfg.revocacionFinal !== false) {
      const f = await rpc('cardiolink_usuario_credencial_emitir_v1', { p_actor: ctx.actor, p_user_id: userId, p_revision_esperada: extra.revision, p_motivo: 'revocación final tras actualizar la contraseña', p_vence_horas: VIGENCIA_TEMPORAL_HORAS });
      if (f.error || !f.data || f.data.ok !== true) {
        log({ paso: 'revocacion_final_fallo', codigo: f.error && (f.error.hint || f.error.code) });
        return falla('REVOCACION_FINAL_NO_CONFIRMADA', { parcial: true });
      }
      return exito({ user_id: userId, password_temporal: password, estado: f.data.estado, expira_en: f.data.expira_en, revision: f.data.revision });
    }
    return exito({ user_id: userId, password_temporal: password, estado: extra.estado, expira_en: extra.expira_en, revision: extra.revision });
  }

  async function restablecerPassword(ctx, b) {
    const e = await rpc('cardiolink_usuario_credencial_emitir_v1', { p_actor: ctx.actor, p_user_id: b.user_id, p_revision_esperada: b.revision, p_motivo: b.motivo ?? null, p_vence_horas: VIGENCIA_TEMPORAL_HORAS });
    if (e.error) return falla(mapearErrorSql(e.error));
    return emitirPasswordTemporal(ctx, b.user_id, { estado: e.data.estado, revision: e.data.revision, expira_en: e.data.expira_en });
  }

  async function editarNombre(ctx, b) {
    if (!nombreOk(b.nombre) || !nombreOk(b.apellido)) return falla('NOMBRE_INVALIDO');
    const r = await rpc('cardiolink_usuario_nombre_v1', { p_actor: ctx.actor, p_user_id: b.user_id, p_nombre: b.nombre, p_apellido: b.apellido, p_revision_esperada: b.revision });
    if (r.error) return falla(mapearErrorSql(r.error));
    return exito({ cambio: r.data.cambio, revision: r.data.revision, nombre: r.data.nombre, apellido: r.data.apellido });
  }

  async function cancelarAlta(ctx, b) {
    const r = await rpc('cardiolink_usuario_alta_cancelar_v1', { p_actor: ctx.actor, p_solicitud: b.solicitud_id });
    if (r.error) return falla(mapearErrorSql(r.error));
    return exito({ estado: r.data.estado, cambio: r.data.cambio });
  }

  // ------ acciones del propio usuario ------
  // Cambia la contraseña con el modo configurado y devuelve { ok, sessionId } o { error }.
  //  - 'usuario': PUT /user con el JWT de la persona. Auth rechaza "same_password" y cierra las OTRAS sesiones conservando la actual (a confirmar en STAGING).
  //  - 'admin':   sondeo (la nueva NO debe entrar con la contraseña vigente) + actualización administrativa (cierra TODAS las sesiones) + ingreso nuevo del servidor.
  async function aplicarPassword(ctx, nueva, { soloEvidencia = null, tras = null } = {}) {
    if (cfg.modoPassword === 'usuario') {
      const u = await A.putUsuario(ctx.jwt, nueva);
      if (u.error) {
        if (u.error.code === 'same_password') {
          // Reintento tras un fallo parcial: si ya hay evidencia de que ESTA emisión recibió una contraseña nueva, no es la temporal.
          if (soloEvidencia && await soloEvidencia()) return { ok: true, sessionId: ctx.claims.session_id, repetido: true };
          return { error: 'PASSWORD_IGUAL_TEMPORAL' };
        }
        if (u.error.code === 'weak_password') return { error: 'PASSWORD_DEBIL' };
        if (u.error.code === 'reauthentication_needed') return { error: 'REAUTENTICACION' };
        if (u.error.code === 'session_not_found' || u.error.status === 401 || u.error.status === 403) return { error: 'SESION_INVALIDA' };
        log({ paso: 'put_user_fallo', codigo: u.error.code }); return { error: codAuth(u.error) };
      }
      if (tras) await tras();                                              // se registra APENAS la contraseña quedó aplicada (sirve de evidencia ante un reintento)
      return { ok: true, sessionId: ctx.claims.session_id };
    }
    // modo admin
    const sonda = await A.iniciarSesion(ctx.email, nueva);
    if (sonda.ok) {
      await A.cerrarSesion(sonda.accessToken, 'local');
      if (!(soloEvidencia && await soloEvidencia())) return { error: 'PASSWORD_IGUAL_TEMPORAL' };
    } else if (sonda.error && sonda.error.code !== 'invalid_credentials') { log({ paso: 'sonda_fallo', codigo: sonda.error.code }); return { error: codAuth(sonda.error) }; }
    const a = await A.actualizarUsuario(ctx.actor, { password: nueva });
    if (a.error) return { error: a.error.code === 'weak_password' ? 'PASSWORD_DEBIL' : codAuth(a.error) };
    if (tras) await tras();
    const s = await A.iniciarSesion(ctx.email, nueva);
    if (!s.ok) return { error: codAuth(s.error), parcial: true };
    const claims = leerClaims(s.accessToken) || {};
    return { ok: true, sessionId: claims.session_id, accessToken: s.accessToken, requiereReingreso: true };
  }

  async function cambiarPasswordObligatorio(ctx, b) {
    const cred = await deps.leerCredencial(ctx.actor);
    if (!cred || !cred.debe_cambiar) return falla('SIN_CAMBIO_PENDIENTE');
    if (new Date(cred.expira_en).getTime() < ahoraMs()) return falla('CREDENCIAL_VENCIDA');
    const iat = Number(ctx.claims.iat || 0);
    if (!iat || iat * 1000 < new Date(cred.emitida_en).getTime() - 1000) return falla('SESION_ANTERIOR');   // el token es anterior al restablecimiento (tolerancia de 1 s por el redondeo de iat)
    const inval = validarPasswordNueva(b.password_nueva, { email: ctx.email });
    if (inval) return falla(inval);
    const evidencia = () => deps.hayEventoPasswordCambiada(ctx.actor, cred.emitida_en);
    const ap = await aplicarPassword(ctx, b.password_nueva, { soloEvidencia: evidencia, tras: () => eventoAuth(ctx.actor, ctx.actor, 'auth_password_cambiada', true) });
    if (ap.error) return falla(ap.error, ap.parcial ? { parcial: true, password_cambiada: true } : {});
    let sid = ap.sessionId;
    let k = await rpc('cardiolink_usuario_credencial_confirmar_v1', { p_user_id: ctx.actor, p_emision: cred.emision_id, p_session_id: sid });
    if (k.error && k.error.hint === 'SESIONES_ANTERIORES') {                    // Auth no cerró las otras sesiones: se cierran con la API oficial y se reintenta UNA vez
      const tok = ap.accessToken || ctx.jwt;
      const o = await A.cerrarSesion(tok, 'others');
      if (o && o.error) return falla('SESIONES_NO_REVOCADAS', { parcial: true });
      k = await rpc('cardiolink_usuario_credencial_confirmar_v1', { p_user_id: ctx.actor, p_emision: cred.emision_id, p_session_id: sid });
    }
    if (ap.accessToken) await A.cerrarSesion(ap.accessToken, 'local');   // la sesión técnica del servidor no queda abierta
    if (k.error) return falla(mapearErrorSql(k.error), { parcial: true, password_cambiada: true });
    return exito({ estado: k.data.estado, cambio: k.data.cambio, requiere_reingreso: !!ap.requiereReingreso });
  }

  async function cambiarPasswordPropia(ctx, b) {
    const m = await deps.miCredencial(ctx.jwt);                                 // RPC atada al JWT: cardiolink_mi_credencial_v1()
    const estado = m && m.estado;
    if (estado === 'pendiente_cambio_password' || estado === 'password_temporal_vencida') return falla(estado === 'password_temporal_vencida' ? 'CREDENCIAL_VENCIDA' : 'USAR_CAMBIO_OBLIGATORIO');
    if (estado !== 'activa' && estado !== 'protegida') return falla('ACCESO_DENEGADO');   // desactivada o sin rol
    if (b.password_actual === b.password_nueva) return falla('PASSWORD_IGUAL_TEMPORAL');
    const inval = validarPasswordNueva(b.password_nueva, { email: ctx.email });
    if (inval) return falla(inval);
    const prueba = await A.iniciarSesion(ctx.email, b.password_actual);   // reautenticación: prueba que quien pide el cambio conoce la contraseña vigente
    if (!prueba.ok) return falla(prueba.error && prueba.error.code === 'invalid_credentials' ? 'PASSWORD_ACTUAL_INCORRECTA' : codAuth(prueba.error));
    await A.cerrarSesion(prueba.accessToken, 'local');
    const ap = await aplicarPassword(ctx, b.password_nueva, { tras: () => eventoAuth(ctx.actor, ctx.actor, 'auth_password_cambiada', true) });
    if (ap.error) return falla(ap.error, ap.parcial ? { parcial: true, password_cambiada: true } : {});
    if (ap.accessToken) await A.cerrarSesion(ap.accessToken, 'local');
    return exito({ cambio: true, requiere_reingreso: !!ap.requiereReingreso });
  }

  const HANDLERS = { crear_usuario: crearUsuario, incorporar_cuenta: incorporarCuenta, cambiar_estado: cambiarEstado, restablecer_password: restablecerPassword, cancelar_alta: cancelarAlta, editar_nombre: editarNombre,
                     cambiar_password_obligatorio: cambiarPasswordObligatorio, cambiar_password_propia: cambiarPasswordPropia };

  // ------ entrada ------
  return async function manejar(req) {
    const origen = req.headers.get('origin');
    const fin = (st, cuerpo) => responder(st, cuerpo, origen, cfg);
    const err = (codigo, extra) => { const f = falla(codigo, extra); return fin(f.http, f.body); };
    try {
      if (req.method === 'OPTIONS') return origen && origenPermitido(origen, cfg) ? new Response(null, { status: 204, headers: { ...BASE_HEADERS, ...cors(origen, cfg) } }) : err('ORIGEN_NO_PERMITIDO');
      if (req.method !== 'POST') return err('METODO_NO_PERMITIDO');
      if (origen && !origenPermitido(origen, cfg)) return err('ORIGEN_NO_PERMITIDO');
      const ip = (req.headers.get('x-forwarded-for') || '').split(',')[0].trim() || 'sin-ip';
      if (!limitador.permitir('ip:' + ip, 120, 60000)) return err('DEMASIADOS_INTENTOS');
      const auth = req.headers.get('authorization') || '';
      const m = /^Bearer ([A-Za-z0-9._-]{20,4096})$/.exec(auth);
      if (!m) return err('SIN_SESION');
      const jwt = m[1];
      if (!/^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*$/.test(jwt)) return err('SESION_INVALIDA');
      if (!/application\/json/i.test(req.headers.get('content-type') || '')) return err('CUERPO_INVALIDO');
      const largo = Number(req.headers.get('content-length') || 0);
      if (largo > cfg.maxBytes) return err('CUERPO_DEMASIADO_GRANDE');
      const texto = await req.text();
      if (new TextEncoder().encode(texto).length > cfg.maxBytes) return err('CUERPO_DEMASIADO_GRANDE');
      let cuerpo; try { cuerpo = JSON.parse(texto); } catch (_e) { return err('CUERPO_INVALIDO'); }
      if (!cuerpo || typeof cuerpo !== 'object' || Array.isArray(cuerpo) || typeof cuerpo.accion !== 'string' || !Object.prototype.hasOwnProperty.call(ACCIONES, cuerpo.accion)) return err('CUERPO_INVALIDO');
      const def = ACCIONES[cuerpo.accion];
      const v = validarCuerpo(cuerpo.accion, cuerpo); if (!v.ok) return err('CUERPO_INVALIDO');
      // 1) identidad: la valida el servidor de Auth (incluye sesión vigente y cuenta no bloqueada); el actor es SIEMPRE user.id
      const u = await deps.authUser(jwt);
      if (!u || !u.id || !esUuid(u.id)) return err('SESION_INVALIDA');
      const claims = leerClaims(jwt) || {};
      if (claims.sub && claims.sub !== u.id) return err('SESION_INVALIDA');
      if (!limitador.permitir('actor:' + cuerpo.accion + ':' + u.id, def.limite[0], def.limite[1])) return err('DEMASIADOS_INTENTOS');
      // 2) autorización: acciones administrativas exigen owner/admin activo (además, cada función SQL revalida p_actor)
      if (def.admin && (await deps.esAdmin(jwt)) !== true) { log({ accion: cuerpo.accion, codigo: 'ACCESO_DENEGADO' }); return err('ACCESO_DENEGADO'); }
      const ctx = { actor: u.id, email: u.email || '', jwt, claims, ambito: resolverAmbito(u.id), hasta: ahoraMs() + cfg.presupuestoMs };
      const r = await HANDLERS[cuerpo.accion](ctx, cuerpo);
      log({ accion: cuerpo.accion, http: r.http, codigo: r.body.codigo || 'OK', ambito: ctx.ambito.id });
      return fin(r.http, r.body);
    } catch (e) {
      if (e instanceof TiempoAgotado) { log({ paso: 'presupuesto_agotado' }); return err('TIEMPO_AGOTADO'); }
      log({ paso: 'excepcion', nombre: e && e.name });
      return err('ERROR_INTERNO');
    }
  };
}

// Deja pasar sólo claves de log conocidas y de tipo simple: nada de contraseñas, tokens ni mensajes libres.
const CLAVES_LOG = new Set(['accion', 'http', 'codigo', 'paso', 'nombre', 'ambito']);
function sanear(e) { const o = {}; for (const k of Object.keys(e || {})) if (CLAVES_LOG.has(k) && (typeof e[k] === 'string' || typeof e[k] === 'number' || e[k] == null)) o[k] = typeof e[k] === 'string' ? e[k].slice(0, 80) : e[k]; return o; }
