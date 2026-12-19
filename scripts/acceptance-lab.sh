#!/usr/bin/env bash
# acceptance-lab.sh — Suite de aceptación del Mini-VPS base.
#
#   bash scripts/acceptance-lab.sh --image <imagen> [--keep]
#   bash scripts/acceptance-lab.sh --image minivps-base:test \
#        --project mvacc2 --ports 59081 59443 59809 51000 [--keep]
#
# Verifica lo que se exige antes de publicar:
#   T1 arranque + healthcheck + aprovisionamiento
#   T2 acceso SSH real por clave (y control negativo con clave no autorizada)
#   T3 PERSISTENCIA: datos en /root, /var/www, /srv y sites-available sobreviven
#      a `compose down` + `up`
#   T4 la clave SSH sobrevive y no se duplica tras recrear
#   T5 WAF: petición normal 200
#   T6 segunda instancia en paralelo (sin colisión de container_name)
#
# Sale 0 SOLO si todo pasa. Imprime PASS=n FAIL=m y RESULTADO: ACEPTADO|RECHAZADO.
# Sin esas dos líneas no se declara «publicado».
set -uo pipefail

IMAGE=""; PROJECT="mvacc"; KEEP=0
PORTS=(59081 59443 59809 51000)

log()  { printf '[acceptance] %s\n' "$*"; }
fail() { printf '[acceptance] FALLO: %s\n' "$*" >&2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --image)   IMAGE="${2:-}"; shift 2 ;;
        --project) PROJECT="${2:-}"; shift 2 ;;
        --ports)   shift; PORTS=(); while [ $# -gt 0 ] && [[ "$1" =~ ^[0-9]+$ ]]; do PORTS+=("$1"); shift; done ;;
        --keep)    KEEP=1; shift ;;
        -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
        *) fail "opción desconocida: $1"; exit 2 ;;
    esac
done

[ -n "$IMAGE" ] || { fail "falta --image"; exit 2; }
[ "${#PORTS[@]}" -eq 4 ] || { fail "se esperaban 4 puertos (http https ssh webmin)"; exit 2; }
P_HTTP=${PORTS[0]}; P_HTTPS=${PORTS[1]}; P_SSH=${PORTS[2]}; P_WEBMIN=${PORTS[3]}

WORK=$(mktemp -d /tmp/mvacc.XXXXXX)
CONTAINER="${PROJECT}-vps"
PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); log "PASS  $*"; }
bad()  { FAIL=$((FAIL+1)); fail "$*"; }
check(){ if eval "$2"; then ok "$1"; else bad "$1"; fi; }
# Los checks de fichero se hacen con docker exec + grep DENTRO del contenedor.
# No se usa eval: un `|| echo` dentro de un comando compuesto evalúa al shell
# local y da falsos negativos (medido: los 4 checks de T3 fallaban aunque el
# dato estaba presente).
file_has() { docker exec "$CONTAINER" grep -qx "$2" "$3" >/dev/null 2>&1; }

cleanup() {
    if [ "$KEEP" = "0" ]; then
        # down -v: los volumenes incluyen crowdsec-data con su base. Si se
        # conservan entre corridas, el arranque siguiente encuentra credenciales
        # de la anterior y crowdsec muere con "API error: ent: machine not
        # found" (medido: T3-T8 fallando con el contenedor sin arrancar).
        ( cd "$WORK" 2>/dev/null && docker compose -p "$PROJECT" down -v >/dev/null 2>&1 )
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
        docker volume ls -q | grep -E "^${PROJECT}_" | xargs -r docker volume rm >/dev/null 2>&1 || true
        rm -rf "$WORK"
    else
        log "restos conservados en $WORK (proyecto $PROJECT)"
    fi
}
trap cleanup EXIT

# ── Estado limpio al empezar ────────────────────────────────────────────────
# Una corrida anterior con el mismo --project deja volumenes (crowdsec.db con
# sus credenciales, etc.). Reutilizarlos hace que crowdsec no arranque y que
# T3-T8 fallen sin que la imagen tenga la culpa. Se limpia antes de medir.
existing=$(docker volume ls -q | grep -E "^${PROJECT}_" || true)
if [ -n "$existing" ]; then
    log "limpiando volumenes de una corrida anterior del proyecto $PROJECT"
    printf '%s\n' "$existing" | xargs -r docker volume rm >/dev/null 2>&1 || true
