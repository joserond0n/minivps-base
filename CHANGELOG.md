# Changelog

Formato: [Keep a Changelog](https://keepachangelog.com/es-ES/1.1.0/) · Versionado semántico.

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
