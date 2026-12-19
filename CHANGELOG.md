# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) · Versionado semántico.

**Cada entrada incluye el impacto en despliegue.** Si una versión no trae esa sección, no está
lista para publicarse: `scripts/check-release-docs.sh` lo verifica en CI.

## [1.7.5] — 2026-12-19

### Corregido

- **CrowdSec moría al recrear el contenedor: `ent: machine not found`.** Con el volumen
  `crowdsec-data` persistente, la credencial de `/etc/crowdsec/local_api_credentials.yaml`
  apunta a una máquina que ya no existe en la base; el bouncer muere después con
  `access forbidden`. Nuevo `scripts/crowdsec-repair.sh` + `systemd/minivps-crowdsec-repair.service`:
  comprueba el LAPI en cada arranque y, si no responde, re-registra la máquina con su
  password y reinicia crowdsec. Idempotente.
- **T7b nuevo en la suite**: crowdsec activo, LAPI responde y AppSec en 7422 tras recrear.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | Reconstruir con `IMAGE_VERSION=1.7.5`. |
| **Volúmenes** | Sin cambios. `crowdsec-data` se conserva. |
| **Rollback** | Volver a `:1.7.4` (el bug de `machine not found` vuelve). |

## [1.7.4] — 2026-12-19

### Añadido

- **`/home` y `/mnt` persisten como volúmenes** (`minivps-home-dir`, `minivps-mnt`) en los tres
  compose. Antes vivían en la capa escribible y se perdían al recrear el contenedor.
  Medido: fichero escrito en `/home` y `/mnt`, `compose down` + `up`, y los dos siguen ahí.
  Ojo: montar `/home` tapa `/home/ubuntu` de la imagen base (dotfiles `.bashrc`/`.profile`);
  el proyecto no usa ese usuario.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar; los volúmenes nuevos se crean solos. |
| **Docker / VM (modo host)** | Reconstruir con `IMAGE_VERSION=1.7.4`; los volúmenes nuevos aparecen en el próximo `up`. |
| **Volúmenes** | Dos nuevos: `minivps-home-dir`, `minivps-mnt`. Compatible con lo existente. |
| **Rollback** | Volver a `:1.7.3`. Los volúmenes nuevos se quedan (no estorban). |

## [1.7.3] — 2026-12-19

### Añadido

- **El CI ejecuta la suite de aceptación antes de publicar la imagen.** Nuevo job
  `acceptance`, del que depende `build`: construye la imagen local y corre
  `scripts/acceptance-lab.sh` completa (T1–T8). Si falla, no se publica nada.
  Motivo: los bloqueos de 1.7.0/1.7.1 (PassEnvironment en `[Unit]`, Webmin con el
  placeholder `x`, puertos fijos chocando, volúmenes viejos) se detectaron a mano en el lab.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | Reconstruir con `IMAGE_VERSION=1.7.3`. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.7.2`. |

## [1.7.2] — 2026-12-19

### Corregido

- **`PassEnvironment=` estaba en `[Unit]` en vez de `[Service]`.** systemd ignora esta
  directiva fuera de `[Service]`, así que el script seguía recibiendo
  `SSH_ALLOW_PASSWORD` vacío y escribía la política por defecto. Medido:
  `systemctl show minivps-ssh-config -p PassEnvironment` devolvía vacío.
  Ahora está en `[Service]`, como en `minivps-first-boot.service`, y T7 de
  `acceptance-lab.sh` comprueba que `systemctl show` lo vea.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | Reconstruir con `IMAGE_VERSION=1.7.2`. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.7.1` (el bug vuelve). |

## [1.7.1] — 2026-12-19

### Corregido

