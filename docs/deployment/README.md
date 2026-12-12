# Despliegue

Dos vías, según dónde vayas a desplegar:

| Vía | Cuándo | Guía |
|---|---|---|
| **VM / host propio** (modo host) | El contenedor debe ser el borde en 80/443, con su TLS y su bloqueo por IP | este documento |
| **Coolify u otro PaaS** | Ya hay un proxy delante; el contenedor no es el borde | [`COOLIFY.md`](COOLIFY.md) |

Antes de empezar, mira la versión que vas a desplegar en `CHANGELOG.md`: cada entrada incluye
el **impacto en despliegue** (qué cambia para ti, si hay migración y cómo volver atrás).

**Fija la versión** (`IMAGE_REF=ghcr.io/joserond0n/minivps-base:1.5.0`), no uses `latest` en
producción.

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
docker exec minivps systemctl is-system-running            # running
docker exec minivps systemctl is-active ssh nginx crowdsec crowdsec-firewall-bouncer
curl -fsS http://127.0.0.1/nginx-health                    # ok
docker exec minivps cscli collections list | tail -3
docker exec minivps cscli bouncers list                    # nginx-bouncer con clave
```

Nota: **no existe** la unidad `crowdsec-nginx-bouncer`. El bouncer de nginx es Lua y vive
dentro de nginx (`/etc/nginx/conf.d/crowdsec_nginx.conf`); se comprueba con el bloqueo
real, no con `systemctl is-active`.

## 3b. Comprobar que las variables del `.env` llegaron de verdad

`systemd` no hereda el entorno del PID 1: la imagen usa `PassEnvironment=` en sus
unidades. Si esa lista se rompe, todo sigue «funcionando» con valores por defecto. Con
`REALIP_TRUSTED` declarado:

```bash
docker exec minivps systemctl show minivps-first-boot -p Environment   # debe listar la variable
docker exec minivps cat /etc/nginx/realip.d/realip.conf               # debe existir
docker exec minivps journalctl -u minivps-first-boot | grep 'real_ip:'
```

## 4. Publicar un sitio

```bash
docker exec -it minivps-base vps-add-service erp \
    --upstream 127.0.0.1:9800 --domain erp.cliente.com --max-body 256m
```

Certificado de Let's Encrypt (HTTP-01, sin token DNS):

```bash
docker exec -it minivps cert.sh issue erp.cliente.com
# requisito: el dominio resuelve aquí y el 80 es alcanzable desde Internet
```

Inactivar, reactivar o eliminar el sitio:

```bash
docker exec -it minivps vps-del-service erp             # inactiva (deja el fichero)
docker exec -it minivps vps-del-service erp --enable    # reactiva
docker exec -it minivps vps-del-service erp --purge     # elimina sitio y certificado
docker exec -it minivps vps-del-service --list
```

Equivalente manual: `rm -f /etc/nginx/sites-enabled/<n>.conf && nginx -t && systemctl
reload nginx`. **Siempre `nginx -t` antes de recargar**: si falla, `reload` no aplica nada
pero el cambio queda en disco y el próximo reinicio no arranca.

## 4b. Proxy TCP (`/etc/nginx/stream.d/`)

El módulo `stream` viene instalado y `nginx.conf` incluye `/etc/nginx/stream.d/*.conf`
dentro de un bloque `stream{}`. El bloque está vacío: no abre ningún puerto.

```bash
docker exec -it minivps cp /etc/nginx/stream.d/postgres.conf.example \
                           /etc/nginx/stream.d/postgres.conf
docker exec -it minivps vi /etc/nginx/stream.d/postgres.conf   # allowlist + deny all
docker exec -it minivps sh -c 'nginx -t && systemctl reload nginx'
docker exec minivps ss -lnt | grep 3541
docker exec minivps tail -5 /var/log/nginx/stream-access.log
```

Regla no negociable: todo fichero de `stream.d` termina en `deny all`. Publicar Postgres
sin allowlist es un incidente.

Módulos dinámicos: los paquetes cargan por `/etc/nginx/modules-enabled/*.conf`. Para un
módulo propio, `load_module /etc/nginx/modules/<modulo>.so;` en un fichero de
`modules-enabled/` (nunca repetir `lua_package_path` ni `lua_shared_dict`: el bouncer ya
los declara y duplicarlos impide arrancar).

## 4c. Despliegue desde la imagen publicada (sin clonar el repositorio)

El repositorio es **público**: los compose se pueden bajar directos y no hace falta
clonar nada.

```bash
mkdir -p /srv/minivps/keys && cd /srv/minivps
curl -fsSLO https://raw.githubusercontent.com/joserond0n/minivps-base/main/docker-compose.yml
curl -fsSLO https://raw.githubusercontent.com/joserond0n/minivps-base/main/docker-compose.bridge.yml
curl -fsSL  https://raw.githubusercontent.com/joserond0n/minivps-base/main/.env.example -o .env
chmod 600 .env
printf '%s\n' "ssh-ed25519 AAAA... admin@mi-pc" >> keys/authorized_keys
chmod 700 keys && chmod 600 keys/authorized_keys
docker compose up -d
```

Errores típicos al desplegar **sin** el repositorio delante:

| Error | Causa |
|---|---|
| `cp: cannot stat '.env.example'` | no estás en el directorio del repo: no hay `.env.example` local |
| `unknown shorthand flag: 'd' in -d` | se rompió el `\` de continuación de línea; usa una sola línea o un script |
| `curl: (22) ... 404` | pediste un fichero a un repo privado (`minivps-waf`); el público es `minivps-base` |
| `Error response from daemon: No such container: ` | el nombre venía de una variable vacía porque el paso anterior falló |
| `Permission denied (publickey)` | falta tu clave en `authorized_keys` (§2b del README) |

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
