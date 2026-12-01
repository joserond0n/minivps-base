# /etc/nginx/sites-available/<servicio>.conf
# Plantilla de publicación. Copiar a sites-available, ajustar y:
#   ln -s /etc/nginx/sites-available/<servicio>.conf /etc/nginx/sites-enabled/
#   nginx -t && systemctl reload nginx
#
# Variables que sustituye `vps-add-service`:
#   __NAME__      nombre corto del servicio (p. ej. odoo)
#   __DOMAIN__    dominio público (p. ej. erp.cliente.com)
#   __UPSTREAM__  host:puerto interno (127.0.0.1:9800 o nombre-de-contenedor:9800)
#   __MAXBODY__   tamaño máximo de subida (p. ej. 256m)

# ── HTTP: solo reto ACME y redirección a HTTPS ───────────────────────────────
server {
    listen      80;
    listen      [::]:80;
    server_name __DOMAIN__;

    # Let's Encrypt HTTP-01: se sirve desde disco, nunca se proxya.
    location ^~ /.well-known/acme-challenge/ {
        root /var/www/html;
        allow all;
        default_type "text/plain";
        try_files $uri =404;
    }

    location / {
        return 301 https://$host$request_uri;
    }
}

# ── HTTPS: reverse proxy del servicio ────────────────────────────────────────
server {
    # nginx 1.24 (el de Ubuntu 24.04) NO acepta la directiva «http2 on;»:
    # se declara en el listen. Si algún día se sube a ≥1.25.1, mover a «http2 on;».
    listen      443 ssl http2;
    listen      [::]:443 ssl http2;
    server_name __DOMAIN__;

    ssl_certificate     /etc/nginx/tls/__NAME__.crt;
    ssl_certificate_key /etc/nginx/tls/__NAME__.key;
    # Descomentar solo si cert.sh generó el chain (si no existe, nginx no arranca):
    #ssl_trusted_certificate /etc/nginx/tls/__NAME__.chain.crt;

    # FIX 5: HSTS solo aquí (en http{} se emitía también por HTTP plano)
    add_header Strict-Transport-Security "max-age=31536000" always;
    add_header X-Content-Type-Options    "nosniff" always;
    add_header X-Frame-Options           "SAMEORIGIN" always;
    add_header Referrer-Policy           "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy        "geolocation=(), microphone=(), camera=()" always;

    client_max_body_size __MAXBODY__;

    # CrowdSec evalúa esta petición automáticamente: el bouncer Lua se engancha en
    # conf.d/crowdsec_nginx.conf con un access_by_lua_block global. No se incluye nada aquí.

    # Cubeta anti-abuso por IP (las zonas se declaran en nginx.conf)
    limit_conn conn_limit_per_ip 30;

    access_log /var/log/nginx/__NAME__.access.log main;
    error_log  /var/log/nginx/__NAME__.error.log warn;

    # ── Reversa ─────────────────────────────────────────────────────────────
    location / {
        proxy_pass         http://__UPSTREAM__;
        proxy_http_version 1.1;

        proxy_set_header Host              $host;
        # $remote_addr ya es la IP real del cliente (real_ip). Se envía esa y no la
        # cadena $proxy_add_x_forwarded_for, que reenviaría cabeceras que el atacante
        # puede falsificar y envenenaría los logs de la aplicación.
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $remote_addr;
        proxy_set_header X-Forwarded-Port  $server_port;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host  $host;
        proxy_set_header Upgrade           $http_upgrade;
        proxy_set_header Connection        $connection_upgrade;

        proxy_connect_timeout 10s;
        proxy_send_timeout    300s;
        proxy_read_timeout    300s;
        proxy_buffering       off;          # necesario para websockets y streaming

        # No envenenar la caché con respuestas de error del backend
        proxy_intercept_errors off;
    }

    # Healthcheck del propio nginx (no toca el backend)
    location = /nginx-health {
        access_log off;
        add_header Content-Type text/plain;
        return 200 "ok\n";
    }
}

# WebSocket upgrade condicional (requerido por el mapeo de arriba)
map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
