# Respaldos de bases de datos

Objetivo: respaldos **verificados**, no solo ejecutados. Un dump que no se ha probado a
restaurar no es un respaldo, es una esperanza.

## Configuración

```bash
install -m 600 /dev/null /etc/minivps/backup.env
```

```dotenv
BACKUP_DIR=/var/backups/minivps
BACKUP_RETENTION_DAYS=14

# Cifrado (opcional pero recomendado si el respaldo sale del host)
BACKUP_PASSPHRASE=cadena-larga-aleatoria

# Copia fuera del host (opcional; requiere rclone configurado)
# BACKUP_REMOTE="rclone b2:mi-bucket/minivps"

# Orígenes. Con host networking, los contenedores se alcanzan por 127.0.0.1:<puerto>
PG_TARGETS="postgres://usuario:clave@127.0.0.1:5432/mibd"
MYSQL_TARGETS="usuario:clave@127.0.0.1:3306/mibd"
```

El temporizador `minivps-db-backup.timer` corre a las **03:30** con hasta 15 min de dispersión,
`Persistent=true` (si el equipo estuvo apagado, se ejecuta al volver) y el servicio con
`CPUQuota=50%`, `Nice=10` e IO de baja prioridad: **respaldar no debe tumbar el servicio**.

## Por qué es eficiente

| Motor | Comando | Motivo |
|---|---|---|
| PostgreSQL | `pg_dump -Fc --compress=9` | formato custom: ya comprimido, permite `pg_restore -t tabla` y restauraciones parciales |
| MySQL/MariaDB | `mysqldump --single-transaction --quick` + `zstd -19` | `--single-transaction` no bloquea InnoDB; `--quick` no carga la tabla en memoria |
| Ambos | verificación tras el dump | `pg_restore --list` y `zstd -t`/`gzip -t` sobre el fichero recién creado |
| Cifrado | `openssl enc -aes-256-cbc -pbkdf2 -iter 200000` | sin dependencias extra |
| Retención | `find -mtime +N -delete` | por antigüedad, no por número de ficheros |

## Verificación manual

```bash
# ejecutar ahora
docker exec minivps systemctl start minivps-db-backup.service
docker exec minivps journalctl -u minivps-db-backup --no-pager | tail -20

# ¿existe el fichero y es válido?
docker exec minivps ls -lh /var/backups/minivps
docker exec minivps sh -c 'pg_restore --list /var/backups/minivps/pg-mibd-*.dump | head'

# el temporizador está armado
docker exec minivps systemctl list-timers minivps-db-backup.timer
```

## Restaurar

**PostgreSQL**

```bash
# base nueva, nunca encima de la de producción
docker exec -i minivps createdb -h 127.0.0.1 -U usuario mibd_restore
docker exec -i minivps pg_restore -h 127.0.0.1 -U usuario -d mibd_restore \
    --no-owner --no-privileges < /ruta/pg-mibd-AAAAMMDD-HHMMSS.dump

# solo una tabla
docker exec -i minivps pg_restore -h 127.0.0.1 -U usuario -d mibd_restore -t pedidos < dump
```

**MySQL/MariaDB**

```bash
zstd -d -c mysql-mibd-*.sql.zst | docker exec -i minivps mysql -h 127.0.0.1 -u usuario mibd_restore
```

Si el fichero está cifrado: `openssl enc -d -aes-256-cbc -pbkdf2 -pass env:BACKUP_PASSPHRASE -in x.enc -out x`.

## Regla de oro

**Prueba la restauración una vez al trimestre**, en una base aparte (`*_restore`) y con datos
reales. Es la única forma de saber que el respaldo sirve antes de necesitarlo.

## Lo que este mecanismo no cubre

- **Filestore** de aplicaciones (adjuntos, imágenes): vive en volúmenes de Docker; se respalda
  aparte con `tar` o `rclone`.
- **Consistencia transaccional multi-base**: si dos bases se relacionan, sus dumps son
  independientes; para eso hace falta snapshot del volumen o `pg_basebackup` + PITR.
- **Copia fuera del host**: si no configuras `BACKUP_REMOTE`, el respaldo vive en el mismo
  disco que los datos. Sirve contra borrados, no contra la pérdida del servidor.
