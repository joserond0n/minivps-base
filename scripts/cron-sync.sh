#!/usr/bin/env bash
# cron-sync.sh — valida e instala el crontab gestionado (volumen → spool de cron).
#
# Por qué existe: /var/spool/cron NO es volumen. Sin este paso, al recrear el
# contenedor el crontab desaparece y parece que «cron se murió». Se ejecuta en
# cada arranque, antes de cron.service (minivps-cron-sync.service).
#
#   Fuente de verdad : /etc/minivps/cron/minivps.crontab   (volumen, editable)
#   Plantilla         : /usr/local/share/minivps/minivps.crontab (imagen)
#   Destino           : /var/spool/cron/crontabs/root
#
# Un crontab inválido NO se instala: se conserva el anterior, se deja constancia
# en failures.log y el arranque continúa. Un fichero roto del operador no puede
# tumbar el servidor, pero tampoco puede colarse en el planificador.
#
# También sustituye @TZ@ por la zona horaria real (TZ del entorno o UTC) y siembra
# catchup.conf si no existe.
set -uo pipefail

SRC=/etc/minivps/cron/minivps.crontab
TEMPLATE=/usr/local/share/minivps/minivps.crontab
CATCHUP=/etc/minivps/cron/catchup.conf
CATCHUP_TPL=/usr/local/share/minivps/catchup.conf
SPOOL=/var/spool/cron/crontabs
LINT=/usr/local/bin/cron-lint.sh
ALERT=/usr/local/bin/minivps-alert.sh
TMP=/run/minivps-crontab.$$
log() { printf '[cron-sync] %s\n' "$*"; }

trap 'rm -f "$TMP"' EXIT

mkdir -p "$(dirname "$SRC")" "$SPOOL" /var/lib/minivps/cron/state /var/lib/minivps/cron/locks

# Semilla: el operador tiene un fichero editable desde el primer arranque.
if [ ! -s "$SRC" ]; then
    if [ -s "$TEMPLATE" ]; then
        install -m 0644 -o root -g root "$TEMPLATE" "$SRC"
        log "crontab sembrado desde la plantilla de la imagen"
    else
        log "sin crontab ni plantilla: nada que instalar"
        exit 0
    fi
fi
[ -s "$CATCHUP" ] || { [ -s "$CATCHUP_TPL" ] && install -m 0644 "$CATCHUP_TPL" "$CATCHUP"; }

# Zona horaria explícita: un cron en UTC cuando el operador razona en otra zona
# es un fallo silencioso de cuatro horas.
TZVAL="${TZ:-UTC}"
case "$TZVAL" in
    ''|*[!A-Za-z0-9/_+-]*) TZVAL=UTC ;;
esac
sed "s|@TZ@|$TZVAL|g" "$SRC" > "$TMP"
chmod 0600 "$TMP"

if [ ! -x "$LINT" ]; then
    log "FALTA cron-lint.sh: no se instala nada (sin validación no hay garantía)"
    exit 1
fi
if ! "$LINT" "$TMP"; then
    log "crontab INVÁLIDO: se conserva el anterior y se registra el fallo"
    [ -x "$ALERT" ] && "$ALERT" "cron-sync" "crontab inválido en $SRC (ver cron-lint)" || true
    exit 0
fi

# Permisos del spool tal como los espera cron (1730 root:crontab).
chown root:crontab "$SPOOL" 2>/dev/null || true
chmod 1730 "$SPOOL" 2>/dev/null || true

if cmp -s "$TMP" "$SPOOL/root" 2>/dev/null; then
    log "crontab sin cambios ($(grep -cvE '^[[:space:]]*(#|$)' "$TMP") línea(s) activa(s)))"
    exit 0
fi

install -m 0600 -o root -g crontab "$TMP" "$SPOOL/root" || { log "no pude escribir en $SPOOL"; exit 1; }
log "crontab instalado: $(grep -cvE '^[[:space:]]*(#|$)' "$TMP") línea(s) activa(s), TZ=$TZVAL"
# cron relee el spool cuando cambia su mtime; no hace falta reiniciarlo.
exit 0
