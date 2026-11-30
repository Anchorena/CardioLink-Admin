#!/bin/sh
# PRUEBA PREPARADA (NO EJECUTADA) · Storage con service_role por HTTP, DESDE EL SERVIDOR/estación del operador, sin exponer ni registrar la clave.
# REQUIERE AUTORIZACIÓN EXPLÍCITA: crea y elimina UN objeto sintético en el bucket de STAGING (qa5s/prueba-service-role.txt). No toca objetos reales. No crea endpoints ni modifica funciones, políticas ni configuración de Storage.
# Uso: sh tests/qa-usuarios-v1/storage-service-role-prueba.sh <project-ref-STAGING> <bucket>   (rechaza cualquier project-ref que no sea el de STAGING)
set -u
REF="${1:?project-ref}"; BUCKET="${2:?bucket}"
[ "$REF" = "yslhwdlzdknhskawqrtv" ] || { echo "ABORTA: sólo STAGING (yslhwdlzdknhskawqrtv)"; exit 2; }
URL="https://$REF.supabase.co"; OBJ="qa5s/prueba-service-role-$(date +%s).pdf"
# La clave se obtiene por la CLI autenticada del operador y vive SÓLO en una variable de este proceso: no se imprime, no se escribe en disco, no va en argumentos visibles (se pasa por stdin al cabezal con --config).
KEY=$(supabase projects api-keys --project-ref "$REF" --output json 2>/dev/null | python3 -I -c "import sys,json; k=[x['api_key'] for x in json.load(sys.stdin) if x.get('name')=='service_role']; print(k[0] if k else '')")
[ -n "$KEY" ] || { echo "ABORTA: no se pudo obtener la clave de servicio (sin mostrarla)"; exit 3; }
curl_s() { printf 'header = "Authorization: Bearer %s"\nheader = "apikey: %s"\n' "$KEY" "$KEY" | curl -s -K - "$@"; }   # -K - lee los encabezados desde stdin: la clave no aparece en `ps` ni en el historial
code() { curl_s -o /dev/null -w '%{http_code}' "$@"; }
echo "1) subir objeto sintético (service_role): $(curl_s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/pdf' --data 'sintetico' "$URL/storage/v1/object/$BUCKET/$OBJ")  (esperado 200)"
echo "2) leer con service_role: $(code "$URL/storage/v1/object/$BUCKET/$OBJ")  (esperado 200)"
echo "3) leer SIN clave ni sesión: $(curl -s -o /dev/null -w '%{http_code}' "$URL/storage/v1/object/authenticated/$BUCKET/$OBJ")  (esperado 400/401/404, nunca 200)"
echo "4) listar el prefijo sintético con service_role: $(curl_s -X POST -H 'Content-Type: application/json' -d '{"prefix":"qa5s/","limit":5}' "$URL/storage/v1/object/list/$BUCKET" | python3 -I -c "import sys,json; print(len(json.load(sys.stdin)), 'objeto(s)')")  (esperado >= 1)"
echo "5) eliminar el objeto sintético: $(code -X DELETE "$URL/storage/v1/object/$BUCKET/$OBJ")  (esperado 200)"
echo "6) comprobar que ya no existe: $(code "$URL/storage/v1/object/$BUCKET/$OBJ")  (esperado 400/404)"
unset KEY
echo "Fin. La clave nunca se imprimió. Verificar luego en el panel que no quedó el objeto qa5s/ y que el recuento de objetos reales no cambió."
