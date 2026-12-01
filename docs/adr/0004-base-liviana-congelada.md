# ADR-0004 — Base liviana con paquetes congelados

**Estado:** aceptada · **Fecha:** 2026-12-01

## Contexto

La plantilla debe servir como **base de despliegues de cualquier tipo**: se arranca una vez y
encima se instalan servicios. Dos requisitos chocan con lo habitual:

1. **Peso mínimo**: cada MB se paga en cada despliegue y en cada copia.
2. **Que no se rompa nunca por una actualización**: un `apt upgrade` silencioso puede cambiar
   nginx, glibc o las reglas y dejar un servicio que funcionaba sin arrancar.

## Decisión

1. **Base fijada por digest**, no por tag: `ubuntu@sha256:562111b8…`. Un tag puede
   reapuntar; un digest no.
2. **Recorte en origen**: `dpkg` excluye documentación, manuales y locales *antes* de
   instalar (`/etc/dpkg/dpkg.cfg.d/01-minivps-slim`), que es más efectivo que borrar después.
3. **Paquetes congelados**: `apt-mark hold` sobre todo lo instalado tras el build.
   `unattended-upgrades`, `apt-daily` y `apt-daily-upgrade` enmascarados.
4. **Se actualiza reconstruyendo, no con `apt upgrade`**: tag nuevo → se prueba → se
   despliega. Las fuentes de apt quedan disponibles para instalar paquetes a mano si hace
   falta, pero nada se actualiza solo.
5. **Herramientas de build fuera del artefacto**: `python3-yaml` se purga al terminar
   (solo se usa para validar el YAML del motor AppSec en build).

## Consecuencia que hay que decir en voz alta

**Sin parches automáticos, la imagen hereda los CVE conocidos de sus versiones.** Es un
intercambio deliberado: *estabilidad de despliegue* a cambio de *ventana de exposición*.

Mitigación prevista:

- Reconstruir la imagen **cada trimestre** (o antes si hay un CVE crítico en nginx, glibc o
  OpenSSL), con un tag nuevo y la misma batería de pruebas.
- El WAF (CrowdSec + CRS) filtra la explotación conocida en HTTP, pero **no** sustituye a un
  parche.

## Verificación

| Comprobación | Cómo |
|---|---|
| Base inmutable | `docker image inspect` muestra el digest de Ubuntu, no el tag |
| Recorte aplicado | `du -sh /usr/share/doc /usr/share/man` → prácticamente vacíos |
| Congelado | `apt-mark showhold` lista los paquetes; `apt upgrade -s` no propone nada |
| Funcional | servicios activos, AppSec en 7422, 200/403 en tráfico normal y SQLi |

## Alternativas descartadas

- **`debian-slim`**: algo más pequeña, pero el requisito del propietario es Ubuntu.
- **`alpine`**: incompatible con systemd, `ufw` y las dependencias de CrowdSec.
- **Actualizar en caliente con `unattended-upgrades`**: rompe el requisito 2.
