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

echo "== 4. Evidencias de laboratorio =="
if grep -qE "EXIT=0|403|200" docs/lab/LAST_TEST_REPORT.md 2>/dev/null; then
    ok "informe de pruebas con resultados"
else
    bad "el informe de pruebas no tiene resultados medidos"
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "RESULTADO: listo para publicar"
    exit 0
else
    echo "RESULTADO: $fail problema(s) — NO publicar"
    exit 1
fi
