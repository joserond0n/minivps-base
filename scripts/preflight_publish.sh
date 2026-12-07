#!/usr/bin/env bash
# preflight_publish.sh — gate previo a publicar el repositorio.
# No publica nada: comprueba que lo publicado será defendible.
set -uo pipefail
fail=0
ok()   { printf '  \033[32mOK\033[0m   %s\n' "$*"; }
bad()  { printf '  \033[31mFALLA\033[0m %s\n' "$*"; fail=$((fail+1)); }
warn() { printf '  \033[33mAVISO\033[0m %s\n' "$*"; }

echo "== 1. Documentación obligatoria =="
for f in README.md SECURITY.md CHANGELOG.md CONTRIBUTING.md NOTICE.md \
         docs/threat-model.md docs/deployment/README.md docs/operations/RUNBOOK.md \
         docs/lab/LAB_ARCHITECTURE.md docs/lab/LAST_TEST_REPORT.md docs/AI_ASSISTANCE.md; do
    [ -s "$f" ] && ok "$f" || bad "$f ausente o vacío"
done
[ -d docs/adr ] && [ "$(ls -1 docs/adr/*.md 2>/dev/null | wc -l)" -ge 3 ] \
    && ok "docs/adr (>=3)" || bad "docs/adr incompleto"

echo "== 2. Higiene de secretos =="
if command -v gitleaks >/dev/null; then
    if gitleaks detect --no-banner --redact -s . >/dev/null 2>&1; then ok "gitleaks sin hallazgos"
    else bad "gitleaks encontró secretos"; fi
else
    warn "gitleaks no instalado: no se puede verificar (instalar antes de publicar)"
fi
# Patrones que nunca deben aparecer: claves de captcha con valor
if grep -rInE "SECRET_KEY=[A-Za-z0-9_-]{20,}|6L[0-9A-Za-z_-]{30,}" --include='*' . 2>/dev/null | grep -v '\.git/' | head -3 | grep -q .; then
    bad "posible clave de captcha en el árbol"
else
    ok "sin claves de captcha en el árbol"
fi
[ -f .env ] && bad ".env presente en el árbol de trabajo (debe estar ignorado y no versionarse)" || ok "sin .env"
if grep -q '^REALIP_TRUSTED=0\.0\.0\.0/0' .env.example 2>/dev/null; then
    bad "REALIP_TRUSTED=0.0.0.0/0 en el ejemplo (permite spoofing)"
else
    ok "REALIP_TRUSTED sin comodín inseguro"
fi

echo "== 3. Artefactos =="
for f in Dockerfile docker-compose.yml scripts/first-boot.sh scripts/vps-add-service \
         scripts/vps-del-service scripts/vps-admin-access scripts/hub-manifest.txt scripts/disable-console.py \
         scripts/acceptance-lab.sh \
         templates/nginx.conf templates/site.conf.tpl templates/stream-postgres.conf.example \
         templates/acquis-appsec.yaml systemd/minivps-first-boot.service \
         systemd/minivps-ufw.service; do
    [ -s "$f" ] && ok "$f" || bad "$f ausente"
done
bash -n scripts/first-boot.sh 2>/dev/null && ok "first-boot.sh sintaxis" || bad "first-boot.sh sintaxis"
bash -n scripts/vps-add-service 2>/dev/null && ok "vps-add-service sintaxis" || bad "vps-add-service sintaxis"
bash -n scripts/vps-del-service 2>/dev/null && ok "vps-del-service sintaxis" || bad "vps-del-service sintaxis"
bash -n scripts/vps-admin-access 2>/dev/null && ok "vps-admin-access sintaxis" || bad "vps-admin-access sintaxis"
bash -n scripts/ufw-setup.sh 2>/dev/null && ok "ufw-setup.sh sintaxis" || bad "ufw-setup.sh sintaxis"
grep -q 'CONF_VERSION' scripts/ufw-setup.sh \
    && ok "ufw con versión de reglas (no se queda en la marca vieja)" || bad "ufw sin CONF_VERSION: no reaplicará puertos nuevos"
python3 -c "import yaml,sys; yaml.safe_load(open('templates/acquis-appsec.yaml'))" 2>/dev/null \
    && ok "acquis-appsec.yaml es YAML válido" || bad "acquis-appsec.yaml inválido"

