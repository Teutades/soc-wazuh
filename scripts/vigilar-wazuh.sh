#!/usr/bin/env bash
# Vigilante diario de disco y cola para Wazuh 4.x.
# Solo lee y avisa: no borra nada ni reinicia servicios.
# Versión: 1.0.0
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

VERSION="1.0.0"
UMBRAL_DISCO="${UMBRAL_DISCO:-80}"          # % de uso de la raíz
UMBRAL_COLA_MB="${UMBRAL_COLA_MB:-5120}"    # MB en la cola del indexer
RUTA_COLA="${RUTA_COLA:-/var/ossec/queue/indexer}"
RUTA_DISCO="${RUTA_DISCO:-/}"

uso() {
  cat <<'EOF'
Uso: vigilar-wazuh.sh [--ayuda]

Variables de entorno opcionales:
  UMBRAL_DISCO    Porcentaje de disco que dispara el aviso (defecto: 80)
  UMBRAL_COLA_MB  Tamaño de la cola en MB que dispara el aviso (defecto: 5120)
  RUTA_COLA       Cola a vigilar (defecto: /var/ossec/queue/indexer)
  RUTA_DISCO      Ruta cuyo sistema de archivos se vigila (defecto: /)

Código de salida: 0 sin avisos, 1 con avisos, 2 error de uso.
EOF
}

case "${1:-}" in
  --ayuda|-h) uso; exit 0 ;;
  "") ;;
  *) echo "Opción no reconocida: $1" >&2; uso >&2; exit 2 ;;
esac

avisos=0
avisar() {
  avisos=1
  printf 'AVISO: %s\n' "$1"
  if command -v logger >/dev/null 2>&1; then
    logger -t vigilar-wazuh -- "$1" || true
  fi
}

uso_disco="$(df -P "$RUTA_DISCO" 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
if [ -n "${uso_disco:-}" ]; then
  printf 'Disco %s: %s %% usado (umbral %s %%)\n' "$RUTA_DISCO" "$uso_disco" "$UMBRAL_DISCO"
  if [ "$uso_disco" -ge "$UMBRAL_DISCO" ]; then
    avisar "disco $RUTA_DISCO al $uso_disco % (umbral $UMBRAL_DISCO %)"
  fi
else
  avisar "no se pudo leer el uso de disco de $RUTA_DISCO"
fi

if [ -d "$RUTA_COLA" ]; then
  cola_mb="$(du -sm "$RUTA_COLA" 2>/dev/null | awk '{print $1}')"
  if [ -n "${cola_mb:-}" ]; then
    printf 'Cola %s: %s MB (umbral %s MB)\n' "$RUTA_COLA" "$cola_mb" "$UMBRAL_COLA_MB"
    if [ "$cola_mb" -ge "$UMBRAL_COLA_MB" ]; then
      avisar "cola $RUTA_COLA con $cola_mb MB (umbral $UMBRAL_COLA_MB MB): el manager puede no estar entregando eventos al indexer"
    fi
  else
    avisar "no se pudo medir la cola $RUTA_COLA"
  fi
else
  printf 'Cola %s: no existe en este nodo (¿manager en otro equipo?)\n' "$RUTA_COLA"
fi

printf 'vigilar-wazuh %s: %s\n' "$VERSION" "$([ "$avisos" -eq 0 ] && echo 'sin avisos' || echo 'con avisos, revisa el journal: journalctl -t vigilar-wazuh')"
exit "$avisos"
