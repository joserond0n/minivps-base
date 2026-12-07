#!/usr/bin/env bash
# acceptance-lab.sh — prueba de aceptación REAL de un Mini-VPS en laboratorio.
#
# Comprueba lo que un `docker build` verde NO demuestra:
#   T1 arranque limpio y aprovisionamiento offline
#   T2 acceso SSH con un cliente real (clave positiva + control negativo)
#   T3 persistencia: recrear el contenedor no pierde sitios, claves ni estado
#   T4 funciones: nginx+TLS, WAF CrowdSec (200→403→200) y login de Webmin
#   T5 idempotencia: reinicios y recreación no duplican claves ni re-aprovisionan
#   T6 registrar una clave NUEVA sin recrear el contenedor (lo que dice el README)
#   T7 logs: rotación real, retención de 90 días declarada y guardia de disco
#   T8 usuarios futuros: datos persistentes, cuenta recreada y auditoría de rutas
#   T9 presupuesto de datos: avisa y falla cuando se supera
#   T10 autocuración: nginx vuelve solo tras morir, health-guard levanta lo parado
#   T11 autodiagnóstico: detecta un certificado a punto de caducar
#   T12 certificados: cert.sh y certbot presentes y con fallo claro sin ACME_EMAIL
#   T13 cron gestionado: sobrevive a recrear, no muere, rechaza duplicados y no se solapa
#
# Uso:
#   bash scripts/acceptance-lab.sh                        # imagen :latest
#   bash scripts/acceptance-lab.sh --image minivps-base:acc1
#   bash scripts/acceptance-lab.sh --keep                 # deja el contenedor vivo
#   bash scripts/acceptance-lab.sh --project mvacc2 --ports 59081 59444 59511 51101
#                                                          # corrida independiente (no borra nada)
#   bash scripts/acceptance-lab.sh --ports 58081 58444 59811 51001
#
# Sale 0 solo si TODAS las pruebas pasan. Cualquier fallo => exit 1 y NO publicar.
# No usa la red de Internet para el arranque: todo el hub viene en la imagen.
set -uo pipefail

IMAGE=ghcr.io/joserond0n/minivps-base:latest
P_HTTP=58081; P_HTTPS=58444; P_SSH=59811; P_WEBMIN=51001
KEEP=0; PROJECT=mvacc; NAME=mv-acc
ROOT=$(cd "$(dirname "$0")/.." && pwd)
REPORT=""

pass=0; fail=0; skip=0
ok()   { printf '  \033[32mPASS\033[0m  %s\n' "$*"; pass=$((pass+1)); }
ko()   { printf '  \033[31mFAIL\033[0m  %s\n' "$*"; fail=$((fail+1)); }
sk()   { printf '  \033[33mSKIP\033[0m  %s\n' "$*"; skip=$((skip+1)); }
hdr()  { printf '\n== %s ==\n' "$*"; }
log()  { printf '[acceptance] %s\n' "$*"; }
die()  { printf '[acceptance] ERROR: %s\n' "$*" >&2; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --image) IMAGE="${2:-}"; shift 2 ;;
        --keep)  KEEP=1; shift ;;
        # Proyecto compose propio: permite repetir la suite sin borrar nada de
        # una corrida anterior (cada proyecto tiene sus volúmenes).
        --project) PROJECT="${2:-}"; NAME="mv-$PROJECT"; shift 2 ;;
        --ports) P_HTTP="${2:-}"; P_HTTPS="${3:-}"; P_SSH="${4:-}"; P_WEBMIN="${5:-}"; shift 5 ;;
        --report) REPORT="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) die "opción desconocida: $1" ;;
    esac
done
REPORT=${REPORT:-$PWD/acceptance-report.txt}

command -v docker >/dev/null || die "docker no está instalado"
docker compose version >/dev/null 2>&1 || die "falta docker compose v2"
command -v ssh >/dev/null || die "falta el cliente ssh"
[ -f "$ROOT/docker-compose.bridge.yml" ] || die "no encuentro docker-compose.bridge.yml en $ROOT"

WORK=$(mktemp -d "/tmp/mvacc.XXXXXX") || die "sin espacio en /tmp"
C=$NAME
cs() { ( cd "$WORK" && docker compose -p "$PROJECT" "$@" ); }
dx() { docker exec "$C" "$@"; }
cleanup() {
    if [ "$KEEP" = "1" ]; then
        log "contenedor dejado vivo: $C (proyecto $PROJECT, dir $WORK)"
    else
        cs down -v >/dev/null 2>&1 || true
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

log "imagen: $IMAGE"
log "puertos: http=$P_HTTP https=$P_HTTPS ssh=$P_SSH webmin=$P_WEBMIN"

# Espera activa sin dormir en bucle infinito.
wait_for() {                                  # wait_for <descripción> <segundos> <comando...>
    local what="$1" secs="$2"; shift 2
    local i=0
    while [ "$i" -lt "$secs" ]; do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 3; i=$((i + 3))
    done
    return 1
}
healthy() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$C" 2>/dev/null)" = healthy ]; }
provisioned() { dx test -f /var/lib/minivps/.provisioned 2>/dev/null; }
ssh_ok() {
    ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile="$WORK/known_hosts" \
        -o ConnectTimeout=8 -i "$WORK/client" -p "$P_SSH" root@127.0.0.1 true 2>/dev/null
}
ssh_other_ok() {
    ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile="$WORK/known_hosts" \
        -o ConnectTimeout=8 -i "$WORK/other" -p "$P_SSH" root@127.0.0.1 true 2>/dev/null
}
# first-boot es una unidad aparte: el healthcheck puede estar verde antes de que
# termine de crear usuarios. Sin esta espera el test mide una carrera, no un fallo.
dx_user_ready() { dx id deploysvc >/dev/null 2>&1; }

