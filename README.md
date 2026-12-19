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

Para que eso no ocurra, el compose monta **`./keys:/etc/minivps/keys:ro`** y la unidad
`minivps-ssh-keys.service` copia esas claves a `/root/.ssh/authorized_keys` en **cada
arranque** (idempotente: no duplica, y una clave añadida después se registra igual).

```bash
# 1) en tu PC
ssh-keygen -t ed25519 -f ~/.ssh/minivps -C "admin@mi-pc"

# 2) en el servidor, ANTES del primer arranque (lo monta el compose)
mkdir -p keys
printf '%s\n' "$(cat ~/.ssh/minivps.pub)" >> keys/authorized_keys
chmod 700 keys && chmod 600 keys/authorized_keys

# 3) entrar
ssh -p 9809 root@<ip-del-servidor>
```

Se acepta cualquiera de las dos formas dentro de `keys/`: un fichero `authorized_keys` o
varios `*.pub`. Añadir una clave **con el contenedor corriendo** ya no exige recrearlo:

```bash
# deja el .pub en keys/ y aplica sin reiniciar el contenedor
docker exec <contenedor> ssh-keys-sync.sh
```

> El directorio se monta **entero**, nunca el fichero suelto: un bind de
> `./keys/authorized_keys:/root/.ssh/authorized_keys` con el fichero inexistente lo crea
> como **directorio** y `sshd` deja de leer claves.

### Persistencia de datos

Los datos sobreviven a `docker compose down` + `up` (sin `-v`). Se montan **raíces**, no
rutas sueltas, para que usuarios y proyectos futuros persistan sin editar el compose:

    /root  /var/www  /srv  /opt  /home  /mnt
    /var/log  /var/lib/minivps
    /etc/nginx/sites-available  /etc/nginx/sites-enabled
    /var/lib/<servicio>   (postgresql, mysql, redis, crowdsec/data)

`/var/lib` **no** se monta entero: contiene `dpkg` y `systemd` y congelaría la
actualización de la imagen. Tampoco `/usr`.

**No persisten** (viven en la capa escribible): el resto de `/etc`, `/var` y `/usr`.
Si un proyecto necesita guardar algo, que use `/opt`, `/srv`, `/home` o `/mnt`.

⚠️ Montar `/home` tapa `/home/ubuntu` de la imagen base (sus `.bashrc`/`.profile`).
El proyecto no usa ese usuario; si lo necesitas, vive en `/root`.

Comprobar en 5 segundos:

```bash
docker exec <c> sh -c 'echo x > /home/p && echo x > /mnt/p'
docker compose down && docker compose up -d && sleep 60
docker exec <c> cat /home/p /mnt/p     # siguen ahi
```

`docker compose down` conserva los volúmenes; `docker compose down -v` **los borra**.

Verificación completa antes de publicar: `bash scripts/acceptance-lab.sh --image <imagen>`.
Debe imprimir `RESULTADO: ACEPTADO`.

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

## Desplegar: las tres vías

Misma imagen (`ghcr.io/joserond0n/minivps-base:<version>`), tres formas de ponerla en marcha.
**Fija la versión** (no uses `latest` en producción): en las tres, `IMAGE_REF` la selecciona.

| Vía | Cuándo | Compose |
|---|---|---|
| **A — Coolify (PaaS)** | Ya hay un proxy delante; el contenedor no es el borde | `docker-compose.coolify.yml` |
| **B — Compose local (VM propia)** | El contenedor es el borde: 80/443 con TLS y bloqueo por IP | `docker-compose.yml` (modo host) |
| **C — Manual (una orden)** | Prueba, rescate, un solo contenedor sin compose | `docker run` |

En las tres, los 16 puertos de proyecto (`9700 9701 9702 9800 9801 9900 9901 8702 8072 8076
8078 8079 8080 8081 8773 8872`) quedan en `0.0.0.0` y `::` — lo que pide `--privileged`
y lo que la imagen declara en `EXPOSE`.

---

### A — Coolify

1. En el panel: *New Resource* → *Docker Compose* → pega `docker-compose.coolify.yml`.
2. `IMAGE_REF=ghcr.io/joserond0n/minivps-base:<version>` en el bloque de variables.
3. En *Custom Docker Options*: `--privileged` (sin él, systemd como PID 1 sale con `exit 255`).
4. Novedades: el domino apunta al **puerto 80** del contenedor (`expose: ["80"]`; el compose
   ya lo declara). Rutas de bind **absolutas** para `keys` (`./keys` no resuelve igual en Coolify).

```bash
# verificar (en el servidor de Coolify)
docker ps --filter name=<nombre>-minivps --format '{{.Names}} {{.Status}}'   # healthy
curl -fsS -o /dev/null -w '%{http_code}\n' http://127.0.0.1/nginx-health     # 200
docker inspect <id> --format '{{index .Config.Labels "org.opencontainers.image.version"}}'
```

Guía completa (requisitos, claves SSH, rollback, problemas conocidos): `docs/deployment/COOLIFY.md`.

---

### B — Compose local (modo host, VM propia)

```bash
mkdir -p /opt/minivps/keys && cd /opt/minivps
cp /ruta/al/repo/docker-compose.yml .            # o docker-compose.bridge.yml para pruebas aisladas
cat > .env <<'ENV'
IMAGE_REF=ghcr.io/joserond0n/minivps-base:<version>
UFW_ADMIN_IP=<tu-ip-de-administracion>
BRAND_NAME=AR Multiservices Int.
ENV
ssh-keygen -t ed25519 -N '' -f keys/admin -C admin@mi-pc   # tu clave de acceso
docker compose up -d
docker compose ps                                    # → healthy
docker compose logs --tail=50
```

