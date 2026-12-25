#!/usr/bin/env bash
# Retención mensual para Wazuh 4.x:
#   1) Política ISM por API: borra índices wazuh-alerts-* y wazuh-archives-*
#      con más de N días (mecanismo propio del indexer, no archivos a mano).
#   2) Purga de archivos de cola con más de N días SOLO en:
#        /var/ossec/queue/indexer   y   /var/ossec/queue/vd
#      Solo archivos (-type f). Nunca directorios, nunca directorios vacíos
#      y nunca otros directorios de trabajo del manager (queue/fts, queue/db…):
#      los demonios los necesitan para arrancar aunque parezcan vacíos.
# Por defecto NO cambia nada: muestra lo que haría. Para aplicar: --ejecutar
# La purga de cola exige además --parar-manager: para el manager, purga y
# lo rearranca, verificando después todos los demonios y la API.
# Versión: 1.0.0
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

VERSION="1.0.0"
DIAS="${DIAS:-30}"
EJECUTAR=0
PARAR_MANAGER=0
SOLO_ISM=0
ARCHIVO_ENTORNO="${ARCHIVO_ENTORNO:-/etc/wazuh-retencion.env}"
URL_INDEXER="${URL_INDEXER:-https://127.0.0.1:9200}"
NOMBRE_POLITICA="${NOMBRE_POLITICA:-wazuh-retencion-30d}"

uso() {
  cat <<'EOF'
Uso: wazuh-retencion.sh [--ejecutar] [--parar-manager] [--solo-ism] [--ayuda]

  Sin --ejecutar    Simulación: lista índices afectados y archivos de cola
                    que se purgarían. No cambia nada.
  --ejecutar        Crea/aplica la política ISM por API.
  --parar-manager   Además purga la cola vieja parando y rearrancando el
                    manager, con verificación final de demonios y API.
  --solo-ism        Solo la parte de índices, nunca la cola.

Configuración (archivo /etc/wazuh-retencion.env, permisos 600, o entorno):
  WAZUH_INDEXER_USER   Usuario del indexer con permiso ISM (obligatorio)
  WAZUH_INDEXER_PASS   Su contraseña (obligatoria; nunca en el script)
  URL_INDEXER          Defecto: https://127.0.0.1:9200
  DIAS                 Retención en días (defecto: 30)
EOF
}

for arg in "$@"; do
  case "$arg" in
    --ejecutar) EJECUTAR=1 ;;
    --parar-manager) PARAR_MANAGER=1 ;;
    --solo-ism) SOLO_ISM=1 ;;
    --ayuda|-h) uso; exit 0 ;;
    *) echo "Opción no reconocida: $arg" >&2; uso >&2; exit 2 ;;
  esac
done

case "$DIAS" in
  ''|*[!0-9]*) echo "DIAS debe ser un número entero: $DIAS" >&2; exit 2 ;;
esac

# Cargar credenciales desde archivo root-only si existe (sin imprimirlas).
if [ -r "$ARCHIVO_ENTORNO" ]; then
  # shellcheck disable=SC1090
  . "$ARCHIVO_ENTORNO"
fi
WAZUH_INDEXER_USER="${WAZUH_INDEXER_USER:-}"
WAZUH_INDEXER_PASS="${WAZUH_INDEXER_PASS:-}"

