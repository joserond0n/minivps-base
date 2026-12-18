#!/usr/bin/env bash
# ssh-keys-sync.sh — registra las claves públicas de /etc/minivps/keys en
# /root/.ssh/authorized_keys.
#
# Se ejecuta en CADA arranque (no detrás de la marca .provisioned): una clave
# añadida después del primer arranque debe registrarse igual, y la marca de
# aprovisionamiento impide que el resto de first-boot.sh vuelva a correr.
#
# Idempotente: compara línea a línea y solo añade lo que falta, así que no
# duplica claves ni desordena el fichero entre arranques.
#
# Entradas aceptadas desde el directorio montado (cualquiera de las dos):
#   /etc/minivps/keys/authorized_keys   (fichero, formato authorized_keys)
#   /etc/minivps/keys/*.pub             (una o varias claves públicas)
set -euo pipefail

KEYS_DIR=/etc/minivps/keys
AUTH=/root/.ssh/authorized_keys
log() { printf '[ssh-keys] %s\n' "$*"; }

mkdir -p /root/.ssh
chmod 0700 /root/.ssh
touch "$AUTH"
chmod 0600 "$AUTH"

[ -d "$KEYS_DIR" ] || { log "sin $KEYS_DIR montado; no hay claves que importar"; exit 0; }

# Reunir candidatas: authorized_keys + *.pub, normalizando y validando formato.
CAND=$(mktemp)
cleanup() { rm -f "$CAND"; }
trap cleanup EXIT

for f in "$KEYS_DIR"/authorized_keys "$KEYS_DIR"/*.pub; do
    [ -f "$f" ] || continue
    # Solo líneas que empiezan por un tipo de clave reconocido; se ignoran
    # comentarios, vacías, y basura que dejaría a sshd sin arrancar.
    while IFS= read -r line; do
        case "$line" in
            ssh-*|ecdsa-*|sk-*) printf '%s\n' "$line" >> "$CAND" ;;
            ""|"#"*) ;;
            *) log "ignorada línea no válida en $(basename "$f")" ;;
        esac
    done < "$f"
done

if [ ! -s "$CAND" ]; then
    rm -f "$CAND"
    log "AVISO: $KEYS_DIR no contiene claves válidas; el acceso SSH quedará solo por contraseña o bloqueado"
    exit 0
fi

# Deduplicar DENTRO de las candidatas. El directorio puede traer la misma clave
# dos veces: `authorized_keys` y un `*.pub` con el mismo contenido. Sin este
# paso, las dos entradas pasan el chequeo contra /root/.ssh/authorized_keys
# (que está vacío en el primer arranque) y se escriben duplicadas.
# Medido: T4 de acceptance-lab.sh -> "se esperaba 1 clave, hay '2'".
uniq "$CAND" > "${CAND}.uniq" && mv "${CAND}.uniq" "$CAND"

ADDED=0
while IFS= read -r key; do
    [ -n "$key" ] || continue
    if grep -qxF -- "$key" "$AUTH"; then
        continue
    fi
    printf '%s\n' "$key" >> "$AUTH"
    ADDED=$((ADDED+1))
done < "$CAND"

TOTAL=$(grep -c . "$AUTH" 2>/dev/null || echo 0)
if [ "$ADDED" -gt 0 ]; then
    log "añadidas $ADDED clave(s); total ahora $TOTAL"
else
    log "sin cambios; $TOTAL clave(s) ya registrada(s)"
fi
