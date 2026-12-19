#!/usr/bin/env bash
# first-boot.sh — trabajo LOCAL y OFFLINE del primer arranque.
# No ejecuta apt ni descarga nada: todo el software y el hub vienen en la imagen.
#   - registra la clave del bouncer contra el LAPI local
#   - escribe la configuración del bouncer (captcha y AppSec por entorno)
#   - genera realip.d si se indican proxies de confianza
#   - aplica la marca en las plantillas y recarga nginx
set -euo pipefail

MARKER=/var/lib/minivps/.provisioned
BC=/etc/crowdsec/bouncers/crowdsec-nginx-bouncer.conf
TPL=/var/lib/crowdsec/lua/templates
BRAND_NAME="${BRAND_NAME:-AR Multiservices Int.}"
log() { printf '[first-boot] %s\n' "$*"; }

[ -f "$MARKER" ] && { log "ya aprovisionado"; exit 0; }
mkdir -p /var/lib/minivps

# ── 1. Esperar al LAPI local ─────────────────────────────────────────────────
for i in $(seq 1 60); do
    cscli lapi status >/dev/null 2>&1 && break
    sleep 2
done
cscli lapi status >/dev/null 2>&1 || log "AVISO: LAPI no responde; se continúa"

# ── 2. Clave del bouncer ─────────────────────────────────────────────────────
API_KEY=""
[ -f "$BC" ] && API_KEY=$(grep -E '^API_KEY=' "$BC" 2>/dev/null | cut -d= -f2- || true)
case "$API_KEY" in ""|"<API_KEY>") API_KEY="";; esac
if [ -z "$API_KEY" ]; then
    API_KEY=$(cscli bouncers add nginx-bouncer -o raw 2>/dev/null | tr -d '[:space:]' || true)
fi
[ -n "$API_KEY" ] || { log "ERROR: sin clave de bouncer"; exit 1; }

# ── 3. Configuración del bouncer (sin secretos en la imagen) ────────────────
[ -f "$BC" ] || { log "ERROR: falta $BC"; exit 1; }
set_kv() {
    local k="$1" v="$2"
    if grep -qE "^${k}=" "$BC"; then
        awk -v k="$k" -v v="$v" 'BEGIN{FS=OFS="="} $1==k{print k"="v; next} {print}' "$BC" > "$BC.t" && mv "$BC.t" "$BC"
    else printf '%s=%s\n' "$k" "$v" >> "$BC"; fi
}
set_kv ENABLED true
set_kv MODE live
set_kv API_URL "http://127.0.0.1:8080/"
set_kv API_KEY "$API_KEY"
set_kv APPSEC_URL "http://127.0.0.1:7422"
# Si el motor AppSec cae, el sitio sigue sirviendo (no se autobloquea).
set_kv APPSEC_FAILURE_ACTION passthrough
if [ -n "${CAPTCHA_PROVIDER:-}" ] && [ -n "${SITE_KEY:-}" ] && [ -n "${SECRET_KEY:-}" ]; then
    set_kv CAPTCHA_PROVIDER "$CAPTCHA_PROVIDER"
    set_kv SITE_KEY "$SITE_KEY"
    set_kv SECRET_KEY "$SECRET_KEY"
    log "captcha: ${CAPTCHA_PROVIDER}"
else
    log "captcha desactivado (sin claves en el entorno)"
fi
chmod 0600 "$BC"

# ── 4. IP real (solo si hay proxies de confianza declarados) ────────────────
mkdir -p /etc/nginx/realip.d
if [ -n "${REALIP_TRUSTED:-}" ]; then
    {
        echo "# Generado en el primer arranque — nunca 0.0.0.0/0: permite spoofing"
        for cidr in $REALIP_TRUSTED; do echo "set_real_ip_from $cidr;"; done
        echo "real_ip_header ${REALIP_HEADER:-X-Forwarded-For};"
        echo "real_ip_recursive on;"
    } > /etc/nginx/realip.d/realip.conf
    log "real_ip: ${REALIP_TRUSTED}"
else
    rm -f /etc/nginx/realip.d/realip.conf
    log "sin proxies de confianza: nginx es el borde"
fi

