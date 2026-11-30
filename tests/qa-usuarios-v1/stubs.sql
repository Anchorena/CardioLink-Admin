-- Stubs mínimos de Supabase + el estado de STAGING/Production verificado en solo lectura (2026-11-24) que necesita el Bloque 1 de Gestión de usuarios.
-- El harness (sql-qa.html) ejecuta este archivo y, a continuación, el SQL REAL de la parte 1 de asociaciones (p1) del repo; luego aplica el Bloque 1.
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;

create schema auth;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub', '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;

-- auth.users: sólo las columnas que usa el Bloque 1 (en STAGING/Production la única columna obligatoria sin default es id; sin triggers)
create table auth.users (
  id uuid primary key, email text, created_at timestamptz default now(), updated_at timestamptz default now(), last_sign_in_at timestamptz, email_confirmed_at timestamptz,
  banned_until timestamptz, deleted_at timestamptz, is_sso_user boolean not null default false, is_anonymous boolean not null default false, raw_app_meta_data jsonb default '{}'::jsonb);

-- auth.sessions: sólo las columnas que usa el Bloque 1 (en STAGING: id y user_id NOT NULL; created_at y not_after nullables; FK a auth.users con cascade; sin triggers)
create table auth.sessions (id uuid primary key, user_id uuid not null references auth.users (id) on delete cascade, created_at timestamptz, updated_at timestamptz, not_after timestamptz, refreshed_at timestamp);

-- cardiolink_user_roles: definición real (migración finanzas_v5 + professional_id + índice único parcial que existe en STAGING y Production)
create table public.cardiolink_user_roles (
  user_id uuid primary key references auth.users (id) on update restrict on delete cascade,
  cardiolink_user_key text null,
  base_role text not null,
  active boolean not null default true,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  created_by uuid null,
  updated_by uuid null,
  revision integer not null default 1,
  professional_id text null,
  constraint cardiolink_user_roles_base_role_ck check (base_role in ('owner', 'admin', 'medico', 'secretaria')),
  constraint cardiolink_user_roles_user_key_ck check (cardiolink_user_key is null or btrim(cardiolink_user_key) <> ''),
  constraint cardiolink_user_roles_revision_ck check (revision > 0),
  constraint cardiolink_user_roles_timestamps_ck check (updated_at >= created_at));
create unique index cardiolink_user_roles_user_key_uq on public.cardiolink_user_roles (lower(btrim(cardiolink_user_key))) where cardiolink_user_key is not null;
create unique index cardiolink_user_roles_professional_id_uq on public.cardiolink_user_roles (professional_id) where professional_id is not null;
alter table public.cardiolink_user_roles enable row level security;
revoke all on table public.cardiolink_user_roles from public, anon, authenticated;
grant all on table public.cardiolink_user_roles to service_role;

create function public.cardiolink_finance_stamp_row() returns trigger language plpgsql set search_path = pg_catalog, public
as $function$
begin
  if tg_op = 'INSERT' then
    new.created_at := clock_timestamp();
    new.updated_at := new.created_at;
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.updated_by := coalesce(auth.uid(), new.updated_by, new.created_by);
    new.revision := 1;
    return new;
  end if;
  if new.revision is distinct from old.revision then
    raise exception using errcode = '40001', message = 'revision must not be changed directly; filter by the expected revision';
  end if;
  new.created_at := old.created_at;
  new.created_by := old.created_by;
  new.updated_at := clock_timestamp();
  new.updated_by := coalesce(auth.uid(), new.updated_by, old.updated_by);
  new.revision := old.revision + 1;
  return new;
end;
$function$;
create trigger cardiolink_user_roles_90_stamp before insert or update on public.cardiolink_user_roles for each row execute function public.cardiolink_finance_stamp_row();

-- cardiolink_atenciones con la fila de configuración legacy (estructura y datos tipo Production: catálogo y usuarios)
create table public.cardiolink_atenciones (id text primary key, payload jsonb not null, updated_at timestamptz default now());
insert into public.cardiolink_atenciones (id, payload) values ('__cardiolink_config_v1', $cfg${"config":{
  "profesionales":[{"id":"general","nombre":"General","activo":true},{"id":"matias","nombre":"Dr. Matías","activo":true},{"id":"rogelio","nombre":"Dr. Rogelio","activo":true},
                   {"id":"humberto_drago","nombre":"Dr. Humberto","activo":true},{"id":"lucas_drago","nombre":"Dr. Lucas","activo":false},{"id":"nuevo_medico","nombre":"Dra. Nueva","activo":true},{"id":"otro_medico","nombre":"Dr. Otro","activo":true}],
  "usuarios":[{"id":"matias","usuario":"matias","rol":"duenio","profesionalId":"matias","aliases":["matias.anchorena"]},
              {"id":"geraldine","usuario":"geraldine","rol":"secretaria","profesionalId":"","aliases":["geral","secretaria1"]},
              {"id":"secretaria","usuario":"secretaria","rol":"secretaria","profesionalId":"","aliases":["administracion"]},
              {"id":"rogelio","usuario":"rogelio","rol":"medico","profesionalId":"rogelio","aliases":["rogelio.anchorena"]},
              {"id":"humberto_drago","usuario":"humberto","rol":"medico","profesionalId":"humberto_drago","aliases":["drago","humberto_drago"]},
              {"id":"lucas_drago","usuario":"lucas","rol":"medico","profesionalId":"lucas_drago","aliases":["lucas_drago"]}]}}$cfg$::jsonb);
alter table public.cardiolink_atenciones enable row level security;
revoke all on public.cardiolink_atenciones from public, anon, authenticated;

-- Para la prueba de asociaciones: contexto de rol y profesionales autorizados de la Secretaría (definiciones reales de Production)
CREATE OR REPLACE FUNCTION public.cardiolink_ctx_rol_v1() RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'pg_catalog', 'public'
AS $f$ SELECT r.base_role FROM public.cardiolink_user_roles r WHERE auth.uid() IS NOT NULL AND r.user_id=auth.uid() AND r.active IS TRUE $f$;
REVOKE ALL ON FUNCTION public.cardiolink_ctx_rol_v1() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cardiolink_ctx_rol_v1() TO authenticated;
