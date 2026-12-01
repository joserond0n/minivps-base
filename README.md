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

## Servicios internos que ya arrancan

| Servicio | Puerto | Función |
|---|---|---|
| nginx | 80 / 443 | publicación y TLS |
| crowdsec | 127.0.0.1:8080 | detección (LAPI) |
| motor AppSec | 127.0.0.1:7422 | inspección HTTP (CRS in-band) |
| crowdsec-nginx-bouncer | — | bloqueo HTTP (403 / captcha) |
| crowdsec-firewall-bouncer | — | bloqueo por paquete (nftables) |
| sshd | 22 | administración |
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