- **Webmin no aceptaba el login con la contraseña de root.** Con `passwd_mode=0` Webmin lee
  su propio fichero `/etc/webmin/miniserv.users`, que nace con el placeholder `root:x:0`
  (hash de 1 carácter). Nadie podía entrar aunque `SSH_ROOT_PASSWORD` estuviera puesta.
  Ahora se fija con `/usr/share/webmin/changepass.pl` en `first-boot.sh` (primer arranque)
  y en `ssh-config-apply.sh` (cada arranque, para contenedores ya aprovisionados).
  Medido: hash de 1 → 73 caracteres; login POST 302 + `GET /` con cookie → `<title>Webmin</title>`.

- **El servicio de política SSH no recibía las variables del contenedor.**
  `minivps-ssh-config.service` no declaraba `PassEnvironment=`: systemd filtra el
  entorno de PID 1, así que el script veía `SSH_ALLOW_PASSWORD` vacío y escribía la
  política por defecto. Medido: `SSH_ALLOW_PASSWORD=1` en el contenedor, el servicio
  logueó `politica actualizada (SSH_ALLOW_PASSWORD=0)` y sshd quedó en
  `passwordauthentication no`. Se añade `PassEnvironment=SSH_ALLOW_PASSWORD SSH_ROOT_PASSWORD`,
  igual que `minivps-first-boot.service`.
- T7 de `acceptance-lab.sh` comprueba ahora que el `.service` declara ese `PassEnvironment`.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | Sin cambios. Reconstruir con `IMAGE_VERSION=1.7.1`. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.7.0` (el bug de PassEnvironment vuelve). |

## [1.7.0] — 2026-12-19

### Añadido

- **Imagen multi-arquitectura `linux/amd64` + `linux/arm64`.** Un solo tag sirve en
  servidores x86_64 y ARM (Ampere, Graviton, Raspberry Pi 4/5, Apple Silicon): `docker pull`
  baja la variante de la máquina sin que el usuario elija.
- **Job `smoke-arm64` en CI**: descarga la variante arm64, la arranca con QEMU y comprueba
  `uname -m == aarch64`, `nginx` y `crowdsec` activos, AppSec escuchando en 7422 y el hub
  horneado. Publicar arm64 sin arrancarla habría sido declarar algo no verificado.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios: `IMAGE_REF=ghcr.io/joserond0n/minivps-base:1.7.0`. En un host ARM baja arm64 solo. |
| **Docker / VM (modo host)** | Igual que antes. `docker manifest inspect` muestra ahora dos plataformas. |
| **ARM (arm64)** | Funciona desde esta versión. En versiones anteriores el pull falla con `no matching manifest for linux/arm64`. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.6.0` (solo amd64). |

## [1.6.0] — 2026-12-18

### Añadido

- **16 puertos reservados para proyectos futuros**, abiertos en `0.0.0.0` y `::` igual que
  los demás: `9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080 8081 8773 8872`.

### Corregido

- Antes había que declarar cada puerto nuevo en tres sitios a mano
  (`docker-compose.bridge.yml`, `EXPOSE`, `UFW_EXTRA_PORTS`). Ahora el conjunto está
  declarado en la **imagen** (`EXPOSE`), en el **compose bridge** y en **ufw-setup.sh**
  (`PROJECT_PORTS`), así que un despliegue nuevo los hereda sin tocar configuración y
  sobreviven a recrear el contenedor.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | `ufw-setup.sh` abre los 16 puertos en el host en cada arranque. Reconstruir con `IMAGE_VERSION=1.6.0`. |
