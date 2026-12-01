# Playbook de respuesta a incidentes — Mini-VPS WAF

Aplicable cuando el incidente afecta al propio borde (nginx/CrowdSec) o a un servicio
publicado detrás de él. Base: NIST SP 800-61 + MITRE ATT&CK.

## 0. Metadatos

| Campo | Valor |
|---|---|
| Alcance | contenedor `minivps-base` y servicios publicados por él |
| Declara crisis | el propietario (AR Multiservices int. SRL) |
| Requiere aprobación | apagar el servicio, rotar certificados, reconstruir el contenedor |
| Evidencia volátil | memoria del proceso, conexiones activas, logs aún no rotados |

## 1. Preparación (antes)

- Volumen `crowdsec-data` montado y con backup.
- `cscli alerts list -o json` exportado a diario (cron del host, no del contenedor).
- Acceso de emergencia al host por consola del hipervisor (no solo SSH).

## 2. Detección y análisis

```bash
# ¿qué está pasando?
docker exec minivps-base cscli alerts list --limit 50
docker exec minivps-base cscli decisions list
docker exec minivps-base cscli metrics

# tráfico anómalo por sitio
docker exec minivps-base awk '{print $1}' /var/log/nginx/<sitio>.access.log \
  | sort | uniq -c | sort -rn | head
# errores 4xx/5xx por minuto
docker exec minivps-base awk '{print $9}' /var/log/nginx/<sitio>.access.log \
  | sort | uniq -c | sort -rn
```

Consultas útiles con `via=` (el peer TCP): si `$remote_addr` y `via` son iguales, no hay
proxy delante; si difieren, la IP recuperada por `real_ip` es la del cliente.

## 3. Contención (preservando evidencia)

Orden de volatilidad (RFC 3227): memoria → conexiones → logs → disco.

```bash
# 1) NO reiniciar el contenedor: se pierden memoria y conexiones.
# 2) Cortar la exposición sin destruir estado:
docker exec minivps-base bash -c 'i=iptables; nft list ruleset > /root/nft-antes.txt'
docker exec minivps-base cscli decisions add --ip <atacante> --duration 168h --reason incidente
# 3) Si hay que aislar del todo: quitar el port mapping del compose y recrear
#    (el contenedor se recrea pero los volúmenes se conservan).
```

**Nunca** reiniciar un contenedor sospechoso de compromiso antes de capturar estado.

## 4. Erradicación

- Si el compromiso es del borde: **reconstruir desde la imagen publicada** (no parchear a mano).
- Rotar: claves del captcha, certificados TLS, clave del bouncer
  (`cscli bouncers delete nginx-bouncer` + borrar `API_KEY` + reiniciar).
- Revisar que el `docker-compose.yml` no haya sido alterado (puertos, privilegios, volúmenes).

## 5. Recuperación

```bash
docker compose pull && docker compose up -d --force-recreate
docker exec minivps-base systemctl is-system-running
docker exec minivps-base nginx -t
curl -fsS http://127.0.0.1/nginx-health
```

Comprobar que las decisiones previas siguen (volumen de datos) y que el bouncer está
registrado con su clave.

## 6. Lecciones aprendidas

Registrar: vector, tiempo de detección, si CrowdSec lo detectó solo o hubo que actuar a mano,
y qué regla faltó. Si faltó una regla, se añade al manifiesto del hub y se reconstruye la
imagen — no se edita el contenedor en caliente.

## Escenarios frecuentes

| Escenario | Señal | Acción |
|---|---|---|
| Fuerza bruta SSH | `ssh-bf` en alerts | ya bloqueado por firewall bouncer; verificar `decisions list` |
| Escaneo/exploit web | `http-probing`, `appsec-*` | ban automático; revisar si el 403 aparece en el log |
| DDoS volumétrico | 429 masivos, latencia | limitar en el host (firewall/CDN), el contenedor solo mitiga a nivel HTTP |
| Falso positivo masivo | muchos 403 a IPs legítimas | revisar `cscli alerts list`, borrar decisiones, ajustar escenario |
| Motor AppSec caído | sitio sirve pero sin inspección | `systemctl status crowdsec`; con `passthrough` no se cae el sitio, pero **no hay WAF** |
