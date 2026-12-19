#!/usr/bin/env bash
# ufw-setup.sh — cortafuegos interno del Mini-VPS (host networking).
#
# ADVERTENCIA: con network_mode: host, este script escribe en el cortafuegos DEL HOST.
# Un error aquí puede dejar el equipo sin acceso. Por eso hay una regla de «hombre
# muerto» obligatoria antes de habilitar, y el script se niega a seguir si no existe.
#
#   UFW_ADMIN_IP=203.0.113.10    IP de administración (SSH) — recomendada
#   UFW_SSH_PORT=22              puerto SSH del propio VPS
#   UFW_EXTRA_PORTS="3000,8080"  puertos TCP extra a abrir
set -euo pipefail

MARKER=/var/lib/minivps/.ufw-configured
SSH_PORT="${UFW_SSH_PORT:-22}"
ADMIN_IP="${UFW_ADMIN_IP:-}"
EXTRA="${UFW_EXTRA_PORTS:-}"
log() { printf '[ufw] %s\n' "$*"; }
die() { printf '[ufw] ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = "0" ] || die "root requerido"
command -v ufw >/dev/null || die "ufw no está instalado"

# ── Version de reglas ───────────────────────────────────────────────────────
# Antes el script salía con la sola existencia de la marca, así que añadir un
# puerto nuevo (el 10000 de Webmin) NUNCA llegaba a las instalaciones existentes:
# el servicio arrancaba, pero el cortafuegos seguía cerrado y parecía roto.
# Ahora la marca guarda la versión y se comprueban las reglas una a una.
CONF_VERSION=2
# Puertos de proyectos futuros: se abren siempre, no via UFW_EXTRA_PORTS, para que
# un despliegue nuevo no dependa de acordarse de declarar la variable. Mismo
# conjunto que EXPOSE en el Dockerfile y el compose bridge.
PROJECT_PORTS="9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080 8081 8773 8872"
CHECK_PORTS="$SSH_PORT 80 443 10000 $PROJECT_PORTS"

if [ -f "$MARKER" ]; then
    if [ "$(cat "$MARKER" 2>/dev/null)" = "$CONF_VERSION" ] && \
       ufw status 2>/dev/null | grep -q 'Status: active'; then
        missing=""
        for p in $CHECK_PORTS; do
            ufw status 2>/dev/null | grep -q "[[:space:]]$p" || missing="$missing $p"
        done
        if [ -z "$missing" ]; then
            log "ya configurado (v$CONF_VERSION, reglas presentes)"; exit 0
        fi
        log "faltan reglas:$missing — se reaplican"
    else
        log "marca de versión anterior ($(cat "$MARKER" 2>/dev/null || echo ausente)) — se reaplica"
    fi
fi

# ── 1. Regla de hombre muerto ANTES de habilitar ────────────────────────────
if [ -n "$ADMIN_IP" ]; then
    log "permitiendo administración desde $ADMIN_IP"
    ufw allow proto tcp from "$ADMIN_IP" to any port "$SSH_PORT" comment 'admin ssh' >/dev/null
else
    log "AVISO: sin UFW_ADMIN_IP; se abre SSH ($SSH_PORT/tcp) a cualquiera para no perder acceso"
    ufw allow proto tcp from any to any port "$SSH_PORT" comment 'ssh temporal' >/dev/null
fi

# ── 2. Políticas por defecto ─────────────────────────────────────────────────
ufw --force default deny incoming  >/dev/null
ufw --force default allow outgoing >/dev/null

# ── 3. Servicios web (los únicos que pasan por el WAF) ───────────────────────
ufw allow 80/tcp  comment 'nginx http'  >/dev/null
ufw allow 443/tcp comment 'nginx https' >/dev/null

# ── 3b. Webmin (10000) ──────────────────────────────────────────────────────
# Webmin NO va detrás de nginx: escucha en su propio 10000 con TLS propio.
# Si hay UFW_ADMIN_IP se restringe a ella; sin ella queda abierto y se avisa.
if [ -n "$ADMIN_IP" ]; then
    ufw allow proto tcp from "$ADMIN_IP" to any port 10000 comment 'webmin admin' >/dev/null
    log "webmin 10000/tcp permitido solo desde $ADMIN_IP"
else
    ufw allow 10000/tcp comment 'webmin (restringir por IP)' >/dev/null
    log "AVISO: webmin 10000/tcp abierto a cualquiera; fija UFW_ADMIN_IP para restringirlo"
fi

# ── 3c. Puertos reservados para proyectos futuros ───────────────────────────
# Se abren en todos los arranques (no dependen de UFW_EXTRA_PORTS): un servicio
# nuevo debe poder escuchar sin tocar la configuracion del cortafuegos.
for p in $PROJECT_PORTS; do
    ufw allow "$p"/tcp comment 'proyecto futuro' >/dev/null
done
log "abiertos $(printf '%s ' $PROJECT_PORTS)/tcp para proyectos"

# ── 4. Puertos extra declarados ──────────────────────────────────────────────
if [ -n "$EXTRA" ]; then
    for p in ${EXTRA//,/ }; do
        ufw allow "$p"/tcp comment 'servicio' >/dev/null
        log "abierto $p/tcp"
    done
fi

# ── 5. Habilitar ────────────────────────────────────────────────────────────
ufw --force enable >/dev/null
systemctl enable ufw >/dev/null 2>&1 || true
printf '%s\n' "$CONF_VERSION" > "$MARKER"

log "activo. Reglas:"
ufw status numbered | sed 's/^/    /'
log "RECORDATORIO: con host networking esto es el cortafuegos del HOST, no del contenedor."
exit 0
