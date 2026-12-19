# AGENTS.md — Mini-VPS base

Reglas duras de este repositorio. **Cada lección medida se añade aquí antes de cerrar la
tarea.** Si se repite un error que ya está documentado, es una violación.

Formato: `- [Síntoma] → [Causa medida] → [Acción correcta] → [Cómo se verifica]`

---

## Índice de diagnóstico — "veo X, voy a Y"

| Si ves esto… | Es casi siempre… | Ve a |
|---|---|---|
| `Permission denied (publickey)` al entrar con `-p 9809` | `authorized_keys` vacío o no montado | §1 SSH |
| `Permission denied (publickey)` y `ssh -vv` dice `Server accepts key` | passphrase en la clave privada | §1 SSH |
| `Conflict. The container name "/minivps-bridge" already in use` | `container_name` fijo | §3 Compose |
| `/root`, `/var/www` o las claves desaparecen tras recrear | volumen no declarado | §2 Persistencia |
| "Solo hice `docker restart` y sigue igual" | `restart` no prueba persistencia | §2 Persistencia |
| `T4 se esperaba 1 clave, hay 'N'` | volúmenes huérfanos `*_minivps-home` | §4 Arneses |
| T3 falla entero con los datos presentes | `eval` + `|| echo` en el check | §4 Arneses |
| La suite prueba un compose con código viejo | tomó `origin/main` por `curl` | §4 Arneses |
| T5 devuelve `000` | consultado por HTTPS sin sitio publicado | §4 Arneses |
| Contenedor no arranca, `exit 255` | falta `--privileged` (systemd PID 1) | §3 Compose |
| `docs/audit/INDEX.md` en `FALLA` | ejecutar `audit-index.sh` y leer la fila | §7 Auditoría |

**Regla**: si resuelves un síntoma que no está aquí, **añade la fila en el mismo commit**.

Convención: **máximo 3 líneas** por lección, empezando por el síntoma literal en `code`.

---

## 0. Gate de publicación

- **Nada se publica sin `RESULTADO: ACEPTADO`**: `bash scripts/acceptance-lab.sh --image <img>`
  debe imprimir `PASS=n FAIL=0`. Sin esa línea, no hay merge a `main`.
- **La suite debe haber rechazado alguna vez.** Si nunca falló, no se sabe si mide algo.
- **La imagen final se prueba descargada**, no construida: `docker logout ghcr.io` +
  `docker pull` sin credenciales, y luego la suite contra ese tag.

## 1. SSH del contenedor

- **`Permission denied (publickey)` en el primer arranque** → la imagen nacía sin
  `authorized_keys` y el compose no montaba `keys/`. → `./keys:/etc/minivps/keys:ro` +
  `minivps-ssh-keys.service` → `ssh-keys-sync.sh` en **cada** arranque (idempotente, fuera de
  la marca `.provisioned`). → `docker exec <c> grep -c . /root/.ssh/authorized_keys` = 1.
- **`Permission denied (publickey)` con la clave YA registrada** → passphrase o par no coincidente;
  `ssh -vv` muestra `Server accepts key`. → `ssh-keygen -y -f <priv>`. Detalle: `docs/lessons/ssh.md`.
- **Montar el directorio `keys/`, nunca el fichero** `authorized_keys` suelto: un bind de
  fichero inexistente se crea como directorio y sshd deja de leer claves en silencio.
- **La clave del control negativo no se deja dentro de `keys/`**: el sync la importaría y el
  test negativo pasaría a positivo.

## 2. Persistencia

- **`compose down` + `up` borraba `/root`, `/var/www`, `/srv` y las claves** → solo estaban
  declarados `crowdsec-data` y `nginx-tls`. → montar raíces persistidas. → T3 de la suite.
- **`docker restart` NO prueba persistencia**: reutiliza el contenedor y la capa escribible.
  Solo vale `down` sin `-v` + `up`.