# ── Preparación del proyecto aislado ─────────────────────────────────────────
mkdir -p "$WORK/keys"
cp "$ROOT/docker-compose.bridge.yml" "$WORK/docker-compose.yml"
printf 'COMPOSE_PROJECT_NAME=%s\nIMAGE_REF=%s\n' "$PROJECT" "$IMAGE" > "$WORK/.env"
cat > "$WORK/docker-compose.override.yml" <<YAML
# Generado por acceptance-lab.sh — aísla la prueba del Mini-VPS en uso.
services:
  minivps:
    container_name: $NAME
    ports: !override
      - "$P_HTTP:80"
      - "$P_HTTPS:443"
      - "$P_SSH:22"
      - "$P_WEBMIN:10000"
YAML

# Clave de cliente REAL, creada ahora (no reutiliza la del operador).
ssh-keygen -q -t ed25519 -N '' -f "$WORK/client" -C "acceptance@lab" || die "ssh-keygen falló"
ssh-keygen -q -t ed25519 -N '' -f "$WORK/other"  -C "no-registrada@lab" || die "ssh-keygen falló"
cat "$WORK/client.pub" > "$WORK/keys/authorized_keys"
chmod 0700 "$WORK/keys"; chmod 0600 "$WORK/keys/authorized_keys"

