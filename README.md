# SOC Wazuh — scripts de operación y mantenimiento

Scripts en castellano para operar un SOC con **Wazuh 4.x** sin que el disco
te despierte un lunes: vigilante diario, retención mensual, limpieza de logs
y diagnóstico de solo lectura. Nacieron de un caso real —una cola de
vulnerabilidades que llenó el disco hasta tumbar manager e indexer— contado
y anonimizado en [`docs/caso-estudio-cola-vulnerabilidades.md`](docs/caso-estudio-cola-vulnerabilidades.md).

> Sin datos de ningún cliente: ni nombres, ni direcciones, ni claves.
> Todo lo configurable va con marcadores genéricos (`SERVIDOR`,
> `IP_DEL_MANAGER`, `USUARIO_INDEXER`…) que sustituyes en tu instalación.

## Qué incluye

| Script | Qué hace | ¿Borra algo? |
| --- | --- | --- |
| [`scripts/vigilar-wazuh.sh`](scripts/vigilar-wazuh.sh) | Avisa si el disco pasa del 80 % o la cola del indexer de 5 GB | No, solo lee y avisa |
| [`scripts/wazuh-retencion.sh`](scripts/wazuh-retencion.sh) | Política ISM de 30 días por API + purga de cola vieja acotada | Sí, con `--ejecutar` |
| [`scripts/limpiar-wazuh.sh`](scripts/limpiar-wazuh.sh) | Logs de alertas/archivo y GC del indexer con más de 30 días | Sí, con `--ejecutar` |
| [`scripts/diagnosticar-wazuh.sh`](scripts/diagnosticar-wazuh.sh) | Foto completa de solo lectura cuando «no entra por web» | No |

Los scripts que borran **simulan por defecto**: sin `--ejecutar` solo listan
lo que harían. Léelo antes de la primera ejecución real.

## Requisitos

- Wazuh 4.x instalado con paquetes y systemd (manager, indexer y dashboard;
  en nodos separados, cada script va en su nodo: vigilante y retención en el
  manager, retención ISM donde responda la API del indexer).
- Bash, `curl`, `find`, `df`, `du` y `logger` (vienen en cualquier
  Debian/Ubuntu/RHEL mínimo).
- Para la retención ISM: un usuario del indexer con permiso para gestionar
  políticas ISM. Su contraseña va en un archivo root-only, nunca en el script.

## Instalación

En el servidor del manager (`SERVIDOR`):

```bash
git clone https://github.com/Teutades/soc-wazuh.git
cd soc-wazuh
sudo install -m 0755 scripts/vigilar-wazuh.sh    /usr/local/bin/
sudo install -m 0755 scripts/wazuh-retencion.sh  /usr/local/bin/
sudo install -m 0755 scripts/limpiar-wazuh.sh    /usr/local/bin/
sudo install -m 0755 scripts/diagnosticar-wazuh.sh /usr/local/bin/
```

Credenciales de la API del indexer, solo legibles por root:

```bash
sudo install -m 0600 /dev/null /etc/wazuh-retencion.env
sudo tee /etc/wazuh-retencion.env >/dev/null <<'EOF'
WAZUH_INDEXER_USER=USUARIO_INDEXER
WAZUH_INDEXER_PASS=CONTRASENA_DEL_INDEXER
URL_INDEXER=https://127.0.0.1:9200
EOF
sudo chmod 600 /etc/wazuh-retencion.env
```

Si el indexer vive en otro nodo, `URL_INDEXER=https://IP_DEL_INDEXER:9200`
y el 9200 accesible solo desde el manager, nunca desde internet.

## Primera ejecución: simular, leer, ejecutar

```bash
sudo vigilar-wazuh.sh                 # foto de disco y cola, sin tocar nada
sudo wazuh-retencion.sh               # simulación: qué índices y cola tocaría
sudo limpiar-wazuh.sh                 # simulación: qué logs borraría
sudo diagnosticar-wazuh.sh            # informe de solo lectura en ./wazuh-diagnostico-*.txt
```

Cuando la simulación te cuadre:

```bash
sudo wazuh-retencion.sh --ejecutar --parar-manager
sudo limpiar-wazuh.sh --ejecutar --con-journal
```

`--parar-manager` para el manager, purga la cola vieja y lo rearranca
verificando después todos los demonios y la salud del clúster por API.
Sin esa opción, la cola no se toca.

## Cron propuesto

Archivos listos en [`cron/`](cron/):

```bash
sudo install -m 0644 cron/vigilar-wazuh.cron   /etc/cron.d/vigilar-wazuh
sudo install -m 0644 cron/wazuh-retencion.cron /etc/cron.d/wazuh-retencion
sudo install -m 0644 cron/limpiar-wazuh.cron   /etc/cron.d/limpiar-wazuh
```

- **Vigilante**: diario a las 07:30. Avisa en el journal
  (`journalctl -t vigilar-wazuh`) si el disco o la cola pasan el umbral.
