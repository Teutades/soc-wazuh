#!/usr/bin/env bash
# Diagnóstico de solo lectura para Wazuh 4.x (paquetes systemd).
# No reinicia servicios, no borra índices y no cambia configuración.
# Versión: 1.0.0 (2026-12-23)

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
umask 077

VERSION="1.0.0"
WRITE_FILE=1

case "${1:-}" in
  --sin-archivo)
    WRITE_FILE=0
    ;;
  --help|-h)
    cat <<'EOF'
Uso:
  sudo bash diagnosticar-wazuh.sh
  sudo bash diagnosticar-wazuh.sh --sin-archivo

Recoge, sin modificar nada: estado y reinicios de servicios, puertos en escucha,
respuesta local del dashboard/indexer, disco, memoria, caducidad de certificados,
configuración de escucha no secreta, cortafuegos y errores recientes relevantes.
Por defecto guarda la salida en ./wazuh-diagnostico-FECHA.txt con permisos 600.
EOF
    exit 0
    ;;
  "")
    ;;
  *)
    echo "Opción no reconocida: $1" >&2
    echo "Prueba: bash diagnosticar-wazuh.sh --help" >&2
    exit 2
    ;;
esac

section() {
  printf '\n===== %s =====\n' "$1"
}

have() {
  command -v "$1" >/dev/null 2>&1
}

run_limited() {
  local seconds="$1"
  shift
  if have timeout; then
    timeout "$seconds" "$@" 2>&1 || true
  else
    "$@" 2>&1 || true
  fi
}