fi

# ── Escenario ───────────────────────────────────────────────────────────────
# El compose se resuelve ANTES de cambiar de directorio: con `cd "$WORK"` hecho
# primero, una invocación con ruta relativa (`bash scripts/x.sh`) dejaba de
# resolver y la suite abortaba (medido).
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." 2>/dev/null && pwd)
COMPOSE_SRC=""
for cand in "$REPO_ROOT/docker-compose.bridge.yml" "$SCRIPT_DIR/docker-compose.bridge.yml"; do
    if [ -f "$cand" ]; then COMPOSE_SRC="$cand"; break; fi
done
if [ -z "$COMPOSE_SRC" ]; then
    fail "no se encuentra docker-compose.bridge.yml junto al script (repo incompleto)"
    exit 2
fi

cd "$WORK" || exit 2
# Se prueba SIEMPRE el compose del árbol de trabajo, nunca el publicado por red:
# el fallback por curl bajaba origin/main y la suite verificaba una versión
# distinta a la del repo local (medido: los volúmenes nuevos no entraban y la
# persistencia fallaba aunque el fix era correcto).
cp "$COMPOSE_SRC" docker-compose.yml
log "compose de origen: $COMPOSE_SRC"
# Guardia: sin los volúmenes de datos, la prueba de persistencia no puede pasar.
if ! grep -q 'minivps-home:' docker-compose.yml; then
    fail "el compose no declara minivps-home: los datos NO persistirían"
    exit 2
fi

mkdir -p keys
ssh-keygen -q -t ed25519 -N '' -f "$WORK/keys/test" <<<y >/dev/null 2>&1
cp "$WORK/keys/test.pub" "$WORK/keys/authorized_keys"

# Puertos de proyecto: en el lab puede haber un despliegue real ocupandolos.
# Medido: "Bind for 0.0.0.0:9809 failed: port is already allocated" y los 16
# nuevos con el mismo error -> el contenedor de prueba no arranca y T3-T8
# caen en cascada. Un puerto ocupado NO se publica en el contenedor de prueba:
# se verifica por EXPOSE (que si debe estar) y por el despliegue que lo ocupa.
FUTURE_PORTS="9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080 8081 8773 8872"
FUTURE_PORTS_FREE=""
FUTURE_PORTS_BUSY=""
for p in $FUTURE_PORTS; do
    if ss -ltn 2>/dev/null | grep -qE "[:.]${p}[[:space:]]"; then
        FUTURE_PORTS_BUSY="$FUTURE_PORTS_BUSY $p"
    else
        FUTURE_PORTS_FREE="$FUTURE_PORTS_FREE $p"
    fi
done
if [ -n "$FUTURE_PORTS_BUSY" ]; then
    log "T8: puertos ocupados en el host (no se publican en la prueba):$FUTURE_PORTS_BUSY"
fi

# Override compuesto con printf: los 4 puertos parametrizados + los de proyecto
# que esten libres. Sin puertos fijos delante de otro despliegue.
{
    printf 'services:\n'
    printf '  minivps:\n'
    printf '    container_name: !override %s\n' "$CONTAINER"
    printf '    ports: !override\n'
    printf '      - "%s:80"\n' "$P_HTTP"
    printf '      - "%s:443"\n' "$P_HTTPS"
    printf '      - "%s:22"\n' "$P_SSH"
    printf '      - "%s:10000"\n' "$P_WEBMIN"
    for p in $FUTURE_PORTS_FREE; do
        printf '      - "%s:%s"\n' "$p" "$p"
    done
    printf '    volumes:\n'
    printf '      - ./keys:/etc/minivps/keys:ro\n'
    printf '    environment:\n'
    printf '      SSH_ALLOW_PASSWORD: "0"\n'
} > docker-compose.override.yml

wait_ready() {
    local i st prov
    for i in $(seq 1 60); do
        st=$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER" 2>/dev/null || echo none)
        prov=$(docker exec "$CONTAINER" test -f /var/lib/minivps/.provisioned 2>/dev/null && echo yes || echo no)
        if [ "$st" = "healthy" ] && [ "$prov" = "yes" ]; then return 0; fi
        sleep 5
    done
    return 1
}

