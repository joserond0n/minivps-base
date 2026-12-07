# Política de seguridad

## Reportar una vulnerabilidad

Contacto: **anibal.shadow@gmail.com** (AR Multiservices int. SRL).
No abras un issue público con detalles explotables. Da: versión de la imagen (digest),
pasos de reproducción y impacto. Respuesta objetivo: 72 h.

## Versiones soportadas

| Tag | Soporte |
|---|---|
| `latest` | sí |
| cualquier otro | solo el último publicado |

## Modelo de seguridad — lo que debes saber antes de desplegar

1. **El contenedor corre `privileged`.** Es el único modo de tener `systemctl` real
   (medido: con solo `SYS_ADMIN` systemd sale con 255). Consecuencia directa: **un RCE en
   cualquier proceso equivale a root del host**. No lo uses para datos de clientes sin
   aislamiento adicional (VM dedicada o contenedores separados).
2. **Solo nginx publica 80/443.** El LAPI (8080) y el motor AppSec (7422) escuchan en
   loopback y no deben publicarse nunca.
3. **`REALIP_TRUSTED` con `0.0.0.0/0` es un fallo de seguridad**: permite falsificar
   `X-Forwarded-For` y hacer que el WAF banee a un tercero o ignore al atacante.
4. **Secretos**: el captcha (`SITE_KEY`, `SECRET_KEY`) y la clave del bouncer viven en
   entorno/`*.conf` con modo 600. Nunca en la imagen ni en el repositorio.
5. **`APPSEC_FAILURE_ACTION=passthrough`**: si el motor AppSec cae, el sitio sigue sirviendo
   **sin inspección**. Es una decisión de disponibilidad sobre seguridad; si tu requisito es
   el contrario, cámbialo a `deny` y asume que un fallo del motor tumba el sitio.
6. **SSH**: de fábrica solo clave pública (`root` con contraseña bloqueada). Con
   `SSH_ALLOW_PASSWORD=1` + `SSH_ROOT_PASSWORD` se habilita contraseña para `root`
   (ADR-0006). Eso convierte el puerto 22 en objetivo de fuerza bruta: contraseña larga
   generada, puerto restringido por IP en el cortafuegos del host y, si es posible, clave
   en lugar de contraseña. Las variables de compose se ven con `docker inspect`.
7. **Webmin (10000)**: panel con TLS propio, fuera del WAF y con autenticación por PAM
   (contraseña de `root`). Webmin ha tenido CVE de ejecución remota; se publica porque es
   el panel elegido. Mitigación obligatoria: `UFW_ADMIN_IP` para limitar el origen,
   contraseña larga y, si se puede, no exponerlo fuera de una VPN. Ver ADR-0007.

## Controles en el pipeline

- `gitleaks` sobre el árbol completo (0 hallazgos para poder publicar).
- `.gitignore` bloquea `.env*`, claves y certificados.
- La imagen no contiene credenciales: se inyectan por entorno.
- El primer arranque solo hace trabajo local (no descarga paquetes).

## Dependencias

El hub de CrowdSec se hornea con el manifiesto `scripts/hub-manifest.txt`. Actualizar reglas
implica reconstruir la imagen: es deliberado, para que el artefacto desplegado sea siempre
reproducible y auditable.
