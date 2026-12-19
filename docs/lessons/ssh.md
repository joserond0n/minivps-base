# Lección extendida — SSH

Detalle de las lecciones de `AGENTS.md`. Aquí vive el **cómo diagnosticar**; en `AGENTS.md`
queda el síntoma y la acción.

## `Permission denied (publickey)`

Síntoma real (2026-12-12, cliente Windows → contenedor por `-p 9809`):

```
root@10.0.1.89: Permission denied (publickey).
```

La tentación es revisar red, firewall, crowdsec o PAM. **Ninguna era la causa.** Secuencia que
funcionó, y el tiempo que costó cada paso descartado:

| Paso | Comando | Qué descartó | Coste si se hace primero |
|---|---|---|---|
| 1 | `ssh -vv ... \| grep -E "Offering\|accepts"` | Si el servidor acepta la clave | 10 s — **hacerlo siempre el primero** |
| 2 | `ssh-keygen -y -f <privada>` | Passphrase / par corrupto | 2 s |
| 3 | `ssh-keygen -lf authorized_keys` | Clave registrada correcta | 2 s |
| 4 | `stat -c "%U:%G %a %n" /root /root/.ssh /root/.ssh/authorized_keys` | Permisos (700/600) | 2 s |
| 5 | `sshd -T \| grep -iE "permitrootlogin\|passwordauthentication"` | Config sshd efectiva | 5 s |
| 6 | `journalctl -u ssh \| grep -i "closed by authenticating"` | PAM vs firma | 5 s |

### El indicador decisivo

```
debug1: Offering public key: <clave> ED25519 SHA256:v0gxh/...
debug1: Server accepts key:   <clave> ED25519 SHA256:v0gxh/...
root@host: Permission denied (publickey).
```

**`Server accepts key` + denegación = el servidor validó el par y el cliente no pudo firmar.**
Causas posibles, en orden de frecuencia:

1. **La clave privada tiene passphrase** y no hay `ssh-agent` que la custodie:
   `ssh-keygen -y -f <privada>` responde `incorrect passphrase supplied to decrypt private key`.
2. Cifrada + `BatchMode=yes` → no pregunta y falla en silencio (exactamente el síntoma de arriba).
3. La privada no corresponde a la pública registrada.

Si `Server accepts key` **no** aparece, el par no está en `authorized_keys` o no coincide.

### Lo que NO era (y por qué se pierde tiempo)

- **Permisos**: eran correctos (`700`, `700`, `600`, `root:root`).
- **PAM**: probado con `UsePAM=no` → mismo fallo.
- **El volumen `/root`**: probado con un usuario y home distintos → mismo fallo.
- **CrowdSec**: `cscli decisions list` → `No active decisions`.
- **`sshd_config`**: `permitrootlogin without-password`, `pubkeyauthentication yes`. Correcto.

Se descartaron todos con comandos, no por intuición. Esa es la diferencia entre una hora y un
minuto.

### Prueba de control que aísla la clave

Con una clave **nueva sin passphrase**:

```
ssh-keygen -q -t ed25519 -N '' -f /tmp/k
# registrar /tmp/k.pub y probar
ssh -i /tmp/k -o BatchMode=yes root@host 'whoami'   →  root  ✅
```

Si la nueva entra y la tuya no, el problema está en la clave, no en el servidor. No seguir
mirando el servidor.

## `Could not resolve hostname <alias>`

`ssh` lee `~/.ssh/config` según el HOME del **passwd** (`getent passwd <user>`), no según el
`HOME` del shell. Si difieren:

```
ssh -G lab | grep -E "^(hostname|identityfile|userknownhostsfile) "
```

Si ahí no aparece el alias, el config está en el sitio equivocado. Copiarlo al HOME del passwd.

## Claves de host

`ssh-keyscan` sobre un `known_hosts` compartido lo corrompe fácilmente. Mantener un fichero
aparte (`UserKnownHostsFile`) y no tocar el global.

## Registro de errores propios en esta lección

- Se probó `sshd -ddd` en un puerto alterno y se interpretó su fracaso (`Missing privilege
  separation directory: /run/sshd`) como un hallazgo del producto. **Era un artefacto de la
  prueba** (faltaba `/run/sshd` en el contenedor de test). Antes de sacar conclusiones de un
  sshd lanzado a mano, crear `/run/sshd` y usar ruta absoluta (`sshd re-exec requires execution
  with an absolute path`).
- Se declaró "el panel no responde" tras un `curl` con salida vacía cuando el comando real se
  había cortado por `timeout`. Verificar el exit code **antes** de interpretar la salida vacía.

## `Permission denied (publickey)` con SSH_ALLOW_PASSWORD=1 ya puesta

### Síntoma medido

```
docker compose up -d      # con SSH_ALLOW_PASSWORD=1 y SSH_ROOT_PASSWORD=...
sshd -T | grep passwordauthentication
passwordauthentication no          # la variable no tuvo efecto
```

El contenedor ya existía: `first-boot.sh` salió en la línea 16
(`[ -f /var/lib/minivps/.provisioned ] && exit 0`) antes de leer la variable.

