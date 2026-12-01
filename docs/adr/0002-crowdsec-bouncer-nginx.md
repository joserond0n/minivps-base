# ADR-0002 — CrowdSec + bouncer de nginx (y no otro WAF)

**Estado:** aceptada · **Fecha:** 2026-12-01

## Contexto

Se necesita bloquear por IP a quien ataca, con detección basada en logs y sin depender de
un panel externo. Se evaluó **open-appsec** (WAF con ML) y se descartó por decisión del
propietario: se prefiere un motor de reputación con bouncer en nginx.

## Decisión

- `crowdsec` como motor (LAPI en `127.0.0.1:8080`).
- `crowdsec-nginx-bouncer` (Lua) para HTTP: decisión `ban` → **403**, `captcha` → página.
- `crowdsec-firewall-bouncer-nftables` para bloqueo a nivel de paquete (SSH).
- Motor **AppSec interno** (`source: appsec`, `127.0.0.1:7422`) con **CRS in-band** para que
  SQLi/XSS/LFI se corten en línea.

## Evidencia

| Prueba | Resultado |
|---|---|
| Decisión `ban` sobre la IP | 403 |
| Al retirarla | 200 |
| SQLi (`UNION SELECT`) | 403 |
| XSS (`<script>`) | 403 |
| Métricas AppSec | `Processed 6 · Blocked 2` |

## Concesiones

- El bouncer Lua se engancha **globalmente** desde `conf.d/crowdsec_nginx.conf`: no hay que
  tocar los sites, pero tampoco se puede excluir un site sin editar ese fichero.
- `CACHE_EXPIRATION=1` (minuto): una decisión nueva tarda hasta ~1 min en aplicarse.
- Con el firewall bouncer activo, un ban corta el paquete antes de llegar a nginx: curl
  devuelve `000` en lugar de la página 403. Para ver la página hay que detenerlo.

## Descartado

- **open-appsec**: funcionaba (attachment precompilado para `1.24.0-2ubuntu7`, modelo
  *Advanced V1.0*), pero el propietario eligió CrowdSec. La integración queda documentada
  por si se quiere recuperar: colección `openappsec/openappsec` ya instalada y acquis para
  `/var/log/nano_agent/cp-nano-http-transaction-handler.log*`.
- **ModSecurity/CRS por separado**: redundante con el motor AppSec de CrowdSec, y dos WAF en
  serie duplican coste y se pisan.
