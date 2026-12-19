#!/usr/bin/env bash
# crowdsec-repair.sh — repara el desajuste de credenciales entre la base de
# CrowdSec y /etc/crowdsec/local_api_credentials.yaml tras recrear el contenedor.
#
# Sintoma (medido): al hacer `compose down` + `up` con el volumen crowdsec-data
# persistente, crowdsec muere con
#   FATAL crowdsec init: ... API error: ent: machine not found
# porque la credencial guardada apunta a un login que ya no existe en la base.
#
# Solucion: registrar de nuevo la maquina que nombra la credencial actual, con
# su password. Idempotente: si ya existe, no hace nada. Si la base no tiene esa
# maquina, la añade y arranca crowdsec.
set -euo pipefail

CRED=/etc/crowdsec/local_api_credentials.yaml
log() { printf '[crowdsec-repair] %s\n' "$*"; }

[ -f "$CRED" ] || { log "sin $CRED; nada que hacer"; exit 0; }
command -v cscli >/dev/null || { log "cscli no instalado; nada que hacer"; exit 0; }

# Si el LAPI contesta, la credencial es buena: no hay nada que reparar.
if cscli lapi status >/dev/null 2>&1; then
    log "LAPI responde; credenciales correctas"
    exit 0
fi

LOGIN=$(awk -F': *' '$1=="login"{print $2; exit}' "$CRED" | tr -d '[:space:]')
PW=$(awk -F': *' '$1=="password"{print $2; exit}' "$CRED" | tr -d '[:space:]')
[ -n "$LOGIN" ] || { log "AVISO: credencial sin login"; exit 0; }

# La maquina ya existe en la base pero con otra password -> borrarla primero.
if cscli machines list 2>/dev/null | grep -qF "$LOGIN"; then
    cscli machines delete "$LOGIN" >/dev/null 2>&1 || true
fi

if cscli machines add "$LOGIN" --password "$PW" \
     --force -f "$CRED" >/dev/null 2>&1; then
    log "maquina $LOGIN registrada de nuevo"
    systemctl restart crowdsec 2>/dev/null || true
    # Da tiempo a que el LAPI levante antes de devolver el control.
    for i in $(seq 1 20); do
        cscli lapi status >/dev/null 2>&1 && break
        sleep 2
    done
    if cscli lapi status >/dev/null 2>&1; then
        log "crowdsec arriba tras la reparacion"
    else
        log "AVISO: crowdsec sigue sin responder"
    fi
else
    log "AVISO: no se pudo registrar la maquina"
fi
exit 0
