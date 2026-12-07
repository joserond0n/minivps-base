# Arquitectura del laboratorio

## Infraestructura

| Elemento | Valor real medido |
|---|---|
| Host de laboratorio | `ssh lab` → `root@armultiservices.sytes.net:9808` |
| Sistema | Ubuntu 24.04.5 LTS |
| Docker | 29.10.1 + compose v2 |
| CPU / RAM | 2 vCPU · 7,7 GiB |
| Alcance de red | NAT del hipervisor (`10.0.1.0/24`, gateway `10.0.1.1`) |

## Contenedores de prueba

| Nombre | Imagen | Puertos | Para qué |
|---|---|---|---|
| `minivps-cs3` | `minivps:cs3` | 8080→80 · 8443→443 | pruebas iterativas de CrowdSec/AppSec |
| `minivps-fresh` | `minivps:waf` | 9080→80 · 9443→443 | aprovisionamiento desde cero |
| `mw-test` | `minivps-base:selftest` | `--network none` | prueba de independencia (sin red) |

Todos: `--privileged --cgroupns=host -v /sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock`.

## Dos planificadores, un dueño por trabajo (ADR-0012)

| Planificador | Dueño de qué | Qué aporta |
|---|---|---|
| systemd timers | guardias, backup, autodiagnóstico, `cert-renew` | `Persistent=true` (recupera lo vencido), `OnFailure`, journal |
| cron (`cron-run`) | certificados, trabajos del operador, `@reboot` catch-up | sintaxis `crontab` que el operador ya conoce, editable en caliente |

Sin solape: `cert.sh renew` toma `flock` sobre `/run/minivps-cert-renew.lock`, así que
timer, cron y ejecución manual se excluyen entre sí; el segundo en llegar se omite y lo
registra. El crontab vive en el volumen `/etc/minivps/cron/minivps.crontab` y
`minivps-cron-sync.service` lo reinstala en `/var/spool/cron/crontabs/root` en cada
arranque (`/var/spool/cron` no es volumen).

## Por qué `privileged`

systemd como PID 1 necesita `privileged: true` + `cgroup: host` + `/sys/fs/cgroup` de
escritura + `tmpfs /run` + `STOPSIGNAL SIGRTMIN+3`. Medido: con solo `--cap-add SYS_ADMIN`
systemd sale con **255** y entra en bucle de reinicio, sin logs útiles.

## Cómo se prueba aquí

```bash
# imagen
cd /srv/eli-git/minivps-repo && docker build -t minivps-base:selftest .

# arranque aislado (sin red: demuestra que no dependemos de nada externo)
docker run -d --name mw-test --network none --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock \
  minivps-base:selftest
docker exec mw-test ip link set lo up      # --network none deja lo caída

# servicio interno de prueba
docker exec -d mw-test sh -c "cd /tmp && python3 -m http.server 9800 --bind 127.0.0.1"
docker exec mw-test vps-add-service demo --upstream 127.0.0.1:9800 --domain test.local

# verificación
docker exec mw-test curl -sk --resolve test.local:443:127.0.0.1 -o /dev/null \
  -w '%{http_code}\n' "https://test.local/?id=1%20UNION%20SELECT%20user%20FROM%20users"
```

### Suite de aceptación (obligatoria antes de publicar)

```bash
cd /srv/eli-git/<repo> && bash scripts/acceptance-lab.sh --image <imagen> [--keep]
```

Cubre lo que el build no demuestra y que ya falló una vez:

| Fase | Qué mide | Criterio |
|---|---|---|
| T1 | arranque limpio, hub offline | healthy, `.provisioned`, 5 servicios active, 0 llamadas a `api.crowdsec.net` |
| T2 | acceso con **cliente ssh real** | login publickey OK + control negativo (`Permission denied` con clave no registrada) |
| T3 | persistencia real (`down` + `up`, sin `-v`) | 16 marcas sobreviven, sitio y cert intactos, clave del bouncer igual, SSH sigue |
| T4 | funciones | ban → 403 y suelta → no 403 sobre `location /`; Webmin `GET → POST → GET` |
| T5 | idempotencia | 2 reinicios: sin claves duplicadas, `nginx -t` OK, marca respetada |
| T6 | clave nueva sin recrear | se registra desde `keys/authorized_keys` y entra |
| T7 | logs | rotación real, `rotate 90`, `MaxRetentionSec=90d`, guardia purga y no deja crecer |
| T8 | usuarios futuros | usuario no root escribe en `/home` y `/srv`, se recrea el contenedor, datos y uid intactos, auditoría detecta escrituras fuera |
| T9 | presupuesto de datos | con 1 MB de presupuesto sale 1; con 8 GB sale 0; queda registro |
| T10 | autocuración | `Restart=always` efectivo, nginx vuelve solo tras SIGKILL, health-guard levanta un servicio parado |
| T11 | autodiagnóstico | `selftest` en 0; con un certificado de 1 día sale 1 y lo nombra |
| T12 | certificados | `certbot`/`cert.sh` presentes, `list` sin red, fallo claro sin `ACME_EMAIL`, `/etc/letsencrypt` persiste |
| T13 | cron gestionado | `cron` activo con `Restart=always`, spool reaplicado tras recrear, lint rechaza duplicado y `--force-renewal`, `flock` omite el solape, fallo alerta, catch-up recupera lo vencido, vuelve tras `SIGKILL` |

Trampa medida: **no valides el WAF contra `/nginx-health`**. Ese `location` usa `return
200` (fase *rewrite*) y esquiva el bouncer por diseño: con el ban activo sigue dando 200.
Se prueba contra `location /` (proxy, fase *access*).

## Limitaciones del laboratorio

- Sin dominio público ni 80/443 alcanzables desde Internet: **la emisión real de Let's
  Encrypt no se puede probar aquí**; sí la ruta completa con certificado autofirmado.
- ARM64 no disponible (sin `binfmt_misc` en el host): la imagen se construye solo para la
  arquitectura del host.
- `--network none` no permite probar captcha (necesita validar con Google).
