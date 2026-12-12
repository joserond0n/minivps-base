# Contribuir

## Ramas y commits

- `feat/<tema>`, `fix/<tema>`, `sec/<tema>`, `docs/<tema>`.
- Conventional Commits. Cuerpo obligatorio explicando **qué se midió**, no solo qué se cambió.
- Trailer de asistencia cuando aplique:
  `Assisted-by: Eli Agent (AR Multiservices int. SRL)`

## Antes de abrir un PR

0. **Lee `AGENTS.md`.** Contiene las lecciones medidas de este repositorio: errores que ya
   se cometieron una vez y no deben repetirse. Si descubres una nueva, **añádela ahí** en el
   mismo PR.

1. **Replicar el gate en local** (no hay CI que sustituya esto):

   ```bash
   ./scripts/preflight_publish.sh
   docker build -t minivps-base:test .
   ```

2. Probar la imagen **de verdad**, con la suite de aceptación:

   ```bash
   bash scripts/acceptance-lab.sh --image minivps-base:test
   # debe imprimir:  RESULTADO: ACEPTADO
   ```

   Sin `RESULTADO: ACEPTADO`, el PR no está listo.
3. Si tocas el hub, actualiza `scripts/hub-manifest.txt` y reconstruye.
4. Si tocas nginx, `nginx -t` dentro del contenedor.

## Qué NO se acepta

- Secretos, claves o certificados en el repositorio (gitleaks lo bloquea).
- `REALIP_TRUSTED=0.0.0.0/0`.
- Publicar el LAPI (8080) o el motor AppSec (7422).
- Añadir dependencias de red al **primer arranque**: la imagen debe seguir siendo
  autocontenida.

## Estilo de documentación

- Español, frases cortas, sin adornos.
- Distinguir siempre **medido** de **esperado**. Si no se ejecutó, se dice.
- Cada decisión con su concesión: si algo se acepta por un motivo, se escribe el motivo.