⚠️ `network_mode: host` + `UFW_ENABLE=1` (por defecto) escribe el **cortafuegos del HOST**.
Fija `UFW_ADMIN_IP` **antes** de levantar o te quedas fuera. Para un lab/host compartido, usa
`docker-compose.bridge.yml` (`UFW_ENABLE=0`, publica puertos uno a uno).

```bash
# manejo
docker compose restart            # reinicia (conserva volumenes)
docker compose down               # para y borra el contenedor (volumenes se quedan)
docker compose down -v            # ⚠️ borra tambien los volumenes (datos y crowdsec.db)
docker compose up -d --force-recreate   # recrea con la imagen/version actual del .env
```

---

### C — Manual (`docker run`)

```bash
docker run -d --name minivps --privileged --cgroupns=host \
  --tmpfs /run --tmpfs /run/lock \
  -p 22:22 -p 80:80 -p 443:443 -p 10000:10000 \
  -p 9700:9700 -p 9701:9701 -p 9702:9702 -p 9800:9800 -p 9801:9801 \
  -p 9900:9900 -p 9901:9901 -p 8702:8702 -p 8072:8072 -p 8076:8076 \
  -p 8078:8078 -p 8079:8079 -p 8080:8080 -p 8081:8081 -p 8773:8773 -p 8872:8872 \
  -v /opt/minivps/keys:/etc/minivps/keys:ro \
  -e SSH_ALLOW_PASSWORD=0 -e BRAND_NAME='AR Multiservices Int.' \
  ghcr.io/joserond0n/minivps-base:<version>
```

`--privileged` es obligatorio (systemd como PID 1). Sin `-p` publicado, el puerto queda solo
dentro; con `-p p:p` se publica en `0.0.0.0`.

```bash
# manejo
docker exec -it minivps systemctl status nginx
docker exec minivps journalctl -u crowdsec --no-pager -n 50
docker restart minivps
docker rm -f minivps           # eliminar
```

---

### Verificar siempre (las tres vías)

```bash
# 1) health + version que corre
docker inspect <c> --format '{{.State.Health.Status}}'                        # healthy
docker inspect <c> --format '{{index .Config.Labels "org.opencontainers.image.version"}}'  # 1.x.y

# 2) servicios dentro
docker exec <c> systemctl is-active nginx crowdsec crowdsec-firewall-bouncer webmin   # active x4
docker exec <c> sh -c 'grep -qi ":1CFE" /proc/net/tcp /proc/net/tcp6'         # AppSec 7422

# 3) puertos en 0.0.0.0: los 4 de siempre + los 16 de proyecto
docker port <c> | grep -c ' -> 0.0.0.0:'                                      # 20
docker port <c> | grep -E ':(9700|8080|8872)'                                  # presentes

# 4) un puerto de proyecto FUNCIONA de verdad (servicio real, 200)
docker exec -d <c> sh -c 'python3 -m http.server 9700 --directory /tmp'
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:9700/               # 200
docker exec <c> pkill -f http.server

# 5) SSH completo (dos direcciones + solo clave si SSH_ALLOW_PASSWORD=0)
docker exec <c> sshd -T | grep -E '^permitrootlogin|^passwordauthentication|^listenaddress'
```

Si **cualquiera** de estos da distinto, no es un problema de configuración: mira
`docker inspect -f '{{.State.ExitCode}}' <c>` (255 = falta `--privileged`) y
`docker logs <c>` / `docker exec <c> journalctl -b --no-pager | tail -100`.

---

### Notas de puertos

- La imagen declara los 20 puertos en `EXPOSE` (`docker inspect ... ExposedPorts`). El compose
  los publica en `0.0.0.0` y `::`. Si usas `-p 9700:9700` a mano, publicas solo ese.
- En el host **no pueden chocar**: si otro contenedor ya usa 9700, el arranque falla con
  `Bind for 0.0.0.0:9700 failed: port is already allocated`. Mira `ss -ltn | grep 9700`.
- UFW dentro del contenedor (modo host) abre los 16 desde `ufw-setup.sh` en cada arranque;
  si faltan, `docker exec <c> ufw status | grep 'proyecto futuro'`.



## Versiones de la imagen

### Arquitecturas

La imagen es **multi-arquitectura**: `linux/amd64` (x86_64) y `linux/arm64` (Ampere,
Graviton, Raspberry Pi 4/5, Apple Silicon). `docker pull` baja la variante de la máquina
sin que tengas que elegir:

```bash
docker pull ghcr.io/joserond0n/minivps-base:1.7.3
# en un x86_64 baja amd64; en un ARM baja arm64
```

Para forzar una variante concreta (p. ej. al construir o en una prueba):

```bash
docker pull --platform linux/arm64 ghcr.io/joserond0n/minivps-base:1.7.3
docker run --rm --platform linux/arm64 <imagen> uname -m    # aarch64
```

Comprobar qué plataformas trae un tag: `docker manifest inspect <imagen> | grep arm64`.

Nota: las versiones **anteriores a 1.7.0 son solo amd64**; en ARM el pull falla con
`no matching manifest for linux/arm64`. Si vienes de esa situación, actualiza a 1.7.0 o
consulta el CHANGELOG para el detalle de la versión.


Cada imagen publicada lleva su versión en un label OCI, consultable sin salir del servidor:

```bash
docker inspect ghcr.io/joserond0n/minivps-base:1.7.3 \
  --format '{{index .Config.Labels "org.opencontainers.image.version"}}'
```

**Fija la versión (`:1.7.3`), no uses `:latest`** en despliegues reales: un redespliegue con
`latest` puede cambiar el comportamiento sin que nadie lo decida. Qué cambió en cada versión y
su impacto en el despliegue está en `CHANGELOG.md`.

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
