# minivps-base — Mini-VPS liviano, congelado y autocontenido

Plantilla propia de **servidor en contenedor** para desplegar servicios de cualquier tipo:

- **nginx** como único punto de publicación (80/443) y **CrowdSec + motor AppSec** (CRS in-band)
  filtrando SQLi/XSS/LFI antes de que lleguen a la aplicación.
- **systemd real** (`systemctl`) y **apt** disponibles dentro del contenedor.
- **Todos los puertos TCP/UDP** alcanzables con `network_mode: host`; el filtrado lo decide
  **UFW desde dentro**.
- **Imagen liviana y congelada**: base fijada por digest, documentación/manuales/locales
  excluidos desde `dpkg`, `apt-mark hold` sobre todo lo instalado. Nada se actualiza solo.
- **Sin nada de VentaX/Odoo**: solo la plataforma y sus servicios internos.

> **Autoría y asistencia:** construido con la asistencia de **Eli Agent**
> (AR Multiservices int. SRL). Alcance real en [`docs/AI_ASSISTANCE.md`](docs/AI_ASSISTANCE.md)
> y firma en [`NOTICE.md`](NOTICE.md).

## Arranque (menos de 5 minutos)

```bash
cp .env.example .env && chmod 600 .env   # fija UFW_ADMIN_IP antes de nada
docker compose up -d
docker exec minivps systemctl is-system-running
curl -fsS http://127.0.0.1/nginx-health
docker exec minivps ufw status numbered
```

> **Nombre del contenedor:** `minivps` en el compose de host
> (`docker-compose.yml`) y **`minivps-bridge`** en el aislado
> (`docker-compose.bridge.yml`, el que baja `install-minivps.sh`). Si copias un
> `docker exec` y responde `No such container`, es esto: no está roto.

## ⚠️ Antes de habilitar UFW

Con `network_mode: host` el contenedor comparte la pila de red del host: **UFW dentro del
contenedor escribe en el cortafuegos del HOST**. Por eso el arranque exige `UFW_ADMIN_IP`
(regla de hombre muerto) y está pensado para un host o VM **dedicada**.

Si no defines `UFW_ADMIN_IP`, el script abre `22/tcp` a cualquiera y lo deja registrado en el
log para que no te quedes fuera.

## Publicar un servicio

```bash
docker exec -it minivps vps-add-service api \
    --upstream 127.0.0.1:3000 --domain api.cliente.com --max-body 64m
docker exec -it minivps ufw allow 3000/tcp comment 'api'   # si debe ser accesible sin nginx
```

## Acceso SSH — solo clave pública (obligatorio)

La imagen no acepta contraseña: `root` tiene la contraseña bloqueada y `sshd` solo ofrece
`publickey`. Si `authorized_keys` está vacío, el login responde exactamente
`Permission denied (publickey)`.

```bash
# 1) en tu PC
ssh-keygen -t ed25519 -f ~/.ssh/minivps -C "admin@mi-pc"

# 2) en el servidor, ANTES del primer arranque (lo monta el compose)
printf '%s\n' "$(cat ~/.ssh/minivps.pub)" >> keys/authorized_keys
chmod 700 keys && chmod 600 keys/authorized_keys

# 3) entrar
ssh -p 9809 root@<ip-del-servidor>
```

Con el contenedor ya corriendo se puede añadir la clave sin recrearlo:

```bash
docker exec minivps sh -c 'mkdir -p /root/.ssh && printf "%s\n" "ssh-ed25519 AAAA..." \
  >> /root/.ssh/authorized_keys && chmod 700 /root/.ssh && chmod 600 /root/.ssh/authorized_keys \
  && chown -R root:root /root/.ssh'
docker exec minivps sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication)'
# permitrootlogin without-password · passwordauthentication no
```

No hace falta reiniciar: `sshd` relee `authorized_keys` en cada intento. Nunca pegues la
clave **privada** (el fichero sin `.pub`) ni un PEM.

### Alternativa: entrar con contraseña de root (opt-in, no recomendado)

Si necesitas administrar sin clave (por ejemplo desde un equipo ajeno), habilítalo de
forma explícita. **No** viene activado en la imagen.

```bash
# .env
SSH_ALLOW_PASSWORD=1
SSH_ROOT_PASSWORD=<contraseña larga; genérala con: openssl rand -base64 24>
```

