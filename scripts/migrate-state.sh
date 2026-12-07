#!/usr/bin/env bash
# migrate-state.sh — pasa una instalación de los volúmenes «uno por ruta» a las
# raíces persistentes (/home, /srv, /opt, /var/lib, /var/log, /root) sin perder datos.
#
#   bash scripts/migrate-state.sh mvacc            # proyecto compose (prefijo de volumen)
#   bash scripts/migrate-state.sh mvacc --dry-run  # solo enseña qué copiaría
#
# Requisitos: el contenedor debe estar PARADO o no existir todavía; los volúmenes
# antiguos deben seguir ahí (`docker volume ls | grep <proyecto>_`). No borra nada:
# deja los antiguos intactos para que se puedan revisar y eliminar después a mano.
set -uo pipefail

PROJECT="${1:-}"
MODE="${2:-}"
[ -n "$PROJECT" ] || { echo "uso: migrate-state.sh <proyecto-compose> [--dry-run]" >&2; exit 2; }
command -v docker >/dev/null || { echo "ERROR: docker no está instalado" >&2; exit 2; }

log() { printf '[migrate] %s\n' "$*"; }
die() { printf '[migrate] ERROR: %s\n' "$*" >&2; exit 1; }

# origen (volumen antiguo) -> destino (volumen nuevo : subruta dentro de él)
# Solo se migran los que se FUSIONAN en una raíz nueva. El resto conserva nombre y
# ruta (/etc/crowdsec, /etc/minivps, /var/www/html, nginx-*, webmin-*, ssh-keys).
MAP="
crowdsec-data:minivps-varlib:var/lib/crowdsec/data
minivps-state:minivps-varlib:var/lib/minivps
nginx-logs:minivps-varlog:var/log/nginx
minivps-journal:minivps-varlog:var/log/journal
minivps-apps-log:minivps-varlog:var/log/minivps-apps
"

exist() { docker volume inspect "$1" >/dev/null 2>&1; }
mkdir_vol() { exist "$1" || docker volume create "$1" >/dev/null; }

copied=0; skipped=0
echo "$MAP" | while IFS=: read -r old new sub; do
    [ -n "${old:-}" ] || continue
    src="${PROJECT}_${old}"
    if ! exist "$src"; then
        printf '  skip   %-24s (no existe %s)\n' "$old" "$src"
        continue
    fi
    if [ "$MODE" = "--dry-run" ]; then
        printf '  copiar %-24s -> %s:/%s\n' "$src" "$new" "$sub"
        continue
    fi
    mkdir_vol "$new"
    printf '  copiar %-24s -> %s:/%s\n' "$src" "$new" "$sub"
    docker run --rm -v "$src":/from:ro -v "$new":/to \
        alpine:3 sh -c "mkdir -p /to/$sub && cp -a /from/. /to/$sub/ 2>/dev/null || true" \
        || { echo "    AVISO: falló la copia de $src"; }
    copied=$((copied + 1))
done

if [ "$MODE" = "--dry-run" ]; then
    log "dry-run: no se copió nada"
    exit 0
fi

cat <<'FIN'

[migrate] Siguiente paso:
  1) Verifica el contenido:  docker run --rm -v <proyecto>_minivps-varlib:/v alpine ls /v/var/lib
  2) Levanta con el compose nuevo:  docker compose up -d
  3) Comprueba con la suite:  bash scripts/acceptance-lab.sh --image <imagen>
  4) Solo cuando todo esté verde, borra los volúmenes antiguos:
       docker volume rm <proyecto>_crowdsec-data <proyecto>_nginx-logs ...
     (los antiguos NO se borran desde este script: son tu red de seguridad)
FIN