# ── T0. Estático ────────────────────────────────────────────────────────────
hdr "T0 · estático"
for f in "$ROOT"/scripts/*.sh "$ROOT"/scripts/vps-add-service "$ROOT"/scripts/vps-del-service "$ROOT"/scripts/vps-admin-access; do
    bash -n "$f" 2>/dev/null && ok "sintaxis $(basename "$f")" || ko "sintaxis $(basename "$f")"
done
( cd "$WORK" && docker compose -p "$PROJECT" config -q ) 2>/dev/null \
    && ok "docker compose config válido" || ko "docker compose config inválido"

# ── T1. Arranque limpio ─────────────────────────────────────────────────────
hdr "T1 · arranque limpio + primer arranque offline"
if cs up -d >/dev/null 2>&1; then ok "docker compose up"; else ko "docker compose up (ver: docker logs $C)"; fi
wait_for healthy 420 healthy && ok "healthcheck healthy" || ko "healthcheck no llega a healthy"
wait_for provisioned 420 provisioned && ok "primer arranque completado (.provisioned)" || ko "sin marca .provisioned"
for s in nginx crowdsec crowdsec-firewall-bouncer ssh webmin; do
    st=$(dx systemctl is-active "$s" 2>/dev/null | head -1)
    [ "$st" = active ] && ok "servicio $s active" || ko "servicio $s = ${st:-desconocido}"
done
coll=$(dx cscli collections list -o raw 2>/dev/null | grep -c . )
[ "${coll:-0}" -ge 15 ] && ok "hub en la imagen: ${coll} colecciones (sin red)" || ko "hub incompleto: ${coll:-0} colecciones"
net=$(dx journalctl -u crowdsec --no-pager 2>/dev/null | grep -c 'api\.crowdsec\.net' || true)
[ "${net:-1}" = "0" ] && ok "0 llamadas a api.crowdsec.net (offline)" || ko "$net llamadas a api.crowdsec.net (no es offline)"

# ── T2. Acceso SSH con cliente real ─────────────────────────────────────────
hdr "T2 · acceso SSH (clave pública, cliente real)"
wait_for ssh_ok 60 ssh_ok && ok "login publickey root con la clave de keys/authorized_keys" \
    || ko "login publickey rechazado (Permission denied)"
h=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile="$WORK/known_hosts" \
      -o ConnectTimeout=8 -i "$WORK/client" -p "$P_SSH" root@127.0.0.1 'hostname' 2>/dev/null)
[ -n "$h" ] && ok "el shell remoto responde (hostname=$h)" || ko "shell remoto no responde"
neg=$(ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile="$WORK/known_hosts" \
      -o ConnectTimeout=8 -i "$WORK/other" -p "$P_SSH" root@127.0.0.1 true 2>&1 | tr -d '\r')
case "$neg" in
    *"Permission denied"*) ok "control negativo: clave no registrada => Permission denied" ;;
    *) ko "control negativo raro: $neg" ;;
esac

# ── T3. Persistencia real (recrear, no solo reiniciar) ──────────────────────
hdr "T3 · persistencia frente a recreación del contenedor"
dx vps-add-service acc --upstream 127.0.0.1:80 --domain acc.local --max-body 8m >/dev/null 2>&1 \
    && ok "sitio publicado con vps-add-service" || ko "vps-add-service falló"
# El fichero se llama <nombre>.conf y el certificado <nombre>.crt (el dominio vive dentro).
# El PRIMER sitio es el que abre el listener 443: hasta que nginx acaba de recargar la
# petición puede dar 000 (conexión rechazada). Se reintenta para no confundir carrera
# de recarga con un fallo del producto.
code=""
for i in 1 2 3 4 5 6; do
    code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "acc.local:$P_HTTPS:127.0.0.1" "https://acc.local:$P_HTTPS/" 2>/dev/null)
    [ "$code" != "000" ] && break
    sleep 3
done
case "$code" in 200|301) ok "sitio HTTPS operativo antes de recrear ($code)" ;; *) ko "sitio HTTPS = $code antes de recrear" ;; esac

MARKERS="/etc/crowdsec/.acc-mark /etc/minivps/.acc-mark /etc/webmin/.acc-mark /var/webmin/.acc-mark
/root/.ssh/.acc-mark /etc/nginx/realip.d/.acc-mark /etc/nginx/sites-available/.acc-mark
/etc/nginx/sites-enabled/.acc-mark /etc/nginx/tls/.acc-mark /var/backups/minivps/.acc-mark
/var/lib/crowdsec/.acc-mark /var/log/nginx/.acc-mark /var/www/html/.acc-mark
/home/.acc-mark /srv/.acc-mark /opt/.acc-mark /var/log/.acc-mark
/var/lib/minivps/.acc-mark /var/lib/postgresql/.acc-mark /var/lib/mysql/.acc-mark
/var/lib/redis/.acc-mark /etc/letsencrypt/.acc-mark"
for m in $MARKERS; do dx touch "$m" 2>/dev/null || ko "no se pudo marcar $m"; done
keyhash=$(dx sha256sum /etc/crowdsec/bouncers/crowdsec-nginx-bouncer.conf 2>/dev/null | cut -d' ' -f1)
outhash=$(dx sha256sum /root/.ssh/authorized_keys 2>/dev/null | cut -d' ' -f1)
# Drop-in del operador: se deja ANTES de recrear para comprobar que sobrevive.
dx sh -c 'mkdir -p /etc/minivps/systemd.d && printf "[Service]\nEnvironment=CERT_WARN_DAYS=30\n" > /etc/minivps/systemd.d/minivps-selftest.conf'

log "recreando contenedor (docker compose down + up, SIN -v)"
cs down >/dev/null 2>&1; cs up -d >/dev/null 2>&1
wait_for healthy 420 healthy && ok "contenedor recreado y healthy" || ko "contenedor recreado no healthy"
lost=""
for m in $MARKERS; do dx test -e "$m" 2>/dev/null || lost="$lost $m"; done
[ -z "$lost" ] && ok "las 22 rutas de estado sobreviven a la recreación" || ko "estado perdido:$lost"
dx test -f /var/lib/minivps/.provisioned 2>/dev/null && ok ".provisioned sobrevive (no re-aprovisiona a ciegas)" || ko ".provisioned perdido"
dx test -f /etc/nginx/sites-available/acc.conf 2>/dev/null && ok "sitio acc.conf sobrevive" || ko "sitio acc.conf perdido"
dx test -f /etc/nginx/tls/acc.crt 2>/dev/null && ok "certificado TLS sobrevive" || ko "certificado TLS perdido"
code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "acc.local:$P_HTTPS:127.0.0.1" "https://acc.local:$P_HTTPS/")
case "$code" in 200|301) ok "sitio sigue respondiendo tras recrear ($code)" ;; *) ko "sitio = $code tras recrear" ;; esac
[ -n "$keyhash" ] && [ "$(dx sha256sum /etc/crowdsec/bouncers/crowdsec-nginx-bouncer.conf 2>/dev/null | cut -d' ' -f1)" = "$keyhash" ] \
    && ok "clave del bouncer intacta (los bans siguen aplicando)" || ko "clave del bouncer cambió o desapareció"
[ -n "$outhash" ] && [ "$(dx sha256sum /root/.ssh/authorized_keys 2>/dev/null | cut -d' ' -f1)" = "$outhash" ] \
    && ok "authorized_keys intacto tras recrear" || ko "authorized_keys cambió tras recrear"
wait_for ssh_ok 60 ssh_ok && ok "SSH sigue funcionando tras recrear" || ko "SSH roto tras recrear"
dx cscli bouncers list -o raw 2>/dev/null | grep -q nginx-bouncer \
    && ok "bouncer de nginx sigue registrado" || ko "bouncer desapareció del LAPI"
# El drop-in dejado en /etc/minivps/systemd.d debe haberse instalado al arrancar.
dx test -f /etc/systemd/system/minivps-selftest.service.d/50-minivps.conf 2>/dev/null \
    && ok "drop-in del operador sobrevive a recrear y se aplica" \
    || ko "drop-in del operador perdido (seguiría en /etc, que no es volumen)"
# ── T4. Funciones: WAF y Webmin ─────────────────────────────────────────────
hdr "T4 · funciones (WAF CrowdSec + login Webmin)"
# El firewall bouncer corta loopback y cuelga cscli (L3 medido): se aparta un momento.
# OJO: se prueba sobre «/» (location / → proxy, fase access). El endpoint /nginx-health
# se sirve con `return` en fase rewrite y ESQUIVA el bouncer por diseño: probarlo ahí
# da 200 con el ban activo y hace creer que el WAF no funciona.
dx systemctl stop crowdsec-firewall-bouncer >/dev/null 2>&1
base=$(dx curl -sk -o /dev/null -w '%{http_code}' --resolve acc.local:443:127.0.0.1 https://acc.local/ 2>/dev/null)
[ "$base" != "403" ] && ok "baseline sin ban ($base, no bloqueado)" || ko "baseline ya bloqueado ($base)"
dx cscli decisions add --ip 127.0.0.1 --duration 2m --reason acceptance >/dev/null 2>&1 \
    && ok "decisión de ban creada" || ko "no se pudo crear la decisión"
dx systemctl reload nginx >/dev/null 2>&1
banned=""
for i in 1 2 3 4; do
    banned=$(dx curl -sk -o /dev/null -w '%{http_code}' --resolve acc.local:443:127.0.0.1 https://acc.local/ 2>/dev/null)
    [ "$banned" = "403" ] && break
    sleep 5
done
[ "$banned" = "403" ] && ok "IP baneada => 403 (bouncer aplica)" || ko "IP baneada => $banned (se esperaba 403)"
dx cscli decisions delete --ip 127.0.0.1 >/dev/null 2>&1
dx systemctl reload nginx >/dev/null 2>&1
clean=""
for i in 1 2 3 4; do
    clean=$(dx curl -sk -o /dev/null -w '%{http_code}' --resolve acc.local:443:127.0.0.1 https://acc.local/ 2>/dev/null)
    [ "$clean" != "403" ] && break
    sleep 5
done
[ "$clean" != "403" ] && ok "sin decisión => $clean (secuencia ban→403→suelta completa)" || ko "sigue bloqueado ($clean) tras borrar la decisión"
dx systemctl start crowdsec-firewall-bouncer >/dev/null 2>&1

# Webmin: un solo curl no prueba nada; hace falta GET (cookie) → POST → GET con sesión.
if dx test -f /etc/webmin/miniserv.conf 2>/dev/null; then
    dx vps-admin-access --password 'Acc3pt-Test-2026' >/dev/null 2>&1 \
        && ok "vps-admin-access aplica contraseña" || ko "vps-admin-access falló"
    jar="$WORK/cookies.txt"
    curl -sk -c "$jar" -o /dev/null "https://127.0.0.1:$P_WEBMIN/" 2>/dev/null
    lc=$(curl -sk -b "$jar" -c "$jar" -o /dev/null -w '%{http_code}' \
        -d 'user=root&pass=Acc3pt-Test-2026' "https://127.0.0.1:$P_WEBMIN/session_login.cgi" 2>/dev/null)
    ic=$(curl -sk -b "$jar" -o /dev/null -w '%{http_code}' "https://127.0.0.1:$P_WEBMIN/" 2>/dev/null)
    case "$lc" in 302|303) ok "login Webmin aceptado ($lc)" ;; *) ko "login Webmin => $lc (302 esperado)" ;; esac
    [ "$ic" = "200" ] && ok "sesión Webmin válida (índice 200)" || ko "índice Webmin con sesión => $ic"
else
    sk "Webmin no está en esta imagen"
fi

# ── T5. Idempotencia ────────────────────────────────────────────────────────
hdr "T5 · idempotencia (reinicio ×2 y re-aprovisionamiento)"
lines_before=$(dx grep -c . /root/.ssh/authorized_keys 2>/dev/null | tr -d ' ')
for i in 1 2; do
    docker restart "$C" >/dev/null 2>&1
    wait_for healthy 300 healthy || ko "reinicio $i no llega a healthy"
done
ok "dos reinicios completados"
[ "$(dx grep -c . /root/.ssh/authorized_keys 2>/dev/null | tr -d ' ')" = "$lines_before" ] \
    && ok "authorized_keys sin duplicados ($lines_before líneas)" || ko "authorized_keys duplicó líneas"
dx test -f /var/lib/minivps/.provisioned 2>/dev/null && ok "marca de aprovisionamiento estable" || ko "marca perdida"
dx nginx -t >/dev/null 2>&1 && ok "nginx -t válido tras reinicios" || ko "nginx -t falla tras reinicios"
wait_for ssh_ok 60 ssh_ok && ok "SSH operativo tras reinicios" || ko "SSH roto tras reinicios"
code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "acc.local:$P_HTTPS:127.0.0.1" "https://acc.local:$P_HTTPS/")
case "$code" in 200|301) ok "sitio sigue respondiendo tras reinicios ($code)" ;; *) ko "sitio = $code tras reinicios" ;; esac
# Con la marca presente, systemd ni ejecuta la unidad (ConditionPathExists=!). Ambas
# señales valen: «ya aprovisionado» si llegó a correr, «unmet condition» si la saltó.
dx journalctl -u minivps-first-boot --no-pager 2>/dev/null | grep -qE 'ya aprovisionado|unmet condition' \
    && ok "first-boot respeta la marca (no re-aprovisiona)" || sk "sin rastro en journal (revisar a mano)"

# ── T6. Clave nueva sin recrear (el camino que documenta el README) ─────────
hdr "T6 · registrar una clave nueva sin recrear el contenedor"
cat "$WORK/other.pub" >> "$WORK/keys/authorized_keys"
docker restart "$C" >/dev/null 2>&1
wait_for healthy 300 healthy && ok "reinicio tras añadir clave => healthy" || ko "no llega a healthy tras añadir clave"
wait_for ssh_other_ok 60 ssh_other_ok && ok "la clave nueva entra SIN recrear el contenedor" \
    || ko "la clave nueva no entra (first-boot no la registró)"
n=$(dx grep -c . /root/.ssh/authorized_keys 2>/dev/null | tr -d ' ')
[ "${n:-0}" -ge 2 ] && ok "authorized_keys tiene las dos claves ($n)" || ko "authorized_keys quedó en ${n:-0}"
wait_for ssh_ok 60 ssh_ok && ok "la clave original sigue valiendo" || ko "se perdió la clave original al añadir otra"

# ── T7. Logs: rotación, retención de 90 días y guardia de disco ─────────────
hdr "T7 · logs (rotación, retención y presupuesto)"
# `command` es un builtin: hay que invocarlo con un shell, `docker exec command`
# intenta ejecutar un binario llamado «command» y falla siempre.
dx sh -c 'command -v logrotate >/dev/null' && ok "logrotate instalado en el contenedor" || ko "logrotate AUSENTE: /etc/logrotate.d/* no se ejecuta nunca"
[ "$(dx systemctl is-active logrotate.timer 2>/dev/null | head -1)" = "active" ] \
    && ok "logrotate.timer active" || ko "logrotate.timer no está activo"
[ "$(dx systemctl is-active minivps-log-guard.timer 2>/dev/null | head -1)" = "active" ] \
    && ok "minivps-log-guard.timer active" || ko "guardia de logs no activa"
# El glob del proyecto tiene que resolver a algo antes del dry-run: si no, logrotate
# avisa de un patrón sin coincidencias y el test daría un falso fallo.
dx sh -c 'mkdir -p /var/log/minivps-apps/acc && : > /var/log/minivps-apps/acc/app.log'
dx logrotate -d /etc/logrotate.d/minivps >/tmp/lrdry 2>&1
lrr=$?
if [ "$lrr" -eq 0 ]; then
    ok "política de rotación válida (dry-run)"
else
    ko "logrotate rechaza la política: $(grep -i 'error' /tmp/lrdry | head -1)"
    dx sh -c 'true'  # mantener el contenedor accesible para diagnóstico
fi

# Rotación real: 2 MB en el log del proyecto y forzar el ciclo.
dx sh -c 'mkdir -p /var/log/minivps-apps/acc && dd if=/dev/zero bs=1M count=2 2>/dev/null | base64 > /var/log/minivps-apps/acc/app.log'
dx logrotate -f /etc/logrotate.d/minivps >/dev/null 2>&1
dx sh -c 'ls /var/log/minivps-apps/acc/ | grep -q "^app.log-" ' \
    && ok "rotación: genera app.log-<fecha>" || ko "no se generó el fichero rotado"
size=$(dx stat -c %s /var/log/minivps-apps/acc/app.log 2>/dev/null || echo 1)
[ "${size:-1}" -eq 0 ] && ok "rotación: trunca el original (0 B)" || ko "el log original no se truncó ($size B)"
nrot=$(dx sh -c 'ls /var/log/minivps-apps/acc/ | grep -c "^app.log-" ')
[ "${nrot:-0}" -le 90 ] && ok "rotados del proyecto: $nrot (<= 90)" || ko "rotados $nrot > 90"

# Retención configurada de verdad (no solo en la documentación).
dx grep -q '^MaxRetentionSec=90d' /etc/systemd/journald.conf.d/90-minivps.conf 2>/dev/null \
    && ok "journald: MaxRetentionSec=90d" || ko "journald sin MaxRetentionSec=90d"
dx grep -q '^SystemMaxUse=' /etc/systemd/journald.conf.d/90-minivps.conf 2>/dev/null \
    && ok "journald: tope de espacio declarado" || ko "journald sin SystemMaxUse (sin tope)"
dx grep -qE 'rotate 90' /etc/logrotate.d/minivps 2>/dev/null \
    && ok "logrotate: rotate 90 en la política global" || ko "logrotate no tiene rotate 90"

# Guardia: debe borrar un rotado de 100 días y dejar constancia.
dx sh -c 'echo viejo | gzip > /var/log/minivps-apps/acc/viejo-20250101.gz && touch -d "100 days ago" /var/log/minivps-apps/acc/viejo-20250101.gz'
dx env LOG_RETENTION_DAYS=90 LOG_JOURNAL_MAX=2G LOG_APPS_MAX_MB=4096 /usr/local/bin/log-guard.sh >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && ok "guardia sale 0 bajo presupuesto" || ko "guardia devolvió $rc"
dx test ! -e /var/log/minivps-apps/acc/viejo-20250101.gz \
    && ok "guardia borró el rotado de 100 días (retención efectiva)" || ko "guardia NO borra rotados fuera de retención"
dx grep -q 'used_before=' /var/lib/minivps/log-guard.log 2>/dev/null \
    && ok "guardia deja registro de auditoría" || ko "guardia sin registro en /var/lib/minivps/log-guard.log"

# ── T8. Persistencia para usuarios futuros (root y no root) ─────────────────
hdr "T8 · usuarios futuros: datos persistentes y cuentas recreadas"
dx sh -c 'grep -q "^deploysvc:" /etc/minivps/users.conf || echo "deploysvc:1500:/bin/bash" >> /etc/minivps/users.conf'
dx useradd -m -u 1500 -s /bin/bash deploysvc 2>/dev/null
dx sh -c 'mkdir -p /srv/proyecto && chown deploysvc:deploysvc /srv/proyecto'
dx su - deploysvc -c 'echo hola > /home/deploysvc/nota.txt && echo estado > /srv/proyecto/datos.txt' 2>/dev/null \
    && ok "usuario no root escribió en /home y /srv" || ko "no se pudo escribir como usuario no root"
uid_antes=$(dx id -u deploysvc 2>/dev/null)
cs down >/dev/null 2>&1; cs up -d >/dev/null 2>&1
wait_for healthy 420 healthy && ok "contenedor recreado (T8)" || ko "no llega a healthy (T8)"
dx test -f /home/deploysvc/nota.txt 2>/dev/null && ok "el fichero del usuario sobrevive" || ko "/home/deploysvc/nota.txt perdido"
dx test -f /srv/proyecto/datos.txt 2>/dev/null && ok "el dato del proyecto en /srv sobrevive" || ko "/srv/proyecto/datos.txt perdido"
wait_for "cuenta recreada" 90 dx_user_ready && ok "la cuenta se recreó desde /etc/minivps/users.conf" \
    || ko "la cuenta no se recreó (los ficheros quedarían huérfanos)"
[ "$(dx id -u deploysvc 2>/dev/null)" = "$uid_antes" ] \
    && ok "el uid se conserva ($uid_antes): sin huérfanos" || ko "uid distinto: $(dx id -u deploysvc)"
[ "$(dx stat -c %u /home/deploysvc/nota.txt 2>/dev/null)" = "$uid_antes" ] \
    && ok "el fichero mantiene su dueño" || ko "el fichero cambió de dueño"

# Auditoría host-side: lo que se escribe FUERA de las raíces debe salir a la luz.
dx sh -c 'echo fuera > /etc/inventado.conf'
audit=$(bash "$ROOT/scripts/state-audit.sh" "$C" 2>&1)
rc=$?
printf '%s\n' "$audit" | grep -q '/etc/inventado.conf' \
    && ok "auditoría detecta la escritura fuera de las raíces" || ko "auditoría no detectó /etc/inventado.conf"
printf '%s\n' "$audit" | grep -q '/home/deploysvc' \
    && ko "auditoría marca /home (debería estar cubierto)" || ok "auditoría no marca las rutas persistentes"
[ "$rc" -eq 1 ] && ok "auditoría sale 1 con rutas sin persistir" || ko "auditoría devolvió $rc (esperado 1)"
dx rm -f /etc/inventado.conf

# ── T9. Presupuesto de datos (no saturación) ─────────────────────────────────
hdr "T9 · presupuesto de datos"
dx systemctl is-active minivps-storage-guard.timer >/dev/null 2>&1 \
    && ok "minivps-storage-guard.timer active" || ko "guardia de datos no activa"
dx env STORAGE_BUDGET_MB=1 /usr/local/bin/storage-guard.sh >/tmp/sg.out 2>&1; rc=$?
[ "$rc" -eq 1 ] && ok "presupuesto excedido => sale 1 (queda visible en systemctl)" || ko "con presupuesto 1 MB devolvió $rc"
dx env STORAGE_BUDGET_MB=8192 /usr/local/bin/storage-guard.sh >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "bajo presupuesto => sale 0" || ko "con presupuesto holgado devolvió $rc"
dx grep -q 'total=' /var/lib/minivps/storage-guard.log 2>/dev/null \
    && ok "guardia de datos deja registro de auditoría" || ko "sin registro en storage-guard.log"

# ── T10. Autocuración ───────────────────────────────────────────────────────
hdr "T10 · autocuración (servicio caído vuelve solo)"
[ "$(dx systemctl show -p Restart --value nginx 2>/dev/null)" = "always" ] \
    && ok "nginx: Restart=always (drop-in aplicado)" || ko "nginx sigue con Restart=no"
[ "$(dx systemctl show -p Restart --value webmin 2>/dev/null)" = "always" ] \
    && ok "webmin: Restart=always" || ko "webmin sigue con Restart=no"
[ "$(dx systemctl is-enabled minivps-health-guard.timer 2>/dev/null)" = "enabled" ] \
    && ok "health-guard.timer habilitado" || ko "health-guard.timer no habilitado"

# Muerte del proceso: systemd debe levantarlo (Restart=always), sin intervención.
# `systemctl kill` mata todo el cgroup de la unidad; con `pkill -f` el patrón
# coincide con la propia línea de pkill y no se mata nada.
dx systemctl kill -s SIGKILL nginx >/dev/null 2>&1
recovered=""
for i in $(seq 1 12); do
    [ "$(dx systemctl is-active nginx 2>/dev/null)" = active ] && { recovered=1; break; }
    sleep 2
done
[ -n "$recovered" ] && ok "nginx vuelve solo tras matar el master (sin tocar nada)" \
    || ko "nginx NO vuelve tras morir el proceso"
code=$(curl -fsS -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P_HTTP/nginx-health" 2>/dev/null)
[ "$code" = "200" ] && ok "sirve 200 tras la recuperación" || ko "health tras recuperar = ${code:-000}"

# Parada explícita: systemd NO reinicia (es una orden del operador). La guardia sí.
dx systemctl stop nginx >/dev/null 2>&1
[ "$(dx systemctl is-active nginx 2>/dev/null)" != active ] && ok "parada explícita respetada" \
    || ko "sigue activo tras systemctl stop"
dx /usr/local/bin/health-guard.sh >/dev/null 2>&1
sleep 3
[ "$(dx systemctl is-active nginx 2>/dev/null)" = active ] \
    && ok "health-guard levanta un servicio parado" || ko "health-guard no recupera nginx"
dx grep -q 'recover=ok' /var/lib/minivps/health-guard.log 2>/dev/null \
    && ok "health-guard deja constancia de la recuperación" || ko "sin registro en health-guard.log"

# ── T11. Autodiagnóstico ────────────────────────────────────────────────────
hdr "T11 · autodiagnóstico (certs, reloj, disco, journal)"
dx systemctl is-enabled minivps-selftest.timer >/dev/null 2>&1 \
    && ok "selftest.timer habilitado" || ko "selftest.timer no habilitado"
dx systemctl is-enabled minivps-cert-renew.timer >/dev/null 2>&1 \
    && ok "cert-renew.timer habilitado" || ko "cert-renew.timer no habilitado"
dx /usr/local/bin/selftest.sh >/dev/null 2>&1; rc=$?
[ "$rc" -eq 0 ] && ok "selftest sale 0 con el sistema sano" || ko "selftest sale $rc en un sistema sano"
# Certificado que caduca mañana: el autodiagnóstico DEBE detectarlo.
dx sh -c 'openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=caduca.local" \
    -keyout /etc/nginx/tls/caduca.key -out /etc/nginx/tls/caduca.crt >/dev/null 2>&1'
out=$(dx /usr/local/bin/selftest.sh 2>&1); rc=$?
[ "$rc" -eq 1 ] && ok "detecta un certificado a 1 día (sale 1)" || ko "no detecta el certificado a punto de caducar (rc=$rc)"
printf '%s\n' "$out" | grep -q 'caduca\.crt' && ok "señala el certificado concreto" || ko "no nombra el certificado"
dx rm -f /etc/nginx/tls/caduca.crt /etc/nginx/tls/caduca.key
dx /usr/local/bin/selftest.sh >/dev/null 2>&1 && ok "vuelve a 0 al retirar el certificado" || ko "sigue fallando tras retirarlo"
dx grep -q 'result=ok' /var/lib/minivps/selftest.log 2>/dev/null \
    && ok "deja historial en /var/lib/minivps/selftest.log" || ko "sin historial de autodiagnóstico"

# ── T12. Certificados (cert.sh + certbot) ───────────────────────────────────
hdr "T12 · certificados: cert.sh y renovación"
dx sh -c 'command -v certbot >/dev/null' && ok "certbot instalado (imagen congelada)" || ko "certbot AUSENTE"
dx sh -c 'command -v cert.sh >/dev/null' && ok "cert.sh existe (antes solo se anunciaba)" || ko "cert.sh AUSENTE"
dx cert.sh list >/dev/null 2>&1 && ok "cert.sh list funciona sin red" || ko "cert.sh list falla"
# Sin ACME_EMAIL debe negarse con un mensaje claro, no intentar y fallar raro.
out=$(dx env -u ACME_EMAIL /usr/local/bin/cert.sh issue ejemplo.local 2>&1); rc=$?
[ "$rc" -eq 2 ] && printf '%s' "$out" | grep -q 'ACME_EMAIL' \
    && ok "sin ACME_EMAIL falla con mensaje claro (no a medias)" \
    || ko "sin ACME_EMAIL: rc=$rc, salida inesperada"
dx test -f /etc/letsencrypt/.acc-mark && ok "/etc/letsencrypt es persistente" || ko "/etc/letsencrypt no persiste"

# ── T13. Cron gestionado (ADR-0012) ─────────────────────────────────────────
hdr "T13 · cron gestionado (persistente, sin duplicados y sin solapes)"
dx systemctl is-enabled cron >/dev/null 2>&1 && ok "cron habilitado en el arranque" || ko "cron no habilitado"
dx systemctl is-active cron >/dev/null 2>&1  && ok "cron activo" || ko "cron no activo"
dx sh -c 'systemctl show -p Restart cron | grep -q Restart=always' \
    && ok "cron con Restart=always (no muere en silencio)" || ko "cron sin Restart=always"
# Esta suite ya recreó el contenedor en T3: si el spool está, se reaplicó solo.
dx test -s /var/spool/cron/crontabs/root \
    && ok "crontab presente en el spool tras la recreación de T3" || ko "el crontab no sobrevivió a recrear"
# El spool es la fuente con @TZ@ ya sustituido: se compara ignorando esa línea.
dx bash -c 'diff <(grep -v "^CRON_TZ=" /etc/minivps/cron/minivps.crontab) <(grep -v "^CRON_TZ=" /var/spool/cron/crontabs/root)' >/dev/null 2>&1 \
    && ok "spool idéntico a la fuente del volumen (salvo CRON_TZ resuelto)" || ko "spool distinto del volumen"
dx /usr/local/bin/cron-lint.sh /etc/minivps/cron/minivps.crontab >/dev/null 2>&1 \
    && ok "el lint acepta el crontab instalado" || ko "el lint rechaza su propio crontab"
dx grep -q '@reboot /usr/local/bin/cron-catchup.sh' /var/spool/cron/crontabs/root \
    && ok "@reboot catch-up instalado" || ko "falta el @reboot catch-up"
# La herramienta real (no solo el fichero) debe listarlos.
dx crontab -l 2>/dev/null | grep -q '/usr/local/bin/cron-run' \
    && ok "crontab -l lista los trabajos" || ko "crontab -l no ve los trabajos"

# El crontab heredado (bloque repetido + --force-renewal) DEBE ser rechazado.
dx sh -c 'cat > /tmp/malo.crontab <<EOF
SHELL=/bin/bash
MAILTO=""
CRON_TZ=UTC
17 4 * * * /usr/local/bin/cron-run cert-renew --timeout 600 -- /usr/local/bin/cert.sh renew
17 4 * * * /usr/local/bin/cron-run cert-renew --timeout 600 -- /usr/local/bin/cert.sh renew
0 4 */30 * * /usr/local/bin/cron-run cert3 --force-renewal --timeout 60 -- /usr/local/bin/cert.sh renew
EOF'
out=$(dx /usr/local/bin/cron-lint.sh /tmp/malo.crontab 2>&1); rc=$?
[ "$rc" -eq 1 ] && ok "el lint rechaza duplicado + --force-renewal (rc=1)" || ko "el lint aceptó el crontab heredado (rc=$rc)"
printf '%s' "$out" | grep -qi 'duplicado'      && ok "explica el duplicado" || ko "no nombra el duplicado"
printf '%s' "$out" | grep -qi 'force-renewal'  && ok "explica el --force-renewal" || ko "no nombra el --force-renewal"
printf '%s' "$out" | grep -q "en el campo"     && ok "avisa del */30 en día del mes" || ko "no avisa del */30"