```bash
docker compose up -d --force-recreate
docker exec minivps sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication)'
# permitrootlogin yes · passwordauthentication yes
ssh -p 9809 root@<ip-del-servidor>
```

Sin dejar la contraseña en el entorno (mejor):

```bash
docker exec -it minivps passwd root      # la pide dos veces, no queda en el historial
docker exec minivps sh -c 'sed -i "s/^PermitRootLogin.*/PermitRootLogin yes/;s/^PasswordAuthentication.*/PasswordAuthentication yes/" /etc/ssh/sshd_config.d/10-minivps.conf && sshd -t && systemctl restart ssh'
```

Riesgo: `root` por contraseña en un puerto expuesto es objetivo de fuerza bruta. Usa una
contraseña larga, limita el puerto por IP en el cortafuegos del host y ten presente que
CrowdSec mitiga pero no elimina el riesgo. Ver
[ADR-0006](docs/adr/0006-ssh-contrasena-opt-in.md) y `SECURITY.md`.

### Si ya no puedes entrar: rescate en una orden

Dentro del contenedor, `vps-admin-access` deja el acceso garantizado y verificado:

```bash
# SSH de root con contraseña + Webmin en el 10000 + reglas de ufw
docker exec -it minivps vps-admin-access --password 'ClaveLargaGenerada' --admin-ip <tu-ip>

# solo mirar cómo está (no cambia nada)
docker exec minivps vps-admin-access --status
```

Deja `PermitRootLogin yes`, `PasswordAuthentication yes`, la contraseña aplicada, Webmin en
el 10000 y los puertos 22/10000 permitidos (solo desde `--admin-ip` si lo indicas). Termina
imprimiendo el estado efectivo de sshd, la cuenta root, los puertos y ufw.

Ojo con la trampa de sshd: **usa el primer valor** de cada directiva y lee
`sshd_config.d/*.conf` en orden alfabético, así que un `99-*.conf` **no** sobrescribe a
`10-minivps.conf`. Edita el 10- o usa un prefijo menor.

## Publicar todos los puertos en `0.0.0.0` (acceso desde cualquier origen)

Por defecto `docker-compose.bridge.yml` publica los cuatro puertos en todas las
interfaces. El resultado esperado de `docker ps` es exactamente:

```
0.0.0.0:80->80/tcp, [::]:80->80/tcp,
0.0.0.0:443->443/tcp, [::]:443->443/tcp,
0.0.0.0:9809->22/tcp, [::]:9809->22/tcp,
0.0.0.0:10000->10000/tcp, [::]:10000->10000/tcp
```

Si falta el 10000 (o cualquier otro), el puerto **no está publicado** en ese contenedor: no
es un problema de Webmin ni del cortafuegos. Se corrige publicándolo.

```bash
# docker run equivalente, con los cuatro puertos
docker run -d --name minivps --restart unless-stopped \
  --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock \
  -p 80:80 -p 443:443 -p 9809:22 -p 10000:10000 \
  -e UFW_ENABLE=0 \
  ghcr.io/joserond0n/minivps-base:latest
```

Para añadir el 10000 a un contenedor que ya corre hay que **recrearlo** (las publicaciones
de puertos no se cambian en caliente):

```bash
docker compose up -d --force-recreate     # con la sección ports actualizada
docker ps --format '{{.Names}} {{.Ports}}' | grep 10000
```

Ojo con el cortafuegos interior: si `UFW_ENABLE=1` y defines `UFW_ADMIN_IP`, el 22 y el 10000
quedan **restringidos a esa IP** aunque Docker los publique en 0.0.0.0. Para acceso desde
cualquier origen, deja `UFW_ADMIN_IP` vacía (o `UFW_ENABLE=0`) y filtra en el host si hace
falta.

## Inactivar y reactivar un sitio

```bash
docker exec -it minivps vps-del-service api              # inactiva (mantiene el fichero)
docker exec -it minivps vps-del-service api --enable     # reactiva
docker exec -it minivps vps-del-service api --purge      # elimina site + certificado
docker exec -it minivps vps-del-service --list           # estado de todos
```

El script valida con `nginx -t` y **revierte el cambio** si nginx rechaza la configuración:
un sitio mal editado nunca deja el servidor sin arrancar. Manualmente es lo mismo:

```bash
docker exec minivps sh -c 'rm -f /etc/nginx/sites-enabled/api.conf \
  && nginx -t && systemctl reload nginx'
```

## Webmin (puerto 10000)

