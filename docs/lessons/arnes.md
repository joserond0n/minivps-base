# Lección extendida — arneses de prueba

Detalle de las lecciones de arnés de `AGENTS.md`. Aquí el cómo; en `AGENTS.md` el síntoma y la acción.

## `FALLO: T4 se esperaba 1 clave, hay '2'`

**No era un bug de `ssh-keys-sync.sh`.** La imagen estaba correcta. El arnés heredaba volúmenes
de corridas anteriores.

### Cómo se midió

```bash
# 1) el contenedor arranca limpio y aun así "sobra" una clave
docker exec t4vps sh -c 'ssh-keygen -lf /root/.ssh/authorized_keys'
# 256 SHA256:jUKf... root@EliAgentLabServer   ← solo 1, primera corrida

# 2) tras recrear, sin motivo aparente
docker exec t4vps sh -c 'grep -c . /root/.ssh/authorized_keys'   # 2, o 3

# 3) la prueba que lo cierra: mirar el volumen, no el contenedor
docker run --rm -v mvacc_minivps-home:/m alpine sh -c 'wc -l /m/.ssh/authorized_keys'
# 3    ← tres claves de tres corridas anteriores
```

### Causa

`docker compose down` **no elimina volúmenes con nombre**. Cada corrida con `--project distinto`
crea su propio `*_minivps-home`, y `ssh-keys-sync.sh` (correctamente) **añade** lo que falte sin
borrar lo previo. El resultado es acumulación: 1 clave por corrida.

Y peor: si el `container_name` del override apunta a otro proyecto, el contenedor **reutiliza**
el volumen del proyecto viejo.

### Acción correcta

```bash
# antes de cada corrida, estado limpio verificado
docker rm -f <proyecto>-vps
docker volume rm $(docker volume ls -q --filter name=^<proyecto>_)   # cuidado: solo del proyecto
docker network rm <proyecto>_default
docker volume ls | grep <proyecto>   # debe salir vacío
```

### Verificación

- Corrida limpia → `PASS=13 FAIL=0` / `RESULTADO: ACEPTADO`.
- **Si no se reproduce en limpio, el defecto era del arnés o del entorno.** No abrir un bug de
  producto sin esta comprobación.

## `check` con `eval` y `|| echo` — falsos negativos

Los cuatro checks de persistencia (T3) fallaban **con los datos presentes**:

```bash
# MAL: el `|| echo 0` lo evalúa el shell local, no el contenedor
NLINES=$(docker exec $C sh -c 'grep -c . /root/.ssh/authorized_keys 2>/dev/null || echo 0')
# producía "0\n2" → comparar contra "1" fallaba siempre

# BIEN: función explícita, sin eval, sin sustitución compuesta
file_has() { docker exec "$CONTAINER" grep -qx "$2" "$3" >/dev/null 2>&1; }
NLINES=$(docker exec "$C" sh -c 'grep -c . /f' | tr -dc '0-9')
```

Regla: **ningún check dentro de `eval`**. Función con nombre + exit code.

## La suite probaba `origin/main` en vez del árbol de trabajo

Síntoma: T3 fallaba aunque el fix era correcto. Causa: si el path local no resolvía, el arnés
hacía `curl` del compose publicado y probaba **otra versión**. Acción: resolver `SCRIPT_DIR`
**antes** de `cd "$WORK"` (con `cd` primero, una ruta relativa deja de resolver) y abortar si no
se encuentra el compose del árbol de trabajo.

## `T5 devolvió 000`

El 443 no abre listener hasta que se publica el primer sitio. Consultar por HTTPS en un
contenedor recién aprovisionado da `000` **por diseño**, no por fallo. T5 va por HTTP.

## `python3 -c` con heredoc

Encadenar `cmd | python3 -c '...'` y capturar con `$( ... || echo err)` produce valores como
`0\nerr`. Salida a fichero (`--output=/tmp/x.json`) y parsear el fichero. Semilla en
`${VAR:-err}`.

## Regla general del arnés

1. Escenario limpio verificado antes de empezar.
2. Probar el árbol de trabajo, nunca lo publicado.
3. No contaminar el escenario (clave del control negativo **fuera** de `keys/`).
4. Sin `eval`, sin sustitución compuesta dentro de checks.
5. Si el verde nunca ha fallado, **probar el gate con un caso roto a propósito** antes de confiar.
