# Despliegue en Coolify

Guía única. Todo lo necesario está aquí: no hace falta buscar en otros repos ni en
documentación externa.

## Qué se despliega y qué NO

| | |
|---|---|
| Imagen | `ghcr.io/joserond0n/minivps-base:<version>` |
| Compose | `docker-compose.coolify.yml` (raíz del repo) |
| ¿Es el borde de red? | **No.** Coolify pone su proxy (Traefik) delante. |
| ¿Puede abrir puertos del host? | **No.** Para eso hace falta `network_mode: host`, que Coolify no soporta. |

Si lo que quieres es un VPS que sea el borde en 80/443 con su propio TLS y bloqueo por IP,
**esto no es tu camino**: usa una VM propia con `docker-compose.yml` (modo host).

## Requisitos en Coolify (los tres, o no arranca)

1. **`--privileged` en Custom Docker Options.**
   `General → Custom Docker Options → --privileged`
   Sin esto, systemd como PID 1 sale con **`exit 255`** y el contenedor no levanta.
2. **Puerto 80 expuesto al proxy.** El compose declara `expose: ["80"]`.
   En *Domains*, añade el dominio apuntando al servicio en el puerto **80**.
3. **Rutas de bind absolutas.** `./keys` resuelve contra el directorio de despliegue de
   Coolify, que cambia entre despliegues. Crea el directorio en el servidor y usa la ruta
   absoluta (`/data/minivps/keys`).

## Preparar las claves SSH (antes del primer despliegue)

La imagen **no tiene contraseña de root**: `/etc/shadow` contiene `root:*` (bloqueada). Solo
entra por clave pública. Si no registras una, el login responde exactamente:

```
Permission denied (publickey).
```

```bash
# en el servidor de Coolify
mkdir -p /data/minivps/keys
ssh-keygen -t ed25519 -N "" -f /tmp/admin -C "admin@mi-pc"
cat /tmp/admin.pub >> /data/minivps/keys/authorized_keys
chmod 700 /data/minivps/keys && chmod 600 /data/minivps/keys/authorized_keys

# guarda /tmp/admin (sin la passphrase) en tu equipo y borralo del servidor
```

El directorio se monta **entero** (`/data/minivps/keys:/etc/minivps/keys:ro`), nunca el fichero
suelto: un bind de fichero inexistente se crea como directorio y sshd deja de leer claves.

## Desplegar

1. `+ New → Docker Compose Empty` (o Git repository con build pipeline **Compose**).
2. Pega el contenido de `docker-compose.coolify.yml`.
3. Ajusta la imagen a la versión fijada: `IMAGE_REF=ghcr.io/joserond0n/minivps-base:1.4.0`.
   **Fija la versión, no uses `latest`**: un redeploy con `latest` puede cambiar el
   comportamiento sin que nadie lo decida.
4. Variables de entorno: deja `UFW_ENABLE=0` (el cortafuegos es del host de Coolify).
5. Deploy. Espera a `healthy` (~40-60 s; `start_period` es de 120 s).

## Verificar que quedó bien

```bash
C=$(docker ps --format '{{.Names}}' | grep -i minivps | head -1)

# 1. version que corre
docker inspect "$C" --format '{{index .Config.Labels "org.opencontainers.image.version"}}'

# 2. servicios arriba
docker exec "$C" systemctl is-active nginx ssh crowdsec webmin

# 3. SSH por clave
ssh -i /ruta/admin root@<ip-o-dominio> 'echo OK; whoami'

# 4. persistencia: sobrevive a redespliegue
docker exec "$C" sh -c 'echo prueba > /root/marca.txt'
# ... redesplegar desde Coolify ...
docker exec "$C" cat /root/marca.txt     # debe seguir ahí
```

Los cuatro puntos de arriba son los mismos que verifica la suite
`scripts/acceptance-lab.sh` en el laboratorio.

## Persistencia

Sobrevive a redespliegue y a `compose down`/`up` (sin `-v`), porque se montan raíces:

    /root  /var/www  /srv  /opt  /var/log
    /etc/nginx/sites-available  /etc/nginx/sites-enabled  /var/lib/minivps
    /var/lib/postgresql  /var/lib/mysql  /var/lib/redis

`/var/lib` **no** se monta entero: contiene `dpkg` y `systemd` y congelaría la actualización.

**Aviso**: en Coolify, "remove volumes" en el panel borra estos datos. No usar salvo reset
deliberado.

## Actualizar a una versión nueva

1. Lee la entrada de esa versión en `CHANGELOG.md` (incluye el impacto en despliegue).
2. Cambia `IMAGE_REF` a la versión nueva (no `latest`).
3. Redeploy. Los volúmenes se conservan.
4. Verifica con los cuatro puntos de "Verificar que quedó bien".

## Rollback

Cambia `IMAGE_REF` de vuelta a la versión anterior y redesplega. Los volúmenes no se tocan,
así que los datos sobreviven mientras el formato en disco sea compatible (se indica en el
CHANGELOG cuando no lo es).

## Problemas conocidos y su causa

| Síntoma | Causa | Solución |
|---|---|---|
| `exit 255`, no arranca | falta `--privileged` | Custom Docker Options: `--privileged` |
| `Permission denied (publickey)` | `authorized_keys` vacío o `keys/` no montado | preparar claves (arriba) |
| `Permission denied (publickey)` y existe la clave | passphrase en la privada | regenerar sin passphrase |
| Sitio antiguo tras deploy | `latest` sin fijar versión | fijar `IMAGE_REF` a la versión |
| Datos perdidos tras redespliegue | se usaron rutas relativas o "remove volumes" | rutas absolutas; no borrar volúmenes |
| El WAF no bloquea nada | Traefik delante; el contenedor no es el borde | asumido; usar VM propia si se necesita borde |
