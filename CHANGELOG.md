# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) · Versionado semántico.

## [1.8.0] — 2026-12-07

### Añadido

- **Cron gestionado (ADR-0012).** `cron.service` con drop-in `Restart=always`/`RestartSec=3`
  y `OnFailure=minivps-alert@`: si crond muere, vuelve en 3 s y queda registrado. Sustituye
  el «no se instala cron» de ADR-0011 por «un dueño por trabajo, con exclusión mutua».
- **Crontab persistente**: fuente de verdad en el volumen (`/etc/minivps/cron/minivps.crontab`);
  `minivps-cron-sync.service` lo valida e instala en `/var/spool/cron/crontabs/root` en cada
  arranque — el spool no es volumen y antes se perdía al recrear el contenedor.
- **`cron-run`**: envoltorio único con `flock` por trabajo (la segunda copia se omite y sale 0),
  `timeout --kill-after`, reintentos con espera creciente, `/var/log/minivps/cron.log` (rota a
  26 semanas) y alerta a `failures.log` + journal al agotar los intentos.
- **`cron-lint.sh`**: gate del crontab. Rechaza trabajos duplicados, `--force-renewal`,
  `acme.sh --force`, rutas con `~`, programas relativos, trabajos sin `cron-run` y VNC sin
  `ENABLE_VNC=1`; avisa de `*/N` en día-del-mes, falta de `CRON_TZ` y de `MAILTO=""`.
  Si no pasa, no se instala: se conserva el crontab anterior.
- **`cron-catchup.sh`** (`@reboot`): recupera lo vencido con el contenedor parado, que es el
  `Persistent=true` que cron no tiene. Tabla en `/etc/minivps/cron/catchup.conf`.
- **`vnc-start.sh`** (opt-in, desactivado): exige `ENABLE_VNC=1`, `vncserver` y
  `/root/.vnc/passwd`; escucha en loopback por defecto.
- **T13** en la suite de aceptación: 15 comprobaciones de cron (persistencia, rechazo de
  duplicados, `flock`, alerta de fallo, catch-up, vuelta tras `SIGKILL`).
- `docs/operations/CRON.md` y `docs/adr/0012-cron-gestionado.md`.

### Corregido

- **Doble renovación → cuota de Let's Encrypt.** `cert.sh renew` toma `flock` sobre
  `/run/minivps-cert-renew.lock`: el timer (00:17/12:17), el cron (04:17/16:17) y una
  ejecución manual ya no pueden solaparse.
- **Crontab heredado con defectos reales**: bloque repetido tres veces, dos `@reboot`
  concatenados, `--force-renewal` (5 certificados duplicados/semana), `*/30` en el campo
  día-del-mes (días 1 y 31, no «cada 30 días»), `~/.acme.sh` sin expandir y VNC abierto.
  Ninguno se instala: los rechaza el lint.

## [1.7.0] — 2026-12-07

### Corregido

- **Si nginx moría, se quedaba muerto.** La unidad de Ubuntu trae `Restart=no` con
  `Type=forking`, y el `restart: unless-stopped` de Docker no reacciona porque el PID 1
  (systemd) sigue vivo: el contenedor quedaba «arriba» con la web caída. Drop-in con
  `Restart=always` + `RestartSec=3` (y `StartLimitBurst=10/300s` para no atascarse).
- **Webmin, igual**: `Restart=always` por drop-in.
- **`cert.sh` no existía** aunque README y `vps-add-service` lo anunciaban, y no había ningún
  cliente ACME: los autofirmados caducaban a los 365 días sin aviso. Ahora hay `cert.sh`
  (`issue|renew|deploy|list`) sobre **certbot** por webroot y `/etc/letsencrypt` es volumen.
- **Timers inútiles** (`fstrim`, `e2scrub_all`, `motd-news`, `apt-daily*`) enmascarados.

### Añadido

- **`minivps-health-guard` (2 min)**: comprueba nginx-health, LAPI, bouncer, Webmin y sshd;
  reinicia lo caído con cooldown de 5 min y lo registra. Cubre el «activo pero mudo».
- **`minivps-selftest` (1 h)**: caducidad de certificados (<14 días), reloj, disco/inodos y
  errores del journal. Historial en `/var/lib/minivps/selftest.log`; sale 1 con hallazgos.
- **`OnFailure=minivps-alert@%n`**: `/var/lib/minivps/failures.log`, historial que sobrevive
  al reinicio (el journal rota).
- **`minivps-cert-renew.timer`** (2×/día) con `--deploy-hook` que copia a `/etc/nginx/tls` y
  recarga nginx.
- **Drop-ins persistentes**: `/etc/minivps/systemd.d/<unidad>.conf` se instala al arrancar;
  un `systemctl edit` deja de perderse al recrear.
- **T10, T11 y T12 en la suite** + 30 checks nuevos en el preflight.
- `Persistent=true` en `db-backup`, `selftest` y `cert-renew`.

### Notas

- **No se instala cron**: un solo planificador (systemd timers). Ver ADR-0011.

## [1.6.0] — 2026-12-07

### Añadido

- **Persistencia por raíces FHS (ADR-0010):** se montan `/home`, `/srv`, `/opt`, `/var/log`,
  `/root/.ssh` y `/var/lib/<servicio>` en vez de rutas sueltas. Cualquier usuario o proyecto
  que se cree **después** queda cubierto sin tocar el compose, y los uid/gid se conservan.
- **Usuarios persistentes:** `/etc/minivps/users.conf` (volumen) + `ensure_users` en
  `first-boot`. Las cuentas se recrean en cada arranque con el mismo uid, así los ficheros del
  volumen no quedan huérfanos (`/etc/passwd` no se persiste a propósito: misma razón que dpkg).
