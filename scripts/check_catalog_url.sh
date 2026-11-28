#!/bin/sh
# Comprueba la dirección del manifiesto del catálogo (CATALOG_MANIFEST_URL) durante la compilación.
# Sin ella, la app publicada nunca descarga catálogos nuevos. En un .xcconfig «//» inicia un comentario:
# «https://ejemplo» queda como «https:» si no se escribe «https:/$()/ejemplo».
# Al archivar Release (ACTION=install) es un error; en las compilaciones normales, solo un aviso.
set -eu
url="${CATALOG_MANIFEST_URL:-}"
message=""
case "$url" in
  https:|https:/|http:|http:/)
    message="CATALOG_MANIFEST_URL quedó cortada en «$url»: en un .xcconfig «//» inicia un comentario. Escribe https:/\$()/servidor/…" ;;
esac
if [ -z "$message" ] && [ "${CONFIGURATION:-}" = Release ]; then
  case "$url" in
    https://?*) ;;
    "") message="CATALOG_MANIFEST_URL está vacía: la app no podrá actualizar el catálogo. Defínela en Config/Release.local.xcconfig." ;;
    *) message="CATALOG_MANIFEST_URL debe usar HTTPS en Release (ahora es «$url»)." ;;
  esac
fi
[ -z "$message" ] && exit 0
if [ "${CONFIGURATION:-}" = Release ] && [ "${ACTION:-build}" = install ]; then
  echo "error: $message"
  exit 1
fi
echo "warning: $message"