# Un crontab inválido NO puede pisar el bueno.
h_before=$(dx sha256sum /var/spool/cron/crontabs/root | cut -d' ' -f1)
dx sh -c 'cp /tmp/malo.crontab /etc/minivps/cron/minivps.crontab'
dx /usr/local/bin/cron-sync.sh >/dev/null 2>&1
h_after=$(dx sha256sum /var/spool/cron/crontabs/root | cut -d' ' -f1)
[ "$h_before" = "$h_after" ] && ok "crontab inválido rechazado: el anterior se conserva" || ko "un crontab inválido pisó el bueno"
dx grep -q 'cron-sync' /var/lib/minivps/failures.log 2>/dev/null \
    && ok "el rechazo queda en failures.log (no en silencio)" || ko "el rechazo no deja rastro"
dx sh -c 'cp /usr/local/share/minivps/minivps.crontab /etc/minivps/cron/minivps.crontab && cron-sync.sh >/dev/null 2>&1'
dx bash -c 'diff <(grep -v "^CRON_TZ=" /etc/minivps/cron/minivps.crontab) <(grep -v "^CRON_TZ=" /var/spool/cron/crontabs/root)' >/dev/null 2>&1 \
    && ok "crontab bueno restaurado y reinstalado" || ko "no se pudo restaurar el crontab"

