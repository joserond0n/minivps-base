#!/usr/bin/env bash
# cron-catchup.sh — ejecuta lo que venció mientras el contenedor estaba parado.
#
# cron no tiene el Persistent=true de systemd: si el contenedor está caído a las
# 04:17, la renovación de ese día no ocurre y nadie se entera hasta que el
# certificado caduca. Esto se lanza desde @reboot y cierra ese hueco.
#
# Tabla: /etc/minivps/cron/catchup.conf → «nombre|periodo_segundos|comando».
# Solo recupera trabajos de cron; los timers de systemd ya traen Persistent=true.
set -uo pipefail
CONF=/etc/minivps/cron/catchup.conf
STATE=/var/lib/minivps/cron/state
RUN=/usr/local/bin/cron-run
now=$(date +%s)
rc_all=0

if [ ! -s "$CONF" ]; then
    printf '[cron-catchup] sin %s: nada que recuperar\n' "$CONF"
    exit 0
fi

set -f   # el comando viene de un fichero: nada de expandir globs
while IFS='|' read -r name period cmd; do
    case "${name:-}" in ''|'#'*) continue ;; esac
    name=$(printf '%s' "$name" | tr -d ' ')
    period=$(printf '%s' "$period" | tr -d ' ')
    cmd=$(printf '%s' "$cmd" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    case "$period" in ''|*[!0-9]*) printf '[cron-catchup] periodo inválido para %s: %s\n' "$name" "$period"; continue ;; esac
    [ -n "$cmd" ] || { printf '[cron-catchup] sin comando para %s\n' "$name"; continue; }
    case "$name" in ''|*[!A-Za-z0-9._-]*) printf '[cron-catchup] nombre inválido: %s\n' "$name"; continue ;; esac

    last=0
    if [ -s "$STATE/$name.last" ]; then
        last=$(cat "$STATE/$name.last" 2>/dev/null || echo 0)
    fi
    case "$last" in ''|*[!0-9]*) last=0 ;; esac

    if [ $(( now - last )) -ge "$period" ]; then
        if [ "$last" -eq 0 ]; then when="nunca"; else when=$(date -u -d "@$last" '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || echo "?"); fi
        printf '[cron-catchup] %s vencido (último OK: %s) → ejecutando\n' "$name" "$when"
        # shellcheck disable=SC2086
        "$RUN" "$name" --timeout 1800 --retries 1 -- $cmd || rc_all=1
    else
        printf '[cron-catchup] %s al día (%ss desde el último OK)\n' "$name" "$(( now - last ))"
    fi
done < "$CONF"
exit "$rc_all"
