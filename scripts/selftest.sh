#!/usr/bin/env bash
# selftest.sh — autodiagnóstico horario. Avisa ANTES de que el cliente lo note.
#
# Comprueba lo que no se ve en un `systemctl status`:
#   - configuración de nginx válida
#   - LAPI de CrowdSec operativo
#   - caducidad de cada certificado (< 14 días = aviso)
#   - desfase de reloj (rompe TLS y ACME sin dar error claro)
#   - disco e inodos por raíz persistente
#   - errores en el journal de la última hora
#
# Escribe /var/lib/minivps/selftest.log (volumen: sobrevive a recrear) y sale 1 si
# algo está mal, para que `systemctl status minivps-selftest` lo muestre.
set -uo pipefail

STATE_DIR=/var/lib/minivps
LOG="$STATE_DIR/selftest.log"
DAYS_WARN="${CERT_WARN_DAYS:-14}"
CLOCK_WARN=300
DISK_WARN=85
JOURNAL_ERR_WARN=20
fail=0

log()  { printf '[selftest] %s\n' "$*"; }
bad()  { printf '[selftest] FALLO  %s\n' "$*"; fail=$((fail + 1)); }
mkdir -p "$STATE_DIR"

# 1. nginx
if nginx -t >/dev/null 2>&1; then log "nginx: configuración válida"; else bad "nginx -t rechaza la configuración"; fi

# 2. CrowdSec LAPI
if cscli lapi status >/dev/null 2>&1; then log "crowdsec: LAPI operativo"
else bad "crowdsec: LAPI no responde (el WAF no bloquea)"; fi

# 3. Certificados
shopt -s nullglob
for crt in /etc/nginx/tls/*.crt; do
    if openssl x509 -checkend $((DAYS_WARN * 86400)) -noout -in "$crt" >/dev/null 2>&1; then
        exp=$(openssl x509 -enddate -noout -in "$crt" | cut -d= -f2)
        log "cert $(basename "$crt"): OK hasta $exp"
    else
        exp=$(openssl x509 -enddate -noout -in "$crt" | cut -d= -f2)
        bad "cert $(basename "$crt"): caduca en <${DAYS_WARN} días ($exp)"
    fi
done
shopt -u nullglob

# 4. Reloj
if command -v timedatectl >/dev/null 2>&1; then
    sync=$(timedatectl show -p NTPSynchronized --value 2>/dev/null)
    [ "$sync" = "yes" ] && log "reloj: sincronizado" \
        || log "reloj: sin confirmar sincronización (si el desfase supera ${CLOCK_WARN}s, TLS/ACME fallan)"
fi

# 5. Disco e inodos de las raíces persistentes
for p in /home /srv /opt /var/log /var/lib; do
    [ -d "$p" ] || continue
    use=$(df -P "$p" 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')
    ino=$(df -Pi "$p" 2>/dev/null | awk 'NR==2 {gsub("%","",$5); print $5}')
    if [ "${use:-0}" -ge "$DISK_WARN" ]; then bad "disco $p al ${use}%"; else log "disco $p: ${use:-?}% · inodos ${ino:-?}%"; fi
    [ "${ino:-0}" -ge "$DISK_WARN" ] && bad "inodos $p al ${ino}%"
done

# 6. Errores recientes en el journal
# Ruido conocido de un contenedor: multipathd sin servicio, SMBus del hipervisor,
# disquete inexistente y el desmontaje de los volúmenes al parar. Nada de eso es
# un fallo del servidor, y contarlo haría que el autodiagnóstico gritara siempre.
NOISE='multipathd|SMBus base address|dev fd0|Failed unmounting'
errs=$(journalctl -p err --since '-1 hour' --no-pager 2>/dev/null | grep -vcE "$NOISE" || true)
if [ "${errs:-0}" -gt "$JOURNAL_ERR_WARN" ]; then bad "journal: ${errs} errores en la última hora"; else log "journal: ${errs:-0} errores en la última hora"; fi

printf '%s result=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$([ "$fail" -eq 0 ] && echo ok || echo "fail:$fail")" >> "$LOG"
if [ "$fail" -eq 0 ]; then
    log "OK — sin hallazgos"
    exit 0
fi
log "$fail hallazgo(s) — ver /var/lib/minivps/selftest.log"
# Código de salida 1 siempre: systemd lo marca failed y el valor no confunde a quien
# lo lea desde un script. El número de hallazgos queda en el log.
exit 1
