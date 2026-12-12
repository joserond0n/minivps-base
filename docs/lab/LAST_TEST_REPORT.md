# Informe de pruebas — último ciclo

**Fecha:** 2026-12-12 · **Imagen:** `minivps-base:fix-persist` (1.67 GB, Ubuntu 24.04 + CrowdSec + nginx 1.24 + Webmin)
**Rama:** `fix/persistencia-ssh-volumenes` · **Host:** EliAgentLabServer (2 vCPU, 7,8 GiB, docker 29.10.1)

**Comando reproducible:**

```bash
cd /srv/eli-git/minivps-base
bash scripts/acceptance-lab.sh --image minivps-base:fix-persist \
     --project mvaccv5 --ports 59091 59453 59819 51100
```

---

## 1. Qué se corrigió en este ciclo

| Defecto | Medición antes | Estado |
|---|---|---|
| `authorized_keys` inexistente → `Permission denied (publickey)` siempre | `cannot open /root/.ssh/authorized_keys`; el compose no montaba `keys/` | corregido |
| Pérdida de datos al recrear | `compose down`+`up` borraba `/root/mi-data.txt`, `/var/www/html/sitio.txt` y `authorized_keys` | corregido |
| `container_name` fijo | `Conflict. The container name "/minivps-bridge" is already in use` | corregido |
| Sin suite de aceptación en el repo | no existía `scripts/acceptance-lab.sh` | añadida |

## 2. Suite de aceptación — resultado real

Dos corridas **independientes**, misma imagen, proyectos y puertos distintos:

| Prueba | mvaccv5 | mvaccv6 |
|---|---|---|
| T1 arranque + healthcheck + aprovisionamiento | PASS | PASS |
| T2 SSH por clave autorizada entra como root | PASS | PASS |
| T2 control negativo (clave no autorizada rechazada) | PASS | PASS |
| T3 recreación vuelve a healthy | PASS | PASS |
| T3 `/root` sobrevive a la recreación | PASS | PASS |
| T3 `/var/www` sobrevive a la recreación | PASS | PASS |
| T3 `/srv` sobrevive a la recreación | PASS | PASS |
| T3 `sites-available` sobrevive a la recreación | PASS | PASS |
| T4 SSH por clave sigue entrando tras recrear | PASS | PASS |
| T4 una sola clave registrada (sin duplicados) | PASS | PASS |
| T4 el sync no importó claves ajenas a `keys/` | PASS | PASS |
| T5 petición normal 200 | PASS | PASS |
| T6 segunda instancia arranca en paralelo | PASS | PASS |

```
PASS=13 FAIL=0
RESULTADO: ACEPTADO
```

Salida íntegra de la corrida `mvaccv5`:

```
[acceptance] compose de origen: /srv/eli-git/minivps-base/docker-compose.bridge.yml
[acceptance] T1 — arranque de minivps-base:fix-persist
[acceptance] PASS  T1 arranque, healthcheck y aprovisionamiento
[acceptance] T2 — acceso SSH
[acceptance] PASS  T2 SSH por clave autorizada entra como root
[acceptance] PASS  T2 control negativo: clave no autorizada rechazada
[acceptance] T3 — persistencia frente a compose down + up
[acceptance] PASS  T3 recreación vuelve a healthy
[acceptance] PASS  T3 /root sobrevive a la recreación
[acceptance] PASS  T3 /var/www sobrevive a la recreación
[acceptance] PASS  T3 /srv sobrevive a la recreación
[acceptance] PASS  T3 sites-available sobrevive a la recreación
[acceptance] T4 — authorized_keys tras recreación
[acceptance] PASS  T4 SSH por clave sigue entrando tras recrear
[acceptance] PASS  T4 una sola clave registrada (sin duplicados)
[acceptance] PASS  T4 el sync no importó claves ajenas a keys/
[acceptance] T5 — WAF (petición normal)
[acceptance] PASS  T5 petición normal 200
[acceptance] T6 — segunda instancia en paralelo (container_name)
[acceptance] PASS  T6 segunda instancia arranca en paralelo

PASS=13 FAIL=0
RESULTADO: ACEPTADO
```

## 3. Doctor: la suite rechaza cuando debe

Antes de estabilizar el arnés se ejecutó contra la imagen y **rechazó** dos veces por
defectos reales del propio arnés (no del producto):

- `PASS=6 FAIL=6`: T3 fallaba porque probaba el compose de `origin/main` (el fallback por
  `curl` bajaba el publicado). La persistencia del producto **sí** funcionaba: verificado a
  mano con `compose down`+`up` y los cuatro ficheros intactos.
