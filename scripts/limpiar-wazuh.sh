#!/usr/bin/env bash
# Limpieza mensual de logs de Wazuh 4.x.
# Por defecto NO borra: muestra lo que borraría. Para borrar: --ejecutar
# Alcance exacto de borrado (solo archivos, nunca directorios):
#   - /var/ossec/logs/alerts/*  y /var/ossec/logs/archives/* con más de N días
#   - /var/log/wazuh-indexer/gc.log.* con más de N días
# Nunca toca índices, colas, configuración, certificados ni bases de datos.
# Versión: 1.0.0
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

VERSION="1.0.0"
DIAS="${DIAS:-30}"
EJECUTAR=0
CON_JOURNAL=0
CON_APT=0

uso() {
  cat <<'EOF'
Uso: limpiar-wazuh.sh [--ejecutar] [--con-journal] [--con-apt] [--ayuda]

  Sin --ejecutar  Solo lista lo que se borraría (modo seguro por defecto).
  --ejecutar      Borra los archivos listados.
  --con-journal   Añade journalctl --vacuum-time=<DIAS>d (solo con --ejecutar).
  --con-apt       Añade apt-get clean (solo con --ejecutar, sistemas Debian/Ubuntu).

Variables de entorno:
  DIAS            Antigüedad mínima en días (defecto: 30)
EOF
}

for arg in "$@"; do
  case "$arg" in
    --ejecutar) EJECUTAR=1 ;;
    --con-journal) CON_JOURNAL=1 ;;
    --con-apt) CON_APT=1 ;;
    --ayuda|-h) uso; exit 0 ;;
    *) echo "Opción no reconocida: $arg" >&2; uso >&2; exit 2 ;;
  esac
done

case "$DIAS" in
  ''|*[!0-9]*) echo "DIAS debe ser un número entero: $DIAS" >&2; exit 2 ;;
esac

if [ "$EJECUTAR" -eq 1 ] && [ "$(id -u)" -ne 0 ]; then
  echo "Para borrar hay que ejecutar como root (sudo)." >&2
  exit 2
fi

total=0
procesar() {
  # $1 = descripción, resto = argumentos de find ya acotados
  local descripcion="$1"
  shift
  local lista cuenta
  lista="$(find "$@" -type f -mtime +"$DIAS" -print 2>/dev/null)"
  if [ -z "$lista" ]; then
    printf '%s: nada con más de %s días\n' "$descripcion" "$DIAS"
    return 0
  fi
  cuenta="$(printf '%s\n' "$lista" | wc -l)"
  total=$((total + cuenta))
  printf '%s: %s archivos con más de %s días\n' "$descripcion" "$cuenta" "$DIAS"
  printf '%s\n' "$lista" | head -n 20
  if [ "$cuenta" -gt 20 ]; then
    printf '  … y %s más\n' "$((cuenta - 20))"
  fi
  if [ "$EJECUTAR" -eq 1 ]; then
    find "$@" -type f -mtime +"$DIAS" -delete 2>/dev/null
    printf '  borrados.\n'
  fi
}

printf 'limpiar-wazuh %s — %s (DIAS=%s)\n' "$VERSION" \
  "$([ "$EJECUTAR" -eq 1 ] && echo 'EJECUTANDO borrado' || echo 'simulación, no se borra nada')" "$DIAS"

[ -d /var/ossec/logs/alerts ]   && procesar "Logs de alertas"  /var/ossec/logs/alerts
[ -d /var/ossec/logs/archives ] && procesar "Logs de archivo"  /var/ossec/logs/archives
[ -d /var/log/wazuh-indexer ]   && procesar "Logs GC del indexer" /var/log/wazuh-indexer -name 'gc.log.*'

if [ "$EJECUTAR" -eq 1 ] && [ "$CON_JOURNAL" -eq 1 ] && command -v journalctl >/dev/null 2>&1; then
  journalctl --vacuum-time="${DIAS}d" || true
fi
if [ "$EJECUTAR" -eq 1 ] && [ "$CON_APT" -eq 1 ] && command -v apt-get >/dev/null 2>&1; then
  apt-get clean || true
fi

df -h / | tail -n 1
if command -v logger >/dev/null 2>&1; then
  logger -t limpiar-wazuh -- "limpieza $VERSION: ejecutar=$EJECUTAR dias=$DIAS archivos=$total" || true
fi
printf 'Total: %s archivos %s.\n' "$total" "$([ "$EJECUTAR" -eq 1 ] && echo 'borrados' || echo 'que se borrarían con --ejecutar')"
exit 0
