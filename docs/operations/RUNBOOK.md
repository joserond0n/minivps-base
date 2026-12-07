# RUNBOOK — operación del Mini-VPS WAF

## Arranque y parada

```bash
docker compose up -d          # arranca (systemd interno gestiona los servicios)
docker compose down           # para
docker compose restart        # reinicia el contenedor completo
docker exec <ctr> systemctl list-units --state=failed   # unidades caídas
```

## Healthchecks

```bash
curl -fsS http://127.0.0.1/nginx-health                  # ok
docker exec <ctr> systemctl is-system-running            # running
docker exec <ctr> nginx -t                               # successful
docker exec <ctr> systemctl is-active crowdsec crowdsec-firewall-bouncer nginx
docker exec <ctr> cscli lapi status                      # LAPI alcanzable
docker exec <ctr> cscli metrics                          # parsers, buckets, AppSec
```

## Logs

| Qué | Comando |
|---|---|
| Acceso por sitio | `docker exec <ctr> tail -f /var/log/nginx/<sitio>.access.log` |
| Errores de nginx (incluye el bouncer) | `docker exec <ctr> tail -f /var/log/nginx/error.log` |
| CrowdSec | `docker exec <ctr> journalctl -u crowdsec -f` |
| Primer arranque | `docker exec <ctr> journalctl -u minivps-first-boot --no-pager` |

Cada línea de acceso termina en `via=<ip>`: es quién abrió la conexión TCP. Si `$remote_addr`
y `via` difieren, hay un proxy delante y `real_ip` está recuperando la IP del cliente.

## Operación diaria

```bash
# ¿quién está bloqueado y por qué?
docker exec <ctr> cscli decisions list
# ¿qué ha detectado?
docker exec <ctr> cscli alerts list --limit 20
# desbloquear un falso positivo
docker exec <ctr> cscli decisions delete --ip 203.0.113.7
# bloquear a mano, siempre con duración
docker exec <ctr> cscli decisions add --ip 203.0.113.7 --duration 24h --reason "abuso"
# bouncers registrados y su última llamada
docker exec <ctr> cscli bouncers list
```

## Fallos comunes

| Síntoma | Causa | Acción |
|---|---|---|
| `curl` a un sitio da **403** con página de marca | decisión `ban` activa | `cscli decisions list`; borrar si es falso positivo |
| `curl` da **000** | firewall bouncer descartó el paquete, o nginx caído | `systemctl is-active nginx`; si es un ban, ver decisiones |
| **502** en un sitio | backend caído o arrancando | `curl` al upstream interno; revisar `start_period` |
| Sitio nuevo no carga y `nginx -t` falla | fichero inválido | `vps-add-service` ya revierte; revisar el error que imprime |
| `"real_ip_header" directive is duplicate` | `realip.conf` en `conf.d/` | mover a `realip.d/` (ya es el sitio correcto) |
| crowdsec no arranca tras tocar su configuración | campo inválido en un YAML | `journalctl -u crowdsec`; el mensaje indica archivo y clave |
| Ban no se aplica al instante | `CACHE_EXPIRATION=1` (minuto) | esperar o `systemctl reload nginx` |
| Todas las IPs del log son `172.17.0.1` | puertos publicados por Docker | `REALIP_TRUSTED` con la red del bridge o `network_mode: host` |
| Tras recrear el contenedor se pierden bans | sin volumen de datos | usar el volumen `crowdsec-data` |
| Hay un ban activo pero `/nginx-health` sigue en **200** | la `location` usa `return 200`: eso se resuelve en la fase *rewrite* y **salta la fase access**, donde engancha el bouncer Lua | probar siempre contra un site con `proxy_pass`/contenido real, nunca contra `/nginx-health` ni contra el `return 301` |
| `cscli decisions add/delete` se queda colgado | se baneó `127.0.0.1` con `crowdsec-firewall-bouncer` activo: nftables corta el loopback y con él el LAPI | `systemctl stop crowdsec-firewall-bouncer`, envolver `cscli` en `timeout 25`, y al terminar volver a arrancarlo |
| `Permission denied (publickey)` al entrar por SSH | `root` sin contraseña y `authorized_keys` vacío (la imagen no acepta password) | deja tu clave en `keys/authorized_keys` del directorio del compose y reinicia; `first-boot` la registra. Alternativa: `vps-admin-access --password` |
| El disco se llena y no sé por qué | logs sin rotación, journal sin tope o un proyecto escribiendo fuera de `/var/log/minivps-apps` | `du -sh /var/log /var/webmin /var/lib/docker/containers`; `journalctl --disk-usage`; `tail -5 /var/lib/minivps/log-guard.log`; `systemctl status minivps-log-guard` |
| Un log no rota a las 24 h | `maxsize 100M` lo rota antes si hay un pico: es intencionado | `logrotate -d /etc/logrotate.d/minivps` muestra qué haría y por qué |
| Necesito más/menos retención | `LOG_RETENTION_DAYS` en el `.env` (aplica en el siguiente arranque) | `docker compose up -d --force-recreate` y verificar con `logrotate -d` |
| Quiero 90 días duros y no perder nada | el tope de espacio gana a los días (ADR-0009) | subir `LOG_JOURNAL_MAX`/`LOG_APPS_MAX_MB` o externalizar los logs a un colector |
| nginx/Webmin caídos pero el contenedor «arriba» | proceso muerto y `Restart=no` de fábrica | `systemctl status nginx`; `health-guard.sh` lo levanta; `tail /var/lib/minivps/health-guard.log` |
| El certificado caduca y nadie avisó | autofirmado (no se renueva solo) o `ACME_EMAIL` sin definir | `cert.sh list`; `selftest.sh` (avisa a 14 días); `cert.sh issue <dominio>` |
| Quiero renovación automática real | hace falta dominio apuntando + 80 público | `ACME_EMAIL` en `.env`, `cert.sh issue --staging` para probar, `systemctl list-timers minivps-cert-renew` |
| Un `systemctl edit` desapareció al recrear | `/etc/systemd` no es volumen | dejar el ajuste en `/etc/minivps/systemd.d/<unidad>.conf` y reiniciar |
| Webmin no responde en 10000 | servicio parado, UFW lo bloquea o `miniserv` con otro puerto | `systemctl status webmin`; `ss -lnt \| grep 10000`; `grep -E '^(port\|ssl)=' /etc/webmin/miniserv.conf`; `ufw status \| grep 10000` |
| Webmin responde pero no deja entrar | contraseña de `root` bloqueada (de fábrica) | `docker exec -it minivps passwd root` |
| Cambié/actualicé reglas y el puerto nuevo sigue cerrado | marca `/var/lib/minivps/.ufw-configured` de una versión anterior | `docker exec minivps /usr/local/bin/ufw-setup.sh` (v1.3.1 reaplica y actualiza la marca) |
| cron no ejecuta nada | `cron.service` parado o el crontab no está en el spool | `systemctl status cron`; `systemctl start minivps-cron-sync.service`; `cron-lint.sh /etc/minivps/cron/minivps.crontab` |
| El trabajo está en el fichero pero no se ejecuta | no pasó el lint (se conserva el anterior) | `cron-lint.sh /etc/minivps/cron/minivps.crontab` y leer el motivo; el rechazo queda en `failures.log` |
| El crontab desapareció tras recrear el contenedor | `cron-sync` no corrió (unidad deshabilitada) | `systemctl status minivps-cron-sync`; `systemctl enable --now minivps-cron-sync.service` |
| `cert.sh renew` sale 0 y «no renueva» | correcto: certbot solo renueva si faltan <30 días | `cert.sh list` para ver la caducidad real |
| Alerta repetida de un trabajo de cron | agotó reintentos | `failures.log`; `journalctl -t minivps-cron -p err`; `tail -20 /var/log/minivps/cron.log` |
| No puedo entrar ni por SSH ni por Webmin | sshd solo-clave y/o `root` bloqueado | `docker exec -it minivps vps-admin-access --password '<clave>' --admin-ip <ip>` |