diagnose() {
  local service state enabled cert enddate code
  local dashboard_code="sin-respuesta"
  local indexer_code="sin-respuesta"
  local root_use="?"
  local indexer_use="?"

  echo "Diagnóstico Wazuh $VERSION — solo lectura"
  echo "Fecha: $(date -Is 2>/dev/null || date)"
  if [ "$(id -u)" -ne 0 ]; then
    echo "AVISO: no se ejecuta como root; certificados, logs y cortafuegos pueden quedar incompletos."
  fi

  section "Sistema"
  if [ -r /etc/os-release ]; then
    grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release || true
  fi
  uname -a
  uptime || true
  section "Servicios"
  for service in wazuh-manager wazuh-indexer wazuh-dashboard filebeat; do
    if have systemctl && systemctl list-unit-files "$service.service" --no-legend 2>/dev/null | grep -q "^$service\.service"; then
      state="$(systemctl is-active "$service" 2>/dev/null || true)"
      enabled="$(systemctl is-enabled "$service" 2>/dev/null || true)"
      echo "$service: estado=${state:-desconocido} arranque=${enabled:-desconocido}"
      systemctl show "$service" \
        -p MainPID -p NRestarts -p ExecMainStartTimestamp -p MemoryCurrent -p LimitNOFILE \
        --no-pager 2>/dev/null || true
    else
      echo "$service: unidad no encontrada (puede ser Docker, otro nodo o no estar instalado)"
    fi
  done

  section "Puertos en escucha"
  if have ss; then
    ss -lntp 2>/dev/null | grep -E ':(443|9200|55000|1514|1515)[[:space:]]' || \
      echo "No se ven escuchas TCP en 443, 9200, 55000, 1514 ni 1515."
  elif have netstat; then
    netstat -lntp 2>/dev/null | grep -E ':(443|9200|55000|1514|1515)[[:space:]]' || true
  else
    echo "No hay ss ni netstat."
  fi

  section "Respuesta local (sin credenciales)"
  if have curl; then
    dashboard_code="$(curl -k -s -o /dev/null -w '%{http_code} tiempo=%{time_total}s' --connect-timeout 3 --max-time 8 https://127.0.0.1/ 2>/dev/null || true)"
    indexer_code="$(curl -k -s -o /dev/null -w '%{http_code} tiempo=%{time_total}s' --connect-timeout 3 --max-time 8 https://127.0.0.1:9200/ 2>/dev/null || true)"
    [ -n "$dashboard_code" ] || dashboard_code="000 tiempo=sin-respuesta"
    [ -n "$indexer_code" ] || indexer_code="000 tiempo=sin-respuesta"
    echo "Dashboard https://127.0.0.1/ -> $dashboard_code"
    echo "Indexer   https://127.0.0.1:9200/ -> $indexer_code (401 sin credenciales es normal si responde)"
  else
    echo "curl no está instalado."
  fi

  section "Disco y memoria"
  local -a df_paths=(/)
  [ -d /var/lib/wazuh-indexer ] && df_paths+=(/var/lib/wazuh-indexer)
  [ -d /var/ossec ] && df_paths+=(/var/ossec)
  df -hT "${df_paths[@]}"
  root_use="$(df -P / 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
  if [ -d /var/lib/wazuh-indexer ]; then
    indexer_use="$(df -P /var/lib/wazuh-indexer 2>/dev/null | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
  fi
  echo "Uso detectado: raíz=${root_use:-?}% partición-indexer=${indexer_use:-?}%"
  echo "Tamaños aproximados (máx. 25 s cada uno):"
  [ -d /var/lib/wazuh-indexer ] && run_limited 25 du -x -sh /var/lib/wazuh-indexer
  [ -d /var/ossec ] && run_limited 25 du -x -sh /var/ossec
  free -h 2>/dev/null || true
  if [ -r /proc/sys/vm/max_map_count ]; then
    echo "vm.max_map_count=$(cat /proc/sys/vm/max_map_count)"
  fi
  if [ -r /etc/wazuh-indexer/jvm.options ]; then
    echo "Heap configurado en /etc/wazuh-indexer/jvm.options:"
    grep -E '^-Xm[sx]' /etc/wazuh-indexer/jvm.options || true
  fi

  section "Certificados (solo fechas, sin claves)"
  if have openssl; then
    local cert_found=0
    for cert in /etc/wazuh-dashboard/certs/*.pem /etc/wazuh-indexer/certs/*.pem; do
      [ -f "$cert" ] || continue
      # Algunos .pem pueden ser claves; openssl x509 simplemente fallará en esos.
      if enddate="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null)"; then
        cert_found=1
        printf '%s  %s' "$cert" "$enddate"
        if openssl x509 -in "$cert" -noout -checkend 0 >/dev/null 2>&1; then
          if openssl x509 -in "$cert" -noout -checkend 2592000 >/dev/null 2>&1; then
            echo "  [vigente >30 días]"
          else
            echo "  [CADUCA EN <=30 DÍAS]"
          fi
        else
          echo "  [CADUCADO]"
        fi
      fi
    done
    [ "$cert_found" -eq 1 ] || echo "No se encontraron certificados .pem en las rutas habituales."
  else
    echo "openssl no está instalado."
  fi

  section "Configuración de escucha (sin contraseñas)"
  if [ -r /etc/wazuh-dashboard/opensearch_dashboards.yml ]; then
    echo "-- /etc/wazuh-dashboard/opensearch_dashboards.yml"
    grep -E '^[[:space:]]*(server\.host|server\.port|opensearch\.hosts|opensearch\.ssl\.verificationMode):' \
      /etc/wazuh-dashboard/opensearch_dashboards.yml || true
  fi
  if [ -r /etc/wazuh-indexer/opensearch.yml ]; then
    echo "-- /etc/wazuh-indexer/opensearch.yml"
    grep -E '^[[:space:]]*(network\.host|http\.port|discovery\.type|cluster\.name):' \
      /etc/wazuh-indexer/opensearch.yml || true
  fi

  section "Cortafuegos local"
  if have ufw; then
    run_limited 8 ufw status numbered
  fi
  if have firewall-cmd; then
    echo "firewalld: $(run_limited 5 firewall-cmd --state)"
    run_limited 8 firewall-cmd --list-all
  fi
  if ! have ufw && ! have firewall-cmd; then
    echo "No se detecta ufw ni firewalld; puede haber nftables/iptables o un cortafuegos externo."
  fi

  section "Docker (si existe)"
  if have docker; then
    run_limited 10 docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
  else
    echo "Docker no detectado."
  fi

  section "Errores recientes relevantes"
  if have journalctl; then
    for service in wazuh-dashboard wazuh-indexer wazuh-manager; do
      echo "-- $service (últimos 14 días, coincidencias)"
      run_limited 15 journalctl -u "$service" --since '-14 days' --no-pager -o short-iso 2>/dev/null | \
        grep -iE 'flood|read-only|disk usage|certificate.*(expired|verify)|expired.*certificate|outofmemory|java heap|econnrefused|unauthorized|unable to connect|not ready|fatal|error' | \
        tail -n 60 || true
    done
  fi
  for log in /var/log/wazuh-indexer/wazuh-indexer.log /var/log/wazuh-dashboard/opensearch_dashboards.log; do
    if [ -r "$log" ]; then
      echo "-- $log (coincidencias recientes)"
      run_limited 15 grep -iE 'flood|read-only|disk usage|certificate.*(expired|verify)|expired.*certificate|outofmemory|java heap|econnrefused|unauthorized|fatal|error' "$log" | tail -n 60 || true
    fi
  done

  section "Lectura rápida"
  code="${dashboard_code%% *}"
  case "$code" in
    200|301|302|401|403)
      echo "- El dashboard responde en local (HTTP $code). Si desde fuera no entra, mira primero VPN, DNS, NAT, IP pública, lista blanca y cortafuegos; no reinstales Wazuh por eso."
      ;;
    000|sin-respuesta)
      echo "- El dashboard no responde en local. Revisa servicio, puerto 443 y errores del dashboard/indexer en esta salida."
      ;;
    502|503|504)
      echo "- Hay respuesta local HTTP $code: el frontal responde, pero algún componente tras él no está listo; indexer y credenciales/certificados son los siguientes sospechosos."
      ;;
    *)
      echo "- Dashboard local: $dashboard_code. Interpreta ese código junto con servicios y logs."
      ;;
  esac

  if [ "${indexer_use:-0}" -ge 85 ] 2>/dev/null || [ "${root_use:-0}" -ge 85 ] 2>/dev/null; then
    echo "- Disco al 85 % o más: OpenSearch puede bloquear shards e índices; al 95 % aplica flood-stage y deja índices en solo lectura. Libera espacio o amplía disco antes de tocar otra cosa y define retención ISM."
  else
    echo "- El disco no aparece en zona de watermark (85 %/90 %/95 %) en esta foto; si el fallo es intermitente, compara cuando falle."
  fi
  echo "- Si otra persona entra y tú no, guarda hora exacta, dirección usada, red/VPN y mensaje del navegador: eso separa fallo del servidor de fallo de tu ruta de acceso."
  echo "- No pegues contraseñas. Revisa IPs/nombres internos antes de compartir el archivo fuera de tu equipo."
}

if [ "$WRITE_FILE" -eq 1 ]; then
  output="./wazuh-diagnostico-$(date +%Y%m%d-%H%M%S).txt"
  diagnose | tee "$output"
  chmod 600 "$output" 2>/dev/null || true
  echo
  echo "Salida guardada en: $output"
else
  diagnose
fi
