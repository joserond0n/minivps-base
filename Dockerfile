# syntax=docker/dockerfile:1.7
# Mini-VPS BASE — imagen autocontenida, liviana y de paquetes CONGELADOS.
#
# Principios (en este orden):
#   1. Autocontenida: todo se instala y configura en build; el despliegue no ejecuta
#      apt ni descarga nada.
#   2. Liviana: base fijada por digest, sin documentación/manuales/locales y sin
#      herramientas que solo sirven para construir.
#   3. Congelada: `apt-mark hold` sobre todo lo instalado y `unattended-upgrades`
#      enmascarado. Los paquetes NO se actualizan en el host: se reconstruye la
#      imagen cuando se decida, con un tag nuevo que se prueba antes.
#
# Consecuencia asumida y documentada en docs/adr/0004: sin parches automáticos,
# el sistema hereda los CVE conocidos de sus versiones. Es el precio de que un
# despliegue no se rompa por una actualización silenciosa.
FROM ubuntu@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b

ARG DEBIAN_FRONTEND=noninteractive
ARG TZ=America/Santo_Domingo
ARG APPSEC_MODE=inband
ARG FREEZE=1
ENV TZ=${TZ}

# ── 1. Recorte desde dpkg ────────────────────────────────────────────────────
# Excluir antes de instalar: así los paquetes no escriben nunca la documentación
# (más efectivo que borrarla después).
RUN printf 'path-exclude=/usr/share/doc/*\npath-exclude=/usr/share/man/*\npath-exclude=/usr/share/info/*\npath-exclude=/usr/share/locale/*\npath-exclude=/usr/share/zoneinfo/right/*\npath-include=/usr/share/doc/*/copyright\n' \
        > /etc/dpkg/dpkg.cfg.d/01-minivps-slim \
 && printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d \
 && chmod 0755 /usr/sbin/policy-rc.d

