# AGENTS.md — Mini-VPS base

Reglas duras de este repositorio. **Cada lección medida se añade aquí antes de cerrar la
tarea.** Si se repite un error que ya está documentado, es una violación.

Formato: `- [Síntoma] → [Causa medida] → [Acción correcta] → [Cómo se verifica]`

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
- **`Permission denied (publickey)` con la clave YA registrada** → la clave privada tiene
  **passphrase** y se conecta con `BatchMode=yes`, o el par no coincide. Medido: `ssh -vv`
  muestra `Server accepts key` y aun así deniega; `ssh-keygen -y -f <privada>` responde
  `incorrect passphrase`. → clave sin passphrase para pruebas, o `ssh-agent`; verificar el par
  con `ssh-keygen -y -f privada` contra el `.pub`. → conexión real `root@<host>` devuelve el
  `whoami` esperado.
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

- **Trivy DS-0002 (HIGH, sin `USER` no-root)** es estructural: el contenedor necesita
  `privileged` + systemd como PID 1. Está declarado en `SECURITY.md` §1. No silenciar la regla:
  documentarla.