echo "== 3b. Contratos que ya se rompieron una vez =="
# Sin PassEnvironment el entorno del compose no llega a las unidades (ADR-0005).
grep -q '^PassEnvironment=.*REALIP_TRUSTED' systemd/minivps-first-boot.service \
    && ok "first-boot: PassEnvironment" || bad "first-boot: falta PassEnvironment (el entorno no llegará)"
grep -q '^PassEnvironment=.*UFW_ADMIN_IP' systemd/minivps-first-boot.service \
    && ok "first-boot: PassEnvironment UFW (ADMIN_IP)" || bad "first-boot sin UFW_ADMIN_IP: ufw-setup abrirá los puertos a cualquiera"
grep -q '^PassEnvironment=.*SSH_ALLOW_PASSWORD' systemd/minivps-first-boot.service \
    && ok "first-boot: PassEnvironment SSH" || bad "first-boot: SSH_ALLOW_PASSWORD sin PassEnvironment"
grep -q '^PassEnvironment=.*UFW_ADMIN_IP' systemd/minivps-ufw.service \
    && ok "ufw: PassEnvironment" || bad "ufw: falta PassEnvironment"
# La superficie nginx que se documenta debe existir en la imagen.
grep -q 'stream.d/\*\.conf' templates/nginx.conf \
    && ok "nginx.conf incluye stream.d" || bad "nginx.conf no incluye stream.d/*.conf"
grep -q 'include /etc/nginx/sites-enabled' templates/nginx.conf \
    && ok "nginx.conf incluye sites-enabled" || bad "nginx.conf no incluye sites-enabled"
grep -q 'libnginx-mod-stream' Dockerfile \
    && ok "Dockerfile instala el módulo stream" || bad "Dockerfile sin libnginx-mod-stream"
grep -q 'install -y --no-install-recommends webmin' Dockerfile \
    && ok "Dockerfile instala webmin" || bad "Dockerfile sin webmin"
grep -qE '^EXPOSE .*10000' Dockerfile \
    && ok "Dockerfile expone 10000" || bad "Dockerfile no expone 10000"
grep -q 'port=10000' Dockerfile \
    && ok "miniserv fijado en 10000" || bad "miniserv sin port=10000"
grep -q '10000' scripts/ufw-setup.sh \
    && ok "ufw contempla 10000" || bad "ufw no abre 10000 (webmin inalcanzable)"
grep -q '"10000:10000"' docker-compose.bridge.yml \
    && ok "compose publica 10000 en 0.0.0.0" || bad "compose sin 10000:10000 (no aparece en docker ps)"
grep -q '"9809:22"' docker-compose.bridge.yml \
    && ok "compose publica SSH en 9809" || bad "compose sin 9809:22"

echo "== 3c. Estado persistente y acceso (fallos reales ya ocurridos) =="
# Recrear el contenedor (lo hace install-minivps.sh) borraba todo lo que no
# estuviera en un volumen: sitios, claves SSH, Webmin, backups. Estos checks
# impiden reintroducir el fallo aunque alguien reescriba el compose.
VOLS="minivps-home minivps-srv minivps-opt minivps-varlog crowdsec-data minivps-state varlib-postgresql varlib-mysql varlib-redis crowdsec-etc nginx-tls minivps-letsencrypt nginx-sites nginx-sites-enabled nginx-realip www minivps-etc minivps-backups ssh-keys webmin-etc webmin-var"
for f in docker-compose.yml docker-compose.bridge.yml; do
    missing=""
    for v in $VOLS; do
        grep -qE "^[[:space:]]+- ${v}:" "$f" || missing="$missing $v"
    done
    [ -z "$missing" ] && ok "$f declara los 21 volúmenes de estado (22 montajes)" \
        || bad "$f sin volúmenes:$missing (se pierde al recrear)"
    grep -qE '^[[:space:]]+- \./keys:/etc/minivps/keys:ro' "$f" \
        && ok "$f monta keys/ (acceso SSH documentado)" \
        || bad "$f no monta ./keys: el paso 2 del README no hace nada"
done
grep -q '/etc/minivps/keys/authorized_keys' scripts/first-boot.sh \
    && ok "first-boot registra las claves de keys/" \
    || bad "first-boot no lee keys/authorized_keys (login dará Permission denied)"
