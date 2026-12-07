# Informe de pruebas — ciclo 1.8.0 (cron gestionado)

**Fecha:** 2026-12-07T19:37:12Z · **Imagen:** `minivps-base:cron2` · **Host:** EliAgentLabServer
**Comando reproducible:**

```
bash scripts/acceptance-lab.sh --image minivps-base:cron2 --project cronacc4 \
     --ports 59094 59464 59524 51114
```

Ciclo que responde a «quiero crontab dentro del contenedor, que no muera al reiniciar y que los
trabajos no fallen». Resultado: se instala cron, pero **no crudo** (ADR-0012). Cron y systemd
conviven con **un dueño por trabajo** y exclusión mutua demostrada donde ambos tocan certificados.

## Lo que el crontab heredado traía y por qué no se instala

| # | Defecto medido | Consecuencia |
|---|---|---|
| C1 | el mismo bloque repetido **3 veces** (marcas 09:27 y 09:44) | cada trabajo corría 3× en el mismo minuto |
| C2 | `@reboot vncserver -localhost no :1@reboot vncserver -localhost no :1` | dos `@reboot` concatenados: comando inválido, no arranca nada |
| C3 | `certbot renew --force-renewal` cada 30 días | Let's Encrypt: 5 certificados duplicados/semana × 3 copias = bloqueo |
| C4 | `acme.sh --cron --force --ecc` en paralelo a certbot | dos clientes ACME sobre el mismo reto del puerto 80 |
| C5 | `0 4 */30 * *` | `*/30` en día-del-mes = días **1 y 31**, no «cada 30 días» |
| C6 | `~/.acme.sh/acme.sh` | el shell de cron no expande `~`; y acme.sh no está en la imagen |
| C7 | VNC con `-localhost no` y sin contraseña | escritorio remoto abierto en el borde del WAF |

El lint los rechaza **todos** (verificado en T13, no en prosa).

## Cómo queda

| Pieza | Qué resuelve | Medido en |
|---|---|---|
| `cron.service` + `Restart=always` | crond muerto vuelve en 3 s en vez de dejar de programar en silencio | T13 (`SIGKILL` → activo) |
| crontab en volumen + `cron-sync` en cada arranque | el spool no es volumen: sin esto desaparecía al recrear | T3 + T13 (spool == fuente) |
| `cron-lint` | rechaza duplicados, `--force-renewal`, `~`, rutas relativas y trabajos sin envoltorio; **no instala** lo que falla | T13 (hash del spool intacto) |
| `cron-run` | `flock` (sin solapes), `timeout`, reintentos, log y alerta | T13 (segunda copia OMITIDA; fallo → `failures.log`) |
| `@reboot cron-catchup` | recupera lo vencido con el contenedor parado (el `Persistent=true` que cron no tiene) | T13 (vencido → ejecuta; al día → no) |
| `flock` dentro de `cert.sh renew` | timer, cron y ejecución manual se excluyen: coincidir no gasta cuota | T12 + T13 |

## Prueba fuera de la suite: crond dispara solo

La suite ejecuta los trabajos a mano; eso no demuestra que `crond` los dispare. Prueba aparte, en
un contenedor vivo (`mvcronsmoke`, `minivps-base:cron1`), con un trabajo `* * * * *`:

```
2026-12-07T19:34:01Z INICIO smoke (intento 1): /bin/date
2026-12-07T19:34:01Z OK smoke (0s, intento 1)
```

```
Dec 07 19:34:01 <host> cron[278]: (root) RELOAD (crontabs/root)
Dec 07 19:34:01 <host> CRON[1195]: (root) CMD (/usr/local/bin/cron-run smoke --timeout 30 -- /bin/date)
```

`crond` releyó el spool sin reiniciarse y ejecutó el trabajo en el segundo 01 del minuto.
Fichero de estado: `ok` en `/var/lib/minivps/cron/state/smoke.result`.

## Salida literal del bloque nuevo (23 comprobaciones)