- **Un volumen con el mismo nombre que el servicio colisiona** con el volumen anónimo de la
  imagen y la persistencia falla sin error. Nombrar distinto y comprobar con
  `docker volume ls` tras el `down`.
- **`/var/lib` nunca entero**: contiene `dpkg` y `systemd`; montar por servicio
  (`/var/lib/postgresql`, `/var/lib/mysql`, `/var/lib/redis`).

## 3. Compose y plataformas

- **`container_name` fijo** → `Conflict. The container name is already in use` y no se pueden
  correr dos instancias. → retirado; el nombre lo da el `--project`.
- **Coolify no soporta `network_mode: host`** → bajo Coolify el contenedor **no es el borde**;
  el proxy (Traefik) queda delante y el WAF solo ve lo que se le reenvía. Para borde real: VM
  propia, no PaaS.
- **Coolify exige `--privileged`** en *Custom Docker Options* o systemd como PID 1 sale 255.
- **`cgroup: host` no es necesario**: medido con `CgroupnsMode=private`, systemd arranca,
  nginx/crowdsec/ssh/webmin quedan `active` y `systemctl restart nginx` funciona.
- **En Coolify, las rutas de bind deben ser absolutas**: `./keys` resuelve contra el directorio
  de despliegue de Coolify, que cambia entre despliegues. Usar `/data/minivps/keys`.
- **`UFW_ENABLE=1` dentro del contenedor escribe el cortafuegos del HOST.** En modo host eso
  puede dejar el host inaccesible. Bajo Coolify, dejar `UFW_ENABLE=0`.

## 4. Arneses de prueba

- **El compose de prueba sale del árbol de trabajo**, no de `origin/main` por `curl`: el
  fallback medía otra versión y daba falsos rojos en T3.
- **No usar `eval` con `|| echo`** en los checks: evalúa al shell local y da falsos negativos.
  Usar funciones (`file_has`).
- **T5 se consulta por HTTP**: el 443 no abre listener hasta publicar el primer sitio; medirlo
  por HTTPS da `000` por diseño, no por fallo.
- **Verificar con `docker compose config`** qué volúmenes/redes se crearán antes de arrancar.

## 5. Riesgos aceptados (no "arreglar" sin revisar SECURITY.md)

- **Trivy `DS-0002` (HIGH, sin `USER` no-root)** → estructural: exige `privileged` + systemd PID 1.
  Declarado en `SECURITY.md` §1. No silenciar: documentar.

## 6. Bugs propios del arnés y del agente (registro obligatorio)

Estos defectos **los cometió el propio agente** al construir la suite y la documentación.
Se registran porque el criterio de esta sección es tan exigente como el del producto: un
arnés con bugs invalida conclusiones.

- **`FALLO: T4 se esperaba 1 clave, hay '2'` en una imagen correcta** → volúmenes huérfanos
  (`*_minivps-home` con `authorized_keys` vieja); `down` no los borra. → limpiar y repetir en
  escenario limpio antes de acusar al producto. Detalle: `docs/lessons/arnes.md`.
- **`check` con `eval` y `|| echo`** devolvía falsos negativos en T3 (los cuatro checks de
  persistencia fallaban con los datos presentes). → funciones explícitas (`file_has`), sin `eval`.
- **La suite tomaba el compose de `origin/main` por `curl`** cuando el path local fallaba:
  verificaba otra versión y daba falsos rojos. → resolver el compose ANTES de `cd` y tomar
  siempre el árbol de trabajo; abortar si no se encuentra.
- **La clave del control negativo se generaba dentro de `keys/`**, y el sync la importaba:
  el control negativo pasaba a ser positivo tras recrear. → generarla fuera de `keys/`.
- **`python3 -c` con heredoc/pipe en scripts bash** producía `0\nerr` y rompía la
  clasificación. → usar `--output` a fichero + `python3 -c` en línea, y `${VAR:-err}`.
- **`N/A` se contaba como `NO_VERIFICABLE`** y `riesgo declarado` caía en el `case` por defecto.
  → clasificar explícitamente los cuatro estados.
