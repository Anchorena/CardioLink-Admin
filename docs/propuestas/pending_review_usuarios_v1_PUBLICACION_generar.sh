#!/bin/sh
# Genera el PAQUETE DE PUBLICACIÓN de Gestión de usuarios V1 (solo archivos locales; no ejecuta nada contra ninguna base):
#   pending_review_usuarios_v1_PUBLICACION_instalacion_completa.sql   los 9 pasos de SQL en el orden exacto (cada uno con su propia transacción y sus precondiciones)
#   pending_review_usuarios_v1_PUBLICACION_rollback_completo.sql      los rollbacks en orden INVERSO
#   pending_review_usuarios_v1_PUBLICACION_MANIFIESTO.txt             md5 de cada pieza, para verificar que lo que se aplica es lo que se ensayó
# Uso (desde la raíz del repositorio): sh docs/propuestas/pending_review_usuarios_v1_PUBLICACION_generar.sh
D=docs/propuestas; P=$D/pending_review_
PASOS="padron_acceso_rol_v1_b_legacy_cierre_total acl_funciones_anon_v1 usuarios_v1 usuarios_v1_incr_nombres usuarios_v1_sesiones_PROPUESTA usuarios_v1_sesiones_PROPUESTA_storage usuarios_v1_sesiones_PROPUESTA_activar atenciones_mensajes_secretaria_v1 atenciones_mensajes_lectura_secretaria_v1"
ROLLBACKS="atenciones_mensajes_lectura_secretaria_v1_rollback atenciones_mensajes_secretaria_v1_rollback usuarios_v1_sesiones_PROPUESTA_gancho_rollback usuarios_v1_sesiones_PROPUESTA_storage_rollback usuarios_v1_sesiones_PROPUESTA_rollback usuarios_v1_incr_nombres_rollback usuarios_v1_rollback acl_funciones_anon_v1_rollback padron_acceso_rol_v1_b_legacy_cierre_total_rollback"
INS=$D/pending_review_usuarios_v1_PUBLICACION_instalacion_completa.sql
RB=$D/pending_review_usuarios_v1_PUBLICACION_rollback_completo.sql
MAN=$D/pending_review_usuarios_v1_PUBLICACION_MANIFIESTO.txt
{ echo "-- CardioLink · Gestión de usuarios V1 · INSTALACIÓN COMPLETA (GENERADO: no editar). NO EJECUTAR sin autorización expresa. Cada paso tiene su transacción, sus precondiciones y sus postcondiciones: si uno aborta, los anteriores ya quedaron aplicados y se retoma desde ese paso (o se revierte en orden inverso)."
  n=0; for f in $PASOS; do n=$((n+1)); echo; echo "-- ================= PASO $n · $f ================="; cat "$P$f.sql"; done; } > "$INS"
{ echo "-- CardioLink · Gestión de usuarios V1 · ROLLBACK COMPLETO en orden inverso (GENERADO: no editar). El rollback del maestro exige antes: SELECT set_config('cardiolink.rollback_confirmado','si',false);"
  n=0; for f in $ROLLBACKS; do n=$((n+1)); echo; echo "-- ================= ROLLBACK $n · $f ================="; cat "$P$f.sql"; done; } > "$RB"
{ echo "# MANIFIESTO del paquete de publicación (md5). Verificar antes de aplicar: md5 -q <archivo>"; for f in $PASOS $ROLLBACKS usuarios_v1_checks usuarios_v1_incr_nombres_checks usuarios_v1_sesiones_PROPUESTA_checks; do printf '%s  %s\n' "$(md5 -q "$P$f.sql")" "pending_review_$f.sql"; done
  printf '%s  %s\n' "$(md5 -q "$INS")" "$(basename "$INS")"; printf '%s  %s\n' "$(md5 -q "$RB")" "$(basename "$RB")"
  printf '%s  %s\n' "$(shasum -a 256 supabase/functions/admin-users/core.mjs | cut -c1-64)" "supabase/functions/admin-users/core.mjs (sha256)"; printf '%s  %s\n' "$(shasum -a 256 supabase/functions/admin-users/index.ts | cut -c1-64)" "supabase/functions/admin-users/index.ts (sha256)"; } > "$MAN"
echo "instalación: $(wc -l < "$INS") líneas · rollback: $(wc -l < "$RB") líneas · manifiesto: $(wc -l < "$MAN") entradas"
