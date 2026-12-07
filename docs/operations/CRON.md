# Cron gestionado en el Mini-VPS

El contenedor trae **dos planificadores a propósito**, con dueños distintos y sin
solape posible. Este documento es el contrato: qué corre dónde, cómo se añade un
trabajo y cómo se comprueba que no falló.

| Planificador | Dueño de qué | Por qué |
|---|---|---|
| **systemd timers** | guardias e infraestructura: `health-guard` (2 min), `log-guard` (15 min), `storage-guard` (30 min), `selftest` (1 h), `db-backup` (03:30), `cert-renew` (00:17/12:17) | `Persistent=true` recupera la ejecución perdida, `OnFailure` y journal sin daemon extra |
| **cron** | trabajos del operador y certificados: `cert-renew` (04:17/16:17), `cert-deploy` (05:37), `@reboot` catch-up | sintaxis que el operador ya conoce; se edita un fichero y se ve al minuto |

Donde ambos tocan lo mismo (**renovación de certificados**) hay **exclusión mutua
real**: `cert.sh renew` toma `flock` sobre `/run/minivps-cert-renew.lock`. Si el
timer ya renovó, la pasada de cron es un `no-op` de certbot; si coinciden, la
segunda se omite y lo registra. No hay doble gasto de cuota.

## 1. Qué garantiza y qué no

**Garantiza:**

- **cron no muere en silencio**: drop-in con `Restart=always` + `RestartSec=3` y
  `OnFailure=minivps-alert@`. Si crond cae por OOM o segfault, vuelve en 3 s.
- **sobrevive a recrear el contenedor**: el crontab vive en el volumen
  `minivps-etc` (`/etc/minivps/cron/minivps.crontab`) y `minivps-cron-sync.service`
  lo revalida e instala en `/var/spool/cron/crontabs/root` en **cada arranque**
  (el spool no es volumen: sin esto se perdía).
- **no se pierde lo vencido**: `@reboot cron-catchup.sh` ejecuta lo que tocaba
  mientras el contenedor estaba parado, según `/etc/minivps/cron/catchup.conf`
  (esto es el `Persistent=true` que cron no tiene).
- **no se solapa**: `flock` por nombre de trabajo. La segunda copia se omite y
  sale 0.
- **no falla en silencio**: `timeout` con `--kill-after`, reintentos con espera
  creciente, `/var/log/minivps/cron.log` (rota a las 26 semanas) y línea en
  `/var/lib/minivps/failures.log` + journal `err` cuando se agota.

**No garantiza:** que el trabajo tenga éxito. Ningún planificador lo garantiza.
Garantiza que **si falla, se sabe, queda registrado y no se pierde la siguiente
ventana**.

## 2. Añadir o cambiar un trabajo

Se edita **solo** el fichero del volumen, nunca el spool:

```bash
docker exec -it minivps nano /etc/minivps/cron/minivps.crontab
docker exec -it minivps cron-sync.sh          # valida + instala (inmediato)
docker exec -it minivps tail -20 /var/log/minivps/cron.log
```

Formato obligatorio: **todo pasa por `cron-run`**.

```
# nombre       timeout  reintentos          ruta absoluta del programa
17 4,16 * * * /usr/local/bin/cron-run cert-renew --timeout 1800 --retries 2 -- /usr/local/bin/cert.sh renew
```

`cron-run` es lo que aporta lock, timeout, reintentos y alerta. Una línea cruda
(`0 4 * * * certbot renew`) la rechaza el lint: sin envoltorio no hay garantía.

### Lo que el lint rechaza (y por qué)

`cron-lint.sh` corre en cada arranque y en cada `cron-sync.sh`. **Si el fichero no
pasa, no se instala: se conserva el anterior y se registra el fallo.** Un crontab
roto no puede colarse en el planificador ni tumbar el arranque.

