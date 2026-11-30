-- Se ejecuta DESPUÉS del SQL real de p1 (asociaciones). Definición real de Production (4C-1) de los profesionales autorizados de la Secretaría: exige rol ACTIVO en ambas cuentas.
CREATE FUNCTION public.cardiolink_profesionales_autorizados_secretaria_v1()
 RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public
AS $body$
 SELECT coalesce(array_agg(DISTINCT m.professional_id), ARRAY[]::text[])
   FROM public.cardiolink_user_roles s
   JOIN public.cardiolink_secretaria_medicos a ON a.secretaria_user_id = s.user_id AND a.activo IS TRUE
   JOIN public.cardiolink_user_roles m ON m.user_id = a.medico_user_id AND m.active IS TRUE AND coalesce(m.professional_id, '') <> ''
  WHERE s.user_id = auth.uid() AND s.active IS TRUE AND s.base_role = 'secretaria'
$body$;
REVOKE ALL ON FUNCTION public.cardiolink_profesionales_autorizados_secretaria_v1() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cardiolink_profesionales_autorizados_secretaria_v1() TO authenticated;
