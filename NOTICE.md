# AVISO

**minivps-base** — Mini-VPS con nginx como reverse proxy único y CrowdSec.

Titular: **AR Multiservices int. SRL** · Contacto: anibal.shadow@gmail.com

## Autoría y asistencia

Diseño, implementación y documentación realizados por **J. Aníbal Rondón** (AR Multiservices
int. SRL) con la asistencia del agente **Eli Agent** (AR Multiservices int. SRL).

El alcance concreto de esa asistencia —qué generó el agente, qué validó una persona y qué
quedó sin verificar— está en [`docs/AI_ASSISTANCE.md`](docs/AI_ASSISTANCE.md). No se reclama
autoría humana sobre lo que produjo el agente, ni autoría del agente sobre las decisiones de
negocio y la aceptación de riesgos, que son del titular.

## Componentes de terceros

| Componente | Licencia | Uso |
|---|---|---|
| nginx | BSD-2-Clause | servidor y reverse proxy |
| CrowdSec | MIT | detección, decisiones y motor AppSec |
| Reglas y escenarios del hub de CrowdSec | MIT / según cada paquete | detección |
| Ubuntu 24.04 (base) | varias (mayoritariamente libre) | sistema operativo |
| lua-cjson, libnginx-mod-http-lua | MIT / BSD | soporte del bouncer Lua |

Las marcas, nombres comerciales y logotipos citados (CrowdSec, nginx, Ubuntu, Google
reCAPTCHA) pertenecen a sus titulares y se usan solo de forma descriptiva.

## Uso

Uso interno y despliegues de AR Multiservices int. SRL y sus clientes. No se concede licencia
de redistribución sin autorización escrita del titular.
