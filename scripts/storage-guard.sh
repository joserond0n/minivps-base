#!/usr/bin/env bash
# storage-guard.sh — presupuesto de disco para datos (no logs) dentro del contenedor.
#
# Vigila las raíces donde vive el estado: /home (usuarios), /srv (proyectos),
# /opt (aplicaciones) y /var/lib (servicios). No borra nada: los datos del cliente
# no se tocan por política. Avisa, ordena a los mayores consumidores y sale 1 para
# que `systemctl status` lo muestre.
#
#   STORAGE_BUDGET_MB=8192   presupuesto total (por defecto 8 GB)
#   STORAGE_ENFORCE=0        si 1, además escribe un AVIso en el journal con prioridad
#
# Los logs tienen su propio guardián (log-guard.sh) con retención de 90 días.
set -uo pipefail

BUDGET_MB="${STORAGE_BUDGET_MB:-8192}"
ROOTS="/home /srv /opt /var/lib"
STATE_DIR=/var/lib/minivps
LOG="$STATE_DIR/storage-guard.log"

log() { printf '[storage-guard] %s\n' "$*"; }
mkdir -p "$STATE_DIR"

declare -A mb
total=0
for r in $ROOTS; do
    [ -d "$r" ] || continue
    kb=$(du -sk "$r" 2>/dev/null | awk '{print $1}')
    mb[$r]=$(( ${kb:-0} / 1024 ))
    total=$(( total + mb[$r] ))
done

line="$(date -u '+%Y-%m-%dT%H:%M:%SZ') total=${total}MB budget=${BUDGET_MB}MB"
for r in $ROOTS; do [ -n "${mb[$r]:-}" ] && line="$line $r=${mb[$r]}MB"; done
printf '%s\n' "$line" >> "$LOG"

# Los cinco mayores consumidores de cada raíz: sin esto el aviso no es accionable.
if [ "$total" -gt "$BUDGET_MB" ]; then
    log "FALLO: datos en ${total} MB > presupuesto ${BUDGET_MB} MB"
    for r in $ROOTS; do
        [ -d "$r" ] || continue
        echo "-- $r (${mb[$r]:-0} MB) top 5:"
        du -sh "$r"/* 2>/dev/null | sort -rh | head -5 | sed 's/^/   /'
    done
    exit 1
fi

pct=$(( total * 100 / (BUDGET_MB > 0 ? BUDGET_MB : 1) ))
if [ "$pct" -ge 80 ]; then
    log "AVISO: datos en ${total} MB (${pct}% de ${BUDGET_MB} MB)"
    du -sh "$ROOTS" 2>/dev/null | sort -rh | head -5 | sed 's/^/   /'
else
    log "datos en ${total} MB (${pct}% de ${BUDGET_MB} MB)"
fi
exit 0
