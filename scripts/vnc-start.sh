#!/usr/bin/env bash
# vnc-start.sh — arranque de VNC (OPT-IN), con los requisitos explícitos.
#
# Un VNC en el borde del WAF es superficie de ataque: sin MFA, con el protocolo
# RFB y, si se publica, con fuerza bruta gratuita. Por eso no se activa solo:
#
#   ENABLE_VNC=1        en el .env del compose
#   vncserver           instalado (NO viene en la imagen base)
#   /root/.vnc/passwd   creado con `vncpasswd` (0600)
#   VNC_BIND=localhost  por defecto: escucha solo en loopback y se publica por
#                       nginx si de verdad hace falta. `VNC_BIND=no` lo abre a la red.
#
# Sin los tres primeros, sale con mensaje claro y NO arranca nada.
set -uo pipefail
log() { printf '[vnc] %s\n' "$*"; }

[ "${ENABLE_VNC:-0}" = "1" ] || { log "ENABLE_VNC=1 no está definido: VNC desactivado (correcto por defecto)"; exit 0; }
command -v vncserver >/dev/null || { log "ERROR: vncserver no está instalado en esta imagen"; exit 2; }
[ -s /root/.vnc/passwd ] || { log "ERROR: falta /root/.vnc/passwd; crea uno con vncpasswd (un VNC sin contraseña no se arranca)"; exit 2; }

BIND="${VNC_BIND:-localhost}"
GEOMETRY="${VNC_GEOMETRY:-1280x800}"
DISPLAY_NUM="${VNC_DISPLAY:-1}"

if pgrep -f "Xtigervnc :$DISPLAY_NUM" >/dev/null 2>&1 || pgrep -f "Xvnc :$DISPLAY_NUM" >/dev/null 2>&1; then
    log "el display :$DISPLAY_NUM ya está en marcha: nada que hacer"
    exit 0
fi

[ "$BIND" = "localhost" ] || log "AVISO: VNC_BIND=$BIND publica el escritorio fuera de loopback; revisa UFW y el threat model"
log "arrancando VNC :$DISPLAY_NUM ($GEOMETRY, bind=$BIND)"
vncserver ":$DISPLAY_NUM" -geometry "$GEOMETRY" -localhost "$BIND" -depth 24
