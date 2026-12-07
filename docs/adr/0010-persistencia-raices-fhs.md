# ADR-0010 — Persistencia por raíces FHS para usuarios y proyectos futuros

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Contexto:** «¿todo lo que se despliegue dentro del contenedor, sea de root o no, sobrevive
  a reiniciar?». Antes, solo rutas enumeradas a mano.

## Contexto

ADR-0008 enumeró 14 rutas concretas. Eso resuelve los fallos conocidos, pero no responde a la
pregunta real: un proyecto nuevo que guarde en `/srv`, un usuario que se cree mañana y escriba
en `/home`, o una base de datos instalada después en `/var/lib/postgresql` caían fuera de la
lista y se perdían al recrear el contenedor.

En Docker no existe «persistir todo»: solo sobrevive lo que está montado. Las alternativas
extremas están descartadas por sus consecuencias:

| Enfoque | Por qué no |
|---|---|
| Montar `/` como volumen | Nace vacío y tapa la imagen: el contenedor no arranca |
| `docker commit` periódico | Imágenes no reproducibles, secretos horneados, actualización rota |
| Sin volúmenes y «no escribir dentro» | No se puede impedir; solo detectar |

## Decisión

1. **Montar las raíces donde vive el estado, no rutas sueltas:**
   `/home` (usuarios, presentes y futuros) · `/srv` (proyectos) · `/opt` (aplicaciones) ·
   `/var/log` (todos los logs, con la política de ADR-0009) · `/root/.ssh` ·
   `/var/www/html` · `/etc/{crowdsec,webmin,minivps}` y `/etc/nginx/{sites,tls,realip.d}` ·
   `/var/backups/minivps`.
   Con eso, `useradd` crea el home **dentro** del volumen y los uid/gid se conservan: no hay
   que tocar nada cuando el usuario o el proyecto es nuevo.

2. **`/var/lib` no se monta entero, se monta por servicio** (`/var/lib/crowdsec`,
   `/var/lib/minivps`, y pre-declarados `postgresql`, `mysql`, `redis`).
   Motivo medido por diseño: `/var/lib` contiene `dpkg` y `systemd`; un volumen ahí hace que
   al actualizar la imagen el contenedor siga leyendo la base de datos de paquetes anterior y
   el sistema quede inconsistente. La comodidad de «un volumen para todo» no compensa eso.

3. **Las cuentas se recrean, no se congelan.** `/etc/passwd` no es volumen (misma razón que
   `dpkg`): tras recrear, los ficheros siguen ahí pero sin dueño. La lista de usuarios vive en
   `/etc/minivps/users.conf` (volumen) y `first-boot` la aplica en cada arranque de forma
   idempotente (`usuario:uid:shell`). Así el uid es estable y no quedan huérfanos.

4. **Auditoría en lugar de fe.** `scripts/state-audit.sh` (host-side, usa `docker diff`)
   compara lo modificado en la capa escribible con los montajes declarados y lista lo que se
   perdería. Se ejecuta en la suite (T8) y puede ir en cron del host. No previene: **demuestra**.

5. **Presupuesto de datos** (`STORAGE_BUDGET_MB`, por defecto 8 GB) con `minivps-storage-guard`:
   mide `/home`+`/srv`+`/opt`+`/var/lib/<servicio>`, avisa y sale 1 al superarse, y muestra los
   cinco mayores consumidores. **No borra datos del cliente**: borrar es otra decisión.

6. **Migración sin pérdida** (`scripts/migrate-state.sh`): copia de los volúmenes antiguos a las
   raíces nuevas (`crowdsec-data`+`minivps-state` → `varlib`, `nginx-logs`+journal+apps →
   `varlog`) y **no borra los antiguos**: quedan como red de seguridad hasta que la suite pase.

## Consecuencias

- **Positivas:** usuarios y proyectos nuevos quedan cubiertos sin configuración; el uid se
  mantiene; hay una forma objetiva (auditoría) de demostrar que nada importante vive fuera; el
  disco tiene presupuesto y aviso.
- **Negativas:** `docker compose down -v` pasa a borrar mucho más (usuarios incluidos); los
  volúmenes entran en el respaldo del host; `users.conf` es ahora el registro de cuentas y hay
  que mantenerlo.
- **Neutras:** lo que se escriba fuera de las raíces (p. ej. `/etc/mi-app.conf`) sigue sin
  persistir; la auditoría lo delata, no lo impide. Si un caso lo exige, se añade el volumen
  concreto.

## Verificación

`acceptance-lab.sh` bloques **T8** (usuario no root escribe en `/home` y `/srv`, se recrea el
contenedor, los datos siguen, la cuenta se recrea con el mismo uid y la auditoría detecta una
escritura en `/etc`) y **T9** (presupuesto: 1 MB fuerza salida 1; 8 GB sale 0; queda registro).
Más 21 marcas de estado en T3, una por montaje.
