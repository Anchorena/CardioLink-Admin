// Entorno de pruebas de admin-users (Bloque 2): PostgreSQL real (PGlite) con el SQL del Bloque 1 aplicado + un Auth SIMULADO en memoria.
// Auth simulado = comportamiento documentado en el código fuente de Supabase Auth (ver pending_review_usuarios_v1_EDGE_OPERACIONES.md §Supuestos):
//   - actualización administrativa de contraseña: cierra TODAS las sesiones;  - PUT /user de la persona: "same_password" y cierra las OTRAS sesiones;
//   - getUser(jwt): falla si la sesión del claim session_id ya no existe o la cuenta está bloqueada;  - signOut: local / others / global.
// Cada comportamiento se puede cambiar (ent.comp) para probar que la lógica NO depende de un supuesto no confirmado.
// Sin red, sin Supabase, sin cuentas reales. Todo vive en la memoria de la página.
import * as coreEstatico from '../../supabase/functions/admin-users/core.mjs';

const b64u = (o) => btoa(JSON.stringify(o)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const lit = (v) => v === null || v === undefined ? 'NULL' : typeof v === 'object' ? "'" + JSON.stringify(v).replace(/'/g, "''") + "'::jsonb" : typeof v === 'number' ? String(v) : typeof v === 'boolean' ? (v ? 'true' : 'false') : "'" + String(v).replace(/'/g, "''") + "'";

export async function crearEntorno({ PGlite, texto, P, config = {}, core = coreEstatico, lease = false, sesiones = false, nombres = false }) {
  const { crearManejador, crearLimitador } = core;
  const db = new PGlite();
  await db.exec(await texto('stubs.sql'));
  await db.exec(await texto(P + 'seguridad_clinica_v1_p1_asociaciones.sql'));
  await db.exec(await texto('stubs_post_p1.sql'));
  await db.exec(await texto(P + 'usuarios_v1.sql'));
  if (nombres) await db.exec(await texto(P + 'usuarios_v1_incr_nombres.sql'));   // incremental de nombres de secretarias (admin-users v8); sin él, v8 debe seguir funcionando para todo lo anterior
  if (sesiones) await db.exec(await texto(P + 'usuarios_v1_sesiones_PROPUESTA.sql'));   // componente base de seguridad de sesiones (revocaciones + token_vigente_v1): sólo para las pruebas de la revocación final
  // la concesión atómica del intento (usuario_alta_intentar/intento_vigente) ya forma parte del SQL maestro; `lease` sólo decide si admin-users la usa (usarLease)
  await db.exec(`create function public.cardiolink_es_admin_u_owner() returns boolean language sql stable security definer set search_path = pg_catalog, public
    as $f$ select exists (select 1 from public.cardiolink_user_roles r where r.user_id = auth.uid() and r.active is true and r.base_role in ('owner', 'admin')) $f$;
    grant execute on function public.cardiolink_es_admin_u_owner() to authenticated;`);

  // profesionales sintéticos adicionales en el catálogo (sólo en esta base en memoria)
  await db.exec(`update public.cardiolink_atenciones set payload = jsonb_set(payload, '{config,profesionales}', (payload #> '{config,profesionales}') || (select jsonb_agg(jsonb_build_object('id', 'qa2_prof' || g, 'nombre', 'QA Dos ' || g, 'activo', true)) from generate_series(1, 10) g)) where id = '__cardiolink_config_v1'`);
  const ent = {
    db, comp: { adminPasswordCierraSesiones: true, userPutCierraOtras: true, banCierraSesiones: false, minPassword: 8 },
    users: new Map(), sessions: new Map(), fallas: new Map(), saltos: new Map(), demoras: new Map(), hooksN: new Map(), reloj: { offset: 0 }, hooks: new Map(), logs: [], respuestas: [], secretos: new Set(), config
  };
  const raw = async (sql) => { await db.exec('reset role;'); return db.query(sql).then((r) => r.rows); };
  ent.q = raw;
  const ejecutar = async (sql) => { await db.exec('reset role;'); await db.exec(sql); };

  // ---- Auth simulado ----
  const ahoraS = () => Math.floor(Date.now() / 1000);
  ent.jwt = (uid, { sid, iat, exp } = {}) => {
    const u = ent.users.get(uid); const i = iat ?? ahoraS();
    const t = b64u({ alg: 'HS256', typ: 'JWT' }) + '.' + b64u({ sub: uid, email: u ? u.email : '', role: 'authenticated', session_id: sid || null, iat: i, exp: exp ?? i + 3600 }) + '.firmaSimulada';
    ent.secretos.add(t); return t;
  };
  const claimsDe = (jwt) => { try { return JSON.parse(atob(jwt.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))); } catch (_e) { return null; } };
  async function crearSesionAuth(uid) {
    const id = crypto.randomUUID(); const t = new Date().toISOString();
    ent.sessions.set(id, { id, user_id: uid, created_at: t });
    await ejecutar(`insert into auth.sessions (id, user_id, created_at, updated_at) values ('${id}', '${uid}', now(), now())`);
    return id;
  }
  async function borrarSesiones(pred) {
    for (const s of [...ent.sessions.values()]) if (pred(s)) { ent.sessions.delete(s.id); await ejecutar(`delete from auth.sessions where id = '${s.id}'`); }
  }
  const validar = (jwt) => {
    const c = claimsDe(jwt); if (!c || !c.sub) return null; const u = ent.users.get(c.sub); if (!u || c.exp * 1000 < Date.now()) return null;
    if (c.session_id && !ent.sessions.has(c.session_id)) return { error: { code: 'session_not_found', status: 403 } };
    if (u.banned) return { error: { code: 'user_banned', status: 403 } };
    return { user: u, claims: c };
  };
  ent.cuentaAuth = async (email, password, { appMeta = {}, creada = null, ultimo = null } = {}) => {
    const id = crypto.randomUUID(); ent.users.set(id, { id, email, password, app_metadata: appMeta, banned: false });
    ent.secretos.add(password);
    await ejecutar(`insert into auth.users (id, email, created_at, last_sign_in_at, raw_app_meta_data) values ('${id}', ${lit(email)}, ${creada ? lit(creada) : 'now()'}, ${ultimo ? lit(ultimo) : 'NULL'}, ${lit(JSON.stringify(appMeta))}::jsonb)`);
    return id;
  };
  // Cuenta con rol ya activa (fixture, como SQL manual): owner/admin/médico/secretaria
  ent.cuentaConRol = async (usuario, rol, { activa = true, prof = null, password = 'Clave-Inicial-77' } = {}) => {
    const email = usuario + '@cardiolink.local'; const id = await ent.cuentaAuth(email, password);
    await ejecutar(`insert into public.cardiolink_user_roles (user_id, cardiolink_user_key, base_role, active, professional_id) values ('${id}', ${lit(email)}, ${lit(rol)}, ${activa}, ${lit(prof)})`);
    return { id, email, password };
  };
  ent.login = async (email, password) => {
    const u = [...ent.users.values()].find((x) => x.email.toLowerCase() === email.toLowerCase());
    if (!u || u.password !== password) return { ok: false, error: { code: 'invalid_credentials', status: 400 } };
    if (u.banned) return { ok: false, error: { code: 'user_banned', status: 400 } };
    const sid = await crearSesionAuth(u.id); await ejecutar(`update auth.users set last_sign_in_at = now() where id = '${u.id}'`);
    return { ok: true, accessToken: ent.jwt(u.id, { sid }), sessionId: sid, userId: u.id };
  };

  // ---- inyección de fallas y puntos de intercalación ----
  const pre = async (nombre) => {
    const h = ent.hooks.get(nombre); if (h) { ent.hooks.delete(nombre); await h(); }
    const hn = ent.hooksN.get(nombre); if (hn) { hn.n--; if (hn.n === 0) { ent.hooksN.delete(nombre); await hn.fn(); } }   // se ejecuta en la N-ésima llamada
    const sk = ent.saltos.get(nombre) || 0; if (sk > 0) { ent.saltos.set(nombre, sk - 1); return false; }
    const n = ent.fallas.get(nombre) || 0; if (n > 0) { ent.fallas.set(nombre, n - 1); return true; } return false;
  };
  const ERR = { code: 'inyectado', status: 500 };
  const demora = async (n) => { const d = ent.demoras.get(n); if (!d) return true; if (!d.siempre) ent.demoras.delete(n); await new Promise((r) => setTimeout(r, d.ms)); return d.efecto !== 'ninguno'; };

  // ---- dependencias del manejador ----
  const claimsSql = (uid) => `select set_config('request.jwt.claims', ${lit(JSON.stringify({ sub: uid, role: 'authenticated' }))}, false)`;
  const claimsSqlSid = (uid, sid) => `select set_config('request.jwt.claims', ${lit(JSON.stringify({ sub: uid, role: 'authenticated', session_id: sid }))}, false)`;
  async function comoRol(rol, uid, expr) {
    await db.exec('reset role;'); await db.query(claimsSql(uid || '00000000-0000-0000-0000-000000000000'));
    await db.exec(`set role ${rol};`);
    try { return (await db.query(expr)).rows; } finally { await db.exec('reset role;'); await db.query("select set_config('request.jwt.claims', '', false)"); }
  }
  ent.ctxRol = async (uid) => (await comoRol('authenticated', uid, 'select public.cardiolink_ctx_rol_v1() as r'))[0].r;
  ent.comoRol = comoRol;
  // ¿el token de (cuenta, sesión) es vigente según la base? (rol authenticated; claims con session_id; requiere sesiones=true)
  ent.tokenVigente = async (uid, sid) => {
    await db.exec('reset role;'); await db.query(claimsSqlSid(uid, sid)); await db.exec('set role authenticated;');
    try { return (await db.query('select public.cardiolink_usuarios_token_vigente_v1() as r')).rows[0].r; } finally { await db.exec('reset role;'); await db.query("select set_config('request.jwt.claims', '', false)"); }
  };
  const deps = {
    limitador: crearLimitador(), ahora: () => Date.now() + ent.reloj.offset,
    azar: (n) => crypto.getRandomValues(new Uint8Array(n)),
    log: (e) => { ent.logs.push(e); },
    async authUser(jwt) { if (await pre('authUser')) return null; const v = validar(jwt); return v && v.user ? { id: v.user.id, email: v.user.email } : null; },
    async esAdmin(jwt) { const v = validar(jwt); if (!v || !v.user) return false; if (ent.forzarAdmin) return true; return (await comoRol('authenticated', v.user.id, 'select public.cardiolink_es_admin_u_owner() as r'))[0].r === true; },
    async miCredencial(jwt) { const v = validar(jwt); if (!v || !v.user) return null; return (await comoRol('authenticated', v.user.id, 'select public.cardiolink_mi_credencial_v1() as r'))[0].r; },
    async rpc(nombre, args) {
      if (await pre('rpc:' + nombre)) return { data: null, error: { code: 'XX000', hint: null } };
      const lista = Object.entries(args).map(([k, v]) => `${k} => ${lit(v)}`).join(', ');
      await db.exec('reset role; set role service_role;');
      try { const r = await db.query(`select to_jsonb(public.${nombre}(${lista})) as r`); return { data: r.rows[0].r, error: null }; }
      catch (e) { return { data: null, error: { code: e.code || 'XX000', hint: e.hint || null } }; }
      finally { await db.exec('reset role;'); await db.query("select set_config('request.jwt.claims', '', false)"); }
    },
    async leerCredencial(uid) { await db.exec('reset role; set role service_role;'); try { return (await db.query(`select debe_cambiar, activar_al_confirmar, expira_en, emitida_en, emision_id from public.cardiolink_usuarios_credenciales_v1 where user_id = '${uid}'`)).rows[0] || null; } finally { await db.exec('reset role;'); } },
    async hayEventoPasswordCambiada(uid, desde) { await db.exec('reset role; set role service_role;'); try { return (await db.query(`select count(*)::int c from public.cardiolink_usuarios_eventos_v1 where user_id = '${uid}' and accion = 'auth_password_cambiada' and registrado_en >= ${lit(new Date(desde).toISOString())}`)).rows[0].c > 0; } finally { await db.exec('reset role;'); } },
    admin: {
      async crearUsuario(a) {
        if (await pre('admin.crearUsuario')) return { user: null, error: ERR };
        if (!(await demora('admin.crearUsuario'))) return { user: null, error: ERR };
        if ([...ent.users.values()].some((x) => x.email.toLowerCase() === a.email.toLowerCase())) return { user: null, error: { code: 'email_exists', status: 422 } };
        ent.secretos.add(a.password); const id = await ent.cuentaAuth(a.email, a.password, { appMeta: a.app_metadata || {} }); return { user: { id }, error: null };
      },
      async buscarPorEmail(email) {
        await demora('admin.buscarPorEmail'); const u = [...ent.users.values()].find((x) => x.email.toLowerCase() === email.toLowerCase()); if (!u) return null;
        const f = (await raw(`select created_at, last_sign_in_at from auth.users where id = '${u.id}'`))[0] || {}; return { id: u.id, app_metadata: u.app_metadata, created_at: f.created_at ? new Date(f.created_at).toISOString() : null, last_sign_in_at: f.last_sign_in_at ? new Date(f.last_sign_in_at).toISOString() : null };
      },
      async actualizarUsuario(id, attrs) {
        if (await pre('admin.actualizarUsuario')) return { error: ERR };
        if (!(await demora('admin.actualizarUsuario'))) return { error: ERR };
        const u = ent.users.get(id); if (!u) return { error: { code: 'user_not_found', status: 404 } };
        if ('password' in attrs) {
          if (attrs.password.length < ent.comp.minPassword) return { error: { code: 'weak_password', status: 422 } };
          ent.secretos.add(attrs.password); u.password = attrs.password;
          if (ent.comp.adminPasswordCierraSesiones) await borrarSesiones((s) => s.user_id === id);
        }
        if ('ban_duration' in attrs) {
          if (await pre('admin.ban')) return { error: ERR };
          u.banned = attrs.ban_duration !== 'none';
          await ejecutar(`update auth.users set banned_until = ${u.banned ? "'infinity'::timestamptz" : 'NULL'} where id = '${id}'`);
          if (u.banned && ent.comp.banCierraSesiones) await borrarSesiones((s) => s.user_id === id);
        }
        return { error: null };
      },
      async eliminarUsuario(id) { if (await pre('admin.eliminarUsuario')) return { error: ERR }; ent.users.delete(id); await borrarSesiones((s) => s.user_id === id); await ejecutar(`delete from auth.users where id = '${id}'`); return { error: null }; },
      async cerrarSesion(jwt, scope) {
        if (await pre('admin.cerrarSesion')) return { error: ERR };
        const v = validar(jwt); if (!v || !v.user) return { error: { code: 'session_not_found', status: 403 } };
        const sid = v.claims.session_id;
        if (scope === 'local') await borrarSesiones((s) => s.id === sid);
        else if (scope === 'others') await borrarSesiones((s) => s.user_id === v.user.id && s.id !== sid);
        else await borrarSesiones((s) => s.user_id === v.user.id);
        return { error: null };
      }
    },
    cliente: {
      async iniciarSesion(email, password) { if (await pre('cliente.iniciarSesion')) return { ok: false, error: ERR }; const r = await ent.login(email, password); return r.ok ? { ok: true, accessToken: r.accessToken } : { ok: false, error: r.error }; },
      async actualizarPasswordComoUsuario(jwt, nueva) {
        if (await pre('cliente.putUser')) return { error: ERR };
        const v = validar(jwt); if (!v || !v.user) return { error: { code: 'session_not_found', status: 403 } };
        if (ent.comp.userPutExigeReauth) return { error: { code: 'reauthentication_needed', status: 400 } };
        if (v.user.password === nueva) return { error: { code: 'same_password', status: 422 } };
        if (nueva.length < ent.comp.minPassword) return { error: { code: 'weak_password', status: 422 } };
        ent.secretos.add(nueva); v.user.password = nueva;
        if (ent.comp.userPutCierraOtras) await borrarSesiones((s) => s.user_id === v.user.id && s.id !== v.claims.session_id);
        return { error: null };
      }
    }
  };
  ent.deps = deps;
  ent.crearManejador = (cfg = {}) => { ent.manejar = crearManejador(deps, { origenesPermitidos: ['https://app.cardiolink.test'], ...config, ...cfg }); return ent.manejar; };
  ent.crearManejador();
  ent.reiniciarLimitador = () => { deps.limitador = crearLimitador(); ent.crearManejador(); };

  // ---- llamada HTTP simulada ----
  ent.llamar = async (jwt, cuerpo, { origen = 'https://app.cardiolink.test', metodo = 'POST', headers = {}, cuerpoCrudo = null, ip = null } = {}) => {
    const h = { 'content-type': 'application/json', ...headers }; if (jwt) h.authorization = 'Bearer ' + jwt; if (origen) h.origin = origen; if (ip) h['x-forwarded-for'] = ip;
    const init = { method: metodo, headers: h }; if (metodo !== 'GET' && metodo !== 'OPTIONS') init.body = cuerpoCrudo ?? JSON.stringify(cuerpo);
    // objeto con la forma mínima de Request: los navegadores no permiten fijar el encabezado Origin en un Request (Deno sí lo recibe)
    const resp = await ent.manejar({ method: metodo, headers: new Headers(h), text: async () => (init.body ?? '') }); const texto = await resp.text();
    let body = null; try { body = texto ? JSON.parse(texto) : null; } catch (_e) { /* no JSON */ }
    ent.respuestas.push({ accion: cuerpo && cuerpo.accion, status: resp.status, texto });
    return { status: resp.status, body, texto, headers: resp.headers };
  };
  ent.eventos = async (uid, accion) => raw(`select * from public.cardiolink_usuarios_eventos_v1 where ${uid ? `user_id = '${uid}'` : 'true'} ${accion ? `and accion = ${lit(accion)}` : ''} order by id`);
  ent.rol = async (uid) => (await raw(`select base_role, active, revision, professional_id from public.cardiolink_user_roles where user_id = '${uid}'`))[0] || null;
  ent.cred = async (uid) => (await raw(`select * from public.cardiolink_usuarios_credenciales_v1 where user_id = '${uid}'`))[0] || null;
  ent.contar = async () => (await raw(`select (select count(*) from public.cardiolink_usuarios_eventos_v1)::int e, (select count(*) from public.cardiolink_usuarios_altas_v1)::int a, (select count(*) from public.cardiolink_usuarios_credenciales_v1)::int c, (select count(*) from public.cardiolink_user_roles)::int r`))[0];
  ent.sesionesDe = (uid) => [...ent.sessions.values()].filter((s) => s.user_id === uid);
  ent.profesionalLibre = async (n = 0) => (await raw(`select k.id from public.cardiolink_usuarios_catalogo_v1() k where k.activo and k.id <> 'general' and k.id ~ '^[a-z0-9_.-]{1,64}$' and not exists (select 1 from public.cardiolink_user_roles x where x.professional_id = k.id) order by k.id offset ${n} limit 1`))[0]?.id || null;
  return ent;
}