- `PASS=11 FAIL=1`: T4 contaba 2 claves porque la suite dejaba la clave del control negativo
  dentro de `keys/`, y el sync la importaba (comportamiento correcto del sync).

Evidencia de que el gate no da verde por defecto: para pasar hubo que corregir el producto
**y** el arnés.

## 4. Gates de seguridad

| Gate | Comando | Resultado |
|---|---|---|
| Gitleaks | `gitleaks dir .` sobre export limpio | **0 hallazgos** (`no leaks found`) |
| Semgrep | `semgrep --config=p/bash scripts/` | **0 hallazgos** |
| Trivy (repo) | `trivy fs --scanners misconfig,secret --severity CRITICAL,HIGH` | 1 HIGH: **DS-0002** (sin `USER` no-root) |

**DS-0002 es un riesgo aceptado y documentado**, no un defecto a corregir: el contenedor
corre `privileged` con systemd como PID 1 por diseño (necesita `systemctl` real para nginx,
crowdsec, ssh y webmin). Un `USER` no-root rompería el producto. Riesgo y alcance en
`SECURITY.md` §1. No se silencia la regla: se declara.

## 5. Verificación manual complementaria

Ejecutada aparte de la suite para no depender de un único arnés:

```
mounts reales:
  volume  <proyecto>_minivps-home  -> /root
  volume  <proyecto>_minivps-srv   -> /srv
  volume  <proyecto>_minivps-www   -> /var/www
  bind    /ruta/keys               -> /etc/minivps/keys

antes de recrear:  DATA-42 / WWW-42 / SRV-42  (/root, /var/www/html, /srv/app)
compose down + up
después:           DATA-42 / WWW-42 / SRV-42  intactos; sites-available también
```

## 6. Lo que NO se pudo verificar aquí

- Emisión real de Let's Encrypt (sin dominio público ni 80/443 abiertos).
- Captcha contra Google (requiere salida a Internet).
- Build ARM64 (host sin `binfmt_misc`).
- Publicación en GHCR desde este host: el push lo hace el workflow de Actions y su resultado
  se verifica aparte con `docker pull` sin credenciales.

---

# Ciclo anterior — 2026-12-07 (imagen 1.3.x)

**Fecha:** 2026-12-07 · **Imagen:** `minivps-base:webmin13` (1.67 GB, Ubuntu 24.04 + CrowdSec + nginx 1.24 + Webmin 2.680)
**Host:** servidor de laboratorio (Docker 29.10.1, cgroup v2, 2 vCPU / 7 GB)

Ciclo dedicado a verificar los arreglos de **1.1.0** (propagación de entorno a systemd,
acceso SSH por clave y superficie nginx), el **acceso SSH por contraseña opt-in de 1.2.0**
y **Webmin publicado en el 10000 de 1.3.0**.

## 1. Construcción

| Paso | Resultado |
|---|---|
| `docker build --build-arg APPSEC_MODE=inband` | **exit 0** |
| Errores de `dpkg` | 0 |
| Tamaño de la imagen | 1.41 GB (incluye `libnginx-mod-stream` y el hub horneado) |

## 2. Arranque (bridge + puertos altos, sin tocar el firewall del host)

```
docker run -d --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --tmpfs /run --tmpfs /run/lock -p 18080:80 -p 18443:443 -p 19809:22 \
  -e REALIP_TRUSTED=203.0.113.0/24 -e BRAND_NAME=ARMultiservicesLab -e UFW_ENABLE=0

estado: running / healthy        (~40 s)
systemctl is-active ssh nginx crowdsec crowdsec-firewall-bouncer -> active active active active
```

`crowdsec-nginx-bouncer.service` **no existe** y no debe buscarse: el bouncer de nginx es
Lua y vive dentro de nginx (`/etc/nginx/conf.d/crowdsec_nginx.conf`).

## 3. Fix 1 — el entorno llega a las unidades systemd

Antes (imagen publicada anterior): `/proc/1/environ` tenía `REALIP_TRUSTED`, la unidad no,
y `realip.conf` nunca aparecía.

Ahora:

```
$ docker exec N grep PassEnvironment /etc/systemd/system/minivps-first-boot.service
PassEnvironment=BRAND_NAME CAPTCHA_PROVIDER SITE_KEY SECRET_KEY REALIP_TRUSTED REALIP_HEADER UFW_ENABLE

$ docker exec N cat /etc/nginx/realip.d/realip.conf
# Generado en el primer arranque — nunca 0.0.0.0/0: permite spoofing
set_real_ip_from 203.0.113.0/24;
real_ip_header X-Forwarded-For;
real_ip_recursive on;

$ docker exec N journalctl -u minivps-first-boot | grep 'real_ip:'
[first-boot] real_ip: 203.0.113.0/24
```

