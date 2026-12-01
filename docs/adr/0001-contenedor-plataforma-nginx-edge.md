# ADR-0001 — Contenedor-plataforma con nginx como único punto de publicación

**Estado:** aceptada · **Fecha:** 2026-12-01

## Contexto

Se necesita una «VPS en contenedor» que se administre como una VPS real: publicar servicios
escribiendo un fichero en `/etc/nginx/sites-available/`, y que nada más escuche en Internet.

Se evaluaron tres colocaciones de nginx respecto a los servicios:

- **A** — todo en un contenedor, `proxy_pass` a `127.0.0.1:<puerto>`.
- **B** — nginx en contenedor *edge* aparte, servicios en contenedores propios por nombre.
- **C** — A más una convención y un helper que genera unidad + site + puerto interno.

## Decisión

**C.** Un único contenedor privilegiado con systemd, nginx como borde y todo servicio en
loopback. Publicar es:

```bash
vps-add-service <nombre> --upstream 127.0.0.1:<puerto> --domain <dominio>
```

## Motivos

- Los ficheros de `sites-available` quedan **idénticos** a los de una VPS física: portables
  sin retoques a un servidor real.
- El helper valida con `nginx -t` y **revierte** si la configuración es inválida; evita el
  fallo clásico de dejar nginx sin arrancar por un symlink mal puesto.
- La IP real del cliente llega sin traducciones adicionales.

## Concesiones

- Sin aislamiento entre servicios: un RCE en uno alcanza a todos (ver riesgo aceptado 1 del
  modelo de amenazas).
- Escalar un servicio obliga a recrear el contenedor.

## Alternativa descartada

**B** solo se justifica con clientes distintos o datos regulados en el mismo host; se pierde
la portabilidad de los site files (los `proxy_pass` apuntan a nombres de contenedor).
