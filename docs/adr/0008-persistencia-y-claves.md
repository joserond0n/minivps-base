# ADR-0008 — Estado persistente explícito y claves de administración montadas

- **Estado:** aceptado
- **Fecha:** 2026-12-07
- **Contexto de la decisión:** recrear el contenedor destruía la configuración del cliente;
  el acceso SSH documentado no funcionaba.

## Contexto

El compose declaraba dos volúmenes (`crowdsec-data`, `nginx-tls`). Todo lo demás
—sitios publicados, `realip.d`, `/root/.ssh`, `/etc/webmin`, `/var/webmin`,
`/var/backups/minivps`, `/var/log/nginx`, `/var/www/html`, las marcas de
aprovisionamiento— vivía en la capa escribible del contenedor.

`docker restart` conserva esa capa, así que el fallo **no aparecía** en la prueba habitual.
Pero `install-minivps.sh` hace `docker rm -f` antes de `docker compose up -d`, y cualquier
actualización de imagen recrea el contenedor. Resultado: un operador que reejecutaba el
instalador «idempotente» perdía los sitios y el acceso, sin ningún aviso.

En paralelo, el README (§Acceso SSH, paso 2) pedía dejar la clave en `keys/authorized_keys`
«antes del primer arranque, lo monta el compose». Ningún compose montaba `keys/`: el paso
no hacía nada y el primer login devolvía `Permission denied (publickey)`, exactamente el
mensaje que el RUNBOOK atribuye a «falta tu clave». El diagnóstico era correcto y la
instrucción que lo resolvía era inoperante.

Medido en el laboratorio antes del cambio:

```
montajes de keys/ en compose: NINGUNO
contenedor healthy → ssh root@127.0.0.1 -p 49810 → Permission denied (publickey)
authorized_keys: 1 línea (clave sin mitad privada en el servidor)
```

## Decisión

1. **14 volúmenes con nombre** en los dos compose (`docker-compose.yml` y
   `docker-compose.bridge.yml`), una ruta por pieza de estado:

   `crowdsec-data` · `crowdsec-etc` · `nginx-tls` · `nginx-sites` · `nginx-sites-enabled`
   · `nginx-realip` · `nginx-logs` · `www` · `minivps-etc` · `minivps-state`
   · `minivps-backups` · `ssh-keys` · `webmin-etc` · `webmin-var`

   `/etc/crowdsec` entra en la lista porque contiene la clave del bouncer: sin ella nginx
   sigue sirviendo pero **deja de bloquear**.

   > ADR-0009 amplía la lista con `minivps-journal` (`/var/log/journal`) y
   > `minivps-apps-log` (`/var/log/minivps-apps`): **16 volúmenes** en total.

2. **`./keys` se monta como directorio read-only** en `/etc/minivps/keys:ro`, no como
   fichero. Un bind de fichero inexistente lo crea como directorio y `sshd` deja de leer
   claves: fallo silencioso, mismo síntoma.

3. **`first-boot.sh` registra las claves antes de comprobar la marca de aprovisionamiento**,
   de forma aditiva y sin duplicar. Así añadir una clave nueva al fichero del host funciona
   con el contenedor ya aprovisionado, sin `docker exec` manual.

3b. **Se elimina `ConditionPathExists=!/var/lib/minivps/.provisioned` de
   `minivps-first-boot.service`.** Medido: con esa condición systemd no volvía a ejecutar
   la unidad tras el primer arranque, así que el paso 3 nunca llegaba a correr en un
   contenedor ya aprovisionado y la clave nueva seguía sin entrar. La marca se comprueba
   dentro del script, que es donde debe decidirse, y el arranque no se alarga: el script
   registra claves y sale antes de esperar al LAPI.

4. **El instalador crea `keys/authorized_keys`** vacío y lo anuncia, para que el primer
   arranque dé una instrucción en vez de un error de autenticación.

5. **Suite de aceptación obligatoria** (`scripts/acceptance-lab.sh`): T1 arranque limpio
   offline · T2 login SSH real con control negativo · T3 persistencia frente a
   `compose down` + `up` · T4 WAF 200→403→200 y login Webmin · T5 reinicios sin duplicar
   claves. `preflight_publish.sh` falla si falta la suite, si un compose pierde un volumen
   de la lista, si desaparece el montaje de `keys/` o si el informe no trae
   `PASS=n` y `RESULTADO: ACEPTADO`.

## Consecuencias

- **Positivas:** recrear el contenedor o actualizar la imagen deja de ser una operación de
  riesgo; el acceso se declara en un fichero del host y es reproducible; los fallos F1/F2
  ya no pueden volver sin romper el gate.
- **Negativas / costes:** más superficie de disco gestionada por Docker; `docker compose
  down -v` pasa a ser la única orden destructiva y hay que tratarla como tal; los volúmenes
  deben incluirse en el respaldo del host (`/var/lib/docker/volumes/...`).
- **Neutras:** el modo host y el aislado comparten la misma lista de volúmenes, así que una
  instalación puede migrar de uno a otro sin perder estado.

## Alternativas descartadas

- **Bind mounts a `/opt/minivps/data`:** exige gestionar propietarios y permisos en el host
  para cada ruta (nginx, webmin, crowdsec usan uids distintos) y rompe en el primer
  `chown` ajeno. Los volúmenes con nombre heredan el contenido de la imagen y no tienen ese
  problema.
- **`docker commit` como respaldo:** produce imágenes no reproducibles, con secretos dentro,
  y no resuelve la actualización de versión.
- **Aceptar la pérdida y documentar «re-publica tus sitios»:** convierte una plantilla de
  servidor en un juguete; el operador no puede distinguir configuración de estado efímero.

## Verificación

`docs/lab/LAST_TEST_REPORT.md` (T3) demuestra que las 14 rutas sobreviven a
`docker compose down` + `up -d`, que el sitio sigue sirviendo 200 y que la clave del bouncer
y `authorized_keys` quedan intactos. Sin esa salida, este ADR no está cumplido.