# flock: dos ejecuciones del MISMO nombre no se solapan; la segunda se omite (exit 0).
dx sh -c 'rm -f /var/log/minivps/cron.log'
dx sh -c 'setsid cron-run solape --timeout 30 -- /bin/sleep 5 >/dev/null 2>&1 < /dev/null & echo lanzado' >/dev/null
sleep 2
rc2=$(dx sh -c 'cron-run solape --timeout 30 -- /bin/sleep 5 >/dev/null 2>&1; echo $?')
[ "$rc2" = "0" ] && ok "la segunda copia sale 0 (omitir no es fallar)" || ko "la segunda copia salió $rc2"
dx grep -q 'OMITIDO solape' /var/log/minivps/cron.log 2>/dev/null \
    && ok "el solape se registra como OMITIDO" || ko "el solape no queda registrado"
sleep 5

# Un trabajo que falla agota reintentos, alerta y sale 1.
rcf=$(dx sh -c 'cron-run fallo --retries 0 --timeout 10 -- /bin/false >/dev/null 2>&1; echo $?')
[ "$rcf" = "1" ] && ok "un trabajo fallido sale 1 (no en silencio)" || ko "un trabajo fallido salió $rcf"
dx grep -q 'cron:fallo' /var/lib/minivps/failures.log 2>/dev/null \
    && ok "el fallo llega a failures.log" || ko "el fallo no llegó a failures.log"
