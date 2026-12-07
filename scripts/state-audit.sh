#!/usr/bin/env bash
# state-audit.sh — demuestra que lo que cambia dentro del contenedor vive en un volumen.
#
# Se ejecuta en el HOST: `docker diff` solo existe desde fuera del contenedor.
#
#   bash scripts/state-audit.sh minivps            # audita y resume
#   bash scripts/state-audit.sh minivps --list     # lista cada ruta sin persistir
#
# Salida: 0 = todo lo modificado está cubierto por un montaje · 1 = hay rutas que se
# perderían al recrear el contenedor. Pensado para cron del host y para la suite (T8).
#
# Por qué existe: los volúmenes cubren rutas conocidas. Cualquier otra escritura
# (un proyecto que guarda en /etc, un usuario que crea /datos, una app que escribe
# en /usr/local) se pierde al recrear y **nadie se entera**. Esto lo hace visible.
set -uo pipefail

CONTAINER="${1:-minivps}"
MODE="${2:-}"
[ -n "$CONTAINER" ] || { echo "uso: state-audit.sh <contenedor> [--list]" >&2; exit 2; }
docker inspect "$CONTAINER" >/dev/null 2>&1 || { echo "ERROR: no existe el contenedor $CONTAINER" >&2; exit 2; }

# Ruido esperado de un sistema que arranca: no es estado del usuario ni del proyecto.
DEFAULT_IGNORE='
/etc/machine-id
/etc/mtab
/etc/resolv.conf
/etc/hosts
/etc/hostname
/etc/subuid
/etc/subgid
/etc/adjtime
/etc/ld.so.cache
/run
/tmp
/var/tmp
/var/cache
/var/spool
/var/lib/systemd
/var/lib/dbus
/var/lib/apt
/var/lib/dpkg
/var/lib/urandom
'

mapfile -t MOUNTS < <(docker inspect -f '{{range .Mounts}}{{.Destination}}{{"\n"}}{{end}}' "$CONTAINER" | grep -v '^$')
[ "${#MOUNTS[@]}" -gt 0 ] || { echo "AVISO: el contenedor no declara montajes" >&2; }

covered() {
    local p="$1" m
    for m in "${MOUNTS[@]}"; do
        [ "$p" = "$m" ] && return 0
        case "$p" in "$m"/*) return 0 ;; esac
    done
    return 1
}

ignored() {
    local p="$1" i
    for i in $DEFAULT_IGNORE; do
        [ "$p" = "$i" ] && return 0
        case "$p" in "$i"/*) return 0 ;; esac
    done
    if [ -f /etc/minivps/state-audit.ignore ]; then
        while IFS= read -r i; do
            case "$i" in ''|'#'*) continue ;; esac
            [ "$p" = "$i" ] && return 0
            case "$p" in "$i"/*) return 0 ;; esac
        done < /etc/minivps/state-audit.ignore
    fi
    return 1
}

bad=0
while IFS= read -r p; do
    covered "$p" && continue
    ignored "$p" && continue
    printf 'SIN PERSISTIR: %s\n' "$p"
    bad=$((bad + 1))
done < <(docker diff "$CONTAINER" 2>/dev/null | awk '{print $2}' | sort -u)

echo "--"
echo "montajes: ${#MOUNTS[@]} · rutas sin persistir: $bad"
if [ "$MODE" = "--list" ]; then
    printf 'montajes declarados:\n'
    printf '  %s\n' "${MOUNTS[@]}"
fi

if [ "$bad" -eq 0 ]; then
    echo "RESULTADO: OK — todo lo modificado está en un volumen"
    exit 0
fi
echo "RESULTADO: ATENCIÓN — $bad ruta(s) se perderían al recrear el contenedor"
echo "Acción: moverlas a /home, /srv, /opt o /var/log (raíces persistentes), declarar"
echo "el volumen en el compose, o añadirlas a /etc/minivps/state-audit.ignore si son ruido."
exit 1