- **Fallo recurrente de mi parte**: declarar "verificado" tras una prueba que nunca falló.
  Todo gate debe probarse contra un caso roto a propósito antes de confiar en su verde.

## 7. Documentación de auditoría

- **`docs/audit/INDEX.md` es generado, no redactado.** `bash scripts/audit-index.sh --image <ref>`
  mide 17 controles contra el repositorio y la imagen; a mano solo se mantiene `SECURITY.md`
  (riesgos y firma del propietario). Editar el índice a mano invalida la auditoría.
- **Cuatro estados, nunca dos**: `PASA` · `FALLA` · `riesgo declarado` · `NO_VERIFICABLE`.
  Un control que no se puede medir se marca `NO_VERIFICABLE`; **no se inventa evidencia**.
- **Un agente mide y reporta la postura; no decide riesgo.** El riesgo aceptado lo firma el
  propietario en `SECURITY.md`. Regla de desacuerdo entre agentes: ante conflicto, prevalece
  la ciberseguridad y la decisión de riesgo escala al propietario.
- **El índice declara explícitamente lo que NO demuestra** (informe firmado, categorización de
  datos, riesgo de negocio). Prometer más cobertura de la real también es un fallo de auditoría.

## 8. Cada versión de imagen alimenta su documentación

**Regla dura.** Un cambio que produce una imagen nueva **no está terminado** hasta que están
actualizados, en el mismo PR:

| Documento | Qué se añade |
|---|---|
| `CHANGELOG.md` | Entrada `## [x.y.z] — YYYY-MM-DD` **con sección "Impacto en despliegue"** (tabla por vía: Coolify, Docker/VM, volúmenes, rollback) |
| `README.md` | Solo si cambia el uso: nuevo comando, nueva vía de despliegue, nueva variable |
| `docs/deployment/COOLIFY.md` | Solo si cambia el despliegue en Coolify: puertos, `--privileged`, rutas de bind, variables |
| `docs/deployment/README.md` | Si cambia el despliegue en VM/host |
| `AGENTS.md` | Esta sección, si aparece una práctica nueva de release |

- **Verificación obligatoria**: `bash scripts/check-release-docs.sh --version x.y.z`. Falla si
  falta cualquier pieza. Sin `RESULTADO: OK`, no hay merge que genere imagen.
- **La versión vive en tres sitios y deben coincidir**: tag publicado, entrada de CHANGELOG y
  label OCI de la imagen (`--build-arg IMAGE_VERSION`). Comprobar con
  `docker inspect <img> --format '{{index .Config.Labels "org.opencontainers.image.version"}}'`.
- **Nunca publicar `latest` como única referencia** en documentación de despliegue: los ejemplos
  fijan versión, para que un redespliegue no cambie comportamiento sin decisión.
- **El CHANGELOG es para quien despliega, no para quien programa.** "Qué cambia para ti" antes
  que "qué fichero toqué". Si una entrada no permite decidir si actualizar, está mal escrita.
- **`docker inspect <img>` dice `version: "latest"` aunque el tag sea `1.5.0`** → `metadata-action`
  pasa sus propios labels al build y **sobrescriben** el `org.opencontainers.image.version` del
  Dockerfile. → no pasar `labels: ${{ steps.meta.outputs.labels }}` al `build-push-action`; dejar
  que el Dockerfile sea la única fuente. → tag y label coinciden
  (`docker pull` sin credenciales + `docker inspect`). Detalle: `docs/lessons/release.md`.
- **Verificar el label exige descargar la imagen publicada**, no la local: un build local con el
  ARG correcto oculta el bug del CI.