Webmin viene **instalado y habilitado**: escucha en `10000` con TLS propio, así que no pasa
por nginx ni por el WAF (`sites-enabled` no lo afecta).

```bash
# contraseña de root (sin ella no hay login: de fábrica está bloqueada)
docker exec -it minivps passwd root

# comprobaciones
docker exec minivps systemctl is-active webmin        # active
docker exec minivps ss -lnt | grep 10000              # 0.0.0.0:10000
curl -k -o /dev/null -w '%{http_code}\n' https://<ip>:10000/   # 200
```

- Compose en bridge: publica `10000:10000`. Con `network_mode: host` ya está accesible.
- UFW: abre 10000 **solo desde `UFW_ADMIN_IP`** si está definida; si no, lo abre avisando.
- Desactivar: `docker exec minivps systemctl disable --now webmin`.
- Riesgo: Webmin ha tenido CVE de ejecución remota. Restringe el origen por IP, usa
  contraseña larga y no lo expongas a Internet abierto. Ver
  [ADR-0007](docs/adr/0007-webmin-en-10000.md) y `SECURITY.md`.

## Persistencia: raíces FHS (usuarios y proyectos futuros incluidos)

Los volúmenes no enumeran rutas sueltas: montan las **raíces** donde vive el estado. Así,
cualquier usuario o proyecto que aparezca **después** queda cubierto sin tocar el compose.

| Raíz | Qué sobrevive | Por qué así |
|---|---|---|
| `/home` | usuarios actuales y **futuros** (`useradd` crea el home dentro) | uid/gid se conservan |
| `/srv` | proyectos desplegados | convención de servicio en Linux |
| `/opt` | aplicaciones de terceros | ídem |
| `/var/log` | nginx, journal y logs de proyectos (con retención de 90 días) | auditoría forense |
| `/var/lib/crowdsec`, `/var/lib/postgresql`, `/var/lib/mysql`, `/var/lib/redis`, `/var/lib/minivps` | estado de cada servicio | `/var/lib` **no** se monta entero (ver abajo) |
| `/etc/crowdsec`, `/etc/webmin`, `/etc/minivps`, `/etc/nginx/{sites,tls,realip.d}` | configuración que el operador cambia | el resto de `/etc` debe venir de la imagen |
| `/var/www/html`, `/var/backups/minivps`, `/root/.ssh` | contenido, respaldos y acceso | — |

**Por qué `/var/lib` no se monta entero:** contiene `dpkg` y `systemd`. Un volumen ahí haría
que al actualizar la imagen el contenedor siguiera leyendo la base de datos de paquetes
anterior: paquetes nuevos con registro viejo, sistema inconsistente. Se monta
`/var/lib/<servicio>`, que es donde de verdad escribe cada base de datos.

**Las cuentas se recrean, los datos no.** `/etc/passwd` tampoco es volumen (misma razón que
`dpkg`). La lista de usuarios vive en `/etc/minivps/users.conf` y `first-boot` la aplica en
cada arranque:

```bash
# /etc/minivps/users.conf  (dentro del contenedor; es volumen)
deploysvc:1500:/bin/bash
```

```bash
docker exec minivps sh -c 'echo "deploysvc:1500:/bin/bash" >> /etc/minivps/users.conf'
docker restart minivps     # se crea con uid 1500 y su home en el volumen
```

Reglas que se derivan:

- **`docker restart` no es una prueba de persistencia**: conserva la capa escribible. La prueba
  es `docker compose down` (sin `-v`) y `up -d`.
- **`docker compose down -v` destruye el estado**, usuarios incluidos. Es la única orden que
  borra los volúmenes.
- Re-ejecutar `install-minivps.sh` **recrea el contenedor y conserva el estado**.

### Demostrar que nada importante vive fuera (auditoría)

```bash
bash scripts/state-audit.sh minivps          # 0 = todo cubierto · 1 = rutas sin persistir
```

Compara lo que cambió en la capa escribible (`docker diff`) con los montajes declarados y lista
lo que se perdería. No lo impide: **lo demuestra**. Ruido conocido (`/run`, `/etc/machine-id`,
`dpkg`) se ignora; se puede ampliar con `/etc/minivps/state-audit.ignore`.

### Presupuesto de datos (que nadie sature el disco)

`minivps-storage-guard.timer` (cada 30 min) mide `/home` + `/srv` + `/opt` + `/var/lib/<servicio>`
y avisa con los cinco mayores consumidores cuando se pasa. **No borra datos del cliente.**