### Causa

Todas las variables de primer arranque (`SSH_ALLOW_PASSWORD`, `SSH_ROOT_PASSWORD`,
`BRAND_NAME`, `UFW_*`, captcha) se congelan tras el primer arranque: el script sale si
existe la marca.

### Acción

`scripts/ssh-config-apply.sh` + `systemd/minivps-ssh-config.service`, sin
`ConditionPathExists`, `Before=ssh.service`: mismo patrón que `ssh-keys-sync.sh`.
Idempotente: escribe el drop-in solo si el contenido cambia y reinicia sshd solo si hubo
cambio. Si existe `/etc/minivps/.ssh-admin-managed` (lo deja `vps-admin-access`), no toca nada.

En el drop-in se declaran explícitamente:

```
ListenAddress 0.0.0.0
ListenAddress ::
```

### Verificación

```
docker exec <c> sshd -T | grep -E ^permitrootlogin

## `Permission denied (publickey)` con SSH_ALLOW_PASSWORD=1 ya puesta

### Sintoma medido

```
docker compose up -d      # con SSH_ALLOW_PASSWORD=1 y SSH_ROOT_PASSWORD=...
docker exec <c> sshd -T | grep passwordauthentication
passwordauthentication no          # la variable no tuvo efecto
```

El contenedor ya existia: `first-boot.sh` salio en la linea 16
(`[ -f /var/lib/minivps/.provisioned ] && exit 0`) antes de leer la variable.

### Causa

Todas las variables de primer arranque (`SSH_ALLOW_PASSWORD`, `SSH_ROOT_PASSWORD`,
`BRAND_NAME`, `UFW_*`, captcha) se congelan tras el primer arranque: el script sale si
existe la marca.

### Accion

`scripts/ssh-config-apply.sh` + `systemd/minivps-ssh-config.service`, sin
`ConditionPathExists`, `Before=ssh.service`: mismo patron que `ssh-keys-sync.sh`.
Idempotente: escribe el drop-in solo si el contenido cambia y reinicia sshd solo si hubo
cambio. Si existe `/etc/minivps/.ssh-admin-managed` (lo deja `vps-admin-access`), no toca nada.

En el drop-in se declaran explicitamente:

```
ListenAddress 0.0.0.0
ListenAddress ::
```

### Verificacion

```
docker exec <c> sshd -T | grep -E '^permitrootlogin|^passwordauthentication|^listenaddress'
```

## Por que el drop-in manda sobre sshd_config

`/etc/ssh/sshd_config` empieza con `Include /etc/ssh/sshd_config.d/*.conf` (linea 12) y
`PermitRootLogin yes` aparece despues (linea 29). sshd usa **la primera** directiva que
lee: el fichero incluido gana. Editar el principal no cambia nada si el drop-in dice lo
contrario.

## Puertos de proyecto: se declaran en tres sitios

Un puerto nuevo no basta con abrirlo en un solo lugar. La imagen `minivps-base`
necesita las tres declaraciones para que un servicio escuche y sea alcanzable
desde fuera, sobreviva a recrear el contenedor y no dependa de una variable que
alguien tenga que recordar.

| Sitio | Que aporta | Si falta |
|---|---|---|
| `Dockerfile` -> `EXPOSE` | Consta en la imagen; `docker inspect` lo declara | El despliegue no lo conoce sin el compose |
| `docker-compose.bridge.yml` -> `ports:` | Publica en `0.0.0.0` y `::` | Escucha dentro pero es inalcanzable desde fuera |
| `scripts/ufw-setup.sh` -> `PROJECT_PORTS` | Abre en el cortafuegos del host (modo host) | En `network_mode: host`, UFW deniega el trafico |

### Conjunto reservado (1.6.0)

9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080 8081 8773 8872

### Verificacion

```
docker port <contenedor> | grep '9700/tcp -> 0.0.0.0:9700'
docker inspect minivps-base:1.6.0 --format '{{json .Config.ExposedPorts}}' | tr ',' '\n' | grep 9700
docker exec -d <contenedor> sh -c 'cd /tmp && python3 -m http.server 9800 &'
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:9800/     # 200
```

Y tras `compose down` + `up`: los mismos puertos siguen publicados (T8 de
`acceptance-lab.sh` lo comprueba en dos puntos distintos del ciclo).

### Trampa del test

`acceptance-lab.sh` escribe un `docker-compose.override.yml` con `ports: !override`.
Ese operador sustituye la lista entera, asi que si amplias el compose bridge y no
el override, el test no ve los puertos nuevos y T8 fallaria por el test, no por el
producto. Mantener ambos en sync.

## Imagen multi-arquitectura (amd64 + arm64)

### Por que la imagen era solo amd64

`docker manifest inspect ghcr.io/joserond0n/minivps-base:1.6.0` devolvia un unico
manifiesto `amd64/linux` (mas el atestation `unknown`). El workflow usaba
`docker/setup-buildx-action@v3` pero **no declaraba `platforms:`**: buildx construye
para la arquitectura del runner, que en GitHub es `ubuntu-latest` = amd64.

No habia nada en el Dockerfile que fijara arquitectura: el instalador de CrowdSec
detecta la plataforma y el repo es `any/any`; apt resuelve los paquetes por
arquitectura. El chokepoint era solo el workflow.

### Que se anadio

```yaml
- uses: docker/setup-qemu-action@v3      # antes del buildx
  with:
    platforms: arm64

- uses: docker/build-push-action@v6
  with:
    platforms: linux/amd64,linux/arm64   # manifiesto multi-arquitectura
```

Con eso, un unico tag (`1.7.0`, `latest`, `sha-...`) sirve en amd64 y arm64: `docker pull`
baja la variante de la maquina sin que el usuario elija.

### Construir arm64 en local

```
docker run --privileged --rm tonistiigi/binfmt --install arm64
docker buildx build --platform linux/arm64 --load -t prueba:arm64 .
```

Sin el paso de binfmt, `docker buildx ls` muestra solo `linux/amd64 (+3)` y el build
arm64 falla. En el lab (x86_64) hizo falta esa instalacion.

### Verificar

```
docker manifest inspect ghcr.io/joserond0n/minivps-base:1.7.0 | grep -c arm64   # >= 1
docker pull --platform linux/arm64 ghcr.io/...:1.7.0
docker run --rm --platform linux/arm64 --privileged ghcr.io/...:1.7.0 uname -m   # aarch64
```

Y el job `smoke-arm64` del CI hace lo mismo: arranca la variante arm64 con QEMU y
comprueba nginx, crowdsec, AppSec en 7422 y el hub horneado.

### Limites

- El arranque en CI es **emulado** (QEMU): prueba que los binarios son arm64 y que los
  servicios levantan, pero no sustituye una prueba en ARM real.
- El tiempo de build crece: la variante arm64 se construye emulada.

### Trampa bajo QEMU: ss no ve el netlink

En el arranque emulado (arm64 con QEMU) `ss -ltn` devuelve
`Cannot open netlink socket: Protocol not supported`. El servicio puede estar escuchando
y `ss` falla igual, asi que un chequeo `ss | grep 7422` da falso negativo.

Vía que si funciona: leer `/proc/net/tcp` (7422 decimal = `1CFE` hex):

```
docker exec c sh -c 'grep -qi ":1CFE" /proc/net/tcp /proc/net/tcp6'
```

Es lo que usa el job `smoke-arm64`.

## systemd no pasa las variables del contenedor a los servicios

### Sintoma medido

`SSH_ALLOW_PASSWORD=1` estaba en el contenedor (`docker exec c echo $SSH_ALLOW_PASSWORD` -> `1`)
pero el servicio de politica SSH escribia la politica por defecto:

```
journalctl -u minivps-ssh-config.service
[ssh-config] politica actualizada (SSH_ALLOW_PASSWORD=0)
```

y `sshd -T` quedaba en `passwordauthentication no`.

### Causa

systemd **filtra** el entorno de PID 1: un `.service` solo recibe las variables
declaradas en `PassEnvironment=`. `systemctl show-environment` apenas muestra
`LANG` y `PATH`, que es la prueba de que no hay herencia implicita.

`minivps-first-boot.service` ya declaraba `PassEnvironment=` con todas las variables;
`minivps-ssh-config.service` no lo hizo.

### Accion

```
[Unit]
PassEnvironment=SSH_ALLOW_PASSWORD SSH_ROOT_PASSWORD
```

En `systemd/minivps-ssh-config.service`. Y T7 de `acceptance-lab.sh` comprueba
que el `.service` del contenedor lo declara.

### Verificacion

```
docker exec c grep PassEnvironment /etc/systemd/system/minivps-ssh-config.service
docker exec c sshd -T | grep passwordauthentication     # yes con SSH_ALLOW_PASSWORD=1
```

## Bouncer de CrowdSec con credenciales obsoletas tras recrear

### Sintoma medido

`crowdsec.service` moria con
`FATAL crowdsec init: ... API error: ent: machine not found`, y el firewall-bouncer
con `API error: access forbidden`. La config del bouncer y
`/etc/crowdsec/local_api_credentials.yaml` traian logins/keys de una instancia
anterior: el volumen `crowdsec-data` se conserva pero la base se regenera.

### Causa

`first-boot.sh` registra maquina y bouncers una sola vez (detras de `.provisioned`).
Al recrear el contenedor con un volumen de otra version, las credenciales guardadas
no coinciden con lo que hay en la base.

### Accion

```
cscli machines delete <login_viejo>
cscli machines add <login> --password <pw> --force -f /etc/crowdsec/local_api_credentials.yaml
cscli bouncers delete <nombre_viejo>
cscli bouncers add <nombre> -o raw      # y escribir la key en la config del bouncer
systemctl restart crowdsec crowdsec-firewall-bouncer
```

### Verificacion

```
docker exec c systemctl is-active nginx crowdsec crowdsec-firewall-bouncer   # active x3
docker exec c cscli bouncers list        # validos, con ultimo pull
docker exec c sh -c 'grep -qi ":1CFE" /proc/net/tcp'   # AppSec 7422
```
