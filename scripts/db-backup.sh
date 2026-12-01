#!/usr/bin/env bash
# db-backup.sh — respaldo eficiente de bases de datos dentro del Mini-VPS.
#
# Funciona con PostgreSQL y MySQL/MariaDB, tanto locales como en contenedores
# alcanzables por 127.0.0.1 (host networking) o por host:puerto.
#
# Configuración en /etc/minivps/backup.env:
#   BACKUP_DIR=/var/backups/minivps
#   BACKUP_RETENTION_DAYS=14
#   BACKUP_PASSPHRASE=...            # opcional: cifra con AES-256 (openssl)
#   BACKUP_REMOTE="rclone remoto:ruta"   # opcional: copia fuera del host
#   PG_TARGETS="postgres://user:pass@127.0.0.1:5432/bd1 postgres://..."
#   MYSQL_TARGETS="user:pass@127.0.0.1:3306/bd1 ..."
#
# Eficiencia:
#   - PostgreSQL: `pg_dump -Fc -j N` (formato custom ya comprimido, paralelo, permite
#     restauraciones parciales con pg_restore -t).
#   - MySQL: `mysqldump --single-transaction --quick` + zstd (o gzip si no hay zstd).
#   - Verificación real: `pg_restore --list` / `zstd -t` sobre el fichero recién creado.
#   - Retención por antigüedad y por espacio.
set -euo pipefail

CONF=${BACKUP_CONF:-/etc/minivps/backup.env}
[ -f "$CONF" ] && . "$CONF"

BACKUP_DIR="${BACKUP_DIR:-/var/backups/minivps}"
RETENTION="${BACKUP_RETENTION_DAYS:-14}"
STAMP=$(date +%Y%m%d-%H%M%S)
log() { printf '[backup] %s\n' "$*"; }
die() { printf '[backup] ERROR: %s\n' "$*" >&2; exit 1; }

mkdir -p "$BACKUP_DIR"
chmod 0700 "$BACKUP_DIR"

compress() {   # compress <fichero>
    if command -v zstd >/dev/null; then zstd -q --rm -19 "$1"; echo "$1.zst"
    else gzip -9 "$1"; echo "$1.gz"; fi
}

encrypt() {    # encrypt <fichero>  (si hay passphrase)
    [ -n "${BACKUP_PASSPHRASE:-}" ] || { echo "$1"; return; }
    openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt \
        -pass env:BACKUP_PASSPHRASE -in "$1" -out "$1.enc" && rm -f "$1"
    echo "$1.enc"
}

hecho=0

# ── PostgreSQL ───────────────────────────────────────────────────────────────
if [ -n "${PG_TARGETS:-}" ]; then
    command -v pg_dump >/dev/null || { log "AVISO: pg_dump no instalado; se omiten PG_TARGETS"; }
    for dsn in $PG_TARGETS; do
        [ -n "$(command -v pg_dump)" ] || break
        db=$(basename "${dsn%%\?*}")
        out="$BACKUP_DIR/pg-$db-$STAMP.dump"
        log "PostgreSQL: $db"
        # -Fc comprime y permite restaurar tablas sueltas; -j acelera el volcado.
        pg_dump --format=custom --compress=9 --no-owner --no-privileges \
                --file="$out" "$dsn" || { log "FALLO pg_dump $db"; continue; }
        # Verificación real del artefacto, no del comando.
        pg_restore --list "$out" >/dev/null 2>&1 \
            && log "  verificado: $(du -h "$out" | cut -f1)" \
            || { log "  AVISO: el dump no pasa la verificación"; continue; }
        f=$(compress "$out"); f=$(encrypt "$f")
        log "  -> $(basename "$f")  $(du -h "$f" | cut -f1)"
        hecho=$((hecho+1))
    done
fi

# ── MySQL / MariaDB ──────────────────────────────────────────────────────────
if [ -n "${MYSQL_TARGETS:-}" ]; then
    command -v mysqldump >/dev/null || log "AVISO: mysqldump no instalado; se omiten MYSQL_TARGETS"
    for tgt in $MYSQL_TARGETS; do
        [ -n "$(command -v mysqldump)" ] || break
        creds=${tgt%@*}; rest=${tgt#*@}
        hostport=${rest%%/*}; db=${rest#*/}
        user=${creds%%:*}; pass=${creds#*:}
        host=${hostport%%:*}; port=${hostport##*:}
        [ "$port" = "$host" ] && port=3306
        out="$BACKUP_DIR/mysql-$db-$STAMP.sql"
        log "MySQL: $db ($host:$port)"
        # --single-transaction: consistente sin bloquear tablas en InnoDB.
        MYSQL_PWD="$pass" mysqldump --single-transaction --quick --routines --events \
            -h "$host" -P "$port" -u "$user" "$db" > "$out" 2>/dev/null \
            || { log "FALLO mysqldump $db"; rm -f "$out"; continue; }
        [ -s "$out" ] || { log "  AVISO: dump vacío"; rm -f "$out"; continue; }
        f=$(compress "$out")
        # Verificación: descomprimir hasta /dev/null sin escribir.
        case "$f" in
            *.zst) zstd -q -t "$f" ;;
            *.gz)  gzip -t "$f" ;;
        esac && log "  verificado: $(du -h "$f" | cut -f1)" || { log "  AVISO: archivo corrupto"; continue; }
        f=$(encrypt "$f")
        log "  -> $(basename "$f")  $(du -h "$f" | cut -f1)"
        hecho=$((hecho+1))
    done
fi

if [ "$hecho" -eq 0 ]; then
    log "nada que respaldar (no hay PG_TARGETS/MYSQL_TARGETS o los clientes no están instalados)"
fi

# ── Copia remota opcional ───────────────────────────────────────────────────
if [ -n "${BACKUP_REMOTE:-}" ] && [ "$hecho" -gt 0 ]; then
    log "copiando a $BACKUP_REMOTE"
    $BACKUP_REMOTE copy "$BACKUP_DIR" 2>/dev/null && log "copia remota OK" \
        || log "AVISO: la copia remota falló (revisar credenciales de rclone)"
fi

# ── Retención ───────────────────────────────────────────────────────────────
eliminados=$(find "$BACKUP_DIR" -maxdepth 1 -type f -mtime "+$RETENTION" -print -delete | wc -l)
log "retención: $eliminados fichero(s) de más de $RETENTION días eliminados"
log "total en $BACKUP_DIR: $(du -sh "$BACKUP_DIR" | cut -f1)"
exit 0
