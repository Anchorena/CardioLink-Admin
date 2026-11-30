/* CardioLink · Gestión de usuarios V1 · Bloque 3 · NÚCLEO PURO (sin DOM, sin red, sin almacenamiento).
   Reglas de presentación de "Usuarios y permisos": estados, filtros, contadores, mensajes de error y textos.
   NO decide nada de seguridad: la autorización, los estados y las reglas las define el servidor (RPC de lectura + Edge Function admin-users).
   Contratos: docs/propuestas/pending_review_usuarios_v1_CONTRATO_EDGE.md y _EDGE_OPERACIONES.md. */
(function (root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.CardioLinkUsuariosCoreV1 = api;
})(typeof window !== 'undefined' ? window : null, function () {
  'use strict';

  // Estados REALES del servidor (cardiolink_usuarios_estado_calc_v1). No se inventan otros.
  const ESTADOS = Object.freeze({
    activa: { etiqueta: 'Activa', clase: 'ok', categoria: 'activo' },
    pendiente_cambio_password: { etiqueta: 'Pendiente de contraseña', clase: 'pend', categoria: 'pendiente' },
    password_temporal_vencida: { etiqueta: 'Credencial vencida', clase: 'venc', categoria: 'pendiente' },
    desactivada: { etiqueta: 'Desactivada', clase: 'off', categoria: 'desactivado' },
    protegida: { etiqueta: 'Protegida', clase: 'prot', categoria: null }
  });
  const ROLES = Object.freeze({ owner: 'Dueño', admin: 'Administrador', medico: 'Médico', secretaria: 'Secretaría' });
  const ROLES_CREABLES = Object.freeze(['medico', 'secretaria']);
  const FILTROS = Object.freeze([
    { id: 'todos', etiqueta: 'Todos' },
    { id: 'medicos', etiqueta: 'Médicos' },
    { id: 'secretaria', etiqueta: 'Secretaría' },
    { id: 'activos', etiqueta: 'Activos' },
    { id: 'pendientes', etiqueta: 'Pendientes' },
    { id: 'desactivados', etiqueta: 'Desactivados' },
    { id: 'vencidas', etiqueta: 'Credencial vencida' }
  ]);
  const ACCIONES_HISTORIAL = Object.freeze({
    alta_reservada: 'Alta iniciada', alta_confirmada: 'Alta confirmada', alta_cancelada: 'Alta cancelada', cuenta_incorporada: 'Cuenta incorporada',
    rol_alta: 'Rol asignado', rol_baja: 'Rol retirado', cambio_rol: 'Cambio de rol', cambio_profesional: 'Cambio de profesional', cambio_clave: 'Cambio de usuario',
    activar: 'Reactivada', desactivar: 'Desactivada', credencial_emitida: 'Contraseña temporal emitida', credencial_confirmada: 'Contraseña nueva confirmada',
    restablecimiento: 'Contraseña temporal emitida', auth_usuario_creado: 'Cuenta de acceso creada', auth_bloqueo: 'Ingreso bloqueado', auth_desbloqueo: 'Ingreso desbloqueado',
    auth_password_emitida: 'Contraseña temporal aplicada', auth_password_cambiada: 'Contraseña cambiada', auth_compensacion: 'Cuenta de acceso revertida', cambio_nombre: 'Nombre actualizado'
  });
  const REGEX_USUARIO = /^[a-z0-9][a-z0-9._-]{2,31}$/;   // = cardiolink_usuarios_login_v1 (el servidor es la autoridad)
  const DOMINIO = '@cardiolink.local';

  const estadoInfo = (estado) => ESTADOS[estado] || { etiqueta: String(estado || 'Sin estado'), clase: 'off', categoria: null };
  const etiquetaRol = (rol) => ROLES[rol] || String(rol || 'Sin rol');
  const etiquetaAccionHistorial = (accion) => ACCIONES_HISTORIAL[accion] || String(accion || '');
  const usuarioCorto = (v) => String(v || '').split('@')[0];

  // Categoría para contadores y filtros: las cuentas protegidas cuentan según su bandera `activo` (no se inventa estado).
  function categoria(c) {
    if (!c) return null;
    if (c.estado === 'protegida') return c.activo === false ? 'desactivado' : 'activo';
    return estadoInfo(c.estado).categoria;
  }
  function resumen(cuentas) {
    const r = { activos: 0, pendientes: 0, desactivados: 0, total: 0 };
    (Array.isArray(cuentas) ? cuentas : []).forEach((c) => {
      r.total++; const k = categoria(c);
      if (k === 'activo') r.activos++; else if (k === 'pendiente') r.pendientes++; else if (k === 'desactivado') r.desactivados++;
    });
    return r;
  }
  // Nombre completo de una secretaria (fuente única: servidor, cardiolink_user_roles.nombre/apellido). Sólo aplica a secretarias; nunca se toma de la configuración heredada.
  function nombreCompleto(c) {
    if (!c || c.rol !== 'secretaria') return '';
    const n = String(c.nombre || '').trim(), a = String(c.apellido || '').trim();
    return n && a ? n + ' ' + a : '';
  }
  function nombreVisible(c) {   // médico = nombre del catálogo de profesionales; secretaria = nombre y apellido del servidor si existen; si no, el usuario
    if (!c) return '';
    return (c.profesional_nombre && String(c.profesional_nombre).trim()) || nombreCompleto(c) || usuarioCorto(c.usuario || c.email) || 'Sin nombre';
  }
  // Nombre o apellido de una persona: se recorta y se colapsan los espacios; 1 a 60 caracteres; sin < > ni caracteres de control (el servidor vuelve a validar y es la autoridad).
  function validarNombrePersona(texto, que) {
    const v = String(texto == null ? '' : texto).replace(/\s+/g, ' ').trim(); const et = que || 'El nombre';
    if (!v) return { ok: false, valor: v, mensaje: et + ' es obligatorio.' };
    if (v.length > 60) return { ok: false, valor: v, mensaje: et + ' admite hasta 60 caracteres.' };
    if (/[\u0000-\u001f\u007f<>]/.test(v)) return { ok: false, valor: v, mensaje: et + ' no puede incluir los símbolos < o >.' };
    return { ok: true, valor: v, mensaje: '' };
  }
  const normalizar = (s) => String(s || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().trim();
  function coincideFiltro(c, filtro) {
    switch (filtro) {
      case 'medicos': return c.rol === 'medico';
      case 'secretaria': return c.rol === 'secretaria';
      case 'activos': return categoria(c) === 'activo';
      case 'pendientes': return categoria(c) === 'pendiente';
      case 'desactivados': return categoria(c) === 'desactivado';
      case 'vencidas': return c.estado === 'password_temporal_vencida';
      default: return true;
    }
  }
  function filtrar(cuentas, { filtro = 'todos', texto = '' } = {}) {
    const q = normalizar(texto);
    return (Array.isArray(cuentas) ? cuentas : []).filter((c) => coincideFiltro(c, filtro) &&
      (!q || normalizar(nombreVisible(c)).includes(q) || normalizar(usuarioCorto(c.usuario || c.email)).includes(q)));   // el nombre mostrado ya incluye el de las secretarias
  }
  function textoAsociaciones(c) {
    if (!c || c.estado === 'protegida' || c.asociaciones === null || c.asociaciones === undefined) return '—';
    if (categoria(c) !== 'activo') return c.estado === 'desactivada' ? '—' : 'Al activarse';
    const n = Number(c.asociaciones) || 0;
    if (c.rol === 'secretaria') return n === 0 ? 'Sin profesionales asociados' : n === 1 ? '1 profesional' : n + ' profesionales';
    if (c.rol === 'medico') return n === 0 ? 'Sin secretaria asignada' : n === 1 ? '1 secretaria' : n + ' secretarias';
    return '—';
  }
  // Acciones que la INTERFAZ ofrece según el estado (comodidad visual; el servidor las vuelve a validar siempre).
  function accionesDisponibles(c) {
    const a = { desactivar: false, reactivar: false, reactivarConPassword: false, restablecer: false, asociaciones: false, editarNombre: false, historial: true };
    if (!c || c.estado === 'protegida') return a;
    a.editarNombre = c.rol === 'secretaria';   // sólo secretarías (los médicos usan su ficha profesional); la interfaz además exige que el servidor ofrezca la función
    if (c.estado === 'activa') { a.desactivar = true; a.restablecer = true; a.asociaciones = c.rol === 'medico' || c.rol === 'secretaria'; }
    else if (c.estado === 'pendiente_cambio_password' || c.estado === 'password_temporal_vencida') { a.desactivar = true; a.restablecer = true; }
    else if (c.estado === 'desactivada') { a.reactivar = true; a.reactivarConPassword = true; }
    return a;
  }
  function validarUsuario(texto) {
    const v = String(texto == null ? '' : texto).trim().toLowerCase();
    if (!v) return { ok: false, valor: v, mensaje: 'Escribí el nombre de usuario.' };
    if (v.includes('@')) return { ok: false, valor: v, mensaje: 'Escribí sólo el nombre de usuario, sin @ ni dominio.' };
    if (!REGEX_USUARIO.test(v)) return { ok: false, valor: v, mensaje: 'Usá de 3 a 32 caracteres: letras minúsculas, números, punto, guion o guion bajo (empezando con letra o número).' };
    return { ok: true, valor: v, mensaje: '' };
  }
  const loginCompleto = (usuario) => String(usuario || '') + DOMINIO;
  function nuevaSolicitudId(cripto) {
    const c = cripto || (typeof crypto !== 'undefined' ? crypto : null);
    if (c && typeof c.randomUUID === 'function') return c.randomUUID();
    if (c && typeof c.getRandomValues === 'function') {
      const b = c.getRandomValues(new Uint8Array(16)); b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
      const h = Array.from(b, (x) => x.toString(16).padStart(2, '0')).join('');
      return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
    }
    throw new Error('Sin generador aleatorio seguro en este navegador.');
  }

  // ---------- Errores de admin-users -> mensaje + clasificación ----------
  // tipo: 'revision' | 'alta_en_curso' | 'ya_existe' | 'definitivo' | 'incierto'
  //  - incierto: no se sabe si el servidor llegó a aplicar el efecto (red, 5xx, 504, parcial): hay que reintentar con la MISMA solicitud o consultar el estado.
  //  - revision: 409 REVISION (la cuenta cambió): recargar y volver a intentar a mano.
  const INCIERTOS = new Set(['AUTH_TIEMPO_AGOTADO', 'TIEMPO_AGOTADO', 'AUTH_NO_DISPONIBLE', 'AUTH_PASSWORD_NO_APLICADA', 'REVOCACION_FINAL_NO_CONFIRMADA', 'ERROR_INTERNO', 'SESIONES_NO_REVOCADAS']);
  const MENSAJE_REVISION = 'Este usuario fue modificado. Actualizá los datos y volvé a intentar.';
  const MENSAJE_ALTA_EN_CURSO = 'La creación de este usuario se está procesando. Esperá unos segundos y consultá el estado, o reintentá: no se va a duplicar la cuenta.';
  function clasificarRespuesta(resp) {   // resp = { status, body } (status 0 = sin respuesta de red)
    const status = Number(resp && resp.status) || 0; const body = (resp && resp.body && typeof resp.body === 'object') ? resp.body : null;
    if (status >= 200 && status < 300 && body && body.ok !== false) return { ok: true, tipo: 'ok', status, body, mensaje: '' };
    const codigo = body && body.codigo ? String(body.codigo) : '';
    if (!status) return { ok: false, tipo: 'incierto', status: 0, codigo: 'RED', mensaje: 'No hubo respuesta del servidor (sin conexión o demora). No sabemos si la operación se aplicó: reintentá con los mismos datos o consultá el estado.', body };
    if (codigo === 'REVISION') return { ok: false, tipo: 'revision', status, codigo, mensaje: MENSAJE_REVISION, body };
    if (codigo === 'ALTA_EN_CURSO') return { ok: false, tipo: 'alta_en_curso', status, codigo, mensaje: MENSAJE_ALTA_EN_CURSO, body };
    const mensaje = (body && body.mensaje && String(body.mensaje)) || (status === 401 ? 'Tu sesión venció. Ingresá de nuevo.' : status === 403 ? 'No tenés permiso para esta operación.' : 'No se pudo completar la operación.');
    const incierto = status >= 500 || (body && body.parcial === true) || INCIERTOS.has(codigo) || status === 504;
    return { ok: false, tipo: incierto ? 'incierto' : 'definitivo', status, codigo: codigo || ('HTTP_' + status), mensaje, body };
  }

  // El usuario sólo se muestra como dato secundario si aporta algo distinto del nombre principal.
  function usuarioSecundario(c) { const u = usuarioCorto(c && (c.usuario || c.email)); return u && normalizar(u) !== normalizar(nombreVisible(c)) ? '@' + u : ''; }
  // Sugerencia de nombre de usuario a partir del profesional del catálogo (id tipo "nombre_apellido" o, si no sirve, su nombre). Siempre editable; el servidor valida.
  function sugerirUsuario(prof) {
    if (!prof) return '';
    const limpio = (t) => normalizar(t).replace(/[^a-z0-9._-]+/g, '.').replace(/\.{2,}/g, '.').replace(/^[._-]+|[._-]+$/g, '');
    const deId = limpio(String(prof.id || '').replace(/_/g, '.'));
    if (REGEX_USUARIO.test(deId) && deId.length <= 32) return deId;
    const partes = String(prof.nombre || '').replace(/\b(dr|dra|doctor|doctora|lic|sr|sra)\b\.?/gi, ' ').split(/\s+/).map(limpio).filter(Boolean);
    const v = limpio(partes.slice(0, 2).join('.'));
    return REGEX_USUARIO.test(v) && v.length <= 32 ? v : '';
  }
  // Nombre del profesional para mostrar; el id sólo se agrega si hay dos con el mismo nombre (desambiguación).
  function etiquetaProfesional(p, lista) {
    const igual = (Array.isArray(lista) ? lista : []).filter((x) => normalizar(x.nombre) === normalizar(p.nombre)).length > 1;
    return p.nombre + (igual ? ' (' + p.id + ')' : '');
  }
  // Agrupa de forma FIABLE los eventos de UN restablecimiento (emisión del administrador + contraseña aplicada + revocación final) sin perder ninguno:
  // sólo cuando son consecutivos, del mismo usuario y actor, y la última emisión es la "revocación final" del servidor (<= 120 s). Si no, quedan sueltos.
  const MOTIVO_FINAL = /^revocación final tras actualizar la contraseña/;
  function agruparHistorial(eventos) {
    const lista = Array.isArray(eventos) ? eventos : []; const salida = []; let i = 0;
    while (i < lista.length) {   // el servidor las entrega de la más nueva a la más vieja
      const a = lista[i]; const b = lista[i + 1]; const c = lista[i + 2];
      const ms = (x) => new Date(x.registrado_en).getTime();
      const t = (x, accion) => x && x.accion === accion && x.user_id === a.user_id && x.actor === a.actor;
      if (a && a.accion === 'credencial_emitida' && MOTIVO_FINAL.test(String(a.motivo || ''))) {
        let n = 0;
        if (t(b, 'auth_password_emitida') && t(c, 'credencial_emitida') && !MOTIVO_FINAL.test(String(c.motivo || '')) && ms(a) - ms(c) <= 120000) n = 3;
        else if (t(b, 'credencial_emitida') && !MOTIVO_FINAL.test(String(b.motivo || '')) && ms(a) - ms(b) <= 120000) n = 2;
        if (n) { const g = lista.slice(i, i + n); const base = g[g.length - 1]; salida.push({ agrupado: true, accion: 'restablecimiento', registrado_en: a.registrado_en, actor_usuario: a.actor_usuario, origen: a.origen, motivo: base.motivo || null, eventos: g }); i += n; continue; }
      }
      salida.push(a); i++;
    }
    return salida;
  }

  // ---------- Textos ----------
  function formatearFecha(iso) {
    if (!iso) return '—'; const d = new Date(iso); if (isNaN(d.getTime())) return '—';
    const z = (n) => String(n).padStart(2, '0');
    return z(d.getDate()) + '/' + z(d.getMonth() + 1) + '/' + d.getFullYear() + ' ' + z(d.getHours()) + ':' + z(d.getMinutes());
  }
  // Instrucciones de acceso para copiar. Incluye la contraseña temporal: sólo se arma en el momento de copiar y no se conserva.
  function textoInstrucciones({ usuario, password, vence, url }) {
    const l = ['Acceso a CardioLink', ''];
    if (url) l.push('Ingresá en: ' + url);
    l.push('Usuario: ' + usuario, 'Contraseña temporal: ' + password);
    if (vence) l.push('Vence: ' + formatearFecha(vence));
    l.push('', 'Al ingresar por primera vez vas a tener que elegir una contraseña nueva. La contraseña temporal es personal: no la compartas.');
    return l.join('\n');
  }
  // Requisitos REALES de admin-users (validarPasswordNueva): sólo orientativos; el servidor decide.
  function requisitosPassword(password, { usuario = '' } = {}) {
    const p = String(password == null ? '' : password); const bajo = p.toLowerCase(); const u = String(usuario || '').toLowerCase();
    const bytes = typeof TextEncoder !== 'undefined' ? new TextEncoder().encode(p).length : p.length;
    return [
      { id: 'largo', texto: 'Al menos 10 caracteres (hasta 72)', ok: p.length >= 10 && bytes <= 72 },
      { id: 'letra', texto: 'Al menos una letra', ok: /[A-Za-zÁÉÍÓÚÜÑáéíóúüñ]/.test(p) },
      { id: 'numero', texto: 'Al menos un número', ok: /[0-9]/.test(p) },
      { id: 'repetida', texto: 'No puede ser un solo carácter repetido', ok: p.length > 0 && !/^(.)\1+$/.test(p) },
      { id: 'usuario', texto: 'No puede contener tu nombre de usuario', ok: p.length > 0 && !(u.length >= 4 && bajo.includes(u)) }
    ];
  }

  return Object.freeze({ ESTADOS, ROLES, ROLES_CREABLES, FILTROS, DOMINIO, REGEX_USUARIO, MENSAJE_REVISION, MENSAJE_ALTA_EN_CURSO,
    estadoInfo, etiquetaRol, etiquetaAccionHistorial, usuarioCorto, categoria, resumen, nombreVisible, nombreCompleto, validarNombrePersona, filtrar, coincideFiltro, textoAsociaciones, accionesDisponibles,
    usuarioSecundario, sugerirUsuario, etiquetaProfesional, agruparHistorial, validarUsuario, loginCompleto, nuevaSolicitudId, clasificarRespuesta, formatearFecha, textoInstrucciones, requisitosPassword });
});