# Si la unidad se condiciona a la marca, no vuelve a ejecutarse y una clave añadida
# después no se registra nunca: el login sigue fallando en un contenedor "ya bueno".
# Se ignora el comentario que documenta el porqué (menciona la condición a propósito).
grep -vE '^[[:space:]]*#' systemd/minivps-first-boot.service | grep -q 'ConditionPathExists=.*provisioned' \
    && bad "first-boot condicionado a .provisioned: no registrará claves nuevas" \
    || ok "first-boot corre en cada arranque y respeta la marca por dentro"
grep -q 'keys/authorized_keys' scripts/install-minivps.sh \
    && ok "instalador crea keys/authorized_keys" \
    || bad "instalador no crea keys/ (bind sin origen)"
[ -s scripts/acceptance-lab.sh ] && ok "suite de aceptación presente" \
    || bad "falta scripts/acceptance-lab.sh (no hay prueba reproducible)"
bash -n scripts/acceptance-lab.sh 2>/dev/null && ok "acceptance-lab.sh sintaxis" \
    || bad "acceptance-lab.sh sintaxis"
grep -q 'SEED_KEYS_NOT_REQUIRED' scripts/first-boot.sh && bad "marcador de prueba en first-boot" || true

echo "== 3d. Logs y retención (desbordamiento de disco) =="
# Medido: la imagen traía /etc/logrotate.d/* sin el binario logrotate, así que
# nada rotaba; journald sin política (sin retención temporal); y /var/log/journal
# fuera de volumen. Estos checks impiden volver a ese estado.
grep -q 'tar gzip logrotate' Dockerfile \
    && ok "Dockerfile instala logrotate" || bad "Dockerfile sin logrotate: las políticas no se ejecutan"
grep -q 'systemctl enable .*logrotate.timer' Dockerfile \
    && ok "Dockerfile activa logrotate.timer" || bad "logrotate.timer no se activa"
grep -q 'systemctl enable .*minivps-log-guard.timer' Dockerfile \
    && ok "Dockerfile activa la guardia de logs" || bad "minivps-log-guard.timer no se activa"
grep -q 'rm -f .*/etc/logrotate.d/nginx' Dockerfile \
    && ok "elimina la política duplicada de nginx (14 días)" || bad "dos políticas para los mismos logs: logrotate las rechaza"
for f in templates/logrotate-minivps.conf templates/journald-minivps.conf \
         scripts/log-guard.sh systemd/minivps-log-guard.service systemd/minivps-log-guard.timer; do
    [ -s "$f" ] && ok "$f" || bad "$f ausente"
done
bash -n scripts/log-guard.sh 2>/dev/null && ok "log-guard.sh sintaxis" || bad "log-guard.sh sintaxis"
grep -q 'rotate 90' templates/logrotate-minivps.conf \
    && ok "política de rotación: 90 días" || bad "política de rotación sin 90 días"
grep -q '^MaxRetentionSec=' templates/journald-minivps.conf \
    && ok "journald con retención temporal" || bad "journald sin MaxRetentionSec"
grep -q '^SystemMaxUse=' templates/journald-minivps.conf \
    && ok "journald con tope de espacio" || bad "journald sin SystemMaxUse (crece sin límite)"
for f in docker-compose.yml docker-compose.bridge.yml; do
    grep -q 'minivps-varlog:/var/log' "$f" \
        && ok "$f persiste el journal y todos los logs" || bad "$f: /var/log sin volumen (se pierde al recrear)"
    grep -q 'minivps-home:/home' "$f" \
        && ok "$f persiste /home (usuarios futuros)" || bad "$f: /home sin volumen"
    grep -q 'minivps-srv:/srv' "$f" \
        && ok "$f persiste /srv (proyectos)" || bad "$f: /srv sin volumen"
    grep -q 'minivps-opt:/opt' "$f" \
        && ok "$f persiste /opt (aplicaciones)" || bad "$f: /opt sin volumen"
    grep -q 'LOG_RETENTION_DAYS' "$f" \
        && ok "$f: retención configurable" || bad "$f sin LOG_RETENTION_DAYS"
    grep -q 'STORAGE_BUDGET_MB' "$f" \
        && ok "$f: presupuesto de datos" || bad "$f sin STORAGE_BUDGET_MB"
done
# /var/lib entero NO se monta: contiene dpkg y systemd (la imagen dejaría de
# actualizarse). Se monta /var/lib/<servicio>.
grep -qE '^[[:space:]]+- (varlib-varlib|minivps-varlib):/var/lib[[:space:]]*$' docker-compose.yml \
    && bad "docker-compose.yml monta /var/lib entero: congela dpkg y rompe la actualización" \
    || ok "/var/lib no se monta entero (correcto)"