```bash
STORAGE_BUDGET_MB=8192     # .env — presupuesto total
docker exec minivps tail -5 /var/lib/minivps/storage-guard.log
```

### Migrar una instalación existente

```bash
bash scripts/migrate-state.sh <proyecto-compose> --dry-run   # ver qué copiaría
bash scripts/migrate-state.sh <proyecto-compose>             # copiar (no borra los antiguos)
```

## Pruebas de aceptación (antes de decir «publicado»)

```bash
bash scripts/acceptance-lab.sh --image <imagen> [--keep]
```

Ejecuta T0–T7 sobre un contenedor aislado en puertos 58081/58444/59811/51001:
arranque limpio offline, **login SSH con un cliente real** (y control negativo con una
clave no registrada), **persistencia frente a recreación**, WAF (ban → 403), login de
Webmin, doble reinicio sin duplicar claves, clave nueva sin recrear y **rotación de logs con
retención de 90 días**. Sale `0` solo si todo pasa; la salida se pega en
[`docs/lab/LAST_TEST_REPORT.md`](docs/lab/LAST_TEST_REPORT.md).

## Logs y retención (90 días sin llenar el disco)

Ningún log puede crecer sin techo. Hay tres capas, y las tres se prueban en T7:

| Capa | Qué hace | Dónde |
|---|---|---|
| `logrotate` + timer | rota a diario, `rotate 90`, `maxsize 100M`, gzip | `/etc/logrotate.d/minivps` |
| journald | `MaxRetentionSec=90d` y `SystemMaxUse=2G` | `/etc/systemd/journald.conf.d/90-minivps.conf` |
| guardia | cada 15 min purga rotados fuera de retención y fuerza rotación/vacuum si se pasa del presupuesto | `minivps-log-guard.timer` → `/usr/local/bin/log-guard.sh` |

Se configura por entorno, sin editar ficheros:

```bash
# .env
LOG_RETENTION_DAYS=90      # días que se conserva todo lo rotado
LOG_JOURNAL_MAX=2G         # tope duro del journal
LOG_APPS_MAX_MB=1024       # presupuesto de logs de nginx + proyectos
```

**Regla que no se puede esconder: el tope de espacio gana a los 90 días.** Si un servicio
escribe más de lo presupuestado, journald borra lo más antiguo antes de los 90 días. Es
deliberado: prefiero perder log antiguo a tumbar el servidor. Para 90 días duros hay que
dimensionar (o externalizar los logs).

Cuánto ocupa de verdad (línea de access log ≈250 B, gzip ≈10 % del texto):

| Tráfico | 90 días en texto | 90 días comprimido |
|---|---|---|
| 10 k req/día | 0,21 GB | 0,02 GB |
| 100 k req/día | 2,10 GB | 0,21 GB |
| 1 M req/día | 20,95 GB | 2,10 GB |

**Convención para cualquier proyecto desplegado dentro:** `vps-add-service` ya le crea
`/var/log/minivps-apps/<nombre>/` (con volumen propio) y su snippet de rotación. El proyecto
solo tiene que escribir ahí, o por stdout a journald.

```bash
# comprobar en cualquier momento
docker exec minivps logrotate -d /etc/logrotate.d/minivps   # dry-run: qué rotaría
docker exec minivps journalctl --disk-usage                # cuánto ocupa el journal
docker exec minivps tail -5 /var/lib/minivps/log-guard.log # qué hizo la guardia
```

## Estabilidad y automatización (dos planificadores, un dueño por trabajo)

El PID 1 es systemd y **la infraestructura corre en timers**: se habilitan en la imagen,
sobreviven al reinicio y comparten journal, dependencias y `OnFailure`.

Además hay **cron** para los certificados y los trabajos del operador (ADR-0012), pero no
crudo: cada línea pasa por `cron-run`, que aporta `flock` (sin solapes), `timeout`,
reintentos y alerta a `failures.log`. El crontab vive en el volumen y se reinstala en cada
arranque, porque `/var/spool/cron` **no** es volumen: sin ese paso desaparecía al recrear.

