#!/usr/bin/env bash
# minivps-alert.sh — deja constancia de una unidad que ha fallado.
# Lo invoca systemd vía OnFailure=minivps-alert@%n.service
#
# El journal rota; este fichero vive en un volumen y sobrevive a recrear el
# contenedor: es el historial que se mira cuando algo falló de madrugada.
set -uo pipefail
UNIT="${1:-desconocida}"
LOG=/var/lib/minivps/failures.log
mkdir -p /var/lib/minivps
printf '%s unidad=%s estado=%s\n' \
    "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$UNIT" \
    "$(systemctl is-failed "$UNIT" 2>/dev/null || echo unknown)" >> "$LOG"
# También al journal con prioridad error, para que salga en `journalctl -p err`.
printf 'unidad fallida: %s\n' "$UNIT" | systemd-cat -t minivps-alert -p err || true
exit 0
