/* Servidor SIMULADO para probar la interfaz "Usuarios y permisos" sin Supabase: 5 RPC de lectura + admin-users con el contrato real (códigos, revisión optimista, idempotencia por solicitud_id).
   Todo en memoria; datos sintéticos. No guarda ni registra contraseñas: el registro de llamadas sólo contiene la acción, la solicitud, la revisión y los NOMBRES de las claves enviadas. */
(function (root) {
  'use strict';
  const iso = (d) => new Date(Date.now() + d * 1000).toISOString();
  function cuenta(o) {
    return Object.assign({ user_id: null, usuario: '', email: '', rol: 'secretaria', activo: true, estado: 'activa', protegida: false, profesional_id: null, profesional_nombre: null, revision: 1,
      creado_en: iso(-86400 * 30), actualizado_en: iso(-3600), credencial: null, auth: { existe: true, confirmada: true, ultimo_ingreso: iso(-7200), bloqueada: false }, asociaciones: 0 }, o);
  }
  function crearServidor() {
    let n = 100; const nuevoId = () => '00000000-0000-4000-8000-' + String(++n).padStart(12, '0');
    const S = { log: [], fallas: [], reservas: new Map(), pwdN: 0, cuentas: [], profesionales: [], sinRol: [], asoc: [], historial: {}, tiempo: 0 };
    const mk = (usuario, rol, extra) => { const u = cuenta(Object.assign({ user_id: nuevoId(), usuario: usuario + '@cardiolink.local', email: usuario + '@cardiolink.local', rol }, extra || {})); S.cuentas.push(u); return u; };
    mk('matias', 'owner', { estado: 'protegida', protegida: true, asociaciones: null });
    mk('adm', 'admin', { estado: 'protegida', protegida: true, asociaciones: null });
    const med = mk('humberto', 'medico', { profesional_id: 'humberto_drago', profesional_nombre: 'Dr. Fernández Drago Humberto' });
    const med2 = mk('lucas', 'medico', { profesional_id: 'lucas_drago', profesional_nombre: 'Dr. Lucas Drago' });
    const sec1 = mk('xime', 'secretaria'); mk('ana', 'secretaria', { estado: 'pendiente_cambio_password', activo: false, credencial: { debe_cambiar: true, activar_al_confirmar: true, expira_en: iso(86400 * 2), vencida: false, activable_desde: iso(-60), cambiada_en: null }, auth: { existe: true, confirmada: true, ultimo_ingreso: null, bloqueada: false } });
    mk('luz', 'secretaria', { estado: 'password_temporal_vencida', activo: false, credencial: { debe_cambiar: true, activar_al_confirmar: true, expira_en: iso(-3600), vencida: true, activable_desde: iso(-86400 * 4), cambiada_en: null }, auth: { existe: true, confirmada: true, ultimo_ingreso: null, bloqueada: false } });
    mk('zoe', 'secretaria', { estado: 'desactivada', activo: false, auth: { existe: true, confirmada: true, ultimo_ingreso: iso(-86400 * 9), bloqueada: true } });
    S.asoc.push({ secretaria_user_id: sec1.user_id, medico_user_id: med.user_id, activo: true });
    S.profesionales = [{ id: 'rogelio_perez', nombre: 'Dr. Rogelio Pérez' }, { id: 'sofia_gomez', nombre: 'Dra. Sofía Gómez' }];
    S.sinRol = [
      { user_id: nuevoId(), email: 'qa_huerfana@cardiolink.local', creada_en: iso(-86400 * 3), ultimo_ingreso: null, confirmada: true, bloqueada: false, proveedor: 'email', es_sso: false, es_anonima: false, eliminada: false, en_alta_en_curso: false, incorporable: true, coincidencias_legacy: [] },
      { user_id: nuevoId(), email: 'humberto@cardiolink.local', creada_en: iso(-86400 * 90), ultimo_ingreso: iso(-86400 * 66), confirmada: true, bloqueada: false, proveedor: 'email', es_sso: false, es_anonima: false, eliminada: false, en_alta_en_curso: false, incorporable: true, coincidencias_legacy: [{ id: 'humberto', rol: 'medico', profesionalId: 'humberto_drago' }] },
      { user_id: nuevoId(), email: 'externa@gmail.com', creada_en: iso(-86400 * 5), ultimo_ingreso: iso(-86400), confirmada: true, bloqueada: false, proveedor: 'google', es_sso: true, es_anonima: false, eliminada: false, en_alta_en_curso: false, incorporable: false, coincidencias_legacy: [] }
    ];
    S.historial[med.user_id] = [{ id: 3, user_id: med.user_id, accion: 'alta_confirmada', actor_usuario: 'matias', origen: 'servicio', motivo: null, registrado_en: iso(-86400 * 20) }];
    const porId = (id) => S.cuentas.find((c) => c.user_id === id);
    const contarAsoc = () => S.cuentas.forEach((c) => { if (c.protegida) return; c.asociaciones = S.asoc.filter((a) => a.activo && (c.rol === 'secretaria' ? a.secretaria_user_id === c.user_id : a.medico_user_id === c.user_id)).length; });
    const pwd = () => 'Tmp' + (++S.pwdN) + 'Zk9mQ4wX7pRt'.slice(0, 10);
    const hist = (uid, accion, motivo) => { (S.historial[uid] = S.historial[uid] || []).unshift({ id: Date.now() + Math.random(), user_id: uid, accion, actor_usuario: 'matias', origen: 'servicio', motivo: motivo || null, registrado_en: new Date().toISOString() }); };
    const err = (status, codigo, mensaje, extra) => ({ status, body: Object.assign({ ok: false, codigo, mensaje }, extra || {}) });
    const tomaFalla = (accion) => { const i = S.fallas.findIndex((f) => f.accion === accion); if (i < 0) return null; return S.fallas.splice(i, 1)[0]; };

    function admin(b) {
      S.log.push({ accion: b.accion, solicitud_id: b.solicitud_id || null, user_id: b.user_id || null, revision: b.revision === undefined ? null : b.revision, claves: Object.keys(b).sort(), activo: b.activo, restablecer: b.restablecer, motivo: b.motivo || null });
      const f = tomaFalla(b.accion); if (f && f.tipo === 'red_antes') return { red: true };
      if (f && f.tipo === 'http') return err(f.status, f.codigo, f.mensaje || 'Error simulado', f.extra);
      switch (b.accion) {
        case 'crear_usuario': {
          const previa = S.reservas.get(b.solicitud_id);
          if (previa) { if (previa.usuario !== b.usuario) return err(409, 'SOLICITUD_DISTINTA', 'Esa solicitud ya se usó con otros datos. Reintentá desde cero.'); return { status: 200, body: { ok: true, repetida: true, sin_password: true, estado: 'pendiente_cambio_password', email: previa.email, mensaje: 'La cuenta ya fue creada. La contraseña temporal no puede mostrarse otra vez: usá "restablecer contraseña".' } }; }
          if (S.cuentas.some((c) => c.usuario.split('@')[0] === b.usuario) || S.reservas.size && [...S.reservas.values()].some((r) => r.usuario === b.usuario)) return err(409, 'USUARIO_EXISTE', 'Ese usuario ya existe.');
          if (b.rol === 'medico' && !S.profesionales.some((p) => p.id === b.professional_id)) return err(409, 'PROFESIONAL_OCUPADO', 'Ese profesional ya está vinculado a otra cuenta.');
          const p = b.rol === 'medico' ? S.profesionales.find((x) => x.id === b.professional_id) : null; const email = b.usuario + '@cardiolink.local';
          const c = mk(b.usuario, b.rol, { estado: 'pendiente_cambio_password', activo: false, profesional_id: p ? p.id : null, profesional_nombre: p ? p.nombre : null, credencial: { debe_cambiar: true, activar_al_confirmar: true, expira_en: iso(72 * 3600), vencida: false, activable_desde: iso(0), cambiada_en: null }, auth: { existe: true, confirmada: true, ultimo_ingreso: null, bloqueada: false } });
          S.reservas.set(b.solicitud_id, { usuario: b.usuario, email, user_id: c.user_id }); if (p) S.profesionales = S.profesionales.filter((x) => x.id !== p.id); hist(c.user_id, 'alta_confirmada');
          if (f && f.tipo === 'red_despues') return { red: true };
          const extra = {};
          if (b.nombre !== undefined) {                                           // v8: nombre y apellido opcionales, sólo secretarías y juntos; si el servidor no ofrece la función o falla, el alta igual se completa
            if (b.rol !== 'secretaria') return err(422, 'ROL_NO_APLICA', 'El nombre se guarda sólo para secretarías.');
            if (S.nombresActivos && !S.nombreFalla) { c.nombre = b.nombre; c.apellido = b.apellido; extra.nombre = b.nombre; extra.apellido = b.apellido; hist(c.user_id, 'cambio_nombre'); } else extra.nombre_pendiente = true;
          }
          return { status: 201, body: Object.assign({ ok: true, user_id: c.user_id, usuario: b.usuario, email, password_temporal: pwd(), expira_en: c.credencial.expira_en, estado: 'pendiente_cambio_password' }, extra) };
        }
        case 'cambiar_estado': {
          const c = porId(b.user_id); if (!c) return err(404, 'NO_ENCONTRADO', 'La cuenta no existe.'); if (c.protegida) return err(403, 'CUENTA_PROTEGIDA', 'Las cuentas de dueño y administrador no se administran desde este módulo.');
          if (c.revision !== b.revision) return err(409, 'REVISION', 'La cuenta cambió mientras la mirabas. Recargá y reintentá.');
          c.revision++; if (b.activo === false) { c.activo = false; c.estado = 'desactivada'; c.auth.bloqueada = true; hist(c.user_id, 'desactivar', b.motivo); return { status: 200, body: { ok: true, estado: 'desactivada', cambio: true, revision: c.revision } }; }
          c.auth.bloqueada = false; if (b.restablecer) { c.activo = false; c.estado = 'pendiente_cambio_password'; c.credencial = { debe_cambiar: true, activar_al_confirmar: true, expira_en: iso(72 * 3600), vencida: false, activable_desde: iso(0), cambiada_en: null }; hist(c.user_id, 'activar', b.motivo); return { status: 200, body: { ok: true, user_id: c.user_id, password_temporal: pwd(), estado: 'pendiente_cambio_password', expira_en: c.credencial.expira_en, revision: c.revision } }; }
          c.activo = true; c.estado = 'activa'; hist(c.user_id, 'activar', b.motivo); return { status: 200, body: { ok: true, estado: 'activa', cambio: true, revision: c.revision } };
        }
        case 'editar_nombre': {
          const c = porId(b.user_id); if (!c) return err(404, 'NO_ENCONTRADO', 'La cuenta no existe.');
          if (c.rol !== 'secretaria') return err(422, 'ROL_NO_APLICA', 'El nombre se guarda sólo para secretarías.');
          if (c.revision !== b.revision) return err(409, 'REVISION', 'La cuenta cambió mientras la mirabas. Recargá y reintentá.');
          if (!String(b.nombre).trim() || !String(b.apellido).trim() || /[<>]/.test(b.nombre + b.apellido)) return err(422, 'NOMBRE_INVALIDO', 'El nombre y el apellido son obligatorios juntos.');
          const igual = c.nombre === b.nombre && c.apellido === b.apellido; if (!igual) { c.nombre = b.nombre; c.apellido = b.apellido; c.revision++; hist(c.user_id, 'cambio_nombre'); }
          return { status: 200, body: { ok: true, cambio: !igual, revision: c.revision, nombre: c.nombre, apellido: c.apellido } };
        }
        case 'restablecer_password': {
          const c = porId(b.user_id); if (!c) return err(404, 'NO_ENCONTRADO', 'La cuenta no existe.'); if (c.protegida) return err(403, 'CUENTA_PROTEGIDA', 'Las cuentas de dueño y administrador no se administran desde este módulo.');
          if (c.revision !== b.revision) return err(409, 'REVISION', 'La cuenta cambió mientras la mirabas. Recargá y reintentá.');
          c.revision++; c.activo = false; c.estado = 'pendiente_cambio_password'; c.credencial = { debe_cambiar: true, activar_al_confirmar: true, expira_en: iso(72 * 3600), vencida: false, activable_desde: iso(0), cambiada_en: null }; hist(c.user_id, 'credencial_emitida', b.motivo);
          return { status: 200, body: { ok: true, user_id: c.user_id, password_temporal: pwd(), estado: 'pendiente_cambio_password', expira_en: c.credencial.expira_en, revision: c.revision } };
        }
        case 'cancelar_alta': { const r = S.reservas.get(b.solicitud_id); if (!r) return { status: 200, body: { ok: true, estado: 'cancelada', cambio: false } }; return err(409, 'ESTADO', 'La operación ya no corresponde al estado actual.'); }
        case 'incorporar_cuenta': {
          const x = S.sinRol.find((z) => z.user_id === b.user_id); if (!x) return err(404, 'NO_ENCONTRADO', 'La cuenta no existe.');
          if (String(b.email_confirmado).toLowerCase() !== x.email.toLowerCase()) return err(422, 'CONFIRMACION_NO_COINCIDE', 'El correo escrito no coincide con el de la cuenta.');
          S.sinRol = S.sinRol.filter((z) => z !== x); const c = mk(x.email.split('@')[0], b.rol, { profesional_id: b.professional_id || null }); return { status: 200, body: Object.assign({ ok: true, user_id: c.user_id, estado: 'activa' }, b.forzar_cambio ? { password_temporal: pwd(), expira_en: iso(72 * 3600) } : {}) };
        }
        case 'cambiar_password_obligatorio': return { status: 200, body: { ok: true, estado: 'activa', cambio: true, requiere_reingreso: false } };
        case 'cambiar_password_propia': if (b.password_actual === 'incorrecta-1234') return err(422, 'PASSWORD_ACTUAL_INCORRECTA', 'La contraseña actual no es correcta.'); return { status: 200, body: { ok: true, cambio: true, requiere_reingreso: S.reingreso === true } };
        default: return err(422, 'CUERPO_INVALIDO', 'Los datos enviados no son válidos.');
      }
    }
    function rpc(nombre, args) {
      S.log.push({ rpc: nombre, args: args ? Object.keys(args).sort() : [], valores: args ? JSON.stringify(args) : '{}' });
      contarAsoc();
      switch (nombre) {
        case 'cardiolink_usuarios_listar_v1': return { data: { generado_en: new Date().toISOString(), cuentas: JSON.parse(JSON.stringify(S.cuentas)).map((c) => { delete c.nombre; delete c.apellido; return c; }) }, error: null };   // el listado real no trae nombres: van por la función aparte
        case 'cardiolink_usuarios_nombres_v1': {
          if (!S.nombresActivos) return { data: null, error: { message: 'Could not find the function public.cardiolink_usuarios_nombres_v1', code: 'PGRST202' } };   // SQL de nombres sin aplicar
          const nombres = {}; S.cuentas.forEach((c) => { if (c.nombre) nombres[c.user_id] = { nombre: c.nombre, apellido: c.apellido }; }); return { data: { generado_en: new Date().toISOString(), nombres }, error: null };
        }
        case 'cardiolink_usuarios_cuentas_sin_rol_v1': return { data: { generado_en: new Date().toISOString(), cuentas: JSON.parse(JSON.stringify(S.sinRol)) }, error: null };
        case 'cardiolink_usuarios_profesionales_disponibles_v1': return { data: { generado_en: new Date().toISOString(), profesionales: JSON.parse(JSON.stringify(S.profesionales)) }, error: null };
        case 'cardiolink_usuarios_historial_v1': return { data: JSON.parse(JSON.stringify(S.historial[args.p_user_id] || [])), error: null };
        case 'cardiolink_mi_credencial_v1': return { data: { estado: S.miEstado || 'activa', debe_cambiar: S.miEstado === 'pendiente_cambio_password', vencida: false, expira_en: iso(3600) }, error: null };
        case 'cardiolink_listar_asociaciones_v1': return { data: { usuarios: S.cuentas.filter((c) => c.activo && ['owner', 'medico', 'secretaria'].includes(c.rol)).map((c) => ({ user_id: c.user_id, usuario: c.usuario, rol: c.rol, profesional_id: c.profesional_id })), asociaciones: JSON.parse(JSON.stringify(S.asoc)) }, error: null };
        case 'cardiolink_asociar_secretaria_medico_v1': { const a = S.asoc.find((x) => x.secretaria_user_id === args.p_secretaria_user_id && x.medico_user_id === args.p_medico_user_id); if (a) a.activo = args.p_activo; else S.asoc.push({ secretaria_user_id: args.p_secretaria_user_id, medico_user_id: args.p_medico_user_id, activo: args.p_activo }); return { data: { ok: true, activo: args.p_activo }, error: null }; }
        default: return { data: null, error: { message: 'RPC desconocida ' + nombre, code: 'PGRST202' } };
      }
    }
    const cliente = {
      supabaseUrl: 'https://yslhwdlzdknhskawqrtv.supabase.co',
      rpc: async (nombre, args) => { await Promise.resolve(); return rpc(nombre, args); },
      auth: { signOut: async () => ({ error: null }),
        getUser: async () => { S.log.push({ auth: 'getUser' }); return S.sesionInvalida ? { data: { user: null }, error: { message: 'JWT expired' } } : { data: { user: { id: 'u' } }, error: null }; },
        signInWithPassword: async () => { S.log.push({ auth: 'signInWithPassword' }); return { data: { user: { id: 'u' } }, error: null }; } },
      functions: { invoke: async (nombre, op) => {
        await new Promise((r) => setTimeout(r, S.tiempo));
        if (nombre !== 'admin-users') return { data: null, error: { name: 'FunctionsHttpError', context: new Response('{}', { status: 404 }) } };
        const r = admin(JSON.parse(JSON.stringify(op.body)));
        if (r.red) return { data: null, error: { name: 'FunctionsFetchError', message: 'Failed to send a request to the Edge Function', context: new TypeError('Failed to fetch') } };
        if (r.status >= 200 && r.status < 300) return { data: r.body, error: null };
        return { data: null, error: { name: 'FunctionsHttpError', message: 'Edge Function returned a non-2xx status code', context: new Response(JSON.stringify(r.body), { status: r.status, headers: { 'content-type': 'application/json' } }) } };
      } }
    };
    return { S, cliente, porId };
  }
  root.UsuariosMockV1 = { crearServidor };
})(window);
