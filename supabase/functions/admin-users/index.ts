// CardioLink Admin · Gestión de usuarios V1 · Bloque 2 · Edge Function "admin-users"
//
// NO DESPLEGADA. Código listo para revisión; se despliega sólo con autorización expresa:
//   supabase functions deploy admin-users --project-ref <STAGING> --no-verify-jwt
// verify_jwt = false (ver supabase/config.toml): la verificación real es interna y más estricta (getUser contra Auth + cardiolink_es_admin_u_owner
// + revalidación del actor en cada función SQL), igual que patient-communications.
//
// Toda la lógica está en core.mjs (pura, testeada con PostgreSQL real y un Auth simulado). Este archivo sólo conecta las dependencias reales:
//   SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (secreto del servidor; jamás al cliente ni a los logs)
//   ADMIN_USERS_ALLOWED_ORIGINS   lista separada por comas con los orígenes de la app (localhost se permite siempre)
//   ADMIN_USERS_MODO_PASSWORD     'usuario' (por defecto) | 'admin' — cómo se cambia la contraseña propia; se decide con la prueba real en STAGING
//   ADMIN_USERS_USAR_LEASE        'si' sólo DESPUÉS de aplicar el incremental _incr_alta_intento.sql (concesión atómica de la recuperación); por defecto no (ventana por edad)
//
// Sin SQL directo sobre auth.*: sólo la API de administración de Auth y las funciones cardiolink_usuario_*_v1.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2.45.4';
import { crearManejador, crearLimitador } from './core.mjs';

const env = (k: string) => Deno.env.get(k) || '';
const URL_ = env('SUPABASE_URL');
const ANON = env('SUPABASE_ANON_KEY');
const SERVICIO = env('SUPABASE_SERVICE_ROLE_KEY');
const RPC_TOPE_MS = 20000;
const OPCIONES = { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } };

// Normaliza los errores de supabase-js a { code, status } sin mensajes libres (que podrían traer datos).
function norm(e: any) {
  if (!e) return null;
  let code = e.code || e.error_code;
  const msg = String(e.message || '');
  if (!code) {
    if (/already been registered|already registered/i.test(msg)) code = 'email_exists';
    else if (/Invalid login credentials/i.test(msg)) code = 'invalid_credentials';
    else if (/same password|different from the old/i.test(msg)) code = 'same_password';
    else if (/password.*(weak|should contain|at least)/i.test(msg)) code = 'weak_password';
  }
  return { code: code || 'desconocido', status: e.status || null };
}

function servicio() {
  if (!URL_ || !SERVICIO) throw new Error('Faltan SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY');
  return createClient(URL_, SERVICIO, OPCIONES);
}
function comoUsuario(jwt: string) {
  if (!URL_ || !ANON) throw new Error('Faltan SUPABASE_URL / SUPABASE_ANON_KEY');
  return createClient(URL_, ANON, { ...OPCIONES, global: { headers: { Authorization: `Bearer ${jwt}` } } });
}

