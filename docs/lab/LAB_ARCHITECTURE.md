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

## Limitaciones del laboratorio

- Sin dominio público ni 80/443 alcanzables desde Internet: **la emisión real de Let's
  Encrypt no se puede probar aquí**; sí la ruta completa con certificado autofirmado.
- ARM64 no disponible (sin `binfmt_misc` en el host): la imagen se construye solo para la
  arquitectura del host.
- `--network none` no permite probar captcha (necesita validar con Google).