```
== T13 · cron gestionado (persistente, sin duplicados y sin solapes) ==
  PASS  cron habilitado en el arranque
  PASS  cron activo
  PASS  cron con Restart=always (no muere en silencio)
  PASS  crontab presente en el spool tras la recreación de T3
  PASS  spool idéntico a la fuente del volumen (salvo CRON_TZ resuelto)
  PASS  el lint acepta el crontab instalado
  PASS  @reboot catch-up instalado
  PASS  crontab -l lista los trabajos
  PASS  el lint rechaza duplicado + --force-renewal (rc=1)
  PASS  explica el duplicado
  PASS  explica el --force-renewal
  PASS  avisa del */30 en día del mes
  PASS  crontab inválido rechazado: el anterior se conserva
  PASS  el rechazo queda en failures.log (no en silencio)
  PASS  crontab bueno restaurado y reinstalado
  PASS  la segunda copia sale 0 (omitir no es fallar)
  PASS  el solape se registra como OMITIDO
  PASS  un trabajo fallido sale 1 (no en silencio)
  PASS  el fallo llega a failures.log
  PASS  el fallo queda en cron.log
  PASS  catch-up detecta la renovación vencida
  PASS  catch-up no repite lo que está al día
  PASS  cron vuelve solo tras SIGKILL (Restart=always)

== RESUMEN ==
PASS=136 FAIL=0 SKIP=0
imagen=minivps-base:cron2 puertos=59094/59464/59524/51114
fecha=2026-12-07T19:37:12Z host=EliAgentLabServer
RESULTADO: ACEPTADO
```

## Historial de este informe

- ciclo 1.8.0 (este): 136 PASS · cron gestionado.
- ciclo 1.7.0: 109 PASS · estabilidad y automatización sin cron (ADR-0011, punto 1 reemplazado
  por ADR-0012).

---

# Informe de pruebas — ciclo 1.7.0 (histórico) (estabilidad y automatización)

**Fecha:** 2026-12-07 · **Imagen:** `minivps-base:acc7` · **Host:** EliAgentLabServer
**Comando reproducible:**

```bash
bash scripts/acceptance-lab.sh --image minivps-base:acc7 --project mvacc2 \
     --ports 59081 59444 59511 51101 --keep
```

Ciclo que cierra la pregunta «¿y si un servicio se cae a las 3 de la mañana?». **No se instaló
cron**: un solo planificador (systemd timers). ADR-0011.

## Hallazgos de este ciclo (medidos)

| # | Fallo | Evidencia |
|---|---|---|
| E1 | **nginx con `Restart=no`** y `Type=forking`: si muere, se queda muerto. El `restart: unless-stopped` de Docker no actúa porque el PID 1 sigue vivo | `systemctl show -p Restart nginx` → `no` |
| E2 | **Webmin igual**: `Restart=no` | `systemctl show -p Restart webmin` |
| E3 | **`cert.sh` no existía** y no había cliente ACME, aunque README y `vps-add-service` lo anuncian: los autofirmados caducaban a 365 días sin aviso | `command -v cert.sh` → nada; `command -v certbot` → nada |
| E4 | Los drop-ins de `/etc/systemd/system` viven fuera de volumen: un `systemctl edit` se pierde al recrear | `/etc` no está en los montajes |
| E5 | Timers inútiles activos: `fstrim`, `e2scrub_all`, `motd-news`, `apt-daily*` | `list-unit-files --state=enabled` |
| E6 | Sin historial de fallos: el journal rota y a las 3:00 nadie lo mira | ausencia de `OnFailure=` |

## Salida literal de los bloques nuevos

```
== T10 · autocuración (servicio caído vuelve solo) ==
  PASS  nginx: Restart=always (drop-in aplicado)
  PASS  webmin: Restart=always
  PASS  health-guard.timer habilitado
  PASS  nginx vuelve solo tras matar el master (sin tocar nada)
  PASS  sirve 200 tras la recuperación
  PASS  parada explícita respetada
  PASS  health-guard levanta un servicio parado
  PASS  health-guard deja constancia de la recuperación

== T11 · autodiagnóstico (certs, reloj, disco, journal) ==
  PASS  selftest.timer habilitado
  PASS  cert-renew.timer habilitado
  PASS  selftest sale 0 con el sistema sano
  PASS  detecta un certificado a 1 día (sale 1)
  PASS  señala el certificado concreto
  PASS  vuelve a 0 al retirar el certificado
  PASS  deja historial en /var/lib/minivps/selftest.log

== T12 · certificados: cert.sh y renovación ==
  PASS  certbot instalado (imagen congelada)
  PASS  cert.sh existe (antes solo se anunciaba)
  PASS  cert.sh list funciona sin red
  PASS  sin ACME_EMAIL falla con mensaje claro (no a medias)
  PASS  /etc/letsencrypt es persistente

== RESUMEN ==
PASS=109 FAIL=0 SKIP=0
imagen=minivps-base:acc7 puertos=59081/59444/59511/51101
fecha=2026-12-07T17:48:32Z host=EliAgentLabServer
RESULTADO: ACEPTADO
```

`bash scripts/preflight_publish.sh` → **exit 0**.

## Cómo falló el test antes de dar verde (y qué se corrigió)

