# Despliegue

## Requisitos

- Docker 24+ con Compose v2.
- Capacidad de ejecutar contenedores **privileged** (systemd como PID 1).
- Puertos 80 y 443 libres en el host.

## 1. Preparar el entorno

```bash
cp .env.example .env && chmod 600 .env
```

| Variable | Obligatoria | Efecto |
|---|---|---|
| `IMAGE_REF` | no | imagen a usar (por defecto `ghcr.io/joserond0n/minivps-base:latest`) |
| `BRAND_NAME` | no | texto de marca en las páginas de bloqueo |
| `CAPTCHA_PROVIDER` | no | `recaptcha` · `hcaptcha` · `turnstile`. Sin las tres claves, captcha desactivado |
| `SITE_KEY` | no | clave pública del captcha |
| `SECRET_KEY` | no | clave privada. **Nunca al repositorio** |
| `REALIP_TRUSTED` | no | CIDR de proxies/CDN de confianza. Vacío = nginx es el borde |
| `REALIP_HEADER` | no | cabecera con la IP del cliente (`X-Forwarded-For` por defecto) |

## 2. Arrancar

```bash
docker compose pull
docker compose up -d
```

El primer arranque ejecuta `minivps-first-boot.service`: registra la clave del bouncer,
escribe la configuración (captcha, AppSec, `real_ip`), aplica la marca y recarga nginx.
**No descarga nada**: el software y el hub vienen en la imagen.

## 3. Verificar

```bash
docker exec minivps-base systemctl is-system-running      # running
docker exec minivps-base systemctl is-active crowdsec crowdsec-firewall-bouncer nginx
curl -fsS http://127.0.0.1/nginx-health                   # ok
docker exec minivps-base cscli collections list | tail -3
docker exec minivps-base cscli bouncers list              # nginx-bouncer con clave
```

## 4. Publicar un sitio

```bash
docker exec -it minivps-base vps-add-service erp \
    --upstream 127.0.0.1:9800 --domain erp.cliente.com --max-body 256m
```

Certificado de Let's Encrypt (HTTP-01, sin token DNS):

```bash
docker exec -it minivps-base cert.sh issue erp.cliente.com
# requisito: el dominio resuelve aquí y el 80 es alcanzable desde Internet
```

## 5. Rollback

```bash
# volver a la imagen anterior
docker compose down
IMAGE_REF=ghcr.io/joserond0n/minivps-base:<tag-anterior> docker compose up -d

# deshacer un sitio concreto
docker exec minivps-base rm -f /etc/nginx/sites-enabled/<sitio>.conf
docker exec minivps-base nginx -t && docker exec minivps-base systemctl reload nginx
```

Si un sitio nuevo rompe nginx, `vps-add-service` ya retira el symlink por su cuenta: nunca
deja el servicio sin arrancar.

## Notas de red

- **Puertos publicados**: el peer que ve nginx es el gateway del bridge (`172.17.0.1`). Hay que
  añadir esa red a `REALIP_TRUSTED` o usar `network_mode: host`. Si no, todos los bans caerían
  sobre el gateway.
- **`network_mode: host`**: recomendado en producción; la IP real llega intacta y no hace
  falta `real_ip`.
- **Nunca** `REALIP_TRUSTED=0.0.0.0/0`: cualquiera podría falsificar `X-Forwarded-For`.