for f in scripts/state-audit.sh scripts/storage-guard.sh scripts/migrate-state.sh \
         systemd/minivps-storage-guard.service systemd/minivps-storage-guard.timer; do
    [ -s "$f" ] && ok "$f" || bad "$f ausente"
done
bash -n scripts/state-audit.sh 2>/dev/null && ok "state-audit.sh sintaxis" || bad "state-audit.sh sintaxis"
bash -n scripts/storage-guard.sh 2>/dev/null && ok "storage-guard.sh sintaxis" || bad "storage-guard.sh sintaxis"
grep -q 'ensure_users' scripts/first-boot.sh \
    && ok "first-boot recrea usuarios desde users.conf" || bad "usuarios no persistentes: sin ensure_users"
grep -q '/etc/minivps/users.conf' Dockerfile \
    && ok "users.conf se siembra en la imagen" || bad "users.conf sin semilla"
grep -q 'minivps-storage-guard.timer' Dockerfile \
    && ok "Dockerfile activa la guardia de datos" || bad "storage-guard.timer no se activa"
grep -q 'T8 · usuarios futuros' scripts/acceptance-lab.sh \
    && ok "suite con T8 (usuarios)" || bad "la suite no prueba usuarios futuros"
grep -q 'T9 · presupuesto' scripts/acceptance-lab.sh \
    && ok "suite con T9 (presupuesto)" || bad "la suite no prueba el presupuesto"
[ -s docs/adr/0010-persistencia-raices-fhs.md ] \
    && ok "ADR-0010 de raíces persistentes" || bad "falta ADR-0010"

echo "== 3e. Estabilidad y automatización (sin cron) =="
# Medido: nginx y Webmin venían con Restart=no; si morían, el contenedor seguía
# "arriba" con la web caída. Y `cert.sh` se anunciaba en README sin existir.
grep -q 'Restart=always' systemd/dropins/nginx.conf \
    && ok "nginx: drop-in con Restart=always" || bad "nginx sin Restart=always (se queda muerto)"
grep -q 'Restart=always' systemd/dropins/webmin.conf \
    && ok "webmin: drop-in con Restart=always" || bad "webmin sin Restart=always"
grep -q 'OnFailure=minivps-alert@%n.service' systemd/dropins/nginx.conf \
    && ok "OnFailure declarado (fallo persistente)" || bad "sin OnFailure: los fallos no dejan rastro"
for f in scripts/health-guard.sh scripts/selftest.sh scripts/cert.sh scripts/alert.sh \
         systemd/minivps-health-guard.service systemd/minivps-health-guard.timer \
         systemd/minivps-selftest.service systemd/minivps-selftest.timer \
         systemd/minivps-cert-renew.service systemd/minivps-cert-renew.timer \
         systemd/minivps-alert@.service; do
    [ -s "$f" ] && ok "$f" || bad "$f ausente"
done
for f in scripts/health-guard.sh scripts/selftest.sh scripts/cert.sh scripts/alert.sh; do
    bash -n "$f" 2>/dev/null && ok "sintaxis $(basename "$f")" || bad "sintaxis $(basename "$f")"
done
grep -q 'certbot' Dockerfile && ok "certbot en la imagen" || bad "certbot ausente: cert.sh no puede emitir"
grep -q 'minivps-health-guard.timer' Dockerfile && ok "health-guard.timer se habilita" || bad "health-guard.timer no se habilita"
grep -q 'minivps-selftest.timer' Dockerfile && ok "selftest.timer se habilita" || bad "selftest.timer no se habilita"
grep -q 'minivps-cert-renew.timer' Dockerfile && ok "cert-renew.timer se habilita" || bad "cert-renew.timer no se habilita"
grep -q 'systemctl mask .*motd-news.timer' Dockerfile && ok "timers inútiles enmascarados" || bad "timers inútiles activos"
grep -q 'apply_systemd_dropins' scripts/first-boot.sh \
    && ok "drop-ins del operador se reinstalan al arrancar" || bad "drop-ins del operador se pierden"
grep -q 'minivps-letsencrypt:/etc/letsencrypt' docker-compose.yml \
    && ok "estado de certbot persistente" || bad "/etc/letsencrypt sin volumen: la renovación se pierde"
