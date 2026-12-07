#!/usr/bin/env bash
# cron-lint.sh — valida el crontab gestionado ANTES de instalarlo.
#
#   cron-lint.sh <fichero>
#
# Un crontab roto no se instala: cron-sync.sh conserva el anterior y lo registra.
# Este es el gate que convierte «el operador pegó lo que le pasaron por chat» en
# un fichero que no programa tres veces la misma renovación ni agota el límite de
# certificados duplicados de Let's Encrypt.
#
# RECHAZA (exit 1, con línea y motivo):
#   1. líneas que no son comentario, ni «5 campos + comando», ni «@keyword + comando»
#   2. @keyword desconocido (solo reboot/yearly/annually/monthly/weekly/daily/midnight/hourly)
#   3. trabajos DUPLICADOS: misma programación + mismo comando normalizado
#   4. --force-renewal en certbot o --force en acme.sh (5 certificados duplicados/semana)
#   5. «~» en la ruta del programa (el shell de cron no la expande) o programa relativo
#   6. trabajos que no pasan por /usr/local/bin/cron-run (sin lock, timeout ni alerta)
#   7. VNC sin ENABLE_VNC=1
# AVISA (exit 0): sin CRON_TZ/TZ explícito, sin MAILTO="", y «*/N» en el día del mes.
set -uo pipefail

f=${1:-}
if [ -z "$f" ] || [ ! -r "$f" ]; then
    printf 'uso: cron-lint.sh <fichero>\n' >&2
    exit 2
fi

errors=0; warnings=0
err()  { printf 'cron-lint: línea %s: %s\n' "$2" "$1" >&2; errors=$((errors + 1)); }
warn() { printf 'cron-lint: aviso %s: %s\n' "$2" "$1" >&2; warnings=$((warnings + 1)); }

declare -A seen=()
declare -A kw=( [reboot]=1 [yearly]=1 [annually]=1 [monthly]=1 [weekly]=1 [daily]=1 [midnight]=1 [hourly]=1 )
has_tz=0; has_mailto=0; n=0; jobs=0

while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=${line%$'\r'}
    trimmed=$(printf '%s' "$line" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

    # Variables de entorno del crontab: no son trabajos.
    case "$trimmed" in
        CRON_TZ=*|TZ=*) has_tz=1; continue ;;
        MAILTO=*)       has_mailto=1; continue ;;
        SHELL=*|PATH=*|HOME=*|LOGNAME=*) continue ;;
        ''|'#'*)        continue ;;
    esac

    first=${trimmed%%[[:space:]]*}
    if [ "$first" = "$trimmed" ]; then
        err "línea sin comando: '$trimmed'" "$n"
        continue
    fi

    case "$first" in
        @*)
            [ -n "${kw[${first#@}]:-}" ] || err "keyword desconocido: $first" "$n"
            sched=$first
            cmd=${trimmed#"$first"}
            cmd=$(printf '%s' "$cmd" | sed 's/^[[:space:]]*//')
            ;;
        *)
            # shellcheck disable=SC2086
            read -r m h dom mon dow cmd_rest <<<"$trimmed"
            if [ -z "${cmd_rest:-}" ]; then
                err "faltan campos: se esperan 5 de tiempo + comando" "$n"
                continue
            fi
            for fld in "$m" "$h" "$dom" "$mon" "$dow"; do
                case "$fld" in
                    *[!0-9*,/-]*) err "campo de tiempo inválido: '$fld'" "$n" ;;
                esac
            done
            case "$dom" in
                \*/[0-9]*) warn "'*/N' en el campo día-del-mes = días N y (N+1), no «cada N días»; para mensual usa 1" "$n" ;;
            esac
            sched="$m $h $dom $mon $dow"
            cmd=$cmd_rest
            ;;
    esac

    [ -n "$cmd" ] || { err "programación sin comando" "$n"; continue; }
    jobs=$((jobs + 1))

    # Duplicados: tres bloques pegados = tres renovaciones forzadas a la misma hora.
    key="$sched|$cmd"
    if [ -n "${seen[$key]:-}" ]; then
        err "trabajo DUPLICADO (ya definido en la línea ${seen[$key]}): $sched $cmd" "$n"
    else
        seen[$key]=$n
    fi

    # Trampas de rate limit: Let's Encrypt permite 5 certificados idénticos por semana.
    case "$cmd" in
        *--force-renewal*)
            err "--force-renewal agota el límite de 5 certificados duplicados/semana; usa 'cert.sh renew'" "$n" ;;
    esac
    case "$cmd" in
        *acme.sh*--force*|*--force*acme.sh*)
            err "acme.sh --force: misma trampa de rate limit, y acme.sh no está en la imagen (solo certbot)" "$n" ;;
    esac

    # El shell de cron (dash, sin login) no expande «~» ni resuelve PATH de usuario.
    case "$cmd" in
        '~'*|'~/'*) err "ruta con «~»: no se expande en cron; usa ruta absoluta" "$n" ;;
    esac

    # Contrato del repo: todo trabajo pasa por cron-run.
    case "$cmd" in
        /usr/local/bin/cron-run\ *) : ;;
        /usr/local/bin/cron-catchup.sh) : ;;
        *) err "el trabajo no pasa por /usr/local/bin/cron-run (sin lock, timeout ni alerta)" "$n" ;;
    esac

    # El objetivo de cron-run también debe ser absoluto.
    case "$cmd" in
        *" -- "*)
            target=${cmd##* -- }
            case "$target" in
                /*) : ;;
                *) err "comando relativo tras «--»: '$target' (cron no tiene tu PATH)" "$n" ;;
            esac
            ;;
    esac

    case "$cmd" in
        *vnc*)
            if [ "${ENABLE_VNC:-0}" != "1" ]; then
                err "VNC sin ENABLE_VNC=1: escritorio remoto en el borde del WAF no se activa por accidente" "$n"
            fi
            ;;
    esac
done < "$f"

[ "$has_tz" -eq 1 ]     || warn "sin CRON_TZ/TZ explícito: los trabajos corren en la zona del contenedor ($(cat /etc/timezone 2>/dev/null || echo UTC))" "-"
[ "$has_mailto" -eq 1 ] || warn 'sin MAILTO="": cron intentará mandar correo, no hay MTA y el fallo quedaría invisible' "-"
[ "$jobs" -gt 0 ]       || warn "el fichero no define ningún trabajo" "-"

if [ "$errors" -gt 0 ]; then
    printf 'cron-lint: %d error(es), %d aviso(s) — NO se instala\n' "$errors" "$warnings" >&2
    exit 1
fi
printf 'cron-lint: OK (%d trabajo(s) en %d línea(s), %d aviso(s))\n' "$jobs" "$n" "$warnings"
exit 0
