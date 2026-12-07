#!/usr/bin/env bash
# cert.sh — emisión, despliegue y renovación de certificados con certbot (webroot).
#
#   cert.sh issue <dominio> [--name <sitio>] [--staging|--dry-run]
#   cert.sh renew [--dry-run]        # lo llama el timer 2 veces al día
#   cert.sh deploy                   # copia los certificados emitidos a /etc/nginx/tls
#   cert.sh list                     # caducidad de cada certificado en uso
#
# Por qué existe: README y vps-add-service anunciaban `cert.sh issue`, pero el
# binario no existía y no había ningún cliente ACME: los certificados autofirmados
# caducaban a los 365 días sin aviso ni renovación.
#
# Requisitos: dominio resolviendo a este servidor y 80 alcanzable desde Internet
# (HTTP-01). Sin eso, `--staging` o `--dry-run` sirven para probar el flujo.
set -uo pipefail

WEBROOT=/var/www/html
TLSDIR=/etc/nginx/tls
EMAIL="${ACME_EMAIL:-}"

log() { printf '[cert] %s\n' "$*"; }
die() { printf '[cert] ERROR: %s\n' "$*" >&2; exit 2; }

deploy() {
    local d name n=0
    mkdir -p "$TLSDIR"
    for d in /etc/letsencrypt/live/*/; do
        [ -d "$d" ] || continue
        name=$(basename "$d")
        # Solo se despliega lo que ya tiene sitio: no se inventan ficheros.
        [ -f "$TLSDIR/$name.crt" ] || continue
        cp -f "$d/fullchain.pem" "$TLSDIR/$name.crt" || { log "AVISO: no pude copiar $name"; continue; }
        cp -f "$d/privkey.pem"  "$TLSDIR/$name.key" || { log "AVISO: no pude copiar la clave $name"; continue; }
        chmod 0600 "$TLSDIR/$name.key"; chmod 0644 "$TLSDIR/$name.crt"
        n=$((n + 1))
    done
    if [ "$n" -gt 0 ]; then
        nginx -t >/dev/null 2>&1 && systemctl reload nginx && log "desplegados $n certificado(s); nginx recargado"
    else
        log "nada que desplegar"
    fi
}

cmd="${1:-}"; shift || true
case "$cmd" in
    issue)
        DOMAIN="${1:-}"; [ -n "$DOMAIN" ] || die "uso: cert.sh issue <dominio> [--name n] [--staging|--dry-run]"
        shift
        NAME=""; MODE=""
        while [ $# -gt 0 ]; do
            case "$1" in
                --name)    NAME="${2:-}"; shift 2 ;;
                --staging) MODE="--staging"; shift ;;
                --dry-run) MODE="--dry-run"; shift ;;
                *) die "opción desconocida: $1" ;;
            esac
        done
        NAME="${NAME:-${DOMAIN%%.*}}"
        command -v certbot >/dev/null || die "certbot no está instalado en esta imagen"
        [ -n "$EMAIL" ] || die "define ACME_EMAIL (correo de registro ACME) en el .env y reinicia"
        mkdir -p "$WEBROOT/.well-known/acme-challenge"
        log "emitiendo $DOMAIN (nombre: $NAME) ${MODE:-producción}"
        # shellcheck disable=SC2086
        certbot certonly --webroot -w "$WEBROOT" -d "$DOMAIN" --cert-name "$NAME" \
            --non-interactive --agree-tos -m "$EMAIL" --keep-until-expiring $MODE \
            || die "certbot falló (¿80 alcanzable y dominio apuntando aquí?)"
        deploy
        ;;
    renew)
        # Exclusión mutua: el timer (00:17/12:17), el cron (04:17/16:17) y un
        # `cert.sh renew` a mano pueden coincidir. Dos renovaciones simultáneas
        # gastan cuota del proveedor y escriben el mismo estado a la vez.
        exec 8>/run/minivps-cert-renew.lock
        flock -n 8 || { log "renovación ya en curso en otro proceso: se omite"; exit 0; }
        DRY=""
        [ "${1:-}" = "--dry-run" ] && DRY="--dry-run"
        command -v certbot >/dev/null || die "certbot no está instalado"
        # shellcheck disable=SC2086
        certbot renew $DRY --deploy-hook "/usr/local/bin/cert.sh deploy" || die "certbot renew falló"
        log "renovación revisada"
        ;;
    deploy)
        deploy
        ;;
    list)
        shopt -s nullglob
        for c in "$TLSDIR"/*.crt; do
            exp=$(openssl x509 -enddate -noout -in "$c" 2>/dev/null | cut -d= -f2)
            printf '%-28s %s\n' "$(basename "$c" .crt)" "${exp:-?}"
        done
        shopt -u nullglob
        [ -n "${c:-}" ] || log "sin certificados en $TLSDIR"
        ;;
    *)
        sed -n '2,11p' "$0"
        exit 2
        ;;
esac