| **Compose bridge** | El `docker-compose.bridge.yml` ya los publica; con `compose up -d --force-recreate` quedan activos. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.5.1`. Los puertos no son datos: no hay migración. |

## [1.5.1] — 2026-12-18

### Corregido

- **`ssh-keys-sync.sh` no deduplicaba claves dentro del directorio.** Si `keys/` traía
  `authorized_keys` y un `*.pub` con la misma clave, ambas pasaban el chequeo contra un
  `authorized_keys` vacío y se escribían repetidas. Ahora se deduplica antes de escribir.
- **`sshd -t` falla con "Missing privilege separation directory: /run/sshd"** dentro de un
  `docker exec` (el tmpfs `/run` puede no tenerlo). El script lo crea antes de validar, y la
  recarga de sshd usa `timeout`: sin él, `systemctl` dentro de un `docker exec` bloqueaba el
  script más de 17 minutos (medido).
- **La política SSH se aplica en cada arranque, no solo en el primero.**
  `first-boot.sh` sale en cuanto existe `/var/lib/minivps/.provisioned`, así que cambiar
  `SSH_ALLOW_PASSWORD` o `SSH_ROOT_PASSWORD` en un contenedor ya creado **no tenía efecto**:
  sshd seguía en `prohibit-password` y el login daba `Permission denied (publickey)` aunque la
  variable estuviera puesta. Nuevo `scripts/ssh-config-apply.sh` +
  `systemd/minivps-ssh-config.service` (corre en cada arranque, como `ssh-keys-sync.sh`).
- El drop-in garantiza `ListenAddress 0.0.0.0` y `ListenAddress ::`: acceso desde cualquier
  dirección. La primera directiva gana en sshd y el `Include` de `sshd_config` está arriba, así
  que este fichero manda sobre lo que se escriba después en el principal.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Sin cambios. Redesplegar con la nueva versión. |
| **Docker / VM (modo host)** | Sin cambios de comportamiento. Reconstruir con `IMAGE_VERSION=1.5.1`. |
| **Volúmenes** | Sin cambios de formato. |
| **Rollback** | Volver a `:1.5.0`. Volúmenes intactos. |
| **Contenedor ya aprovisionado** | Recrear con `compose up -d --force-recreate` para que el servicio nuevo aplique la política; `restart` no basta. |

## [1.5.0] — 2026-12-12

### Añadido

- **`docker-compose.coolify.yml`**: despliegue en Coolify (sin `network_mode: host`, sin
  `container_name` fijo, con los volúmenes de persistencia). Guía completa en
  `docs/deployment/COOLIFY.md`.
- **Versión consultable en la imagen**: label OCI `org.opencontainers.image.version`, construido
  desde `--build-arg IMAGE_VERSION`. `docker inspect` responde qué versión corre un despliegue
  sin mirar el repositorio.
- **`scripts/check-release-docs.sh`**: falla si una versión no tiene entrada de CHANGELOG, guía
  de Coolify, compose de Coolify o la práctica registrada en `AGENTS.md`.

### Impacto en despliegue

| Vía | Acción |
|---|---|
| **Coolify** | Usar la nueva `docker-compose.coolify.yml`. Requiere `--privileged` en *Custom Docker Options* y rutas de bind absolutas para `keys`. **Primera vez que se documenta esta vía**: no hay migración, es un despliegue nuevo. |
| **Docker / VM (modo host)** | Sin cambios de comportamiento. Reconstruir con `--build-arg IMAGE_VERSION=1.5.0` para que la imagen declare su versión. |
| **Volúmenes** | Sin cambios de formato. Compatible con 1.4.0 y anterior. |
| **Rollback** | Volver a `:1.4.0`. Los volúmenes no se tocan. |

## [1.4.0] — 2026-12-12

### Corregido (crítico — pérdida de datos y acceso SSH imposible)

- **`Permission denied (publickey)` en el primer arranque, siempre.** La imagen nacía sin
  `/root/.ssh/authorized_keys` y `first-boot.sh` no registraba ninguna clave: el README decía
  «lo monta el compose», pero `docker-compose.bridge.yml` **no montaba** `./keys`. Añadido el
  montaje (`./keys:/etc/minivps/keys:ro`) y la unidad `minivps-ssh-keys.service`, que importa
  las claves con `ssh-keys-sync.sh` en **cada arranque** (idempotente, sin duplicados). Corre
  fuera de la marca `.provisioned`, así que una clave añadida después del primer arranque
  también se registra.
- **Los datos se perdían al recrear el contenedor.** El compose solo declaraba
  `crowdsec-data` y `nginx-tls`: `/root`, `/var/www`, `/srv`, `/opt`, los sitios de nginx y
  `/var/log` vivían en la capa escribible. Medido antes del arreglo: `docker compose down` +
  `up` borraba `authorized_keys` y los datos de usuario. Ahora se montan **raíces**
  (`minivps-home`, `-www`, `-srv`, `-opt`, `-sites`, `-sites-enabled`, `-varlog`, `-state`) y
  los datos por servicio en `/var/lib/<servicio>` (postgresql, mysql, redis) — `/var/lib`
  nunca entero, porque contiene `dpkg` y `systemd`.
- **`container_name: minivps-bridge` fijo.** Impedía dos instancias: la segunda fallaba con
  `Conflict. The container name "/minivps-bridge" is already in use`, y con ello cualquier
  prueba en paralelo. Retirado; el nombre lo da el proyecto de compose.

### Añadido

- **`scripts/acceptance-lab.sh`**: suite de aceptación reproducible (T1 arranque · T2 SSH por
  clave + control negativo · T3 persistencia de `/root`, `/var/www`, `/srv` y
  `sites-available` frente a `down`+`up` · T4 la clave sobrevive y no se duplica, sin
  importar claves ajenas · T5 WAF 200 · T6 segunda instancia en paralelo). Sale 0 solo si
  todo pasa e imprime `RESULTADO: ACEPTADO`. Sin esa línea no se declara publicado.

## [1.3.2] — 2026-12-07

### Corregido

- **El 10000 no aparecía en `docker ps`.** `docker-compose.bridge.yml` no publicaba el puerto
  de Webmin, así que el panel escuchaba dentro del contenedor y era inalcanzable desde fuera
  (`0.0.0.0:10000->10000/tcp` no existía). Se publica, y el SSH del contenedor pasa de
  `2222` a **`9809`** para que el mapeo sea el mismo que en el resto de servidores.
- Documentado el `docker run` equivalente con los cuatro puertos y la diferencia entre
  *publicar* el puerto y *abrirlo en el UFW interior*: con `UFW_ENABLE=1` y `UFW_ADMIN_IP`
  definida, 22 y 10000 quedan restringidos a esa IP aunque Docker los publique en 0.0.0.0.

## [1.3.1] — 2026-12-07

### Corregido

- **Añadir un puerto nuevo no llegaba a las instalaciones existentes.** `ufw-setup.sh`
  salía en cuanto existía `/var/lib/minivps/.ufw-configured`, así que el 10000 de Webmin
  nunca se abría en un despliegue ya configurado: el panel arrancaba, pero el cortafuegos
  seguía cerrado y parecía roto. Ahora la marca guarda una **versión** (`2`) y el script
  comprueba las reglas una a una (SSH, 80, 443, 10000); si falta alguna, las reaplica.

### Añadido

- **`vps-admin-access`**: una orden dentro del contenedor que deja garantizado el acceso de
  administración — `PermitRootLogin yes`, `PasswordAuthentication yes`, contraseña de `root`
  (por stdin), Webmin en el 10000 con `ssl=1` y las reglas de ufw (con `--admin-ip` para
  restringirlas) — y termina mostrando el estado real. Con `--status` solo informa.
- Aviso documentado: **`sshd` usa el PRIMER valor** de cada directiva y los ficheros de
  `sshd_config.d` se leen en orden alfabético, así que un `99-*.conf` **no** sobrescribe a
  `10-minivps.conf`. Hay que editar el 10- (lo que hace el script) o usar un prefijo menor.

## [1.3.0] — 2026-12-07

### Añadido

- **Webmin incluido y habilitado, escuchando en el puerto 10000** (`ssl=1` en
  `miniserv.conf`, `EXPOSE … 10000`, `webmin.service` enabled). Se instala en la capa del
  build donde `systemctl` es un stub, porque su `postinst` lo invoca y sin systemd como
  PID 1 el `dpkg` fallaría.
- `docker-compose.bridge.yml` publica `10000:10000`; en `network_mode: host` el puerto ya
  está accesible.
- `ufw-setup.sh` abre 10000 **restringido a `UFW_ADMIN_IP`** cuando está definida; si no,
  lo abre dejando el aviso en el log. Sin esa regla, un despliegue con UFW habría dejado
  Webmin inalcanzable.
- ADR-0007 con el riesgo aceptado y las mitigaciones (contraseña larga, origen restringido,
  colecciones de webmin en CrowdSec, VPN si es posible).

### Notas de seguridad

- Webmin no pasa por nginx ni por el WAF: tiene su propio TLS y su propio servidor.
- La contraseña de `root` sigue bloqueada de fábrica; para entrar en Webmin hay que fijarla
  (`SSH_ROOT_PASSWORD` o `docker exec -it minivps passwd root`).

## [1.2.0] — 2026-12-07

### Añadido

- **Acceso SSH por contraseña, opt-in** (`SSH_ALLOW_PASSWORD=1` + `SSH_ROOT_PASSWORD`).
  Por defecto la imagen sigue aceptando solo clave pública. `first-boot.sh` escribe
  `sshd_config.d/10-minivps.conf`, aplica la contraseña con `chpasswd` (por stdin: no
  queda en `ps`, ni en el journal, ni en la imagen), valida con `sshd -t` y revierte si
  la configuración es rechazada. Ambas variables van en `PassEnvironment`.
- ADR-0006 con el riesgo aceptado y las condiciones de uso.

### Notas de seguridad

- Habilitar contraseña para `root` y exponer el 22 a Internet convierte el servicio en
  objetivo de fuerza bruta. CrowdSec (colección sshd) y el firewall bouncer lo mitigan,
  no lo eliminan: usa contraseña larga generada (`openssl rand -base64 24`), limita el
  puerto por IP en el cortafuegos del host y prefiere clave + `SSH_ALLOW_PASSWORD=0`.
- Las variables de compose son visibles con `docker inspect`: si no quieres eso, deja
  `SSH_ROOT_PASSWORD` vacía y ejecuta `docker exec -it minivps passwd root`.

## [1.1.0] — 2026-12-07

### Corregido (fallos medidos en laboratorio sobre la imagen publicada)

- **Las variables del compose no llegaban a las unidades systemd.** Docker entrega el
  entorno al PID 1, pero systemd no lo propaga: `REALIP_TRUSTED`, `BRAND_NAME`,
  `CAPTCHA_*` y `UFW_*` se ignoraban en silencio (`realip.conf` nunca se generaba). Se
  añade `PassEnvironment=` a `minivps-first-boot.service` y `minivps-ufw.service`.
  Ver [ADR-0005](docs/adr/0005-entorno-a-systemd-passenvironment.md).
- **Sin acceso SSH posible de fábrica.** `PermitRootLogin prohibit-password` +
  `PasswordAuthentication no` + `root` con contraseña bloqueada + `authorized_keys`
  vacío = `Permission denied (publickey)`. Se documenta el alta de la clave antes del
  primer arranque y se prepara `/root/.ssh` con modo 0700 en el build.
- **`/etc/nginx/stream.d/` no existía ni se incluía** y el módulo `stream` no estaba
  instalado: cualquier proxy TCP documentado era imposible. Se instala
  `libnginx-mod-stream`, se crea el directorio y se añade `stream { include
  /etc/nginx/stream.d/*.conf; }` (vacío por defecto: no abre nada).
- **Documentación con nombre de contenedor equivocado** (`minivps-base` en lugar de
  `minivps`): los comandos de verificación fallaban al copiarlos.

### Añadido

- **`vps-del-service`**: inactivar (`--disable`), reactivar (`--enable`), eliminar
  (`--purge`) y listar (`--list`) sitios, con `nginx -t` y reversión automática si la
  configuración es rechazada. Publicar e inactivar deja de ser editar a mano symlinks.
- **`/etc/nginx/stream.d/`** con plantilla `postgres.conf.example` (allowlist +
  `deny all` obligatorios) y logs propios `stream-access.log` / `stream-error.log`.
- **`/etc/nginx/modules/`** creado para módulos propios; los paquetes siguen cargando por
  `/etc/nginx/modules-enabled/*.conf`.
- Guía de **superficie nginx** en el README y en `docs/deployment/README.md`: publicar e
  inactivar sitios, editar `nginx.conf`, módulos dinámicos y `stream.d`.
- Sección de **acceso SSH** (clave obligatoria) y **solución de problemas** con los
  errores reales (`cp: cannot stat '.env.example'`, `unknown shorthand flag: 'd'`,
  `curl 404` al clonar un repo privado, `No such container`, `Permission denied
  (publickey)`).
- `docs/lab/LAST_TEST_REPORT.md` reescrito con las mediciones de este ciclo (incluida la
  prueba de enforcement del bouncer y la propagación de entorno).

### Notas de operación

- `cscli decisions add|delete` puede quedarse colgado si se banea `127.0.0.1` con el
  firewall bouncer activo (nftables corta el loopback y con él el LAPI). Para pruebas
  locales: detener `crowdsec-firewall-bouncer` primero y envolver `cscli` en `timeout`.
- La caché del bouncer (`CACHE_EXPIRATION=1`) exige `systemctl reload nginx` para que una
  decisión nueva se aplique de inmediato.

## [1.0.0] — 2026-12-01

### Añadido

- Imagen **autocontenida** `minivps-base`: Ubuntu 24.04 + systemd real, nginx 1.24 con módulo
  Lua, CrowdSec 1.x y su bouncer, motor AppSec con CRS in-band, firewall bouncer nftables.
- Hub completo **horneado** en la imagen (11 parsers, 17 colecciones, 6 escenarios; total
  verificado 19 colecciones / 94 escenarios / 221 appsec-rules).
- `vps-add-service`: publica un servicio interno generando el site, el symlink y el
  certificado autofirmado; valida con `nginx -t` y revierte si falla.
- `first-boot.sh` + `minivps-first-boot.service`: primer arranque **offline** (clave del
  bouncer y configuración, sin red).
- IP real del cliente con `real_ip` estricto (`realip.d/`), log con `via=$realip_remote_addr`.
- Páginas de bloqueo y captcha con marca configurable (`BRAND_NAME`).
- Documentación completa: threat model, 3 ADR, despliegue, runbook, playbook de incidentes.

### Corregido durante el desarrollo (fallos medidos)

- `dpkg` abortaba al instalar CrowdSec en build: su `postinst` llama a `systemctl` por ruta
  absoluta. Se sustituye por un stub durante el build y se restaura al final.
- La imagen quedaba enrolada en CrowdSec Console y **moría sin red**
  (`FATAL … api.crowdsec.net`). Se elimina el bloque `online_client` y el build falla si
  no se consigue.
- `nginx` dependía de que CrowdSec arrancara (`Before=nginx.service`): eliminado, el sitio
  sirve aunque el motor de detección esté caído.
- Contención del lock de `apt` en el primer arranque (unattended-upgrades + instalador).
- `realip.conf` en `conf.d/` duplicaba directivas y dejaba nginx sin recargar: movido a
  `realip.d/`.

### Seguridad

- `APPSEC_FAILURE_ACTION=passthrough` (disponibilidad sobre inspección); documentado y
  reversible.
- Sin secretos en la imagen: captcha y clave del bouncer entran por entorno y se escriben
  con modo 600.
- Riesgo aceptado declarado: contenedor `privileged` (requisito de systemd).