| Timer / unidad | Cadencia | Para qué |
|---|---|---|
| `minivps-first-boot` | cada arranque | claves, usuarios, política de logs, drop-ins del operador |
| `minivps-health-guard` | 2 min | **autocuración**: reinicia nginx/CrowdSec/bouncer/Webmin/sshd si están caídos o mudos |
| `minivps-selftest` | 1 h | certs (<14 días), reloj, disco/inodos, errores del journal |
| `minivps-cert-renew` | 2×/día | `certbot renew` + despliegue a `/etc/nginx/tls` + reload |
| `minivps-log-guard` | 15 min | retención de 90 días y presupuesto de logs |
| `minivps-storage-guard` | 30 min | presupuesto de datos (`/home`, `/srv`, `/opt`, `/var/lib`) |
| `logrotate` | diario | rotación con `rotate 90` |

### Cron (gestionado, no crudo)

| Trabajo | Cadencia | Para qué |
|---|---|---|
| `cert-renew` | 04:17 y 16:17 | `certbot renew` — solo actúa si faltan <30 días |
| `cert-deploy` | 05:37 | copia a `/etc/nginx/tls`, `nginx -t` y reload |
| `@reboot cron-catchup` | cada arranque | recupera lo vencido con el contenedor parado |

```bash
docker exec -it minivps nano /etc/minivps/cron/minivps.crontab   # ÚNICO punto de edición
docker exec minivps cron-sync.sh                                 # valida e instala ya
docker exec minivps tail -20 /var/log/minivps/cron.log
docker exec minivps systemctl status cron                        # debe estar active
```

`cron-lint.sh` rechaza duplicados, `--force-renewal` (Let's Encrypt limita a **5 certificados
duplicados por semana**), rutas con `~` y trabajos sin `cron-run`. Si el fichero no pasa el
lint, **no se instala**: se conserva el anterior y queda en `failures.log`. La renovación de
certificados tiene exclusión mutua real con el timer (`flock` dentro de `cert.sh`), así que
coincidir no gasta cuota. Detalle completo: [`docs/operations/CRON.md`](docs/operations/CRON.md).

### Si un servicio muere

Dos capas, y las dos se prueban en T10:

1. **`Restart=always`** por drop-in en `nginx` y `webmin` (venían con `Restart=no`): si el
   proceso muere, vuelve en 3 s.
2. **`health-guard`**: si el servicio está «activo» pero ya no responde (`/nginx-health`,
   LAPI, Webmin), lo reinicia — con cooldown de 5 min por servicio para no entrar en bucle.

Los fallos dejan rastro **persistente** en `/var/lib/minivps/failures.log` (no rota, es
volumen), porque el journal sí rota y a las 3:00 nadie lo está mirando.

### Certificados (lo que antes se anunciaba y no existía)

```bash
docker exec -it minivps cert.sh issue erp.cliente.com     # ACME_EMAIL obligatorio en .env
docker exec minivps cert.sh renew --dry-run               # probar sin gastar límites
docker exec minivps cert.sh list                          # caducidad de cada certificado
```

`cert.sh` usa certbot por webroot: el server por defecto ya sirve
`/.well-known/acme-challenge/`. El resultado se copia a `/etc/nginx/tls/<sitio>.crt|key` y se
recarga nginx. `/etc/letsencrypt` es volumen, así que la renovación conserva su estado al
recrear el contenedor.

**Sin dominio público ni 80 alcanzable no hay emisión real** — usa `--staging` o `--dry-run`
para validar el flujo. Los autofirmados no se renuevan solos: `selftest` avisa 14 días antes.

### Ajustes del cliente que sobreviven

```bash
# dentro del contenedor, en el volumen /etc/minivps
echo -e '[Service]\nEnvironment=CERT_WARN_DAYS=30' > /etc/minivps/systemd.d/minivps-selftest.conf
docker restart minivps     # first-boot lo instala en /etc/systemd/system/<unidad>.d/
```

Un `systemctl edit` directo se pierde al recrear (`/etc/systemd` no es volumen); este camino no.

### Diagnóstico rápido

```bash
docker exec minivps systemctl list-timers --all      # qué corre y cuándo
docker exec minivps tail -5 /var/lib/minivps/selftest.log
docker exec minivps tail -5 /var/lib/minivps/health-guard.log
docker exec minivps tail -5 /var/lib/minivps/failures.log
docker exec minivps systemctl status cron                    # cron vivo
docker exec minivps tail -5 /var/log/minivps/cron.log        # qué corrió y cómo acabó
```

## Superficie nginx (rutas y para qué sirve cada una)