| Rechazo | Motivo |
|---|---|
| trabajo duplicado | tres bloques pegados = tres renovaciones forzadas a la misma hora |
| `--force-renewal` / `acme.sh --force` | Let's Encrypt limita a **5 certificados duplicados por semana**; forzar es la vía rápida a quedarse sin certificado |
| `~` o programa relativo | el shell de cron (dash, sin login) no expande `~` ni tiene tu `PATH` |
| trabajo sin `cron-run` | sin lock ni timeout ni alerta: falla en silencio |
| VNC sin `ENABLE_VNC=1` | escritorio remoto en el borde del WAF no se activa por accidente |

Avisa (no bloquea) de: `*/N` en el campo **día del mes** (`*/30` significa días 1
y 31, no «cada 30 días»), falta de `CRON_TZ`/`TZ` y falta de `MAILTO=""` (sin MTA,
cron intentaría mandar correo y el fallo quedaría invisible).

### Zona horaria

`CRON_TZ=@TZ@` se sustituye en cada arranque por `${TZ:-UTC}`. Para fijarla:

```
# .env
TZ=America/Santo_Domingo
```

## 3. Certificados: la cadencia correcta

```
17 4,16 * * * ... cert.sh renew      # certbot solo renueva si faltan <30 días
37 5   * * * ... cert.sh deploy      # copia a /etc/nginx/tls + nginx -t + reload
```

`certbot renew` **sin** `--force-renewal` es idempotente y gratis: dos pasadas al
día no gastan cuota y cubren cualquier caída de la CA. Forzar la renovación cada
30 días, como hacía el crontab heredado, agota el límite de duplicados.

`acme.sh` **no está en la imagen**: un solo cliente ACME, un solo estado
(`/etc/letsencrypt`, que es volumen). Mezclar dos clientes sobre el mismo puerto 80
y los mismos dominios es una fuente de fallos sin contrapartida.

## 4. VNC (opt-in, desactivado por defecto)

La línea existe comentada en la plantilla. Para usarla hacen falta **tres** cosas:

```
ENABLE_VNC=1          # .env del compose
vncserver             # instalado a mano en el contenedor (no viene en la imagen)
/root/.vnc/passwd     # creado con vncpasswd, modo 0600
```

Sin las tres, `vnc-start.sh` sale con mensaje claro y no arranca nada. Por defecto
escucha **solo en loopback** (`VNC_BIND=localhost`); publicarlo exige decidirlo a
propósito y revisar el threat model.

## 5. Verificación (lo que se mide, no lo que se promete)

```bash
# cron vivo y con reinicio automático
systemctl is-active cron && systemctl show -p Restart cron     # active / Restart=always
docker exec minivps systemctl kill -s SIGKILL cron              # debe volver en ~3 s
# el crontab instalado coincide con el volumen
docker exec minivps diff /etc/minivps/cron/minivps.crontab /var/spool/cron/crontabs/root
# el lint rechaza lo que debe rechazar
docker exec minivps cron-lint.sh /etc/minivps/cron/minivps.crontab
# rastro de ejecuciones
docker exec minivps tail -20 /var/log/minivps/cron.log
docker exec minivps tail -20 /var/lib/minivps/failures.log
```

Todo esto está automatizado en `scripts/acceptance-lab.sh` (**T13**): recreación
del contenedor, muerte de crond, rechazo de un crontab duplicado, catch-up de lo
vencido y no-solape con `flock`.

## 6. Fallos comunes

| Síntoma | Causa | Qué hacer |
|---|---|---|
| «cron no ejecuta nada» | `cron.service` parado o el crontab no instalado | `systemctl status cron`; `systemctl start minivps-cron-sync.service` |
| el trabajo está en el fichero pero no en el spool | no pasó el lint | `cron-lint.sh <fichero>` y leer el motivo |
| `cert.sh renew` sale 0 siempre | es correcto: certbot no renueva si faltan >30 días | `cert.sh list` para ver la caducidad |
| el log no crece | el trabajo no está en el spool, o el nombre no coincide | `grep -c . /var/spool/cron/crontabs/root` |
| alerta repetida de un trabajo | agotó reintentos | `failures.log` + `journalctl -t minivps-cron -p err` |
