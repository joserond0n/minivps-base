# ADR-0012 — Cron gestionado: segundo planificador con dueño, lock y catch-up

- **Estado:** aceptado · **Sustituye parcialmente** a ADR-0011, punto 1
  («no se instala cron»).
- **Fecha:** 2026-12-07
- **Contexto:** el propietario pide un `crontab` dentro del contenedor que no
  muera al reiniciar y cuyas renovaciones de certificado nunca fallen, portando un
  crontab heredado de una VPS con systemd.

## Contexto medido

El crontab heredado, tal como llegó, **no se puede instalar**: contiene los fallos
que producen justo lo que se quería evitar.

| Defecto | Consecuencia |
|---|---|
| El mismo bloque repetido **3 veces** (marcas de tiempo 09:27 y 09:44) | cada trabajo corre 3× en el mismo minuto |
| `@reboot vncserver -localhost no :1@reboot vncserver -localhost no :1` | dos `@reboot` concatenados: el comando es inválido, no arranca nada |
| VNC con `-localhost no` y sin contraseña | escritorio remoto abierto en el borde del WAF; `vncserver` no está en la imagen |
| `certbot renew --force-renewal` | Let's Encrypt: **5 certificados duplicados por semana**; forzar + triplicado = bloqueo |
| `acme.sh --cron --force --ecc` en paralelo a certbot | dos clientes ACME sobre el mismo reto del puerto 80 y dos estados distintos |
| `0 4 */30 * *` | en el campo día-del-mes, `*/30` = días **1 y 31**, no «cada 30 días» |
| `~/.acme.sh/acme.sh` | el shell de cron no expande `~`; y acme.sh no está en la imagen (solo certbot) |
| `systemctl reload nginx` dentro del trabajo | aquí sí funciona (systemd es PID 1), pero arrastraba los fallos anteriores |

Además, dos restricciones del repo que el crontab heredado ignoraba:
`/var/spool/cron` **no es volumen** (el crontab desaparece al recrear el contenedor)
y `Persistent=true` de los timers **no tiene equivalente en cron** (lo que vence
con el contenedor parado no se ejecuta nunca).

## Decisión

Se instala cron, pero **no crudo**. La regla es: cron puede existir porque cada
trabajo pasa por un envoltorio que aporta las garantías que cron no da, y porque
su superficie está delimitada.

1. **`cron.service` habilitado + drop-in `Restart=always`/`RestartSec=3`**
   (`StartLimitIntervalSec=300`, `StartLimitBurst=10`, `OnFailure=minivps-alert@`).
   El `restart: unless-stopped` de Docker no cubre esto: solo mira al PID 1.

2. **Crontab en volumen, instalado en cada arranque.**
   Fuente de verdad `/etc/minivps/cron/minivps.crontab` (volumen `minivps-etc`).
   `minivps-cron-sync.service` (oneshot, `Before=cron.service`) lo valida y lo
   escribe en `/var/spool/cron/crontabs/root`.

3. **Gate de validación: `cron-lint.sh`.** Rechaza duplicados, `--force-renewal`,
   rutas con `~` o relativas, trabajos sin `cron-run` y VNC sin `ENABLE_VNC=1`.
   **Si no pasa, no se instala**: se conserva el crontab anterior y se registra en
   `failures.log`. Un fichero del operador no puede tumbar el arranque ni colarse
   en el planificador.

4. **Envoltorio único `cron-run`**: `flock` por nombre (sin solapes), `timeout`
   con `--kill-after`, reintentos con espera creciente, `/var/log/minivps/cron.log`,
   journal con `logger -t minivps-cron` y alerta a `failures.log` al agotar.

5. **`@reboot cron-catchup.sh`** con tabla `catchup.conf`: recupera lo vencido
   durante una parada (el `Persistent=true` que cron no tiene).

6. **Reparto de dueños, sin solape.** Los timers conservan guardias, backup y
   autodiagnóstico; cron se queda con certificados y con los trabajos del
   operador. Donde ambos tocan certificados, **`cert.sh renew` toma `flock`**
   sobre `/run/minivps-cert-renew.lock`: coincidencia = la segunda se omite.

7. **Un solo cliente ACME: certbot.** `acme.sh` no se instala (ver ADR-0011 y el
   punto 3 de este ADR): dos clientes sobre el mismo estado es un fallo esperando.

8. **VNC desactivado por defecto** (`ENABLE_VNC=1`, `vncserver` instalado y
   `/root/.vnc/passwd` obligatorios; bind en loopback por defecto).

## Consecuencias

- **Positivas:** el operador tiene `crontab` con la sintaxis que ya conoce y
  sobrevive a recrear el contenedor; ningún trabajo falla en silencio ni se
  solapa; lo vencido durante una parada se recupera; los certificados tienen dos
  rutas independientes (timer y cron) con exclusión mutua, así que un fallo de
  cualquiera de los dos planificadores no deja el certificado sin renovar.
- **Negativas:** un proceso más (crond) y una capa propia que mantener
  (`cron-run`, `cron-lint`, `cron-sync`, `cron-catchup`); superficie de error
  nueva si alguien edita el spool a mano (por eso el lint corre en cada arranque
  y el fichero del volumen es el único punto de edición); la imagen crece con el
  paquete `cron` (~1 MB).
- **Neutras:** la doctrina «un solo planificador» de ADR-0011 queda **reemplazada**
  por «un solo dueño por trabajo, con exclusión mutua demostrada».

## Verificación

`scripts/acceptance-lab.sh` **T13**:

- `cron.service` activo y `Restart=always` efectivo; tras `systemctl kill -s SIGKILL
  cron` vuelve solo y sigue instalando el crontab.
- El spool coincide con el volumen y **sobrevive a `compose down` + `up`**.
- Un crontab con el bloque duplicado + `--force-renewal` **es rechazado** y el
  anterior se conserva (comparación de hash).
- `cron-catchup.sh` con marcas vencidas ejecuta el trabajo; con marcas frescas, no.
- Dos `cron-run` simultáneos del mismo nombre: el segundo se **omite** (flock).
- Un trabajo que falla agota reintentos, escribe en `failures.log` y sale 1.