const deps = {
  limitador: crearLimitador(),
  ahora: () => Date.now(),
  azar: (n: number) => crypto.getRandomValues(new Uint8Array(n)),
  // Registro sin datos sensibles (core.mjs ya filtra las claves permitidas).
  log: (e: Record<string, unknown>) => console.log('admin-users', JSON.stringify(e)),

  // Identidad: Auth valida firma, expiración, sesión vigente y cuenta no bloqueada.
  async authUser(jwt: string) {
    const { data, error } = await createClient(URL_, ANON, OPCIONES).auth.getUser(jwt);
    if (error || !data || !data.user) return null;
    return { id: data.user.id, email: data.user.email || '' };
  },
  async esAdmin(jwt: string) {
    const { data, error } = await comoUsuario(jwt).rpc('cardiolink_es_admin_u_owner');
    return !error && data === true;
  },
  async miCredencial(jwt: string) {
    const { data, error } = await comoUsuario(jwt).rpc('cardiolink_mi_credencial_v1');
    return error ? null : data;
  },
  // Cada llamada SQL tiene un tope de tiempo: si la base o la plataforma se demoran, la función responde 504 en vez de quedar colgada (la operación puede haberse aplicado: el cliente debe verificar).
  async rpc(nombre: string, args: Record<string, unknown>) {
    try {
      const { data, error } = await servicio().rpc(nombre, args).abortSignal(AbortSignal.timeout(RPC_TOPE_MS));
      if (error && /abort|timeout/i.test(String((error as any).message || '') + String((error as any).name || ''))) return { data: null, error: { code: 'TIMEOUT', hint: null, message: undefined } };
      return { data, error: error ? { code: (error as any).code, hint: (error as any).hint, message: undefined } : null };
    } catch (e) {
      if (e && ((e as any).name === 'AbortError' || (e as any).name === 'TimeoutError')) return { data: null, error: { code: 'TIMEOUT', hint: null, message: undefined } };
      throw e;
    }
  },
  async leerCredencial(uid: string) {
    const { data } = await servicio().from('cardiolink_usuarios_credenciales_v1').select('debe_cambiar, activar_al_confirmar, expira_en, emitida_en, emision_id').eq('user_id', uid).maybeSingle();
    return data;
  },
  async hayEventoPasswordCambiada(uid: string, desde: string) {
    const { count } = await servicio().from('cardiolink_usuarios_eventos_v1').select('id', { count: 'exact', head: true }).eq('user_id', uid).eq('accion', 'auth_password_cambiada').gte('registrado_en', desde);
    return (count || 0) > 0;
  },

  admin: {
    async crearUsuario(attrs: Record<string, unknown>) {
      const { data, error } = await servicio().auth.admin.createUser(attrs as any);
      return { user: data && data.user ? { id: data.user.id } : null, error: norm(error) };
    },
    // listUsers no filtra por correo: recorrido acotado (10 páginas x 200). Alcanza para un consultorio; ver README si la base crece.
    async buscarPorEmail(email: string) {
      const cli = servicio(); const buscado = email.toLowerCase();
      for (let pagina = 1; pagina <= 10; pagina++) {
        const { data, error } = await cli.auth.admin.listUsers({ page: pagina, perPage: 200 });
        if (error || !data) return null;
        const u = data.users.find((x: any) => (x.email || '').toLowerCase() === buscado);
        if (u) return { id: u.id, app_metadata: u.app_metadata || {}, created_at: u.created_at || null, last_sign_in_at: u.last_sign_in_at || null };
        if (data.users.length < 200) return null;
      }
      return null;
    },
    async actualizarUsuario(id: string, attrs: Record<string, unknown>) {
      const { error } = await servicio().auth.admin.updateUserById(id, attrs as any);
      return { error: norm(error) };
    },
    async eliminarUsuario(id: string) {
      const { error } = await servicio().auth.admin.deleteUser(id);
      return { error: norm(error) };
    },
    async cerrarSesion(jwt: string, scope: 'global' | 'local' | 'others') {
      const { error } = await servicio().auth.admin.signOut(jwt, scope);
      return { error: norm(error) };
    }
  },

  cliente: {
    async iniciarSesion(email: string, password: string) {
      const { data, error } = await createClient(URL_, ANON, OPCIONES).auth.signInWithPassword({ email, password });
      if (error || !data || !data.session) return { ok: false, error: norm(error) || { code: 'desconocido', status: null } };
      return { ok: true, accessToken: data.session.access_token };
    },
    // PUT /user con el JWT de la persona (fetch directo: el cliente sin sesión local no puede usar auth.updateUser).
    async actualizarPasswordComoUsuario(jwt: string, password: string) {
      const r = await fetch(`${URL_}/auth/v1/user`, { method: 'PUT', signal: AbortSignal.timeout(15000), headers: { apikey: ANON, Authorization: `Bearer ${jwt}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ password }) });
      if (r.ok) { await r.arrayBuffer(); return { error: null }; }
      let cuerpo: any = {}; try { cuerpo = await r.json(); } catch (_e) { /* sin cuerpo */ }
      return { error: { code: cuerpo.error_code || cuerpo.code || 'desconocido', status: r.status } };
    }
  }
};

const origenes = env('ADMIN_USERS_ALLOWED_ORIGINS').split(',').map((o) => o.trim()).filter(Boolean);
const manejar = crearManejador(deps, { origenesPermitidos: origenes, modoPassword: env('ADMIN_USERS_MODO_PASSWORD') || 'usuario', usarLease: env('ADMIN_USERS_USAR_LEASE') === 'si' });

Deno.serve((req: Request) => manejar(req));