dx grep -q 'FALLIDO fallo' /var/log/minivps/cron.log 2>/dev/null \
    && ok "el fallo queda en cron.log" || ko "el fallo no queda en cron.log"

# Catch-up: lo vencido durante una parada se recupera en @reboot.
dx sh -c 'mkdir -p /var/lib/minivps/cron/state && date -d "3 days ago" +%s > /var/lib/minivps/cron/state/cert-renew.last'
out=$(dx /usr/local/bin/cron-catchup.sh 2>&1)
printf '%s' "$out" | grep -q 'cert-renew vencido' \
    && ok "catch-up detecta la renovación vencida" || ko "catch-up no detectó la renovación vencida"
dx sh -c 'date +%s > /var/lib/minivps/cron/state/cert-renew.last'
out=$(dx /usr/local/bin/cron-catchup.sh 2>&1)
printf '%s' "$out" | grep -q 'cert-renew al día' \
    && ok "catch-up no repite lo que está al día" || ko "catch-up repite trabajos al día"

# cron debe volver solo si muere.
dx systemctl kill -s SIGKILL cron >/dev/null 2>&1
back=0
for _i in $(seq 1 20); do
    if dx systemctl is-active cron >/dev/null 2>&1; then back=1; break; fi
    sleep 1
done
[ "$back" -eq 1 ] && ok "cron vuelve solo tras SIGKILL (Restart=always)" || ko "cron NO vuelve tras SIGKILL"

# ── Resumen ─────────────────────────────────────────────────────────────────
{
    printf '\n== RESUMEN ==\n'
    printf 'PASS=%d FAIL=%d SKIP=%d\n' "$pass" "$fail" "$skip"
    printf 'imagen=%s puertos=%s/%s/%s/%s\n' "$IMAGE" "$P_HTTP" "$P_HTTPS" "$P_SSH" "$P_WEBMIN"
    printf 'fecha=%s host=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$(hostname)"
} | tee -a "$REPORT"

[ "$fail" -eq 0 ] && { echo "RESULTADO: ACEPTADO"; exit 0; }
echo "RESULTADO: RECHAZADO ($fail fallo(s)) — NO publicar"
exit 1