- **`Permission denied (publickey)` con `SSH_ALLOW_PASSWORD=1` ya puesta** → `first-boot.sh` sale
  en cuanto existe `/var/lib/minivps/.provisioned`, así que la variable nunca se lee en un
  contenedor ya creado. → `ssh-config-apply.sh` + `minivps-ssh-config.service` re-aplican la
  política en cada arranque (mismo patrón que `ssh-keys-sync.sh`). → `sshd -T` muestra
  `passwordauthentication yes` tras recrear. Detalle: `docs/lessons/ssh.md`.
- **`sshd_config` con `Include ...sshd_config.d/*.conf` arriba y `PermitRootLogin` abajo** → gana
  la primera directiva, así que el drop-in manda. No editar el principal.

- **`authorized_keys` con la misma clave repetida tras arrancar** → `ssh-keys-sync.sh` lee
  `keys/authorized_keys` y `keys/*.pub`; si ambos traen la misma clave, las dos pasan el
  chequeo contra un `authorized_keys` vacío y se escriben duplicadas. → `uniq` sobre las
  candidatas antes de escribir. → `grep -c . /root/.ssh/authorized_keys` = 1.

- **T2/T4 fallan de forma intermitente con "T4 SSH por clave roto tras recrear"** →
  el healthcheck (nginx) responde a los ~10 s y el contenedor figura `healthy`, pero sshd
  no acepta conexiones hasta t=3 (~20-30 s). → `wait_ssh()` tras `wait_ready` en T1 y T3:
  sondea SSH real hasta que entra. → `PASS=18 FAIL=0`.

- **Un puerto nuevo no se abre en un solo sitio** → hay que declararlo en tres:
  `EXPOSE` (Dockerfile), `docker-compose.bridge.yml` (`ports:`), y `ufw-setup.sh`
  (`PROJECT_PORTS`, o `UFW_EXTRA_PORTS` si es de un solo despliegue). Si falta uno,
  el servicio escucha pero es inalcanzable, o se pierde al recrear. → los 16 puertos
  de proyecto (`9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080
  8081 8773 8872`) están en los tres. → `docker port <c>` y `curl` al puerto.
- **El override del test usa `ports: !override`** → si amplías el compose y no el
  override de `acceptance-lab.sh`, el test no verifica el puerto nuevo. → mantener
  ambos en sync; T8 lo comprueba.

- **`docker manifest inspect` muestra solo `amd64`** → el workflow usa `buildx` pero sin
  `platforms:`: buildx construye para la arquitectura del runner (ubuntu-latest = amd64).
  → `setup-qemu-action@v3` + `platforms: linux/amd64,linux/arm64` en el build-push-action.
  → `docker manifest inspect` lista las dos plataformas y `uname -m` dentro da `aarch64`.
- **Para construir arm64 en local hace falta binfmt**:
  `docker run --privileged --rm tonistiigi/binfmt --install arm64`. Sin el, `buildx ls`
  muestra solo `linux/amd64 (+3)` y el build arm64 falla.
- **No publicar una arquitectura sin arrancarla** → job `smoke-arm64` (QEMU) verifica
  `uname -m == aarch64`, `nginx`/`crowdsec` activos y AppSec en 7422.

- **Un servicio systemd no ve las variables del contenedor** → systemd filtra el entorno
  de PID 1; sin `PassEnvironment=` el script recibe la variable vacia y aplica la politica
  por defecto (medido: `SSH_ALLOW_PASSWORD=1` en el contenedor, el servicio logeo
  `SSH_ALLOW_PASSWORD=0` y sshd quedo en `passwordauthentication no`).
  → declarar `PassEnvironment=` en el `.service`, igual que `minivps-first-boot.service`.
  → `systemctl show-environment` solo muestra LANG/PATH: no asumir herencia.

- **Webmin rechaza el login con la contrasena correcta de root** → con `passwd_mode=0` Webmin
  lee `/etc/webmin/miniserv.users` y NO `/etc/shadow`; nace con el placeholder `root:x:0`
  (hash de 1 caracter). → fijarla con `/usr/share/webmin/changepass.pl /etc/webmin root <pw>`
  en `first-boot.sh` y en `ssh-config-apply.sh` (cada arranque).
  → `awk -F: '{print length($2)}' /etc/webmin/miniserv.users` > 1 y login POST 302 +
  `GET /` con cookie -> `<title>Webmin</title>`.
