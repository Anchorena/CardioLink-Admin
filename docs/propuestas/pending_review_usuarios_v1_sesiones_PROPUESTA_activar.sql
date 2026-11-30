-- CardioLink · Gestión de usuarios V1 · SEGURIDAD DE SESIONES · ACTIVACIÓN DEL GANCHO (PROPUESTA, NO EJECUTAR sin autorización expresa)
-- Requiere haber aplicado pending_review_usuarios_v1_sesiones_PROPUESTA.sql. Hace que PostgREST ejecute la función de control antes de CADA pedido.
-- COMPONENTE 2 de 3 (1 = base, 2 = este gancho, 3 = política de Storage). Rollback propio e independiente: pending_review_usuarios_v1_sesiones_PROPUESTA_gancho_rollback.sql (efecto inmediato).
-- El control sólo actúa sobre el rol authenticated y FALLA CERRADO (error interno, NULL o claims ilegibles = acceso denegado; rollback instantáneo); ver pending_review_usuarios_v1_SESIONES_INFORME.md y el plan 2B.
-- NO modifica ctx_rol_v1 ni ninguna política. Se desactiva con el bloque de REVERSA (al final) o con el rollback completo.
--
-- ADVERTENCIA: afecta a TODOS los pedidos de la API. Antes de usarla en Production hay que probarla en STAGING (plan en pending_review_usuarios_v1_EDGE_PLAN_QA_STAGING.md, bloque S).
-- Es la forma "heredada" de configurar PostgREST (variable del rol authenticator); la documentación de PostgREST recomienda otra vía (db-pre-config). Si el proyecto alojado no admite
-- este ALTER ROLE, NO hay alternativa equivalente sin tocar las funciones de acceso: ver el informe de seguridad de sesiones, opción B.

ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.cardiolink_usuarios_guard_token_v1';
NOTIFY pgrst, 'reload config';

-- ===== REVERSA (ejecutar si algo sale mal; no borra datos) =====
-- ALTER ROLE authenticator RESET pgrst.db_pre_request;
-- NOTIFY pgrst, 'reload config';