# ── 2. Paquetes base (mínimos) ───────────────────────────────────────────────
# Una sola política de logs: /etc/logrotate.d/nginx (14 días, `invoke-rc.d`) se
# elimina abajo porque choca con /etc/logrotate.d/minivps (logrotate rechaza
# entradas duplicadas para los mismos ficheros).
RUN apt-get update && apt-get install -y --no-install-recommends \
        systemd systemd-sysv dbus \
        nginx libnginx-mod-http-lua libnginx-mod-stream lua-cjson \
        curl ca-certificates gnupg lsb-release \
        openssl nftables procps iproute2 tar gzip logrotate \
        python3 openssh-server ufw \
        postgresql-client default-mysql-client zstd \
        certbot cron util-linux \
        build-essential lua5.1-dev liblua5.1-0-dev python3-yaml \
    && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /usr/share/doc/* /usr/share/man/* \
    && rm -f /etc/nginx/sites-enabled/default /etc/logrotate.d/nginx

# ── 3. CrowdSec + bouncers + Webmin ──────────────────────────────────────────
# El postinst consulta systemd por ruta absoluta: se sustituye el binario por un
# stub durante el build y se restaura al final (systemd ya está instalado). Webmin
# se instala aquí por el mismo motivo: su postinst también llama a systemctl.
#
# Webmin: su repositorio está firmado con una clave DSA-1024 que apt/gpgv modernos
# rechazan ("untrusted public key algorithm: dsa1024"). Se usa [trusted=yes] sobre
# HTTPS, que es la vía que documenta el propio vendor para este caso; la alternativa
# (tar.gz + setup.sh) no crea la unidad systemd que necesitamos.
RUN cp -a /usr/bin/systemctl /usr/bin/systemctl.real \
 && printf '#!/bin/sh\nexit 0\n' > /usr/bin/systemctl && chmod 0755 /usr/bin/systemctl \
 && curl -fsSL https://install.crowdsec.net | sh \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
        crowdsec crowdsec-nginx-bouncer crowdsec-firewall-bouncer-nftables \
 && echo "deb [trusted=yes] https://download.webmin.com/download/repository sarge contrib" \
        > /etc/apt/sources.list.d/webmin.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends webmin \
 && rm -rf /var/lib/apt/lists/* /var/cache/apt/*

# ── 4. Hub horneado (0 descargas en el despliegue) ──────────────────────────
COPY scripts/hub-manifest.txt /tmp/hub-manifest.txt
RUN cscli hub update >/dev/null 2>&1 || true \
 && cscli hub upgrade >/dev/null 2>&1 || true \
 && while read -r kind name; do \
        [ -z "$kind" ] || [ "${kind#\#}" != "$kind" ] && continue; \
        cscli "$kind" install "$name" >/dev/null 2>&1 || echo "AVISO: fallo $kind $name"; \
    done < /tmp/hub-manifest.txt \
 && rm -f /tmp/hub-manifest.txt

# ── 4b. Sin enrolamiento en la nube (si no, muere sin red) ──────────────────
COPY scripts/disable-console.py /usr/local/bin/disable-console.py
RUN cscli console disable >/dev/null 2>&1 || true; \
    python3 /usr/local/bin/disable-console.py; \
    rm -f /etc/crowdsec/online_api_credentials.yaml

# ── 5. Motor AppSec (in-band con CRS: bloquea en línea) ─────────────────────
ARG APPSEC_MODE
RUN cat > /etc/crowdsec/appsec-configs/crs-inband.yaml <<'EOF'
name: crowdsecurity/crs-inband
default_remediation: ban
inband_rules:
  - crowdsecurity/crs
EOF

COPY templates/acquis-appsec.yaml /etc/crowdsec/acquis.d/appsec.yaml
RUN if [ "$APPSEC_MODE" = "outofband" ]; then \
        sed -i 's|crowdsecurity/crs-inband|crowdsecurity/crs|' /etc/crowdsec/acquis.d/appsec.yaml; \
    fi \
 && python3 -c "import yaml; d=yaml.safe_load(open('/etc/crowdsec/acquis.d/appsec.yaml')); assert isinstance(d['appsec_configs'], list); print('[build] appsec ok:', d['appsec_configs'])"

# ── 6. nginx, sshd, ufw y plantillas ────────────────────────────────────────
COPY templates/nginx.conf    /etc/nginx/nginx.conf
COPY templates/site.conf.tpl /usr/local/share/minivps/site.conf.tpl
COPY templates/stream-postgres.conf.example /etc/nginx/stream.d/postgres.conf.example
COPY scripts/vps-add-service /usr/local/bin/vps-add-service
COPY scripts/vps-del-service /usr/local/bin/vps-del-service
COPY scripts/vps-admin-access /usr/local/bin/vps-admin-access
COPY scripts/first-boot.sh   /usr/local/bin/first-boot.sh
COPY scripts/ufw-setup.sh    /usr/local/bin/ufw-setup.sh
COPY scripts/log-guard.sh    /usr/local/bin/log-guard.sh
COPY scripts/storage-guard.sh /usr/local/bin/storage-guard.sh
COPY scripts/health-guard.sh /usr/local/bin/health-guard.sh
COPY scripts/selftest.sh     /usr/local/bin/selftest.sh
COPY scripts/cert.sh         /usr/local/bin/cert.sh
COPY scripts/cron-run        /usr/local/bin/cron-run
COPY scripts/cron-lint.sh    /usr/local/bin/cron-lint.sh
COPY scripts/cron-sync.sh    /usr/local/bin/cron-sync.sh
COPY scripts/cron-catchup.sh /usr/local/bin/cron-catchup.sh
COPY scripts/vnc-start.sh    /usr/local/bin/vnc-start.sh
COPY templates/minivps.crontab /usr/local/share/minivps/minivps.crontab
COPY templates/catchup.conf  /usr/local/share/minivps/catchup.conf
COPY scripts/alert.sh        /usr/local/bin/minivps-alert.sh
COPY templates/logrotate-minivps.conf   /etc/logrotate.d/minivps
COPY docs/operations/CRON.md            /usr/local/share/doc/minivps/CRON.md
COPY templates/journald-minivps.conf    /etc/systemd/journald.conf.d/90-minivps.conf
COPY systemd/minivps-first-boot.service /etc/systemd/system/minivps-first-boot.service
COPY systemd/minivps-ufw.service        /etc/systemd/system/minivps-ufw.service
COPY systemd/minivps-log-guard.service  /etc/systemd/system/minivps-log-guard.service
COPY systemd/minivps-log-guard.timer    /etc/systemd/system/minivps-log-guard.timer
COPY systemd/minivps-storage-guard.service /etc/systemd/system/minivps-storage-guard.service
COPY systemd/minivps-storage-guard.timer   /etc/systemd/system/minivps-storage-guard.timer
COPY systemd/minivps-health-guard.service  /etc/systemd/system/minivps-health-guard.service
COPY systemd/minivps-health-guard.timer    /etc/systemd/system/minivps-health-guard.timer
COPY systemd/minivps-selftest.service      /etc/systemd/system/minivps-selftest.service
COPY systemd/minivps-selftest.timer        /etc/systemd/system/minivps-selftest.timer
COPY systemd/minivps-cert-renew.service    /etc/systemd/system/minivps-cert-renew.service
COPY systemd/minivps-cert-renew.timer      /etc/systemd/system/minivps-cert-renew.timer
COPY systemd/minivps-cron-sync.service     /etc/systemd/system/minivps-cron-sync.service
COPY systemd/dropins/cron.conf             /etc/systemd/system/cron.service.d/10-minivps.conf
COPY systemd/minivps-alert@.service        /etc/systemd/system/minivps-alert@.service
# Drop-ins: sin ellos nginx y Webmin se quedan muertos (Restart=no de fábrica).
COPY systemd/dropins/nginx.conf                        /etc/systemd/system/nginx.service.d/10-minivps.conf
COPY systemd/dropins/webmin.conf                       /etc/systemd/system/webmin.service.d/10-minivps.conf
COPY systemd/dropins/crowdsec.conf                     /etc/systemd/system/crowdsec.service.d/10-minivps.conf
COPY systemd/dropins/crowdsec-firewall-bouncer.conf    /etc/systemd/system/crowdsec-firewall-bouncer.service.d/10-minivps.conf
COPY systemd/minivps-db-backup.service  /etc/systemd/system/minivps-db-backup.service
COPY systemd/minivps-db-backup.timer    /etc/systemd/system/minivps-db-backup.timer
COPY scripts/db-backup.sh               /usr/local/bin/db-backup.sh

RUN mkdir -p /etc/nginx/sites-available /etc/nginx/sites-enabled /etc/nginx/tls \
             /etc/nginx/realip.d /etc/nginx/stream.d /etc/nginx/modules /etc/nginx/conf.d \
             /var/www/html /var/log/nginx /var/lib/minivps /etc/minivps \
             /etc/minivps/logrotate.d /var/log/minivps-apps /var/log/journal \
             /srv /opt /home /etc/letsencrypt /etc/minivps/systemd.d \
 && printf '# Usuarios persistentes — formato: usuario:uid:shell\n# Se aplican en cada arranque (first-boot). Ejemplo:\n# deploysvc:1500:/bin/bash\n' > /etc/minivps/users.conf \
 && chmod 0644 /etc/minivps/users.conf \
 && chmod 0755 /usr/local/bin/*.sh /usr/local/bin/cron-run /usr/local/bin/vps-add-service /usr/local/bin/vps-del-service /usr/local/bin/vps-admin-access \
 && chmod 0644 /etc/logrotate.d/minivps /etc/systemd/journald.conf.d/90-minivps.conf \
 && mkdir -p /root/.ssh && chmod 0700 /root/.ssh \
 && ssh-keygen -A \
 && if grep -q '^port=' /etc/webmin/miniserv.conf; then \
        sed -i 's/^port=.*/port=10000/' /etc/webmin/miniserv.conf; \
    else echo 'port=10000' >> /etc/webmin/miniserv.conf; fi \
 && sed -i 's/^ssl=.*/ssl=1/' /etc/webmin/miniserv.conf \
 && printf 'PermitRootLogin prohibit-password\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' \
        > /etc/ssh/sshd_config.d/10-minivps.conf \
 && chmod 0600 /etc/ssh/sshd_config.d/10-minivps.conf \
 && mv -f /usr/bin/systemctl.real /usr/bin/systemctl \
 && rm -f /usr/sbin/policy-rc.d \
 && systemctl mask unattended-upgrades.service apt-daily.service apt-daily-upgrade.service \
 && systemctl mask fstrim.timer e2scrub_all.timer motd-news.timer apt-daily.timer apt-daily-upgrade.timer \
 && systemctl enable crowdsec crowdsec-firewall-bouncer nginx ssh webmin cron minivps-cron-sync.service minivps-first-boot.service minivps-ufw.service \
 && systemctl enable minivps-db-backup.timer logrotate.timer minivps-log-guard.timer minivps-storage-guard.timer \
                    minivps-health-guard.timer minivps-selftest.timer minivps-cert-renew.timer

# ── 7. Congelar y adelgazar ────────────────────────────────────────────────
# apt-mark hold: ningún «apt upgrade» toca lo instalado. Las fuentes se quedan,
# así se puede instalar algo a mano si hace falta; actualizar es reconstruir.
RUN if [ "$FREEZE" = "1" ]; then \
        apt-mark hold $(dpkg-query -W -f='${Package}\n' | grep -v '^$' | tr '\n' ' ') >/dev/null 2>&1 || true; \
    fi \
 && apt-get purge -y python3-yaml build-essential lua5.1-dev liblua5.1-0-dev >/dev/null 2>&1 || true \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/* /var/cache/apt/* /tmp/* /root/.cache \
           /usr/share/doc/* /usr/share/man/* /usr/share/locale/* \
 && find /var/log -type f -exec truncate -s 0 {} \; 2>/dev/null || true

# ── 8. Metadatos / salud ────────────────────────────────────────────────────
EXPOSE 80 443 22 10000
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1/nginx-health || exit 1

STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