grep -q 'T10 · autocuración' scripts/acceptance-lab.sh && ok "suite con T10" || bad "la suite no prueba autocuración"
grep -q 'T11 · autodiagnóstico' scripts/acceptance-lab.sh && ok "suite con T11" || bad "la suite no prueba autodiagnóstico"
grep -q 'T12 · certificados' scripts/acceptance-lab.sh && ok "suite con T12" || bad "la suite no prueba certificados"
[ -s docs/adr/0011-estabilidad-automatizacion.md ] \
    && ok "ADR-0011 de estabilidad" || bad "falta ADR-0011"
# Cron gestionado (ADR-0012, sustituye al «sin cron» de ADR-0011): existe, pero
# con dueño por trabajo, lock, catch-up y lint. Un cron crudo sigue siendo un fallo.
grep -qE '(^|[[:space:]])cron([[:space:]]|\\|$)' Dockerfile \
    && ok "cron instalado como capa gestionada (ADR-0012)" || bad "cron ausente: cron-run no tendría planificador"
grep -q 'Restart=always' systemd/dropins/cron.conf 2>/dev/null \
    && ok "cron con Restart=always (no muere en silencio)" || bad "cron sin Restart=always: muere y nadie lo nota"
[ -x scripts/cron-lint.sh ] && ok "cron-lint.sh presente y ejecutable" || bad "falta el lint: un crontab roto se instalaría"
grep -q 'cron-sync.sh' systemd/minivps-cron-sync.service 2>/dev/null \
    && ok "crontab reaplicado en cada arranque" || bad "el crontab no sobrevive a recrear el contenedor"
grep -q 'cron-catchup' templates/minivps.crontab 2>/dev/null \
    && ok "@reboot catch-up declarado" || bad "sin catch-up: lo vencido durante una parada se pierde"
grep -q 'minivps-cron-sync.service' Dockerfile \
    && ok "cron-sync habilitado en la imagen" || bad "cron-sync no se habilita"
grep -q 'flock' scripts/cert.sh \
    && ok "cert.sh con exclusión mutua (timer vs cron)" || bad "cert renew sin lock: doble renovación y doble gasto de cuota"
grep -q 'T13 · cron' scripts/acceptance-lab.sh \
    && ok "suite con T13 (cron)" || bad "la suite no prueba cron"
[ -s docs/adr/0012-cron-gestionado.md ] \
    && ok "ADR-0012 de cron gestionado" || bad "falta ADR-0012"
[ -s docs/operations/CRON.md ] \
    && ok "runbook de cron" || bad "falta docs/operations/CRON.md"
grep -q 'max-size' docker-compose.bridge.yml \
    && ok "bridge: logs de Docker con tope" || bad "bridge sin logging: json-file crece sin límite"
grep -q 'var/log/minivps-apps' scripts/vps-add-service \
    && ok "vps-add-service asigna directorio y cuota de logs" || bad "proyectos nuevos sin cuota de logs"
grep -q 'T7 · logs' scripts/acceptance-lab.sh \
    && ok "suite con T7 (logs)" || bad "la suite no prueba la rotación"
[ -s docs/adr/0009-logs-retencion-90-dias.md ] \
    && ok "ADR-0009 de logs" || bad "falta ADR-0009"

echo "== 4. Evidencias de laboratorio =="
if grep -qE "EXIT=0|403|200" docs/lab/LAST_TEST_REPORT.md 2>/dev/null; then
    ok "informe de pruebas con resultados"
else
    bad "el informe de pruebas no tiene resultados medidos"
fi
# Un informe sin la salida de la suite no es evidencia: es una narración.
grep -q 'RESULTADO: ACEPTADO' docs/lab/LAST_TEST_REPORT.md 2>/dev/null \
    && ok "informe con veredicto de la suite de aceptación" \
    || bad "el informe no incluye 'RESULTADO: ACEPTADO' de acceptance-lab.sh"
grep -qE 'PASS=[0-9]+' docs/lab/LAST_TEST_REPORT.md 2>/dev/null \
    && ok "informe con conteo PASS/FAIL real" \
    || bad "falta el conteo PASS/FAIL (no hay números que verificar)"

echo
if [ "$fail" -eq 0 ]; then
    echo "RESULTADO: listo para publicar"
    exit 0
else
    echo "RESULTADO: $fail problema(s) — NO publicar"
    exit 1
fi