- **Un `curl` de prueba de Webmin da 401 aunque el login funcione** → hay que encadenar
  la cookie de sesion (`-c jar -b jar` en los dos pasos: GET inicial y POST), o el POST
  devuelve `500 Cache issue or no cookies support`.

- **`PassEnvironment=` en `[Unit]` no hace nada** → es directiva de `[Service]`;
  en `[Unit]` systemd la ignora y el script recibe la variable vacia (medido:
  `systemctl show -p PassEnvironment` devolvia vacio y sshd quedaba en
  `passwordauthentication no` aunque el `.service` declarase la linea).
  → ponerla bajo `[Service]`, como en `minivps-first-boot.service`.
  → `systemctl show minivps-ssh-config -p PassEnvironment` debe listarlas.

- **Los bugs se encontraban a mano despues de publicar** → los bloqueos de 1.7.0/1.7.1
  (PassEnvironment en [Unit], Webmin con el placeholder `x`, puertos fijos chocando,
  volumenes viejos) los detecte en el lab, no en el CI. → job `acceptance` en
  `.github/workflows/build.yml`, que necesita `gate` y del que depende `build`:
  construye la imagen y corre `scripts/acceptance-lab.sh` completa ANTES de publicar.
  Si falla, no hay imagen. → el PR muestra "Aceptacion (suite completa)" en verde.
- **La suite cubre**: T1 arranque, T2 SSH + control negativo, T3 persistencia, T4 claves,
  T5 WAF, T6 instancia paralela, T7 politica SSH/PassEnvironment/Webmin, T8 puertos
  (EXPOSE, 0.0.0.0, servicio real, tras recrear).

- **Con `compose down` + `up` se perdia `/etc`, `/var`, `/usr`, `/home`, `/mnt`** -> solo
  persiste lo que esta montado como volumen. Ahora: `/root /var/www /srv /opt /home /mnt`,
  `/var/log /var/lib/minivps`, `/etc/nginx/sites-{available,enabled}` y `/var/lib/<servicio>`.
  -> un proyecto que guarde datos usa `/opt`, `/srv`, `/home` o `/mnt`; nunca `/etc`, `/var`, `/usr`.
  -> `/var` y `/usr` NO se montan enteros: congelarian `dpkg`/`systemd` y la actualizacion.
  -> `docker compose down` conserva volumenes; `docker compose down -v` LOS BORRA.
  -> prueba: `echo x > /home/p && echo x > /mnt/p`, `down`+`up`, `cat /home/p /mnt/p`.
- **Montar `/home` tapa `/home/ubuntu` de la imagen base** (sus `.bashrc`/`.profile`). El
  proyecto no usa ese usuario. -> tras tocar volumenes de `/home`, verificar que `id ubuntu`
  sigue en `/etc/passwd` y que el resto del `/home` propio respondio.

- **`crowdsec` muere con `FATAL ... API error: ent: machine not found` tras recrear** -> el
  volumen `crowdsec-data` se conserva y `/etc/crowdsec/local_api_credentials.yaml` apunta a
  una maquina que ya no existe en la base; el bouncer muere despues con `access forbidden`.
  -> `crowdsec-repair.sh` (corre en cada arranque, After=crowdsec): si `cscli lapi status`
  falla, borra y re-registra la maquina con su password y reinicia crowdsec.
  -> `docker exec <c> cscli lapi status` OK y `systemctl is-active crowdsec` = active.
- **No basta con `cscli machines add` sin `--force -f <cred>`** -> sin el flag, cscli se
  niega ("credentials file already exists") y crea otra credencial. Con `--force -f` escribe
  la misma que ya usa el agente.
- **T7b comprueba esto tras recrear**: crowdsec active, LAPI responde, AppSec 7422.
