#!/usr/bin/env bash
# install-minivps.sh — arranca el Mini-VPS desde la imagen publicada en un solo paso.
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/joserond0n/minivps-base/main/scripts/install-minivps.sh)
#   .../install-minivps.sh --alt-ports          # 48080/48443/49809/41000 (host con puertos ocupados)
#   .../install-minivps.sh --dir /opt/minivps   # otro directorio
#   .../install-minivps.sh --keep               # no borra el contenedor existente
#
# Idempotente: se puede reejecutar. No toca nada fuera del directorio y del contenedor.
# Reejecutarlo RECREA el contenedor (docker rm -f) pero NO borra el estado: los
# volúmenes declarados en el compose conservan sitios, claves SSH, Webmin, backups
# y marcas de aprovisionamiento. Solo `docker compose down -v` los destruye.
# Existe porque pegar un `docker run` largo en una terminal se rompe con el salto de línea
# ("flag needs an argument: 'v' in -v") y deja fragmentos ejecutándose como comandos.
set -euo pipefail

REPO=joserond0n/minivps-base
BRANCH=main
DIR=/opt/minivps
ALT=0; KEEP=0

log() { printf '[minivps] %s\n' "$*"; }
die() { printf '[minivps] ERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --alt-ports) ALT=1; shift ;;
        --dir)       DIR="${2:-}"; [ -n "$DIR" ] || die "--dir necesita ruta"; shift 2 ;;
        --keep)      KEEP=1; shift ;;
        -h|--help)   sed -n '2,14p' "$0"; exit 0 ;;
        *)           die "opción desconocida: $1" ;;
    esac
done

# ── 1. Requisitos ───────────────────────────────────────────────────────────
command -v docker >/dev/null || die "docker no está instalado"
docker compose version >/dev/null 2>&1 || die "falta el plugin docker compose v2"
docker info >/dev/null 2>&1 || die "sin acceso al daemon docker (¿sudo o grupo docker?)"
command -v curl >/dev/null || die "falta curl"

# ── 2. Ficheros ─────────────────────────────────────────────────────────────
mkdir -p "$DIR"
cd "$DIR"
log "descargando compose de $REPO ($BRANCH)"
curl -fsSL -o docker-compose.yml \
    "https://raw.githubusercontent.com/$REPO/$BRANCH/docker-compose.bridge.yml" \
    || die "no se pudo descargar el compose (¿repo privado o sin red?)"

# ── 2b. Claves de administración ────────────────────────────────────────────
# El compose monta ./keys en el contenedor y first-boot registra las claves de
# keys/authorized_keys. Se crea el directorio aquí para que el primer arranque
# avise con un mensaje claro en vez de fallar con "Permission denied (publickey)".
mkdir -p "$DIR/keys"
chmod 0700 "$DIR/keys"
if [ ! -f "$DIR/keys/authorized_keys" ]; then
    : > "$DIR/keys/authorized_keys"
    chmod 0600 "$DIR/keys/authorized_keys"
fi
log "claves SSH: pega tu clave pública en $DIR/keys/authorized_keys (se registra al arrancar)"

if [ "$ALT" = "1" ]; then
    cat > docker-compose.override.yml <<'YAML'
# Generado por install-minivps.sh --alt-ports
services:
  minivps:
    ports: !override
      - "48080:80"
      - "48443:443"
      - "49809:22"
      - "41000:10000"
YAML
    log "puertos alternativos: 48080-80 · 48443-443 · 49809-22 · 41000-10000"
else
    rm -f docker-compose.override.yml
    log "puertos: 80-80 · 443-443 · 9809-22 · 10000-10000"
fi

# ── 3. Contenedores previos ─────────────────────────────────────────────────
if [ "$KEEP" != "1" ]; then
    for c in minivps minivps-bridge; do
        if docker inspect "$c" >/dev/null 2>&1; then
            log "eliminando contenedor previo: $c"
            docker rm -f "$c" >/dev/null
        fi
    done
fi

# ── 4. Arranque ─────────────────────────────────────────────────────────────
log "arrancando (pull + up)"
docker compose up -d 2>&1 | tail -3

# ── 5. Espera del healthcheck ───────────────────────────────────────────────
NAME=$(docker compose ps --format '{{.Name}}' 2>/dev/null | head -1)
[ -n "$NAME" ] || die "no se pudo determinar el nombre del contenedor"
for i in $(seq 1 60); do
    st=$(docker inspect -f '{{.State.Health.Status}}' "$NAME" 2>/dev/null || echo unknown)
    [ "$st" = healthy ] && break
    sleep 5
done
st=$(docker inspect -f '{{.State.Health.Status}}' "$NAME" 2>/dev/null || echo unknown)
if [ "$st" != healthy ]; then
    docker logs --tail 40 "$NAME" 2>&1
    die "healthcheck en '$st' (logs arriba)"
fi

# ── 5b. Esperar al aprovisionamiento ────────────────────────────────────────
# first-boot tarda 1-3 min (espera al LAPI). Si se ejecuta vps-admin-access antes
# de que termine, el aprovisionamiento puede sobrescribir la config de SSH.
log "esperando a que el primer arranque termine (marca .provisioned)"
for i in $(seq 1 60); do
    docker exec "$NAME" test -f /var/lib/minivps/.provisioned 2>/dev/null && break
    sleep 5
done
if docker exec "$NAME" test -f /var/lib/minivps/.provisioned 2>/dev/null; then
    log "primer arranque completado"
else
    log "AVISO: aún no hay marca de aprovisionamiento; revisa docker logs $NAME"
fi

# ── 6. Resumen ──────────────────────────────────────────────────────────────
IP=$(hostname -I 2>/dev/null | awk '{print $1}')
SSHP=$(docker port "$NAME" 22 2>/dev/null | head -1 | awk -F: '{print $NF}')
WEBP=$(docker port "$NAME" 10000 2>/dev/null | head -1 | awk -F: '{print $NF}')
SSHP=${SSHP:-9809}
WEBP=${WEBP:-10000}
echo
log "contenedor $NAME: $(docker inspect -f '{{.State.Status}} / {{.State.Health.Status}}' "$NAME")"
log "puertos publicados:"
docker ps --filter "name=$NAME" --format '{{.Ports}}' | tr ',' '\n' | sed 's/^/    /'
printf '\n[minivps] Listo. Siguiente paso (una sola línea):\n\n'
printf "    docker exec -it %s vps-admin-access --password 'TuClaveLarga'\n\n" "$NAME"
printf '  y comprobar:\n\n'
printf '    docker exec %s vps-admin-access --status\n' "$NAME"
printf "    curl -k -o /dev/null -w 'webmin=%%{http_code}\\\\n' https://%s:%s/\n" "${IP:-127.0.0.1}" "$WEBP"
printf '    ssh -p %s root@%s\n\n' "$SSHP" "${IP:-<ip>}"
printf '  Directorio con el compose: %s\n' "$DIR"
printf '  Reejecutar este instalador es seguro (idempotente).\n'
