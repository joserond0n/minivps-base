# ADR-0006 — Acceso SSH por contraseña: opt-in, nunca por defecto

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Decide:** J. Aníbal Rondón (AR Multiservices int. SRL)

## Contexto

La imagen se entrega con `PermitRootLogin prohibit-password`, `PasswordAuthentication no`,
`root` con contraseña bloqueada (`*`) y `authorized_keys` vacío. Es el estado más seguro,
pero obliga a registrar una clave **antes** de poder administrar el servidor. En el uso
real apareció el error `Permission denied (publickey)` sin más pista, y el operador pidió
poder entrar con contraseña de `root` desde cualquier lugar.

## Decisión

Habilitar contraseña **solo por petición explícita**, con dos variables de entorno:

| Variable | Efecto |
|---|---|
| `SSH_ALLOW_PASSWORD=1` | escribe `PermitRootLogin yes`, `PasswordAuthentication yes`, `KbdInteractiveAuthentication yes` en `/etc/ssh/sshd_config.d/10-minivps.conf` |
| `SSH_ROOT_PASSWORD=<valor>` | aplica la contraseña de `root` con `chpasswd` por stdin |

Ambas se propagan con `PassEnvironment` (ADR-0005), se aplican en `first-boot.sh`, se
validan con `sshd -t` y se revierten si sshd rechaza la configuración. El valor de la
contraseña nunca se escribe en la imagen, ni en el journal, ni en `ps`.

El valor por defecto sigue siendo `SSH_ALLOW_PASSWORD=0`: una imagen pública no debe
nacer con login por contraseña de root habilitado.

## Consecuencias

- Quien despliegue con `SSH_ALLOW_PASSWORD=1` debe asumir el riesgo: `root` por contraseña
  en un puerto expuesto es el objetivo natural de la fuerza bruta. CrowdSec (colección
  sshd) y el firewall bouncer mitigan, no eliminan.
- Las variables de compose son visibles con `docker inspect`. Alternativa sin dejarla en
  el entorno: `docker exec -it minivps passwd root`.
- `first-boot` corre una sola vez (marca `/var/lib/minivps/.provisioned`). Para cambiarlo
  después: borrar la marca y reiniciar la unidad, o editar el fichero y
  `systemctl restart ssh`.
- La contraseña debe ser larga y única (`openssl rand -base64 24`). No se acepta la
  contraseña vacía: `chpasswd` falla y `root` sigue bloqueado.

## Verificación

```bash
docker exec N sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication)'
# permitrootlogin yes · passwordauthentication yes
sshpass -p '<clave>' ssh -o PreferredAuthentications=password -p 2222 root@host 'id -un'   # root
```

Sin `SSH_ALLOW_PASSWORD=1`, `sshd -T` debe seguir mostrando `without-password` y `no`.