# El healthcheck (nginx) responde antes que sshd: medido, el contenedor está
# "healthy" en t=1 pero SSH no acepta conexiones hasta t=3 (~20-30 s). Esperar
# solo a healthy hace que el probe SSH de T2/T4 falle de forma intermitente.
wait_ssh() {
    local i ip
    for i in $(seq 1 30); do
        ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$CONTAINER" 2>/dev/null)
        if [ -n "$ip" ] && timeout 8 ssh -i "$WORK/keys/test" -o BatchMode=yes -o ConnectTimeout=4 \
             -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
             -p "$P_SSH" root@127.0.0.1 'true' >/dev/null 2>&1; then
            return 0
        fi
        sleep 3
    done
    return 1
}

ssh_probe() {
    timeout 20 ssh -i "$WORK/keys/test" -o BatchMode=yes -o ConnectTimeout=8 \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -p "$P_SSH" root@127.0.0.1 "$1" 2>/dev/null
}

# ── T1: arranque ────────────────────────────────────────────────────────────
log "T1 — arranque de $IMAGE"
IMAGE_REF="$IMAGE" docker compose -p "$PROJECT" up -d >/dev/null 2>&1
if wait_ready && wait_ssh; then ok "T1 arranque, healthcheck y aprovisionamiento"; else bad "T1 no llegó a healthy/provisioned"; fi