# ── 5. Marca (idempotente) ───────────────────────────────────────────────────
brand() {
    local f="$1"; shift
    [ -f "$f" ] || return 0
    grep -q "$BRAND_NAME" "$f" && return 0
    cp -n "$f" "$f.orig" 2>/dev/null || true
    while [ $# -gt 0 ]; do sed -i "s|$1|$2|g" "$f"; shift 2; done
    log "marca aplicada: $(basename "$f")"
}
brand "$TPL/ban.html" \
    "CrowdSec Access Forbidden" "Access Blocked by ${BRAND_NAME} CyberSecurity Platform" \
    "This security check has been powered by" "Automatically Protected by ${BRAND_NAME} and been powered with" \
    "CrowdSec Ban" "Access Limited - ${BRAND_NAME}" \
    "You are unable to visit the website" "Your request has been blocked from visiting this website"
brand "$TPL/captcha.html" \
    "CrowdSec Captcha" "Captcha - ${BRAND_NAME}" \
    "This security check has been powered by" "Automatically Protected by ${BRAND_NAME} and been powered with"

# ── 5b. Acceso SSH (clave por defecto; contraseña solo si se pide) ───────────
# La imagen NO acepta contraseña de fábrica: root tiene la contraseña bloqueada y
# sshd solo ofrece publickey. Para entrar con contraseña hay que habilitarlo de
# forma explícita con SSH_ALLOW_PASSWORD=1 (riesgo aceptado, ver SECURITY.md).
#
# Las CLAVES PÚBLICAS se importan aquí desde el volumen /etc/minivps/keys antes
# de escribir sshd_config: sin este paso la imagen nacía con `authorized_keys`
# inexistente y el primer login devolvía «Permission denied (publickey)» sin
# explicación posible. `ssh-keys-sync.sh` es idempotente (no duplica).
if /usr/local/bin/ssh-keys-sync.sh; then
    log "SSH: claves importadas desde /etc/minivps/keys"
else
    log "AVISO: ssh-keys-sync.sh falló; se continúa sin claves importadas"
fi
#
# Si el operador ya lo gestionó a mano (vps-admin-access deja esta marca), NO se
# toca: si no, el primer arranque pisaba su configuración y el login volvía a dar
# "Permission denied (publickey)" sin explicación.
SSHD_CONF=/etc/ssh/sshd_config.d/10-minivps.conf
SSHD_BAK=/tmp/10-minivps.conf.bak
SSH_MANAGED=/etc/minivps/.ssh-admin-managed
[ -f "$SSHD_CONF" ] && cp -f "$SSHD_CONF" "$SSHD_BAK"

if [ -f "$SSH_MANAGED" ]; then
    log "SSH: gestionado por vps-admin-access; no se modifica"
elif [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ]; then
    cat > "$SSHD_CONF" <<'EOF'
# Generado por first-boot.sh a partir de SSH_ALLOW_PASSWORD=1
# Acceso por contraseña habilitado para root. Riesgo aceptado y documentado.
PermitRootLogin yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
EOF
    chmod 0600 "$SSHD_CONF"
    log "SSH: acceso por CONTRASEÑA habilitado para root (SSH_ALLOW_PASSWORD=1)"
else
    cat > "$SSHD_CONF" <<'EOF'
# Generado por first-boot.sh: solo clave pública (por defecto)
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF
    chmod 0600 "$SSHD_CONF"
    log "SSH: solo clave pública (para habilitar contraseña: SSH_ALLOW_PASSWORD=1)"
fi

# La contraseña se aplica por stdin: no aparece en `ps`, ni en el journal, ni en la
# imagen. `chpasswd` no deja rastro del valor en los logs del sistema.
if [ -n "${SSH_ROOT_PASSWORD:-}" ]; then
    if printf 'root:%s\n' "$SSH_ROOT_PASSWORD" | chpasswd 2>/dev/null; then
        log "SSH: contraseña de root aplicada"
    else
        log "AVISO: SSH_ROOT_PASSWORD no se pudo aplicar (¿caracteres no válidos?)"
    fi
    # Webmin NO usa /etc/shadow: con passwd_mode=0 lee su propio fichero
    # /etc/webmin/miniserv.users, que nace con el placeholder "root:x:0" (hash de
    # 1 caracter). Sin este paso el login de Webmin siempre falla. Medido: tras
    # changepass.pl el hash pasa de 1 a 73 caracteres y el POST da 302.
    if [ -x /usr/share/webmin/changepass.pl ] && \
       /usr/share/webmin/changepass.pl /etc/webmin root "$SSH_ROOT_PASSWORD" >/dev/null 2>&1; then
        log "Webmin: contraseña de root aplicada"
    else
        log "AVISO: no se pudo fijar la contraseña de Webmin (¿webmin instalado?)"
    fi
    [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ] || \
        log "AVISO: hay SSH_ROOT_PASSWORD pero SSH_ALLOW_PASSWORD != 1: la contraseña no servirá para entrar"
elif [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ]; then
    log "AVISO: SSH_ALLOW_PASSWORD=1 sin SSH_ROOT_PASSWORD: la contraseña de root sigue bloqueada, define una o usa 'passwd'"
fi

if sshd -t 2>/dev/null; then
    systemctl restart ssh 2>/dev/null || true
    log "SSH: sshd recargado"
else
    log "ERROR: sshd rechaza la configuración; se restaura la anterior"
    [ -f "$SSHD_BAK" ] && cp -f "$SSHD_BAK" "$SSHD_CONF"
    systemctl restart ssh 2>/dev/null || true
fi
rm -f "$SSHD_BAK"

# ── 6. Validar y recargar ────────────────────────────────────────────────────
nginx -t
systemctl reload nginx

# ── 7. Cortafuegos interno (solo si se pide explícitamente) ──────────────────
# En host networking esto escribe en el cortafuegos del HOST: por eso es opt-in.
if [ "${UFW_ENABLE:-0}" = "1" ]; then
    /usr/local/bin/ufw-setup.sh || log "AVISO: ufw-setup.sh falló; revisar antes de reiniciar"
else
    log "UFW no solicitado (UFW_ENABLE != 1); el cortafuegos queda como esté"
fi

touch "$MARKER"
log "OK — bouncer registrado, nginx recargado"
exit 0
