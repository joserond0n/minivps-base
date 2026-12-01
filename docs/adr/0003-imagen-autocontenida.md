# ADR-0003 — Imagen autocontenida: todo horneado, cero dependencias en el despliegue

**Estado:** aceptada · **Fecha:** 2026-12-01

## Contexto

El requisito es una **plantilla propia desde una fuente única**: desplegar no debe requerir
`apt`, ni descargar paquetes, ni resolver el hub de CrowdSec, ni depender de una imagen base
de Linux que pueda cambiar bajo los pies.

## Decisión

1. **Todo se instala y configura en el build**: paquetes, CrowdSec, bouncers, hub completo
   (parsers, colecciones, escenarios, appsec-configs y reglas), plantillas con marca y
   configuración de nginx.
2. **El primer arranque es local y offline**: solo registra la clave del bouncer contra el
   LAPI local y escribe su configuración. No hay red implicada.
3. **Sin enrolamiento en la nube**: se ejecuta `cscli console disable` y se borra
   `online_api_credentials.yaml`. Ver abajo por qué es obligatorio.
4. La imagen se publica en el registro propio (`ghcr.io/joserond0n/minivps-base`), que pasa a
   ser la fuente única.

## Cómo se consigue instalar CrowdSec en build (lo que no es obvio)

El `postinst` de CrowdSec consulta systemd (`systemctl show`) y ejecuta `systemctl` por
**ruta absoluta**; sin systemd como PID 1 el `postinst` falla y `dpkg` aborta. Solución
medida y aplicada:

- `/usr/sbin/policy-rc.d` → `exit 101` (los postinst no arrancan servicios).
- Sustituir `/usr/bin/systemctl` por un stub que devuelve 0 **durante el build**, con
  respaldo del binario real y **restauración** antes de cerrar la imagen.

Orden importa: el stub se crea **después** de instalar systemd (antes, el binario no existe)
y antes de instalar CrowdSec.

## Prueba de independencia

Se arranca con `--network none` (sin red alguna, solo loopback levantado a mano):

| Comprobación | Resultado |
|---|---|
| Hub disponible sin red | `19 colecciones · 94 escenarios · 221 appsec-rules` |
| `systemd` | `running`, servicios activos |
| Motor AppSec | escuchando en `127.0.0.1:7422` |
| Primer arranque | completa sin red (clave del bouncer es local) |

## Fallo que motivó el punto 3

Con la imagen construida por `--auto`, el primer arranque sin red moría:

```
FATAL api server init: authenticate watcher (…): Post "https://api.crowdsec.net/v3/watchers/login":
dial tcp: lookup api.crowdsec.net on 8.8.8.8:53: network is unreachable
```

CrowdSec reintentaba cada minuto y **nginx nunca llegaba a arrancar** por una dependencia de
orden en la unidad. Corregido: se desactiva el enrolamiento y la unidad ya no bloquea a nginx.

## Concesiones

- Actualizar el hub requiere **reconstruir** la imagen (no hay `cscli hub update` en
  producción). Es el precio de la reproducibilidad; el manifiesto está en
  `scripts/hub-manifest.txt`.
- La imagen pesa ~920 MB por llevar el hub y las reglas dentro.
- Sin volumen de datos, un contenedor nuevo regenera la clave del bouncer y pierde las
  decisiones anteriores.