**Corregido y verificado.** `systemctl show -p Environment` sale vacío y es correcto: las
variables de `PassEnvironment` se inyectan al ejecutar, no aparecen en `Environment=`.

## 4. Fix 2 — acceso SSH por clave

| Caso | Resultado |
|---|---|
| Sin clave | `Permission denied (publickey)` |
| Con clave en `/root/.ssh/authorized_keys` | `SSH_OK` · usuario `root` · Ubuntu 24.04.5 |
| `sshd -T` | `permitrootlogin without-password` · `passwordauthentication no` |

`sshd` relee `authorized_keys` en cada intento: no hace falta reiniciar ni recrear.

## 5. Fix 3 — superficie nginx

```
$ docker exec N ls /usr/lib/nginx/modules/
ndk_http_module.so  ngx_http_lua_module.so  ngx_stream_module.so

$ docker exec N ls /etc/nginx/stream.d/
postgres.conf.example

$ docker exec N ss -lntH | grep 3541
0.0.0.0:3541                     <- listener del stream.d de prueba
$ docker exec N curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:3541/   -> 200
```

Sitios publicados con `vps-add-service` y gestionados con `vps-del-service`:

```
vps-del-service --list          -> demo  activo     demo.local  443
curl (site con proxy_pass)      -> 200
vps-del-service demo            -> inactivo (nginx -t OK, reload OK)
curl                            -> sin listener (000)
vps-del-service demo --enable   -> activo
curl                            -> 200
```

## 6. WAF: bouncer Lua y AppSec

Con un site `proxy_pass` real y la IP del cliente (`172.17.0.1`, gateway del bridge):

| Acción | Respuesta |
|---|---|
| Petición normal | **200** |
| `cscli decisions add --ip 172.17.0.1 --duration 5m` + `systemctl reload nginx` | **403** (página «Access Limited - AR Multiservices Int.») |
| `cscli decisions delete --ip 172.17.0.1` + reload | **200** |
| SQLi `1' UNION SELECT 1,2--` | **403** |
| XSS `<script>alert(1)</script>` | **403** |

**Trampa medida (dos veces):** probar el WAF contra `/nginx-health` (o contra cualquier
`location` con `return`) da **200 con el ban activo**. `return` se resuelve en la fase
*rewrite*, antes de la fase *access* donde engancha `access_by_lua_block`. Hay que probar
sobre un site que llegue a `proxy_pass`/contenido real. Un sitio que sirve con `return 200`
no queda protegido por el bouncer.

**Trampa 2:** `cscli decisions add|delete` se quedó colgado **3 minutos** al banear
`127.0.0.1` con `crowdsec-firewall-bouncer` activo: nftables corta el loopback y con él el
LAPI. En pruebas locales: detener el firewall bouncer, envolver `cscli` en `timeout 25` y
volver a arrancarlo al final.

## 7. Acceso SSH por contraseña (opt-in, 1.2.0)

```
docker run … -e SSH_ALLOW_PASSWORD=1 -e SSH_ROOT_PASSWORD='<clave larga>' …

[first-boot] SSH: acceso por CONTRASEÑA habilitado para root (SSH_ALLOW_PASSWORD=1)
[first-boot] SSH: contraseña de root aplicada
[first-boot] SSH: sshd recargado

$ sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication)'
permitrootlogin yes
passwordauthentication yes
```

| Caso | Resultado |
|---|---|
| `ssh` con la contraseña correcta | **LOGIN_PASSWORD_OK** · usuario `root` |
| `ssh` con contraseña incorrecta | `Permission denied (publickey,password,keyboard-interactive)` |
| Contenedor **sin** `SSH_ALLOW_PASSWORD` | `permitrootlogin without-password`, `passwordauthentication no`; el login por contraseña sigue rechazado |

El valor por defecto no cambia: sin la variable, la imagen solo acepta clave pública.

## 8. Webmin en 10000 (1.3.0)

| Prueba | Resultado |
|---|---|
| `systemctl is-active webmin` | `active` (y `enabled`) |
| `ss -lntH \| grep 10000` | `0.0.0.0:10000` |
| `miniserv.conf` | `port=10000` · `ssl=1` · `listen=10000` |
| Paquete | `webmin 2.680` |
| `GET https://<host>:<puerto>/` | **200** · `<title>Login to Webmin</title>` |
| `POST /session_login.cgi` con cookie previa, `root` + contraseña | **302** + `Set-Cookie` (sesión) |
| `GET /` con la sesión | **200** · `<title>Webmin</title>` (dashboard, 82 KB) |
| Contraseña incorrecta | **200** con «Login failed»; `GET /` sigue en la página de login |
| Publicación | `31000:10000` en el lab (el 10000 del host estaba ocupado); el compose usa `10000:10000` |

