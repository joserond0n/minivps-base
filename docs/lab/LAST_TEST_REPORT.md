# Informe de pruebas — último ciclo

**Fecha:** 2026-12-01 · **Imagen:** `minivps-base:selftest` (918 MB, Ubuntu 24.04 + CrowdSec 1.8.2)
**Comando reproducible:** ver `docs/lab/LAB_ARCHITECTURE.md` §«Cómo se prueba aquí».

## 1. Construcción (todo horneado, sin dependencias en el despliegue)

| Paso | Resultado |
|---|---|
| `docker build` | **EXIT=0** |
| Errores de `dpkg` | **0** |
| Fallos al instalar el hub | **0** |
| Tamaño final | 918 MB |

## 2. Hub horneado — disponible sin red

Arranque con `--network none`:

```
colecciones:   19
escenarios:    94
appsec-rules:  221
```

## 3. Primer arranque offline

```
[first-boot] marca aplicada: captcha.html
nginx: configuration file /etc/nginx/nginx.conf test is successful
[first-boot] OK — bouncer registrado, nginx recargado
Finished minivps-first-boot.service
```

Marcador `/var/lib/minivps/.provisioned` creado. **Cero** llamadas a `api.crowdsec.net`
(`journalctl -u crowdsec | grep -c api.crowdsec.net` → `0`).

## 3b. Estado final del contenedor limpio (imagen publicada)

```
habilitados: crowdsec · crowdsec-firewall-bouncer · nginx · minivps-first-boot
activos:     active · active · active · active
motor AppSec: 127.0.0.1:7422 escuchando
FATAL en el arranque: 0
peticiones a api.crowdsec.net: 0
```

## 3c. CI del repositorio (run 46576931801)

| Job | Resultado |
|---|---|
| Gate (gitleaks + preflight) | success |
| Construir y publicar (GHCR) | success |
| Prueba de humo (pull + arranque sin red + servicios + AppSec + hub) | success |

## 4. Bloqueo por decisión

| Acción | Respuesta |
|---|---|
| Petición normal | 200 |
| `cscli decisions add --ip 127.0.0.1 --type ban` | 403 (con página de marca) |
| `cscli decisions delete --ip 127.0.0.1` | 200 |
| Con firewall bouncer activo + ban | `000` (paquete descartado) |

## 5. Motor AppSec (CRS in-band)

| Payload | Respuesta |
|---|---|
| Normal | 200 |
| SQLi `UNION SELECT` | **403** |
| XSS `<script>alert(1)</script>` | **403** |
| Métricas | `Processed 6 · Blocked 2` |

Con CRS **out-of-band** (config por defecto): alertas `sql_injection 40 / xss 40 / lfi 40`
generadas, pero **sin bloqueo** — motivo por el que se usa `crs-inband`.

## 6. IP real del cliente

| Caso | `$remote_addr` | `via` |
|---|---|---|
| Borde directo, sin cabecera | IP del cliente | — |
| Proxy de confianza + `XFF: 203.0.113.77` | **203.0.113.77** | IP del proxy |
| Origen no confiable + `XFF: 198.51.100.9` | **IP del origen** (cabecera ignorada) | IP del origen |
| Dos saltos `203.0.113.77, 198.51.100.5` | **198.51.100.5** (primera no confiable) | IP del proxy |

## 7. Lo que NO se pudo verificar aquí

- Emisión real de Let's Encrypt (sin dominio público ni 80/443 abiertos).
- Captcha contra Google (requiere salida a Internet).
- Build ARM64 (host sin `binfmt_misc`).