- **`scripts/state-audit.sh`**: auditoría host-side con `docker diff` que lista lo modificado
  **fuera** de los montajes. No lo impide: lo demuestra. Sale 1 si algo se perdería.
- **`scripts/storage-guard.sh` + timer**: presupuesto de datos (`STORAGE_BUDGET_MB`, 8 GB por
  defecto), con los cinco mayores consumidores al avisar. No borra datos del cliente.
- **`scripts/migrate-state.sh`**: migración de los volúmenes antiguos a las raíces nuevas, con
  `--dry-run` y sin borrar los antiguos.
- **T8 y T9 en la suite**: usuario no root escribe en `/home` y `/srv`, se recrea el contenedor
  y todo sigue (cuenta incluida, mismo uid); la auditoría detecta una escritura en `/etc`; el
  presupuesto de datos falla cuando corresponde.
- **21 checks nuevos en el preflight**, incluido uno que **rechaza montar `/var/lib` entero**.

### Cambiado

- Los volúmenes pasan de 16 rutas sueltas a 20 (raíces + servicios pre-declarados).
  Instalaciones existentes: `bash scripts/migrate-state.sh <proyecto>`.

## [1.5.0] — 2026-12-07

### Corregido

- **Ningún log se rotaba: el disco podía llenarse.** La imagen traía cinco políticas en
  `/etc/logrotate.d/` (entre ellas la de nginx, con `rotate 14`) pero **`logrotate` no estaba
  instalado**: nada las ejecutaba. Ahora se instala, se activa `logrotate.timer` y la política
  de nginx se sustituye por una única de 90 días (ADR-0009).
- **journald sin política.** Sin `SystemMaxUse` ni `MaxRetentionSec`, el journal crecía hasta
  un tope oculto (~10 % del FS) y no garantizaba ningún periodo de retención. Ahora
  `MaxRetentionSec=90d` + `SystemMaxUse=2G` + `SystemKeepFree=1G`.
- **El journal no sobrevivía a recrear el contenedor.** `/var/log/journal` y
  `/var/log/minivps-apps` no eran volúmenes, así que «90 días» era imposible de cumplir.
- **El compose bridge no limitaba los logs de Docker** (`logging:` ausente): el `json-file`
  crecía sin techo en `/var/lib/docker`. Se añade `max-size: 50m` / `max-file: 5`.

### Añadido

- **`log-guard`** (`minivps-log-guard.timer`, cada 15 min): purga rotados con más de
  `LOG_RETENTION_DAYS` días, y si los logs superan el presupuesto fuerza `logrotate -f` y
  `journalctl --vacuum-size`. Deja auditoría en `/var/lib/minivps/log-guard.log` y **sale 1**
  si no consigue bajar del presupuesto.
- **Cuota automática por proyecto**: `vps-add-service` crea `/var/log/minivps-apps/<nombre>/`
  y su snippet en `/etc/minivps/logrotate.d/` (que es volumen y sobrevive a recrear).
- **Configurable por entorno**: `LOG_RETENTION_DAYS` (90), `LOG_JOURNAL_MAX` (2G),
  `LOG_APPS_MAX_MB` (1024). `first-boot` los aplica en cada arranque.
- **T7 en la suite**: rotación real (2 MB → `app.log-<fecha>` + original a 0 B), retención
  declarada y guardia borrando un rotado de 100 días.
- **17 checks nuevos en el preflight** (ADR-0009, logrotate, timer, journald, volúmenes,
  `logging:` del bridge, cuota por proyecto y T7).

## [1.4.0] — 2026-12-07

### Corregido

- **Recrear el contenedor borraba la configuración.** Solo había 2 volúmenes
  (`crowdsec-data`, `nginx-tls`): sitios publicados, `realip.d`, `/root/.ssh`,
  `/etc/webmin`, `/var/webmin`, respaldos, logs y las marcas de aprovisionamiento vivían en
  la capa escribible. `docker restart` lo ocultaba; `install-minivps.sh` (que hace
  `docker rm -f`) y cualquier actualización de imagen lo destruían. Ahora los dos compose
  declaran **14 volúmenes** (ADR-0008) y la suite T3 lo demuestra.
- **El acceso SSH documentado no funcionaba.** El README pedía dejar la clave en
  `keys/authorized_keys` indicando que «lo monta el compose», pero ningún compose montaba
  `keys/`. El paso no hacía nada y el primer login devolvía `Permission denied (publickey)`.
  Ahora `./keys` se monta read-only en `/etc/minivps/keys` y `first-boot.sh` registra las
  claves en cada arranque, sin duplicarlas.
- **Una clave añadida después no se registraba.** `minivps-first-boot.service` llevaba
  `ConditionPathExists=!/var/lib/minivps/.provisioned`: systemd no volvía a ejecutar la
  unidad tras el primer arranque, así que el registro de claves nunca corría en un
  contenedor ya aprovisionado. La condición se elimina; la marca se comprueba dentro del
  script (lo detectó la prueba T6 de la suite).

### Añadido

- **`scripts/acceptance-lab.sh`**: suite de aceptación reproducible (T1 arranque limpio
  offline · T2 login SSH real con control negativo · T3 persistencia frente a
  `compose down`/`up` · T4 WAF 200→403→200 y login de Webmin · T5 doble reinicio sin
  duplicar claves). Sale `0` solo si todo pasa.
- **Gate ampliado**: `preflight_publish.sh` verifica los 14 volúmenes en ambos compose, el
  montaje de `keys/`, que `first-boot` lea esas claves, que el instalador cree el fichero y
  que el informe de laboratorio traiga `PASS=n` + `RESULTADO: ACEPTADO`.
- `keys/` y `acceptance-report.txt` añadidos a `.gitignore`.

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
