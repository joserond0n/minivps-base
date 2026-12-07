# ADR-0009 — Logs: 90 días de retención con presupuesto de disco

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Contexto:** ningún log del contenedor se rotaba y el journal podía crecer sin política.

## Contexto medido

| Hallazgo | Evidencia |
|---|---|
| `logrotate` **no estaba instalado**, aunque existían 5 políticas en `/etc/logrotate.d/` | `command -v logrotate` → ausente; `dpkg -l logrotate` → no instalado |
| La política de nginx decía `rotate 14` (14 días, no 90) y nunca se ejecutaba | `cat /etc/logrotate.d/nginx` |
| `journald` sin una sola directiva: tope ~10 % del FS y **retención temporal 0** | `/etc/systemd/journald.conf` sin directivas |
| `/var/log/journal` y `/var/log` **fuera de volúmenes**: el journal desaparecía al recrear | `docker inspect` vs. lista del compose |
| El compose bridge **no declaraba `logging:`**: el `json-file` de Docker crecía sin techo | `grep logging docker-compose.bridge.yml` |

Consecuencia: el disco no se llenaba *todavía* (78 GB de 2 TB), pero no existía ninguna
garantía. El riesgo real no era nginx (90 días de access log comprimido a 100 k req/día son
~210 MB), sino **journald** y cualquier proyecto que escribiera logs sin cuota.

## Decisión

1. **`logrotate` instalado y `logrotate.timer` activo.** Sin el binario, las políticas son
   decoración. Se elimina `/etc/logrotate.d/nginx` para que exista **una sola** stanza por
   fichero (logrotate rechaza entradas duplicadas).

2. **Política única en `/etc/logrotate.d/minivps`**: `daily · rotate 90 · maxsize 100M ·
   compress · delaycompress · dateext · datefmt -%Y%m%d`, con `postrotate` real
   (`kill -USR1` a nginx, no `invoke-rc.d`, que no existe sin init de SysV).

3. **journald con presupuesto** en `/etc/systemd/journald.conf.d/90-minivps.conf`:
   `Storage=persistent · Compress=yes · SystemMaxUse=2G · SystemMaxFileSize=100M ·
   SystemKeepFree=1G · MaxRetentionSec=90d · MaxFileSec=1day`.

4. **Dos volúmenes nuevos**: `minivps-journal:/var/log/journal` y
   `minivps-apps-log:/var/log/minivps-apps`. Los 90 días solo existen si el log sobrevive a
   recrear el contenedor.

5. **Convención obligatoria y automática**: al publicar con `vps-add-service`, el proyecto
   recibe `/var/log/minivps-apps/<nombre>/` y su snippet en `/etc/minivps/logrotate.d/`
   (volumen, así que sobrevive). Nadie tiene que acordarse de configurar la rotación.

6. **Guardia de disco** (`minivps-log-guard.timer`, cada 15 min):
   borra rotados con más de `LOG_RETENTION_DAYS`, y si el uso de `/var/log` + `/var/webmin`
   supera el presupuesto (`LOG_JOURNAL_MAX` + `LOG_APPS_MAX_MB`) fuerza `logrotate -f` y
   `journalctl --vacuum-size`. Deja una línea de auditoría por ejecución y **sale 1 si no
   consigue bajar**, para que `systemctl status` lo muestre.

7. **Todo configurable por entorno**, sin editar ficheros:
   `LOG_RETENTION_DAYS` (90) · `LOG_JOURNAL_MAX` (2G) · `LOG_APPS_MAX_MB` (1024).
   `first-boot` los aplica en cada arranque porque `/etc` no es volumen.

## Regla que no se puede esconder

**El tope de espacio gana a los 90 días.** Si un servicio escribe más de lo presupuestado,
journald borra lo más antiguo antes de los 90 días. Es deliberado: prefiero perder log viejo
a tumbar el servidor. Para 90 días duros hay que dimensionar el presupuesto (fórmula abajo) o
externalizar los logs.

Dimensionado (línea de access log ≈250 B, gzip ≈10 % del texto):

| Tráfico | 90 días texto | 90 días comprimido |
|---|---|---|
| 10 k req/día | 0,21 GB | 0,02 GB |
| 100 k req/día | 2,10 GB | 0,21 GB |
| 1 M req/día | 20,95 GB | 2,10 GB |

Default elegido: 2 GB de journal + 1 GB de logs de aplicaciones/nginx comprimidos, que cubre
tráfico medio con holgura y deja el disco del host por debajo del 20 % de uso.

## Consecuencias

- **Positivas:** el disco no se llena por logs; 90 días garantizados mientras el uso quepa en
  el presupuesto; cualquier proyecto nuevo hereda la política sin configurar nada; todo
  verificable en T7 y vigilado por 17 checks del gate.
- **Negativas:** los volúmenes de logs deben entrar en el respaldo del host; un `down -v`
  borra el histórico; `maxsize` puede rotar antes de 24 h si hay un pico.
- **Neutras:** si el cliente exige inmutabilidad o auditoría externa, hace falta externalizar
  (Vector/rsyslog a un colector); este ADR no lo cubre.

## Verificación

`scripts/acceptance-lab.sh` bloque **T7**: logrotate presente y timer activo, dry-run válido,
rotación real (2 MB → `app.log-<fecha>` + original a 0 B), `MaxRetentionSec=90d` y
`SystemMaxUse` declarados, `rotate 90` en la política, y la guardia borrando un rotado de 100
días y dejando constancia. Sin esa salida, este ADR no está cumplido.