Dos trampas medidas en la propia prueba:

1. **El POST de login exige la cookie de la primera visita.** Sin ella, `session_login.cgi`
   devuelve **500** con «Cache issue or no cookies support» — parece un fallo de Webmin o de
   credenciales y no lo es. Hay que hacer `GET /` con `-c jar` antes del POST.
2. **La contraseña de `root` está bloqueada de fábrica.** Webmin autentica por PAM, así que
   sin `SSH_ROOT_PASSWORD` o `passwd root` el login no puede funcionar aunque el panel
   responda 200.

Nota de build: el repositorio de Webmin está firmado con una clave DSA-1024 que `apt`/`gpgv`
modernos rechazan («untrusted public key algorithm: dsa1024»). El build usa `[trusted=yes]`
sobre HTTPS (vía documentada por el vendor) y Webmin se instala en la misma capa donde
`systemctl` es un stub, porque su `postinst` lo invoca.

## 9. Lo que NO se pudo verificar aquí

- Emisión real de Let's Encrypt (sin dominio público).
- Captcha contra Google/hCaptcha (requiere salida a Internet).
- Build ARM64 (host sin `binfmt_misc`).
- `network_mode: host`: deliberadamente no se probó en un host compartido, porque
  `minivps-ufw.service` escribe el cortafuegos del host.

---

# Ciclo anterior — 2026-12-01 (imagen 1.0.0)

**Imagen:** `minivps-base:selftest` (918 MB, Ubuntu 24.04 + CrowdSec 1.8.2)

## 1. Construcción (todo horneado, sin dependencias en el despliegue)

| Paso | Resultado |
|---|---|
| `docker build` | **EXIT=0** |
| Errores de `dpkg` | **0** |
| Fallos al instalar el hub | **0** |
| Tamaño final | 918 MB |

## 2. Hub horneado — disponible sin red

Arranque con `--network none`:

```
colecciones:   19
escenarios:    94
appsec-rules:  221
```

## 3. Primer arranque offline

```
[first-boot] marca aplicada: captcha.html
nginx: configuration file /etc/nginx/nginx.conf test is successful
[first-boot] OK — bouncer registrado, nginx recargado
Finished minivps-first-boot.service
```

Marcador `/var/lib/minivps/.provisioned` creado. **Cero** llamadas a `api.crowdsec.net`
(`journalctl -u crowdsec | grep -c api.crowdsec.net` → `0`).

## 3b. Estado final del contenedor limpio (imagen publicada)

```
habilitados: crowdsec · crowdsec-firewall-bouncer · nginx · minivps-first-boot
activos:     active · active · active · active
motor AppSec: 127.0.0.1:7422 escuchando
FATAL en el arranque: 0
peticiones a api.crowdsec.net: 0
```

## 3c. CI del repositorio (run 46576931801)

| Job | Resultado |
|---|---|
| Gate (gitleaks + preflight) | success |
| Construir y publicar (GHCR) | success |
| Prueba de humo (pull + arranque sin red + servicios + AppSec + hub) | success |

## 4. Bloqueo por decisión

| Acción | Respuesta |
|---|---|
| Petición normal | 200 |
| `cscli decisions add --ip 127.0.0.1 --type ban` | 403 (con página de marca) |
| `cscli decisions delete --ip 127.0.0.1` | 200 |
| Con firewall bouncer activo + ban | `000` (paquete descartado) |

## 5. Motor AppSec (CRS in-band)

| Payload | Respuesta |
|---|---|
| Normal | 200 |
| SQLi `UNION SELECT` | **403** |
| XSS `<script>alert(1)</script>` | **403** |
| Métricas | `Processed 6 · Blocked 2` |

Con CRS **out-of-band** (config por defecto): alertas `sql_injection 40 / xss 40 / lfi 40`
generadas, pero **sin bloqueo** — motivo por el que se usa `crs-inband`.

## 6. IP real del cliente

| Caso | `$remote_addr` | `via` |
|---|---|---|
| Borde directo, sin cabecera | IP del cliente | — |
| Proxy de confianza + `XFF: 203.0.113.77` | **203.0.113.77** | IP del proxy |
| Origen no confiable + `XFF: 198.51.100.9` | **IP del origen** (cabecera ignorada) | IP del origen |
| Dos saltos `203.0.113.77, 198.51.100.5` | **198.51.100.5** (primera no confiable) | IP del proxy |

## 7. Lo que NO se pudo verificar aquí

- Emisión real de Let's Encrypt (sin dominio público ni 80/443 abiertos).
- Captcha contra Google (requiere salida a Internet).
- Build ARM64 (host sin `binfmt_misc`).