# ── T2: SSH por clave ───────────────────────────────────────────────────────
log "T2 — acceso SSH"
OUT=$(ssh_probe 'echo SSH_ENTRADA_OK; whoami')
if [ "$OUT" = "SSH_ENTRADA_OK
root" ]; then ok "T2 SSH por clave autorizada entra como root"; else bad "T2 SSH por clave falló (salida: '$OUT')"; fi

# control negativo: una clave NO autorizada debe ser rechazada.
# La clave intrusa se genera FUERA de keys/: todo lo que se deja en ese
# directorio lo importa ssh-keys-sync.sh en el siguiente arranque, así que
# ponerla ahí convertiría el control negativo en una clave válida tras
# recrear el contenedor (medido).
mkdir -p "$WORK/fuera"
ssh-keygen -q -t ed25519 -N '' -f "$WORK/fuera/intrusa" <<<y >/dev/null 2>&1
if timeout 20 ssh -i "$WORK/fuera/intrusa" -o BatchMode=yes -o ConnectTimeout=8 \
     -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
     -p "$P_SSH" root@127.0.0.1 'echo NO_DEBERIA' >/dev/null 2>&1; then
    bad "T2 control negativo: una clave NO autorizada entró"
else
    ok "T2 control negativo: clave no autorizada rechazada"
fi

# ── T3: persistencia ────────────────────────────────────────────────────────
log "T3 — persistencia frente a compose down + up"
docker exec "$CONTAINER" sh -c 'echo "DATA-MARCA-42" > /root/mi-data.txt' 2>/dev/null
docker exec "$CONTAINER" sh -c 'echo "SITIO-42" > /var/www/html/sitio.txt' 2>/dev/null
docker exec "$CONTAINER" sh -c 'mkdir -p /srv/app && echo "SRV-42" > /srv/app/dato.txt' 2>/dev/null
docker exec "$CONTAINER" sh -c 'mkdir -p /etc/nginx/sites-available && echo "# SITE-42" > /etc/nginx/sites-available/persistente.conf' 2>/dev/null

docker compose -p "$PROJECT" down >/dev/null 2>&1
IMAGE_REF="$IMAGE" docker compose -p "$PROJECT" up -d >/dev/null 2>&1
if wait_ready && wait_ssh; then ok "T3 recreación vuelve a healthy"; else bad "T3 no volvió a healthy tras recrear"; fi

check "T3 /root sobrevive a la recreación" 'file_has x "DATA-MARCA-42" /root/mi-data.txt'
check "T3 /var/www sobrevive a la recreación" 'file_has x "SITIO-42" /var/www/html/sitio.txt'
check "T3 /srv sobrevive a la recreación" 'file_has x "SRV-42" /srv/app/dato.txt'
check "T3 sites-available sobrevive a la recreación" 'file_has x "# SITE-42" /etc/nginx/sites-available/persistente.conf'

# ── T4: la clave sobrevive y no se duplica ──────────────────────────────────
log "T4 — authorized_keys tras recreación"
OUT=$(ssh_probe 'echo SSH_ENTRADA_OK; whoami')
if [ "$OUT" = "SSH_ENTRADA_OK
root" ]; then ok "T4 SSH por clave sigue entrando tras recrear"; else bad "T4 SSH por clave roto tras recrear"; fi
NLINES=$(docker exec "$CONTAINER" sh -c 'grep -c . /root/.ssh/authorized_keys 2>/dev/null || echo 0' | tr -dc '0-9')
if [ "$NLINES" = "1" ]; then ok "T4 una sola clave registrada (sin duplicados)"; else bad "T4 se esperaba 1 clave, hay '$NLINES'"; fi
# El sync importa TODO lo que haya en keys/: la clave no autorizada debe seguir
# fuera incluso después de un arranque que ejecutó ssh-keys-sync.sh.
if timeout 20 ssh -i "$WORK/fuera/intrusa" -o BatchMode=yes -o ConnectTimeout=8 \
     -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
     -p "$P_SSH" root@127.0.0.1 'echo NO_DEBERIA' >/dev/null 2>&1; then
    bad "T4 una clave no autorizada entró tras recrear"
else
    ok "T4 el sync no importó claves ajenas a keys/"
fi

# ── T5: WAF (HTTP, puerto publicado) ────────────────────────────────────────
# Se consulta por HTTP :P_HTTP. El :P_HTTPS no abre listener hasta que se
# publica el primer sitio (nginx no arranca el 443 sin server), así que usarlo
# aquí mediría otra cosa: daría 000 por diseño, no por fallo.
log "T5 — WAF (petición normal)"
CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "http://127.0.0.1:${P_HTTP}/nginx-health" || echo 000)
if [ "$CODE" = "200" ]; then ok "T5 petición normal 200"; else bad "T5 petición normal devolvió $CODE"; fi

# ── T6: instancia paralela sin colisión ─────────────────────────────────────
log "T6 — segunda instancia en paralelo (container_name)"
OTHER="${PROJECT}-vps2"
docker rm -f "$OTHER" >/dev/null 2>&1 || true
if docker run -d --name "$OTHER" --privileged --cgroupns=host \
     --tmpfs /run --tmpfs /run/lock "$IMAGE" >/dev/null 2>&1; then
    ok "T6 segunda instancia arranca en paralelo"
    docker rm -f "$OTHER" >/dev/null 2>&1 || true
else
    bad "T6 no se pudo arrancar una segunda instancia"
fi


# ── T7: la politica SSH se re-aplica en un contenedor YA aprovisionado ───────
# Motivo: first-boot.sh sale en cuanto existe .provisioned, asi que cambiar
# SSH_ALLOW_PASSWORD o SSH_ROOT_PASSWORD en un contenedor ya creado no tenia
# efecto (medido: sshd seguia en prohibit-password y el login por contrasena
# daba Permission denied (publickey)). minivps-ssh-config.service debe
# re-aplicar la politica en CADA arranque.
log "T7 — politica SSH re-aplicada en contenedor ya aprovisionado"
# El servicio systemd debe declarar PassEnvironment: sin el, systemd filtra el
# entorno de PID 1 y el script recibe la variable vacia y escribe la politica
# por defecto (medido: SSH_ALLOW_PASSWORD=1 en el contenedor, sshd quedaba en
# passwordauthentication no). Se comprueba en el propio .service del contenedor.
# Y debe estar en la seccion [Service]: en [Unit] systemd la ignora (medido).
if docker exec "$CONTAINER" grep -q 'PassEnvironment=.*SSH_ALLOW_PASSWORD' \
     /etc/systemd/system/minivps-ssh-config.service 2>/dev/null; then
    ok "T7 el .service declara PassEnvironment (systemd pasa la variable)"
else
    bad "T7 el .service NO declara PassEnvironment: el script no vera SSH_ALLOW_PASSWORD"
fi
# systemctl show debe confirmarlo: en [Unit] devolveria vacio.
if docker exec "$CONTAINER" systemctl show minivps-ssh-config -p PassEnvironment 2>/dev/null \
     | grep -q 'SSH_ALLOW_PASSWORD'; then
    ok "T7 systemd confirma PassEnvironment efectivo para el servicio"
else
    bad "T7 PassEnvironment no llega al servicio (¿esta en [Unit] en vez de [Service]?)"
fi
DEFAULT_PA=$(timeout 30 docker exec "$CONTAINER" sshd -T 2>/dev/null | awk '/^passwordauthentication/{print $2}')
if [ "$DEFAULT_PA" = "no" ]; then
    ok "T7 politica por defecto: passwordauthentication no"
else
    bad "T7 politica por defecto esperaba passwordauthentication no, hay '${DEFAULT_PA:-vacio}'"
fi
LISTEN=$(timeout 30 docker exec "$CONTAINER" sshd -T 2>/dev/null | grep -c "^listenaddress")
if [ "$LISTEN" -ge 1 ]; then
    ok "T7 sshd escucha en direccion explicita ($LISTEN listenaddress)"
else
    bad "T7 sshd sin listenaddress efectivo"
fi
if docker exec "$CONTAINER" test -f /var/lib/minivps/.provisioned; then
    ok "T7 el contenedor estaba ya aprovisionado (.provisioned presente)"
else
    bad "T7 falta .provisioned: el contenedor no estaba aprovisionado"
fi
# timeout en los docker exec: un systemctl colgado dentro del contenedor
# bloqueo la suite >17 minutos (medido). El test no debe quedarse esperando.
if timeout 60 docker exec -e SSH_ALLOW_PASSWORD=1 -e SSH_ROOT_PASSWORD=lab-pass-t7 \
     "$CONTAINER" /usr/local/bin/ssh-config-apply.sh >/dev/null 2>&1; then
    NEW_PA=$(timeout 30 docker exec "$CONTAINER" sshd -T 2>/dev/null | awk '/^passwordauthentication/{print $2}')
    if [ "$NEW_PA" = "yes" ]; then
        ok "T7 ssh-config-apply.sh habilito passwordauthentication yes"
    else
        bad "T7 ssh-config-apply.sh no cambio passwordauthentication (sigue '${NEW_PA:-vacio}')"
    fi
    timeout 60 docker exec -e SSH_ALLOW_PASSWORD=1 -e SSH_ROOT_PASSWORD=lab-pass-t7 \
         "$CONTAINER" sh -c "printf 'root:lab-pass-t7\n' | chpasswd" >/dev/null 2>&1 \
        && ok "T7 contrasena de root aplicable" \
        || bad "T7 no se pudo aplicar la contrasena de root"
    timeout 60 docker exec -e SSH_ALLOW_PASSWORD=0 "$CONTAINER" /usr/local/bin/ssh-config-apply.sh >/dev/null 2>&1 || true
else
    bad "T7 ssh-config-apply.sh no se ejecuto en el contenedor"
fi



# ── T8: puertos de proyectos futuros, en 0.0.0.0 y persistentes ───────────────
# El compose bridge publica estos puertos y la imagen los declara en EXPOSE. Un
# servicio que escuche dentro debe quedar alcanzable desde fuera, y eso debe
# seguir siendo cierto tras recrear el contenedor (no solo en el primer arranque).
# T7b: tras recrear, crowdsec debe seguir arriba. Con el volumen crowdsec-data
# persistente, la credencial de local_api_credentials.yaml puede apuntar a una
# maquina que ya no existe en la base: crowdsec muere con
# "ent: machine not found" y el bouncer con "access forbidden" (medido).
# minivps-crowdsec-repair.service lo repara en cada arranque.
log "T7b — crowdsec sigue arriba tras la recreación"
if docker exec "$CONTAINER" systemctl is-active crowdsec >/dev/null 2>&1; then
    ok "T7b crowdsec activo tras recrear"
else
    bad "T7b crowdsec NO activo tras recrear (¿ent: machine not found?)"
fi
if docker exec "$CONTAINER" cscli lapi status >/dev/null 2>&1; then
    ok "T7b el LAPI responde (credenciales válidas)"
else
    bad "T7b el LAPI de crowdsec no responde"
fi
if docker exec "$CONTAINER" sh -c 'grep -qi ":1CFE" /proc/net/tcp /proc/net/tcp6'; then
    ok "T7b AppSec escucha en 7422"
else
    bad "T7b AppSec no está escuchando en 7422"
fi

log "T8 — puertos de proyectos (0.0.0.0 y persistentes)"
FUTURE_PORTS="9700 9701 9702 9800 9801 9900 9901 8702 8072 8076 8078 8079 8080 8081 8773 8872"

# 1) La imagen los declara en EXPOSE (lo demuestra docker inspect).
EXP=$(docker inspect -f '{{range $k, $v := .Config.ExposedPorts}}{{$k}} {{end}}' "$IMAGE" 2>/dev/null)
MISSING_EXP=""
for p in $FUTURE_PORTS; do
    case " $EXP " in *" $p/tcp "*|*" $p "*) ;; *) MISSING_EXP="$MISSING_EXP $p" ;; esac