## Acceso SSH (solo clave)

```bash
docker exec minivps sh -c 'mkdir -p /root/.ssh && printf "%s\n" "ssh-ed25519 AAAA..." \
  >> /root/.ssh/authorized_keys && chmod 700 /root/.ssh && chmod 600 /root/.ssh/authorized_keys \
  && chown -R root:root /root/.ssh'
docker exec minivps sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication)'
docker port minivps 22
```

`sshd` relee `authorized_keys` en cada intento: no hace falta reiniciar ni recrear.
Si recreas el contenedor sin volumen para `/root/.ssh`, la clave se pierde.

## Superficie nginx: publicar, inactivar, stream y módulos

```bash
# estado de los sitios
docker exec minivps vps-del-service --list

# inactivar / reactivar / eliminar (valida nginx -t y revierte si falla)
docker exec minivps vps-del-service <sitio>
docker exec minivps vps-del-service <sitio> --enable
docker exec minivps vps-del-service <sitio> --purge

# manual, equivalente
docker exec minivps sh -c 'rm -f /etc/nginx/sites-enabled/<sitio>.conf && nginx -t && systemctl reload nginx'

# proxy TCP
docker exec -it minivps cp /etc/nginx/stream.d/postgres.conf.example /etc/nginx/stream.d/postgres.conf
docker exec -it minivps sh -c 'nginx -t && systemctl reload nginx'
docker exec minivps tail -3 /var/log/nginx/stream-access.log

# modulos: los paquetes cargan por modules-enabled/*.conf
docker exec minivps ls /etc/nginx/modules-enabled/
```

Nunca recargues sin `nginx -t`: un fichero inválido en `sites-enabled` deja el próximo
arranque roto aunque el `reload` actual no aplique nada.

## Actualizar la imagen

```bash
docker compose pull && docker compose up -d --force-recreate
docker exec <ctr> cscli decisions list   # con volumen, las decisiones sobreviven
```

## Reconstruir el hub (nuevas reglas)

El hub está horneado: no se actualiza en caliente.

```bash
# en el repo: añadir/actualizar entradas en scripts/hub-manifest.txt
docker build -t minivps-base:nuevo .
# probar y publicar con el tag nuevo
```

## Respuesta rápida a incidente

1. **Contener**: si el tráfico es malicioso masivo, `cscli decisions add --ip <rango>` o
   bloquear en el firewall del host.
2. **Preservar evidencia**: copiar `/var/log/nginx/*.access.log` y
   `cscli alerts list -o json` antes de reiniciar nada.
3. **Diagnosticar**: `cscli alerts list`, `cscli decisions list`, `cscli metrics`.
4. **Erradicar**: si se sospecha compromiso del contenedor, **no reiniciar** (se pierde
   memoria): `docker export` del contenedor para análisis y reconstruir desde la imagen.
5. Detalle en `docs/incident-response/PLAYBOOK.md`.