- **Retención**: día 1 a las 06:00, con `--ejecutar --parar-manager`.
- **Limpieza de logs**: día 1 a las 05:00, con `--ejecutar --con-journal`.

## Configuración

| Variable | Defecto | Para qué |
| --- | --- | --- |
| `UMBRAL_DISCO` | `80` | % de disco que dispara el aviso del vigilante |
| `UMBRAL_COLA_MB` | `5120` | MB de cola que disparan el aviso |
| `DIAS` | `30` | Retención de índices, cola y logs |
| `URL_INDEXER` | `https://127.0.0.1:9200` | API del indexer |
| `ARCHIVO_ENTORNO` | `/etc/wazuh-retencion.env` | Dónde viven las credenciales |

## Alcance exacto de borrado

Para que nadie tenga que fiarse: esto es todo lo que se borra, y nada más.

- **Índices**: la política ISM borra `wazuh-alerts-*` y `wazuh-archives-*`
  con más de `DIAS` días. Es el mecanismo propio del indexer; no se tocan
  archivos de índices a mano.
- **Cola**: archivos (`-type f`) con más de `DIAS` días solo dentro de
  `/var/ossec/queue/indexer` y `/var/ossec/queue/vd`. Nunca directorios,
  nunca directorios vacíos y nunca otros directorios de trabajo del manager
  (`queue/fts`, `queue/db`…): los demonios los necesitan para arrancar
  aunque parezcan vacíos. Borrarlos tumba `wazuh-analysisd`; está aprendido
  a la mala y documentado en el caso de estudio.
- **Logs**: archivos con más de `DIAS` días en `/var/ossec/logs/alerts`,
  `/var/ossec/logs/archives` y `gc.log.*` de `/var/log/wazuh-indexer`.
- **Nunca**: configuración, certificados, bases de datos de agentes,
  índices a mano ni colas de otros módulos.

Ojo con la cola: es trabajo sin procesar, no basura. Si crece, el problema
es que el manager no entrega al indexer; purgar lo viejo sin arreglar la
entrega solo esconde el síntoma. Por eso el vigilante avisa antes.

## Agentes desde otra sede (resumen)

Puertos que necesitan los agentes contra el manager: **1514 TCP/UDP**
(comunicación) y **1515 TCP** (registro, solo al enrolar). Nunca abras
55000, 9200 ni el dashboard a internet: esos van por VPN.

Con IP estática en ambas sedes y pfSense, dos vías sin unir las redes:

1. **NAT filtrado**: port forward de 1514/1515 solo desde la IP pública de
   la otra sede, clave de registro en authd y cerrar el 1515 tras enrolar.
   Todos los agentes de esa sede quedan cubiertos por su única IP pública.
2. **Túnel acotado por destino**: selectores /32 y reglas en la interfaz del
   túnel que solo permitan agentes → `IP_DEL_MANAGER` en 1514/1515 y
   bloqueen todo lo demás en ambos sentidos. Así ninguna red entra en la otra.

## Verificación

```bash
journalctl -t vigilar-wazuh --since today      # avisos del vigilante
sudo /var/ossec/bin/wazuh-control status       # todos los demonios
curl -k -u USUARIO_INDEXER https://127.0.0.1:9200/_cluster/health
df -h / && sudo du -sh /var/ossec/queue/indexer /var/ossec/queue/vd
```

En nodo único, salud `yellow` con réplicas sin asignar es normal; `red` no.

## Desinstalación

```bash
sudo rm /usr/local/bin/vigilar-wazuh.sh /usr/local/bin/wazuh-retencion.sh \
        /usr/local/bin/limpiar-wazuh.sh /usr/local/bin/diagnosticar-wazuh.sh
sudo rm /etc/cron.d/vigilar-wazuh /etc/cron.d/wazuh-retencion /etc/cron.d/limpiar-wazuh
sudo rm /etc/wazuh-retencion.env
```

La política ISM ya creada sigue en el indexer; si quieres retirarla,
bórrala desde la API o el dashboard. Los índices ya borrados no vuelven:
ajusta `DIAS` a tu obligación de conservación antes de ejecutar.

## Avisos de seguridad

- Prueba primero en una máquina virtual o en un nodo de laboratorio.
- Las credenciales solo en `/etc/wazuh-retencion.env` con permisos 600.
  Nunca en el script, en el cron ni en el chat.
- El informe de `diagnosticar-wazuh.sh` puede contener rutas y estados
  internos: revísalo antes de compartirlo fuera de tu equipo.
- Validación de estos scripts: sintaxis (`bash -n`), shellcheck y
  simulaciones; el comportamiento contra tu clúster concreto lo confirmas
  tú con la simulación previa. Ningún script de mantenimiento sustituye a
  las copias de seguridad.

## Autor

gitmaster — Sistemas127, desde el Norte Verde.
Licencia MIT: úsalo, adáptalo y comparte las mejoras.