- El primer intento buscaba el texto `caduca.local` cuando el fichero se llama `caduca.crt`:
  falso negativo del test, no del producto.
- `selftest` contaba como fallo el ruido normal de arranque de un contenedor (multipathd,
  SMBus del hipervisor, disquete inexistente, desmontaje de volúmenes al parar). Ahora hay una
  lista explícita de ruido y el código de salida es 1 (no el número de hallazgos).
- El drop-in de prueba se llamaba `minivps-selftest.conf` y se instalaba en `minivps-selftest.d`
  (sin `.service`): ahora se asume `.service` cuando el nombre no trae tipo.

## Lo que este ciclo no prueba

- **Emisión real de Let's Encrypt**: exige dominio apuntando y 80 alcanzable desde Internet
  (la VM está tras NAT, solo 9808 reenviado). Se validó `cert.sh list`, el fallo claro sin
  `ACME_EMAIL` y la persistencia de `/etc/letsencrypt`; el flujo `issue --staging` necesita red
  pública.
- Renovación a los 60 días reales (no se puede acelerar sin tocar el reloj).
- Cuota dura por usuario (loop ext4): sigue siendo presupuesto + alerta.

---

# Informe de pruebas — ciclo 1.6.0 (logs + raíces persistentes)

**Fecha:** 2026-12-07 · **Imagen:** `minivps-base:acc5` · **Host:** EliAgentLabServer
**Comando reproducible:** `bash scripts/acceptance-lab.sh --image minivps-base:acc5`

Ciclo que cierra dos preguntas de operación: «¿los logs pueden llenar el disco?» y «¿lo que
despliegue cualquier usuario, incluso uno que no existe todavía, sobrevive a reiniciar?».

## Hallazgos de este ciclo (medidos antes del cambio)

| # | Fallo | Evidencia |
|---|---|---|
| F6 | **Ningún log se rotaba**: 5 políticas en `/etc/logrotate.d/` y `logrotate` **no instalado** | `command -v logrotate` → ausente; `dpkg -l logrotate` → no instalado |
| F7 | La política de nginx decía `rotate 14` y nunca se ejecutaba | `cat /etc/logrotate.d/nginx` |
| F8 | `journald` sin una sola directiva: tope oculto y **sin retención temporal** | `/etc/systemd/journald.conf` vacío de directivas |
| F9 | `/var/log/journal` fuera de volumen: el journal moría al recrear | `docker inspect` vs. compose |
| F10 | El compose bridge no limitaba los logs de Docker (`logging:` ausente) | `grep logging docker-compose.bridge.yml` |
| F11 | Solo rutas enumeradas: un usuario o proyecto nuevo caía fuera | ADR-0008 vs. pregunta del operador |
| F12 | El snippet por proyecto y el glob global cubrían **el mismo fichero** → `logrotate` fallaba por «duplicate log entry» | lo destapó T7 (2 FAIL) antes de publicar |

## Salida literal de la suite (bloques nuevos)

```
== T7 · logs (rotación, retención y presupuesto) ==
  PASS  logrotate instalado en el contenedor
  PASS  logrotate.timer active
  PASS  minivps-log-guard.timer active
  PASS  política de rotación válida (dry-run)
  PASS  rotación: genera app.log-<fecha>
  PASS  rotación: trunca el original (0 B)
  PASS  rotados del proyecto: 1 (<= 90)
  PASS  journald: MaxRetentionSec=90d
  PASS  journald: tope de espacio declarado
  PASS  logrotate: rotate 90 en la política global
  PASS  guardia sale 0 bajo presupuesto
  PASS  guardia borró el rotado de 100 días (retención efectiva)
  PASS  guardia deja registro de auditoría

== T8 · usuarios futuros: datos persistentes y cuentas recreadas ==
  PASS  usuario no root escribió en /home y /srv
  PASS  contenedor recreado (T8)
  PASS  el fichero del usuario sobrevive
  PASS  el dato del proyecto en /srv sobrevive
  PASS  la cuenta se recreó desde /etc/minivps/users.conf
  PASS  el uid se conserva (1500): sin huérfanos
  PASS  el fichero mantiene su dueño
  PASS  auditoría detecta la escritura fuera de las raíces
  PASS  auditoría no marca las rutas persistentes
  PASS  auditoría sale 1 con rutas sin persistir

== T9 · presupuesto de datos ==
  PASS  minivps-storage-guard.timer active
  PASS  presupuesto excedido => sale 1 (queda visible en systemctl)
  PASS  bajo presupuesto => sale 0
  PASS  guardia de datos deja registro de auditoría

== RESUMEN ==
PASS=84 FAIL=0 SKIP=0
imagen=minivps-base:acc5 puertos=58081/58444/59811/51001
fecha=2026-12-07T15:40:34Z host=EliAgentLabServer
RESULTADO: ACEPTADO
```

