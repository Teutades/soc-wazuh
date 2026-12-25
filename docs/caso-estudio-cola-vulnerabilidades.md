# Caso de estudio: la cola de vulnerabilidades que llenó el disco

Caso real, anonimizado: sin cliente, sin direcciones y sin nombres de equipo.
Sirve para reconocer el patrón antes de reinstalar nada.

## Síntomas

- Un Wazuh 4.x al que «cada pocos meses» no se podía entrar por web.
  La solución aplicada hasta entonces era reinstalar, y funcionaba… unos meses.
- El dashboard respondía a veces y otras no; otra persona sí podía entrar.
- La API del manager aparecía offline en el dashboard.

## Diagnóstico, en orden

```text
df -h /                         → raíz al 100 %, 0 disponibles
du /var                         → casi todo el disco estaba en /var
du /var/ossec                   → el manager, no los índices
du /var/ossec/queue             → la cola se llevaba la mayor parte
du /var/ossec/queue/indexer     → estados de vulnerabilidades sin entregar
du /var/ossec/queue/vd          → feed de vulnerabilidades acumulado
```

Entre la cola de estados de vulnerabilidades
(`queue/indexer/wazuh-states-vulnerabilities-*`) y el feed
(`queue/vd/feed`) sumaban decenas de GB: el manager llevaba tiempo sin
entregar esos eventos al indexer y los encolaba en disco hasta llenarlo.
Con el disco al 100 %, manager e indexer no podían escribir y caían;
el dashboard quedaba vivo pero sin nadie detrás. Reinstalar solo
reiniciaba la cuenta atrás.

Causas que se sumaron:

1. **Sin retención**: índices y colas crecían sin límite ni política ISM.
2. **Heap del indexer mínimo** (1 GB en una máquina con RAM de sobra):
   el recolector de basura trabajaba sin parar y el indexer se ahogaba.
3. **Permisos**: un directorio de trabajo del indexer pertenecía a root
   con permisos cerrados y el servicio no podía ni configurar sus logs.
4. **Sin vigilancia**: nadie miraba disco ni cola hasta que la web caía.

## Recuperación sin reinstalar

1. Purgar solo lo regenerable con los servicios caídos: la cola de estados
   de vulnerabilidades y el feed (se regeneran con un escaneo nuevo).
   Alertas e índices, intactos. El disco bajó del 100 % a menos del 40 %.
2. Corregir propietario y permisos del directorio del indexer.
3. Subir el heap del indexer a un tamaño acorde a la RAM (8 GB en aquel caso).
4. Arrancar en orden —indexer, manager, dashboard— y esperar a que el
   clúster termine de levantar: `yellow` en nodo único es normal.
5. Cambiar la contraseña de administración que se había expuesto durante
   el diagnóstico. Si una clave aparece donde no debe, se cambia, no se discute.

## La lección que costó un demonio

Al automatizar la purga mensual de cola, una primera versión borraba
también los directorios vacíos dentro de `queue/`. Borró `queue/fts`,
un directorio de trabajo que `wazuh-analysisd` necesita para arrancar,
y la API volvió a caer con el manager «en marcha».

Reglas que salieron de ahí y que aplican los scripts de este repo:

- Purgar solo archivos (`-type f`), solo en directorios nombrados
  (`queue/indexer` y `queue/vd`), solo por antigüedad.
- Nunca borrar directorios vacíos dentro de directorios de trabajo.
- Tras cualquier limpieza, verificar **todos** los demonios y la API,
  no solo que la unidad principal figure activa.
- Simulación por defecto: listar antes de borrar, siempre.

## Prevención instalada

- Vigilante diario de disco y cola con aviso en el journal.
- Retención ISM de 30 días para `wazuh-alerts-*` y `wazuh-archives-*`.
- Limpieza mensual de logs y purga acotada de cola vieja.
- Heap del indexer dimensionado y permisos revisados.

La moraleja: un SOC que no se vigila a sí mismo acaba siendo el incidente.