| Ruta | Uso |
|---|---|
| `/etc/nginx/sites-available/` | un fichero por sitio; aquí se edita |
| `/etc/nginx/sites-enabled/` | symlinks; **presencia = sitio publicado** |
| `/etc/nginx/nginx.conf` | configuración global (TLS, límites, logs, `map`) |
| `/etc/nginx/conf.d/` | fragmentos incluidos en `http{}` (aquí entra el bouncer Lua de CrowdSec) |
| `/etc/nginx/modules-enabled/*.conf` | `load_module` de los paquetes |
| `/etc/nginx/modules/` | módulos propios (`load_module /etc/nginx/modules/x.so;`) |
| `/etc/nginx/stream.d/*.conf` | proxy TCP/UDP (`stream{}`): Postgres, MQTT, etc. |
| `/etc/nginx/realip.d/*.conf` | `set_real_ip_from` generado desde `REALIP_TRUSTED` |
| `/etc/nginx/tls/<sitio>.crt|.key` | certificados por sitio |

Ciclo de trabajo, siempre el mismo:

```bash
docker exec -it minivps sh                                   # dentro del contenedor
vi /etc/nginx/sites-available/mi-sitio.conf
ln -sfn /etc/nginx/sites-available/mi-sitio.conf /etc/nginx/sites-enabled/mi-sitio.conf
nginx -t && systemctl reload nginx                           # sin -t no recargues
```

Proxy TCP con `/etc/nginx/stream.d/` (el módulo `stream` viene instalado):

```bash
docker exec -it minivps cp /etc/nginx/stream.d/postgres.conf.example \
                           /etc/nginx/stream.d/postgres.conf
docker exec -it minivps vi /etc/nginx/stream.d/postgres.conf   # allowlist + deny all
docker exec -it minivps sh -c 'nginx -t && systemctl reload nginx'
docker exec minivps ss -lnt | grep 3541
```

`stream{}` está vacío por defecto: no abre ningún puerto hasta que pongas un `*.conf`.
Un fichero de `stream.d` **debe** terminar en `deny all`.

## Servicios internos que ya arrancan

| Servicio | Puerto | Función |
|---|---|---|
| nginx | 80 / 443 | publicación y TLS |
| crowdsec | 127.0.0.1:8080 | detección (LAPI) |
| motor AppSec | 127.0.0.1:7422 | inspección HTTP (CRS in-band) |
| crowdsec-nginx-bouncer | — | bloqueo HTTP (403 / captcha) |
| crowdsec-firewall-bouncer | — | bloqueo por paquete (nftables) |
| sshd | 22 | administración |
| webmin | 10000 | panel de administración (TLS propio, fuera del WAF) |
| ufw | — | cortafuegos (opt-in con `UFW_ENABLE=1`) |

## Respaldos de bases de datos

Incluye `db-backup.sh` + temporizador diario (03:30) con verificación real del artefacto:

- PostgreSQL: `pg_dump -Fc` (comprimido, permite restaurar una tabla suelta).
- MySQL/MariaDB: `mysqldump --single-transaction` + `zstd`.
- Cifrado opcional con AES-256, copia remota opcional con `rclone`, retención por días.
- `CPUQuota=50%` y IO de baja prioridad: respaldar no tumba el servicio.

Configuración y restauración: [`docs/operations/BACKUPS.md`](docs/operations/BACKUPS.md).

## Documentación

| Documento | Contenido |
|---|---|
| [`docs/threat-model.md`](docs/threat-model.md) | STRIDE y riesgos aceptados |
| [`docs/adr/`](docs/adr/) | 4 decisiones con sus concesiones |
| [`docs/deployment/README.md`](docs/deployment/README.md) | variables, paso a paso, rollback |
| [`docs/operations/RUNBOOK.md`](docs/operations/RUNBOOK.md) | operación diaria y fallos comunes |
| [`docs/incident-response/PLAYBOOK.md`](docs/incident-response/PLAYBOOK.md) | incidentes sobre el propio borde |
| [`docs/lab/LAST_TEST_REPORT.md`](docs/lab/LAST_TEST_REPORT.md) | resultados medidos |

## Advertencia que no se puede omitir

Sin parches automáticos, la imagen **hereda los CVE conocidos** de sus versiones. Se actualiza
**reconstruyendo** con un tag nuevo y probándolo, no con `apt upgrade` en caliente. Ver
[ADR-0004](docs/adr/0004-base-liviana-congelada.md).

## Licencia

Uso interno de AR Multiservices int. SRL. Ver [`NOTICE.md`](NOTICE.md).