T0–T6 (sintaxis, arranque offline, SSH real con control negativo, persistencia de las 21 rutas,
WAF, Webmin, reinicios y clave nueva) siguen en verde en la misma corrida: **84 checks, 0 fallos**.

## Cómo falló el test antes de fallar el producto

Tres corridas dieron rojo por culpa del propio test y quedó documentado para no repetirlo:
`command -v` es un builtin y `docker exec` no lo ejecuta; el healthcheck puede estar verde antes
de que `first-boot` cree el usuario (carrera de 2 s); y `wait_for` recibe primero una descripción,
así que pasarle el número en su lugar anula el bucle. Las tres se corrigieron en el test.

## Lo que este ciclo no prueba

- Internet en 80/443 y emisión real de Let's Encrypt (VM tras NAT, solo 9808 reenviado).
- Restauración de un respaldo real (`pg_dump` + restore) contra un motor vivo.
- Cuota **dura** por usuario (loop ext4): hoy hay presupuesto + alerta, no bloqueo del kernel.

---

# Informe de pruebas — ciclo 1.4.0/1.5.0 (persistencia y claves)

**Fecha:** 2026-12-07 · **Imagen:** `minivps-base:acc2` (1 665 540 033 B · `2e3eab7f5a05`)
· **Host:** EliAgentLabServer (Docker 29.10.1, 2 vCPU / 7,8 GB)
**Comando reproducible:**

```bash
bash scripts/acceptance-lab.sh --image minivps-base:acc2
# exit 0 = todas las pruebas pasan; exit 1 = NO publicar
```

Este informe no dice «funciona»: pega la salida de la suite. Una afirmación sin `PASS=` y
`RESULTADO:` detrás es una narración, no evidencia.

## 1. Qué se corrigió y cómo se detectó

| # | Fallo medido antes del cambio | Cómo se detectó |
|---|---|---|
| F1 | El README pedía dejar la clave en `keys/authorized_keys` «lo monta el compose», pero **ningún compose montaba `keys/`**: el paso no hacía nada y el login devolvía `Permission denied (publickey)` | `grep keys docker-compose*.yml` → sin resultados; login real al contenedor en el puerto 49810 → `Permission denied` |
| F2 | Recrear el contenedor borraba sitios, `/root/.ssh`, Webmin, backups y marcas: solo había **2 volúmenes** | `docker inspect` del contenedor vivo (14 montajes de un override externo) frente a 2 en el compose versionado |
| F3 | `preflight_publish.sh` no comprobaba volúmenes ni acceso, así que F1/F2 no rompían el gate | lectura del gate: 0 menciones a `volume`/`keys` |
| F4 | `install-minivps.sh` hace `docker rm -f` en cada ejecución y se anuncia como idempotente: con 2 volúmenes, reejecutarlo destruía la configuración | lectura del script + semántica de compose |
| F5 | `minivps-first-boot.service` llevaba `ConditionPathExists=!/var/lib/minivps/.provisioned`: tras el primer arranque **nunca volvía a ejecutarse**, así que una clave añadida después no se registraba | lo destapó la prueba T6 de esta misma suite (2 FAIL en la primera corrida) |

## 2. Construcción

| Paso | Resultado |
|---|---|
| `docker build --build-arg APPSEC_MODE=inband -t minivps-base:acc2 .` | **EXIT=0** |
| Errores de `dpkg` / instalación del hub | 0 |
| Tamaño | 1 665 540 033 B |

## 3. Suite de aceptación — salida literal

