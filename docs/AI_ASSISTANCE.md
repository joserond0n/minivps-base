# Asistencia de IA — alcance real

Este documento declara, sin inflarlo, qué parte del proyecto produjo **Eli Agent** y qué parte
requirió una persona. La regla es simple: lo que no se ejecutó y se midió, no se presenta como
verificado.

## Qué generó el agente

- La estructura del repositorio y toda la documentación (`README`, threat model, ADR,
  despliegue, runbook, playbook, políticas).
- `Dockerfile` (incluido el mecanismo de instalación de CrowdSec en build con stub de
  `systemctl` y la eliminación del enrolamiento en la nube).
- `scripts/first-boot.sh`, `scripts/vps-add-service`, `scripts/disable-console.py`,
  `scripts/hub-manifest.txt`, `templates/nginx.conf`, `templates/site.conf.tpl`.
- Las pruebas ejecutadas en el laboratorio y los informes con sus salidas reales
  (`docs/lab/LAST_TEST_REPORT.md`).

## Qué validó una persona

- **Las decisiones de arquitectura**: elegir opción C (contenedor-plataforma con nginx como
  único punto de publicación) frente a A o B, y descartar open-appsec en favor de CrowdSec.
- **Los riesgos aceptados**: contenedor `privileged`, `APPSEC_FAILURE_ACTION=passthrough`, y
  la exposición de puertos en `0.0.0.0`.
- **La política de marca** en las páginas de bloqueo y captcha.
- La revisión de cada entrega antes de considerarla cerrada.

## Qué quedó sin verificar (declarado)

- **Emisión real de Let's Encrypt**: no hay dominio público ni 80/443 alcanzables desde el
  laboratorio. Se probó la ruta completa con certificado autofirmado y la mecánica de
  HTTP-01 (reto servido con 200 `text/plain`, resto 301), pero no una emisión real.
- **Captcha contra Google**: requiere salida a Internet; se verificó que la página se sirve
  con la marca y el widget presente, no una validación real de reCAPTCHA.
- **Build ARM64**: el host de laboratorio no tiene `binfmt_misc`.
- **Comportamiento bajo carga real**: se midieron límites y bloqueos funcionales, no
  capacidad (2 vCPU en el laboratorio).

## Errores del agente que costaron medidas

Se registran porque forman parte del alcance real: se inventó una clave de configuración
(`outofband_action`) que no existe y **dejó CrowdSec sin arrancar**; se borró el fichero de
credenciales de Console creyendo que bastaba, y la imagen murió sin red; se colocó
`realip.conf` en `conf.d/`, duplicando directivas. Los tres se detectaron probando, no
leyendo, y están documentados en `CHANGELOG.md` y en los ADR.

## Firma

Los commits que incluyan trabajo del agente llevan el trailer:

```
Assisted-by: Eli Agent (AR Multiservices int. SRL)
```