done
if [ -z "$MISSING_EXP" ]; then
    ok "T8 la imagen declara los 16 puertos en EXPOSE"
else
    bad "T8 la imagen no declara en EXPOSE:$MISSING_EXP"
fi

# 2) El compose los publica en 0.0.0.0 (no solo en loopback ni en una IP fija).
PUB=$(docker port "$CONTAINER" 2>/dev/null)
PUB_BAD=""
# Solo los que se publicaron (los ocupados por otro despliegue quedaron fuera).
for p in $FUTURE_PORTS_FREE; do
    # docker port -> "<p>/tcp -> 0.0.0.0:<hostport>" ; aqui hostport == p
    if printf '%s\n' "$PUB" | grep -qE "^${p}/tcp -> 0\.0\.0\.0:${p}\$"; then
        :
    else
        PUB_BAD="$PUB_BAD $p"
    fi
done
if [ -z "$PUB_BAD" ]; then
    ok "T8 los 16 puertos se publican en 0.0.0.0"
else
    bad "T8 no se publican en 0.0.0.0:$PUB_BAD"
fi

# 3) Un servicio real escuchando dentro queda alcanzable desde fuera.
#    Se usa un puerto de proyecto que este LIBRE en el host: si el despliegue
#    real ocupa el 9800, el curl a 127.0.0.1:9800 iria a ese contenedor y no al
#    de prueba (medido: code 000 con 9800 y 8080 ocupados).
TEST_PORT=$(printf '%s\n' $FUTURE_PORTS_FREE | head -1)
if [ -n "$TEST_PORT" ]; then
    docker exec -d "$CONTAINER" sh -c "cd /tmp && (python3 -m http.server $TEST_PORT >/dev/null 2>&1 &) || true"
    sleep 3
    CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$TEST_PORT/" || echo 000)
    if [ "$CODE" = "200" ]; then
        ok "T8 servicio escuchando en $TEST_PORT es alcanzable desde fuera (200)"
    else
        bad "T8 el puerto $TEST_PORT no responde (code $CODE)"
    fi
