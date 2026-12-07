# Modelo de amenazas — minivps-base

Método: STRIDE sobre los activos reales de la imagen. Cada riesgo aceptado se registra con
su contramedida o con la razón por la que se acepta.

## Activos

| Activo | Dónde |
|---|---|
| Tráfico HTTP/HTTPS de todos los sitios | nginx 80/443 |
| Claves del bouncer y del captcha | `/etc/crowdsec/bouncers/*.conf` (600) |
| Decisiones y alertas | `/var/lib/crowdsec/data` |
| Plantillas de bloqueo con la marca | `/var/lib/crowdsec/lua/templates` |
| Servicios internos | `127.0.0.1:<puerto>` (no publicados) |
| Certificados TLS | `/etc/nginx/tls` (600) |

## Superficie expuesta

- **80/tcp** — reto ACME + 301 a HTTPS. Nada más.
- **443/tcp** — único punto de entrada de aplicaciones.
- **22/tcp opcional** (si se publica como 9809) — solo si se decide; CrowdSec lo cubre por
  la colección `sshd` y el firewall bouncer.
- **No se publica** 8080 (LAPI), 7422 (motor AppSec), ni ningún puerto de servicio.

## STRIDE

| Amenaza | Vector | Mitigación / estado |
|---|---|---|
| **S**poofing | `X-Forwarded-For` falsificado para que el WAF banee a un tercero o se salte un ban | `real_ip` solo desde CIDR de confianza; medido: origen no confiable → cabecera ignorada |
| **T**ampering | Petición manipulada para esquivar el WAF (codificaciones, doble codificación) | motor AppSec con CRS in-band: SQLi/XSS/LFI → 403 (medido) |
| **R**epudiation | No saber quién atacó | log con `$remote_addr` real + `via=$realip_remote_addr`; `cscli decisions/alerts` |
| **I**nformation disclosure | Versión de nginx, stack traces, paneles internos | `server_tokens off`; cabeceras de seguridad; LAPI y AppSec solo en loopback |
| **D**enial of service | Flood HTTP, conexiones lentas | `limit_conn`/`limit_req` (429), timeouts cortos, bouncer por reputación, `http-dos` |
| **E**levation of privilege | RCE en nginx/crowdsec o en un servicio interno | contenedor `privileged` (ver riesgo aceptado 1) |

## Riesgos aceptados (declarados, no ocultos)

1. **`privileged: true` + `cgroup: host`.** Es el precio de tener `systemctl` real: medido,
   con solo `SYS_ADMIN` systemd sale con 255 y entra en bucle. Consecuencia: un RCE en
   cualquier proceso del contenedor equivale a root del host. **No apto para datos de
   clientes sin aislamiento adicional** (VM dedicada, o mover servicios a contenedores
   separados — opción B del diseño).
2. **Sin volúmenes por defecto**: reconstruir el contenedor pierde decisiones y
   certificados. El `docker-compose.yml` los declara; en producción hay que usarlos.
3. **`APPSEC_FAILURE_ACTION=passthrough`**: si el motor AppSec cae, el sitio sigue sirviendo
   sin inspección. Se elige *disponibilidad* sobre *inspección*; si el requisito fuese lo
   contrario, cambiar a `deny` y asumir que un fallo del motor tumba el sitio.
4. **El captcha no sustituye al bloqueo**: es una segunda oportunidad para tráfico dudoso;
   los bans firmes se hacen por decisión (`ban`).
5. **Tras un `docker build`, la clave del bouncer se regenera** si se reconstruye sin el
   volumen de datos; el primer arranque la vuelve a crear, pero los bans previos se pierden.

6. **Cron como ejecución programada de root (ADR-0012).** Un crontab es ejecución
   arbitraria como root a una hora fija: quien pueda escribir en
   `/etc/minivps/cron/minivps.crontab` (volumen) ya es root, así que no añade una vía
   nueva de escalada, pero **sí** añade persistencia silenciosa. Mitigación: el fichero es
   el único punto de edición, el lint rechaza trabajos sin `cron-run` y cada ejecución deja
   rastro en `/var/log/minivps/cron.log` (rota) y en el journal. Auditar con
   `grep -c . /var/spool/cron/crontabs/root` y `diff` contra el volumen.
7. **VNC desactivado por defecto.** `vnc-start.sh` no arranca sin `ENABLE_VNC=1`,
   `vncserver` instalado y `/root/.vnc/passwd`. Si se habilita con `VNC_BIND=no`, queda un
   escritorio remoto sin MFA expuesto: es una decisión del operador, no un valor por defecto,
   y por eso el lint lo bloquea en el crontab mientras `ENABLE_VNC` no sea 1.

## Lo que este proyecto NO protege

- Ataques a la capa TCP distintas de fuerza bruta/reputación (para eso, firewall del host).
- Vulnerabilidades propias de las aplicaciones internas (el WAF filtra patrones, no arregla
  código).
- Exfiltración por canales laterales o abuso de funcionalidad legítima autenticada.
