#!/usr/bin/env bash
# ssh-config-apply.sh — aplica la politica SSH de /etc/ssh/sshd_config.d/10-minivps.conf
# en CADA arranque, no solo en el primero.
#
# Motivo: first-boot.sh sale en cuanto existe /var/lib/minivps/.provisioned. Cambiar
# SSH_ALLOW_PASSWORD o SSH_ROOT_PASSWORD en un contenedor ya aprovisionado no tenia
# efecto: sshd seguia en prohibit-password y el usuario veia "Permission denied
# (publickey)" aunque la variable estuviera puesta. Igual que con las claves
# (ssh-keys-sync.sh), esto debe re-aplicarse en cada arranque.
#
# Idempotente: escribe el fichero solo si su contenido cambia y recarga sshd solo
# si hubo cambio. No toca la configuracion si la gestiona vps-admin-access.
set -euo pipefail

SSHD_CONF=/etc/ssh/sshd_config.d/10-minivps.conf
SSHD_BAK=/tmp/10-minivps.conf.bak
SSH_MANAGED=/etc/minivps/.ssh-admin-managed
log() { printf '[ssh-config] %s\n' "$*"; }

if [ -f "$SSH_MANAGED" ]; then
    log "gestionado por vps-admin-access; no se modifica"
    exit 0
fi

mkdir -p /etc/ssh/sshd_config.d
# sshd -t exige el directorio de separacion de privilegios. En un docker exec
# sin systemd el tmpfs /run puede no tenerlo: sin esto la validacion falla con
# "Missing privilege separation directory: /run/sshd" y el script no aplica nada.
mkdir -p /run/sshd
chmod 0755 /run/sshd

# Contenido deseado segun el entorno. La primera aparicion de una directiva es la
# que gana en sshd: el Include de sshd_config esta arriba, asi que este fichero
# manda sobre lo que se escriba despues en el principal.
# ListenAddress explicito = acceso desde cualquier direccion (0.0.0.0 y ::).
if [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ]; then
    WANT="$(cat <<'EOF'
# Generado por ssh-config-apply.sh (SSH_ALLOW_PASSWORD=1)
# Acceso por contrasena habilitado para root. Riesgo aceptado y documentado.
PermitRootLogin yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
ListenAddress 0.0.0.0
ListenAddress ::
EOF
)"
else
    WANT="$(cat <<'EOF'
# Generado por ssh-config-apply.sh: solo clave publica (por defecto)
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
ListenAddress 0.0.0.0
ListenAddress ::
EOF
)"
fi

if [ -f "$SSHD_CONF" ] && [ "$(cat "$SSHD_CONF")" = "$WANT" ]; then
    log "sin cambios; sshd ya tiene la politica pedida"
else
    [ -f "$SSHD_CONF" ] && cp -f "$SSHD_CONF" "$SSHD_BAK"
    printf '%s\n' "$WANT" > "$SSHD_CONF"
    chmod 0600 "$SSHD_CONF"
    log "politica actualizada (SSH_ALLOW_PASSWORD=${SSH_ALLOW_PASSWORD:-0})"

    if sshd -t 2>/dev/null; then
        # timeout: dentro de un docker exec, systemctl puede quedarse esperando
        # al manager y bloquear el script (medido: colgado >17 minutos). El
        # recargo no es critico: sshd aplica el drop-in al siguiente reinicio.
        timeout 20 systemctl restart ssh >/dev/null 2>&1 || \
            timeout 20 systemctl restart sshd >/dev/null 2>&1 || true
        log "sshd recargado"
    else
        log "ERROR: sshd rechaza la configuracion; se restaura la anterior"
        [ -f "$SSHD_BAK" ] && cp -f "$SSHD_BAK" "$SSHD_CONF"
        exit 1
    fi
fi

# La contrasena se aplica por stdin: no aparece en ps ni en el journal.
if [ -n "${SSH_ROOT_PASSWORD:-}" ]; then
    if printf 'root:%s\n' "$SSH_ROOT_PASSWORD" | chpasswd 2>/dev/null; then
        log "contrasena de root aplicada"
    else
        log "AVISO: SSH_ROOT_PASSWORD no se pudo aplicar (caracteres no validos?)"
    fi
    [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ] || \
        log "AVISO: hay SSH_ROOT_PASSWORD pero SSH_ALLOW_PASSWORD != 1: la contrasena no servira para entrar"
    # Webmin usa su propio fichero (/etc/webmin/miniserv.users, passwd_mode=0),
    # no /etc/shadow. Nace con el placeholder "root:x:0" (hash de 1 caracter), asi
    # que el login de Webmin falla siempre hasta que se fija aqui. Medido: el
    # hash pasa de 1 a 73 caracteres y el POST de login devuelve 302.
    if [ -x /usr/share/webmin/changepass.pl ] && \
       /usr/share/webmin/changepass.pl /etc/webmin root "$SSH_ROOT_PASSWORD" >/dev/null 2>&1; then
        log "Webmin: contrasena de root aplicada"
    else
        log "AVISO: no se pudo fijar la contrasena de Webmin"
    fi
elif [ "${SSH_ALLOW_PASSWORD:-0}" = "1" ]; then
    log "AVISO: SSH_ALLOW_PASSWORD=1 sin SSH_ROOT_PASSWORD: root sigue sin contrasena utilizable"
fi

exit 0