```
[acceptance] imagen: minivps-base:acc2
[acceptance] puertos: http=58081 https=58444 ssh=59811 webmin=51001

== T0 · estático ==
  PASS  sintaxis acceptance-lab.sh
  PASS  sintaxis db-backup.sh
  PASS  sintaxis first-boot.sh
  PASS  sintaxis install-minivps.sh
  PASS  sintaxis preflight_publish.sh
  PASS  sintaxis ufw-setup.sh
  PASS  sintaxis vps-add-service
  PASS  sintaxis vps-del-service
  PASS  sintaxis vps-admin-access
  PASS  docker compose config válido

== T1 · arranque limpio + primer arranque offline ==
  PASS  docker compose up
  PASS  healthcheck healthy
  PASS  primer arranque completado (.provisioned)
  PASS  servicio nginx active
  PASS  servicio crowdsec active
  PASS  servicio crowdsec-firewall-bouncer active
  PASS  servicio ssh active
  PASS  servicio webmin active
  PASS  hub en la imagen: 19 colecciones (sin red)
  PASS  0 llamadas a api.crowdsec.net (offline)

== T2 · acceso SSH (clave pública, cliente real) ==
  PASS  login publickey root con la clave de keys/authorized_keys
  PASS  el shell remoto responde (hostname=5b982e17337d)
  PASS  control negativo: clave no registrada => Permission denied

== T3 · persistencia frente a recreación del contenedor ==
  PASS  sitio publicado con vps-add-service
  PASS  sitio HTTPS operativo antes de recrear (301)
[acceptance] recreando contenedor (docker compose down + up, SIN -v)
  PASS  contenedor recreado y healthy
  PASS  las 14 rutas de estado sobreviven a la recreación
  PASS  .provisioned sobrevive (no re-aprovisiona a ciegas)
  PASS  sitio acc.conf sobrevive
  PASS  certificado TLS sobrevive
  PASS  sitio sigue respondiendo tras recrear (301)
  PASS  clave del bouncer intacta (los bans siguen aplicando)
  PASS  authorized_keys intacto tras recrear
  PASS  SSH sigue funcionando tras recrear
  PASS  bouncer de nginx sigue registrado

== T4 · funciones (WAF CrowdSec + login Webmin) ==
  PASS  baseline sin ban (301, no bloqueado)
  PASS  decisión de ban creada
  PASS  IP baneada => 403 (bouncer aplica)
  PASS  sin decisión => 301 (secuencia ban→403→suelta completa)
  PASS  vps-admin-access aplica contraseña
  PASS  login Webmin aceptado (302)
  PASS  sesión Webmin válida (índice 200)

== T5 · idempotencia (reinicio ×2 y re-aprovisionamiento) ==
  PASS  dos reinicios completados
  PASS  authorized_keys sin duplicados (1 líneas)
  PASS  marca de aprovisionamiento estable
  PASS  nginx -t válido tras reinicios
  PASS  SSH operativo tras reinicios
  PASS  sitio sigue respondiendo tras reinicios (301)
  PASS  first-boot respeta la marca (no re-aprovisiona)

== T6 · registrar una clave nueva sin recrear el contenedor ==
  PASS  reinicio tras añadir clave => healthy
  PASS  la clave nueva entra SIN recrear el contenedor
  PASS  authorized_keys tiene las dos claves (2)
  PASS  la clave original sigue valiendo

== RESUMEN ==
PASS=53 FAIL=0 SKIP=0
imagen=minivps-base:acc2 puertos=58081/58444/59811/51001
fecha=2026-12-07T14:50:33Z host=EliAgentLabServer
RESULTADO: ACEPTADO
```

## 4. El test también sabe fallar

Corrida previa sobre la imagen **anterior** al arreglo (`minivps-base:acc1`, con F2 y F5
presentes):

```
PASS=41 FAIL=6 SKIP=1
RESULTADO: RECHAZADO (6 fallo(s)) — NO publicar
```

Detectó el estado perdido, la marca y el registro de claves. Tres de esos 6 fallos eran del
propio test (hostname del contenedor, `acc.conf` en vez de `acc.local.conf`, y una carrera de
1 s al abrir el listener 443 con el primer sitio); se corrigieron porque el fallo era del
test, no del producto, y quedaron documentados.

## 5. Lo que esta suite no prueba (no se puede, aquí)

- **Internet en 80/443**: la VM está tras NAT y el host solo reenvía `9808`; todo se mide en
  puertos altos publicados. El acceso público exige `portproxy` en el hipervisor (N3).
- **Emisión real de Let's Encrypt**: necesita dominio apuntando y 80 alcanzable. Se prueba la
  ruta completa con certificado autofirmado.
- **Captcha**: exige claves de proveedor y salida a Internet.
- **Restauración de respaldo**: `db-backup.sh` se instala, pero este ciclo no ejecuta un
  `pg_dump` + restore real (requiere un motor de BD vivo). Pendiente.

## 6. Veredicto

`PASS=53 FAIL=0 SKIP=0` sobre `minivps-base:acc2`, con `RESULTADO: ACEPTADO`. Los dos fallos
que impedían decir «publicado» (acceso y persistencia) quedan cerrados y **vigilados por el
gate**: si alguien vuelve a quitar un volumen, el montaje de `keys/` o la condición de la
unidad, `preflight_publish.sh` falla y no hay PR.

---

# Histórico: ciclo 1.3.0 (Webmin)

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