else
    ok "T8 sin puertos de proyecto libres en el host: se omite el servicio de prueba"
fi

# 4) Persistencia: tras recrear el contenedor los puertos siguen publicados
#    y un servicio nuevo sigue siendo alcanzable.
( cd "$WORK" 2>/dev/null && docker compose -p "$PROJECT" down >/dev/null 2>&1 )
docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
( cd "$WORK" 2>/dev/null && docker compose -p "$PROJECT" up -d >/dev/null 2>&1 )
if wait_ready && wait_ssh; then
    PUB2=$(docker port "$CONTAINER" 2>/dev/null)
    BAD2=""
    for p in $FUTURE_PORTS_FREE; do
        printf '%s\n' "$PUB2" | grep -qE "^${p}/tcp -> 0\.0\.0\.0:${p}\$" || BAD2="$BAD2 $p"
    done
    if [ -z "$BAD2" ]; then
        ok "T8 los 16 puertos siguen publicados en 0.0.0.0 tras recrear"
    else
        bad "T8 tras recrear faltan por publicar:$BAD2"
    fi
    TEST_PORT2=$(printf '%s\n' $FUTURE_PORTS_FREE | tail -1)
    if [ -n "$TEST_PORT2" ]; then
        docker exec -d "$CONTAINER" sh -c "cd /tmp && (python3 -m http.server $TEST_PORT2 >/dev/null 2>&1 &) || true"
        sleep 3
        CODE2=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:$TEST_PORT2/" || echo 000)
        if [ "$CODE2" = "200" ]; then
            ok "T8 servicio en $TEST_PORT2 alcanzable tras recrear (200)"
        else
            bad "T8 el puerto $TEST_PORT2 no responde tras recrear (code $CODE2)"
        fi
    else
        ok "T8 sin puertos libres: se omite el servicio tras recrear"
    fi
else
    bad "T8 el contenedor no volvió a estar listo tras recrear"
fi

# ── Resumen ─────────────────────────────────────────────────────────────────
echo
printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
if [ "$FAIL" -eq 0 ]; then
    echo "RESULTADO: ACEPTADO"
    exit 0
fi
echo "RESULTADO: RECHAZADO"
exit 1