if [ "$EJECUTAR" -eq 1 ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "Para ejecutar hay que ser root (sudo)." >&2
    exit 2
  fi
  if [ -z "$WAZUH_INDEXER_USER" ] || [ -z "$WAZUH_INDEXER_PASS" ]; then
    echo "Faltan WAZUH_INDEXER_USER / WAZUH_INDEXER_PASS en $ARCHIVO_ENTORNO (600) o en el entorno." >&2
    exit 2
  fi
  command -v curl >/dev/null 2>&1 || { echo "curl no está instalado." >&2; exit 2; }
fi

api() {
  # $1 método, $2 ruta, $3 cuerpo JSON opcional. Imprime código HTTP.
  local metodo="$1" ruta="$2" cuerpo="${3:-}"
  if [ -n "$cuerpo" ]; then
    curl -k -s -o /tmp/wazuh-retencion-respuesta.json -w '%{http_code}' \
      --connect-timeout 5 --max-time 60 \
      -u "$WAZUH_INDEXER_USER:$WAZUH_INDEXER_PASS" \
      -X "$metodo" "$URL_INDEXER$ruta" \
      -H 'Content-Type: application/json' -d "$cuerpo"
  else
    curl -k -s -o /tmp/wazuh-retencion-respuesta.json -w '%{http_code}' \
      --connect-timeout 5 --max-time 60 \
      -u "$WAZUH_INDEXER_USER:$WAZUH_INDEXER_PASS" \
      -X "$metodo" "$URL_INDEXER$ruta"
  fi
}

printf 'wazuh-retencion %s — %s (DIAS=%s, indexer %s)\n' "$VERSION" \
  "$([ "$EJECUTAR" -eq 1 ] && echo 'EJECUTANDO' || echo 'simulación, no se cambia nada')" \
  "$DIAS" "$URL_INDEXER"

# --- 1) Política ISM -------------------------------------------------------
politica="$(cat <<JSON
{
  "policy": {
    "description": "Borra indices de Wazuh con mas de $DIAS dias",
    "default_state": "retencion",
    "states": [
      {
        "name": "retencion",
        "actions": [],
        "transitions": [
          { "state_name": "borrar", "conditions": { "min_index_age": "${DIAS}d" } }
        ]
      },
      {
        "name": "borrar",
        "actions": [ { "delete": {} } ],
        "transitions": []
      }
    ],
    "ism_template": [
      { "index_patterns": ["wazuh-alerts-*", "wazuh-archives-*"], "priority": 200 }
    ]
  }
}
JSON
)"

if [ "$EJECUTAR" -eq 1 ]; then
  codigo="$(api PUT "/_plugins/_ism/policies/$NOMBRE_POLITICA" "$politica")"
  printf 'Política ISM %s: HTTP %s\n' "$NOMBRE_POLITICA" "$codigo"
  case "$codigo" in
    200|201) ;;
    *) echo "La API rechazó la política; respuesta en /tmp/wazuh-retencion-respuesta.json" >&2; exit 1 ;;
  esac
  for patron in 'wazuh-alerts-*' 'wazuh-archives-*'; do
    codigo="$(api POST "/_plugins/_ism/add/$patron" "{\"policy_id\": \"$NOMBRE_POLITICA\"}")"
    printf 'Aplicar a %s: HTTP %s\n' "$patron" "$codigo"
  done
else
  printf 'Se crearía la política ISM %s (borrar wazuh-alerts-* y wazuh-archives-* a los %s días)\n' \
    "$NOMBRE_POLITICA" "$DIAS"
  printf 'y se aplicaría también a los índices ya existentes.\n'
fi

# --- 2) Cola vieja (solo archivos, solo dos directorios) -------------------
if [ "$SOLO_ISM" -eq 0 ]; then
  for dir in /var/ossec/queue/indexer /var/ossec/queue/vd; do
    if [ -d "$dir" ]; then
      cuenta="$(find "$dir" -type f -mtime +"$DIAS" -print 2>/dev/null | wc -l)"
      printf 'Cola %s: %s archivos con más de %s días\n' "$dir" "$cuenta" "$DIAS"
    else
      printf 'Cola %s: no existe en este nodo\n' "$dir"
    fi
  done

  if [ "$EJECUTAR" -eq 1 ] && [ "$PARAR_MANAGER" -eq 1 ]; then
    echo "Parando wazuh-manager para purgar la cola…"
    systemctl stop wazuh-manager
    for dir in /var/ossec/queue/indexer /var/ossec/queue/vd; do
      if [ -d "$dir" ]; then
        find "$dir" -type f -mtime +"$DIAS" -delete
      fi
    done
    echo "Rearrancando wazuh-manager…"
    systemctl start wazuh-manager
    sleep 5
    # Verificación completa: no basta con que el servicio principal viva.
    if [ -x /var/ossec/bin/wazuh-control ]; then
      /var/ossec/bin/wazuh-control status || true
    fi
    systemctl is-active wazuh-manager wazuh-indexer wazuh-dashboard || true
    codigo="$(api GET '/_cluster/health')"
    printf 'Salud del clúster por API: HTTP %s\n' "$codigo"
  elif [ "$EJECUTAR" -eq 1 ]; then
    echo "Cola no purgada: falta --parar-manager (la purga con el manager vivo no es segura)."
  fi
fi

if command -v logger >/dev/null 2>&1; then
  logger -t wazuh-retencion -- "retencion $VERSION: ejecutar=$EJECUTAR parar_manager=$PARAR_MANAGER dias=$DIAS" || true
fi
exit 0
