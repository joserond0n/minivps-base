#!/usr/bin/env bash
# log-guard.sh — red de seguridad del disco. Se ejecuta por timer cada 15 minutos.
#
# Por qué existe: logrotate y journald tienen cada uno su límite, pero nada impide
# que un proyecto escriba fuera de la convención, o que alguien suba `rotate` a 1000.
# Esta guardia garantiza tres cosas:
#   1. Ningún log guardado supera LOG_RETENTION_DAYS días (borra rotados antiguos).
#   2. El uso total de logs no supera el presupuesto (fuerza rotación y vacuum).
#   3. Queda rastro de cada intervención (auditoría en /var/lib/minivps/log-guard.log).
#
# Sale 0 si todo quedó bajo presupuesto; 1 si hubo que intervenir y no bastó
# (systemd lo marca como failed y `systemctl status` lo muestra).
set -uo pipefail

RET_DAYS="${LOG_RETENTION_DAYS:-90}"
JOURNAL_MAX="${LOG_JOURNAL_MAX:-2G}"
APPS_MB="${LOG_APPS_MAX_MB:-1024}"
STATE_DIR=/var/lib/minivps
LOG="$STATE_DIR/log-guard.log"
LR_CONF=/etc/logrotate.d/minivps

log() { printf '[log-guard] %s\n' "$*"; }

to_mb() {                                  # 2G -> 2048 ; 512M -> 512 ; 1073741824 -> 1024
    local v="$1"
    case "$v" in
        *[Gg]) echo $(( ${v%[Gg]} * 1024 )) ;;
        *[Mm]) echo "${v%[Mm]}" ;;
        *[Kk]) echo $(( ${v%[Kk]} / 1024 )) ;;
        *)     echo $(( v / 1048576 )) ;;
    esac
}

mkdir -p "$STATE_DIR"
JOURNAL_MB=$(to_mb "$JOURNAL_MAX")
BUDGET_MB=$(( JOURNAL_MB + APPS_MB ))

used_mb() {                                # /var/log (incluye journal) + /var/webmin
    local kb
    kb=$(du -sk /var/log /var/webmin 2>/dev/null | awk '{s+=$1} END{print s+0}')
    echo $(( kb / 1024 ))
}

before=$(used_mb)

# ── 1. Retención: nada guardado más viejo que RET_DAYS ──────────────────────
purged=0
while IFS= read -r f; do
    rm -f "$f" && purged=$((purged + 1))
done < <(find /var/log /var/webmin -type f \( -name '*.gz' -o -name '*.xz' -o -name '*.[0-9]' \) \
            -mtime +"$RET_DAYS" 2>/dev/null)

# ── 2. Presupuesto: si se pasa, recortar de verdad ──────────────────────────
action="ninguna"
if [ "$before" -gt "$BUDGET_MB" ]; then
    action="rotar+vacuum"
    log "uso ${before} MB > presupuesto ${BUDGET_MB} MB (journal ${JOURNAL_MB} MB + apps ${APPS_MB} MB)"
    logrotate -f "$LR_CONF" >/dev/null 2>&1 || log "AVISO: logrotate -f devolvió error"
    journalctl --vacuum-size="$JOURNAL_MAX" >/dev/null 2>&1 || log "AVISO: vacuum del journal falló"
    # Segunda pasada de retención: la rotación recién forzada puede dejar ficheros viejos.
    find /var/log /var/webmin -type f -name '*.gz' -mtime +"$RET_DAYS" -delete 2>/dev/null || true
fi

after=$(used_mb)
printf '%s used_before=%sMB used_after=%sMB budget=%sMB retention=%sd purged=%s action=%s\n' \
    "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$before" "$after" "$BUDGET_MB" "$RET_DAYS" "$purged" "$action" >> "$LOG"

if [ "$after" -gt "$BUDGET_MB" ]; then
    log "FALLO: sigue por encima del presupuesto (${after} MB > ${BUDGET_MB} MB). Revisar qué escribe."
    exit 1
fi
[ "$action" != "ninguna" ] || [ "$purged" -gt 0 ] && log "uso ${after} MB / ${BUDGET_MB} MB · purgados ${purged} · acción: ${action}"
exit 0
