#!/usr/bin/env bash
# health-guard.sh — autocuración: comprueba lo que de verdad sirve y levanta lo caído.
#
# Por qué existe: `docker restart: unless-stopped` solo reacciona si muere el PID 1.
# Si muere nginx (Type=forking, Restart=no por defecto) o Webmin, el contenedor sigue
# "arriba", el healthcheck se pone unhealthy y nadie reinicia nada. Medido en el lab.
#
# Complementa a `Restart=always` (drop-in): aquel cubre la muerte del proceso, este
# cubre el caso de un servicio "activo" que ya no responde.
set -uo pipefail

STATE_DIR=/var/lib/minivps
LOG="$STATE_DIR/health-guard.log"
STATE="$STATE_DIR/health-guard.state"
COOLDOWN=300            # no reintentar el mismo servicio antes de 5 min
mkdir -p "$STATE_DIR"; touch "$STATE" 2>/dev/null || true

log() { printf '[health-guard] %s\n' "$*"; }

last_action() { awk -v u="$1" '$1==u {print $2}' "$STATE" 2>/dev/null | tail -1; }
mark_action() {
    local u="$1" now; now=$(date +%s)
    { grep -v "^$u " "$STATE" 2>/dev/null; printf '%s %s\n' "$u" "$now"; } > "$STATE.t" && mv "$STATE.t" "$STATE"
}

fail=0
recover() {
    local unit="$1" why="$2" now last
    now=$(date +%s); last=$(last_action "$unit")
    if [ -n "${last:-}" ] && [ $((now - last)) -lt "$COOLDOWN" ]; then
        log "$unit sigue mal ($why); en espera por cooldown"
        fail=1; return
    fi
    log "$unit caído ($why) → restart"
    mark_action "$unit"
    systemctl restart "$unit" >/dev/null 2>&1 || true
    sleep 3
    if [ "$(systemctl is-active "$unit" 2>/dev/null)" = active ]; then
        printf '%s %s recover=%s why="%s"\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$unit" ok "$why" >> "$LOG"
        log "$unit recuperado"
    else
        printf '%s %s recover=fail why="%s"\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$unit" "$why" >> "$LOG"
        log "$unit NO vuelve"
        fail=1
    fi
}

# 1. nginx: proceso vivo + responde por HTTP
if [ "$(systemctl is-active nginx 2>/dev/null)" != active ]; then
    recover nginx "inactive"
elif ! curl -fsS -m 5 -o /dev/null http://127.0.0.1/nginx-health 2>/dev/null; then
    recover nginx "sin respuesta en /nginx-health"
fi

# 2. CrowdSec: el LAPI responde (sin él el bouncer deja de bloquear)
if [ "$(systemctl is-active crowdsec 2>/dev/null)" != active ]; then
    recover crowdsec "inactive"
elif ! cscli lapi status >/dev/null 2>&1; then
    recover crowdsec "LAPI no responde"
fi

# 3. Bouncer de firewall (bloqueo por paquete)
[ "$(systemctl is-active crowdsec-firewall-bouncer 2>/dev/null)" = active ] \
    || recover crowdsec-firewall-bouncer "inactive"

# 4. Webmin: proceso + HTTPS en 10000
if [ "$(systemctl is-active webmin 2>/dev/null)" != active ]; then
    recover webmin "inactive"
elif ! curl -sk -m 5 -o /dev/null https://127.0.0.1:10000/ 2>/dev/null; then
    recover webmin "sin respuesta en 10000"
fi

# 5. sshd: sin esto no se entra
[ "$(systemctl is-active ssh 2>/dev/null)" = active ] || recover ssh "inactive"

if [ "$fail" -eq 0 ]; then
    log "todo en pie"
else
    log "hay servicios que no se recuperan: revisar /var/lib/minivps/health-guard.log"
fi
exit "$fail"
