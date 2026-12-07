# ADR-0011 — Estabilidad y automatización sin cron

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Contexto:** el contenedor podía quedarse «arriba» con la web caída, y anunciaba un
  `cert.sh` que no existía.

## Contexto medido

| Hallazgo | Evidencia |
|---|---|
| **cron no está instalado** (ni debe estarlo: el PID 1 es systemd) | `command -v cron` → nada; `dpkg -l cron` → `un` |
| **nginx: `Restart=no`** con `Type=forking` | `systemctl show -p Restart nginx` |
| **Webmin: `Restart=no`** | `systemctl show -p Restart webmin` |
| `docker restart: unless-stopped` **no** cubre esto: solo reacciona si muere el PID 1; con nginx muerto el contenedor sigue «healthy→unhealthy» y nadie lo reinicia | comportamiento de Docker |
| **`cert.sh` no existía** y no había ningún cliente ACME, aunque README y `vps-add-service` lo anuncian | `command -v cert.sh` → nada; `command -v certbot` → nada |
| Los drop-ins de administrador en `/etc/systemd/system` viven fuera de volumen | `/etc` no está en la lista de montajes |
| Timers inútiles habilitados: `fstrim`, `e2scrub_all`, `motd-news`, `apt-daily*` | `list-unit-files --state=enabled` |

Consecuencia: un operador podía tener el servidor «arrancado», sin web, sin certificado
válido y sin ninguna señal hasta que el cliente llamaba.

## Decisión

1. **Un solo planificador: systemd timers.** No se instala cron. Añadirlo sería un segundo
   planificador, otro proceso que puede morir sin que nadie lo note y logs fuera del journal.

2. **`Restart=always` + `RestartSec=3` por drop-in** en `nginx` y `webmin`, con
   `StartLimitIntervalSec=300`/`StartLimitBurst=10` para no quedarse atascado en `failed`
   ni entrar en bucle infinito.

3. **`health-guard` (cada 2 min)**: comprueba `nginx-health`, `cscli lapi status`, el bouncer,
   Webmin y sshd; reinicia lo caído con **cooldown de 5 min** por servicio (sin tormenta de
   reinicios) y lo registra. Cubre el caso que `Restart=` no ve: servicio «activo» que ya no
   responde.

4. **`selftest` (cada hora)**: `nginx -t`, LAPI, **caducidad de cada certificado**
   (`CERT_WARN_DAYS`, 14 por defecto), sincronización de reloj, disco/inodos de las raíces
   persistentes y errores del journal en la última hora. Historial en
   `/var/lib/minivps/selftest.log` (volumen); sale 1 si hay hallazgos.

5. **`OnFailure=minivps-alert@%n`** en nginx, Webmin, CrowdSec, bouncer y selftest →
   `/var/lib/minivps/failures.log` + `journalctl -p err`. El journal rota; este fichero no.

6. **`cert.sh` de verdad + certbot por webroot** (`/.well-known/acme-challenge/` ya lo sirve
   el server por defecto) con `cert.sh issue|renew|deploy|list`, `minivps-cert-renew.timer`
   dos veces al día y `--deploy-hook` que copia a `/etc/nginx/tls` y recarga nginx.
   `/etc/letsencrypt` pasa a ser volumen: sin él, la renovación perdería su estado al recrear.
   Sin `ACME_EMAIL` el script **se niega con un mensaje claro** en vez de fallar a medias.

7. **Drop-ins persistentes del operador**: `/etc/minivps/systemd.d/<unidad>.conf` (volumen) →
   `first-boot` los instala en `/etc/systemd/system/<unidad>.d/50-minivps.conf` y hace
   `daemon-reload`. Un `systemctl edit` deja de evaporarse.

8. **Enmascarar timers inútiles** en la imagen y `Persistent=true` en `db-backup` y
   `selftest`/`cert-renew` para que un reinicio no se salte la ejecución.

## Consecuencias

- **Positivas:** el servicio vuelve solo en los dos modos de fallo (proceso muerto y servicio
  mudo); los certificados se emiten y renuevan sin intervención y con aviso previo; hay
  historial de fallos que sobrevive al reinicio; los ajustes del cliente persisten.
- **Negativas:** la imagen crece (~50 MB por certbot); `Restart=always` puede enmascarar un
  fallo de configuración que se repite — por eso el alertado y el cooldown del health-guard;
  la emisión real exige dominio + 80 público (N3 en este lab, tras NAT).
- **Neutras:** `cert.sh` no sustituye a un balanceador con terminación TLS; es emisión y
  renovación para un servidor único.

## Verificación

- **T10**: `Restart=always` efectivo en nginx y Webmin; tras `systemctl kill -s SIGKILL nginx`
  el servicio vuelve solo y sirve 200; tras `systemctl stop nginx` (parada explícita, systemd
  no reinicia) el `health-guard` lo levanta y deja constancia.
- **T11**: `selftest` en 0 con el sistema sano; con un certificado de 1 día **sale 1 y nombra
  el certificado**; vuelve a 0 al retirarlo; historial escrito.
- **T12**: `certbot` y `cert.sh` presentes; `cert.sh list` funciona sin red; sin
  `ACME_EMAIL` sale 2 con mensaje claro; `/etc/letsencrypt` persiste.
- **T8 (ampliado)**: un drop-in dejado en `/etc/minivps/systemd.d` reaparece instalado tras
  recrear el contenedor.
