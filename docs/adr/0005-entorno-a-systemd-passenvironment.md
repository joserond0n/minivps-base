# ADR-0005 — El entorno de Docker llega a las unidades systemd con `PassEnvironment`

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Decide:** J. Aníbal Rondón (AR Multiservices int. SRL)

## Contexto

El despliegue se configura con variables de compose (`.env` → `environment:`):
`BRAND_NAME`, `CAPTCHA_PROVIDER`, `SITE_KEY`, `SECRET_KEY`, `REALIP_TRUSTED`,
`REALIP_HEADER`, `UFW_ENABLE`, `UFW_ADMIN_IP`, `UFW_SSH_PORT`, `UFW_EXTRA_PORTS`.
Quien las consume es `first-boot.sh` y `ufw-setup.sh`, lanzados por unidades systemd
(`minivps-first-boot.service`, `minivps-ufw.service`).

Medido en el laboratorio con la imagen publicada (`sha256:d871f6fc…`):

```
docker run -e REALIP_TRUSTED=203.0.113.0/24 -e BRAND_NAME=ARMultiservicesLab -e UFW_ENABLE=0

/proc/1/environ                                   -> REALIP_TRUSTED=203.0.113.0/24
systemctl show minivps-first-boot -p Environment  -> Environment=
journalctl -u minivps-first-boot                  -> [first-boot] sin proxies de confianza: nginx es el borde
                                                  -> [first-boot] UFW no solicitado (UFW_ENABLE != 1)
ls /etc/nginx/realip.d/                            -> (sin realip.conf)
```

Docker entrega el entorno al PID 1 (systemd), pero systemd **no lo propaga** a las
unidades: cada unidad arranca con un entorno limpio más lo que declare
(`Environment=`, `EnvironmentFile=`, `PassEnvironment=`). El `EnvironmentFile=-` de las
unidades tolera que el fichero no exista, así que el fallo es **silencioso**: la imagen
arranca, el healthcheck pasa y las variables no hacen nada.

## Decisión

Declarar explícitamente `PassEnvironment=` en las dos unidades, con la lista cerrada de
variables que el compose documenta:

- `minivps-first-boot.service`: `BRAND_NAME CAPTCHA_PROVIDER SITE_KEY SECRET_KEY
  REALIP_TRUSTED REALIP_HEADER UFW_ENABLE`.
- `minivps-ufw.service`: `UFW_ADMIN_IP UFW_SSH_PORT UFW_EXTRA_PORTS`.

Se descartó escribir un `/etc/minivps/first-boot.env` desde un entrypoint: obliga a
sustituir `CMD ["/sbin/init"]` por un wrapper, complica el modo "systemd como PID 1" y
añade un proceso que puede fallar antes que systemd. `PassEnvironment` es una línea por
unidad, no toca el contrato de arranque y es auditable en el propio repositorio.

## Consecuencias

- Las variables del compose pasan a tener efecto real (antes eran decorativas).
- Lista cerrada: una variable nueva del compose debe añadirse también al
  `PassEnvironment` de su unidad. Queda como regla de revisión en el PR.
- `EnvironmentFile=` sigue teniendo prioridad para uso avanzado: fichero en
  `/etc/minivps/*.env` montado desde el host; sirve para secretos que no quieres en la
  línea de comandos.

## Verificación (obligatoria en cada build)

```bash
docker run -d --name v --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw --tmpfs /run --tmpfs /run/lock \
  -e REALIP_TRUSTED=203.0.113.0/24 -e BRAND_NAME=PRUEBA ghcr.io/joserond0n/minivps-base:latest

docker exec v systemctl show minivps-first-boot -p Environment    # debe listar REALIP_TRUSTED=...
docker exec v cat /etc/nginx/realip.d/realip.conf                 # debe existir
docker exec v journalctl -u minivps-first-boot | grep 'real_ip:'  # debe decir 203.0.113.0/24
```

Si `Environment=` sale vacío o el artefacto no aparece, la propagación está rota: no se
publica la imagen.
