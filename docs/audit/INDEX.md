# Índice de auditoría — minivps-base

<sub>Generado por `scripts/audit-index.sh` el 2026-12-12T12:16:31Z. **No editar a mano.**</sub>

| Commit | Rama | PASA | FALLA | Riesgo declarado | N/A | No verificable |
|---|---|---|---|---|---|---|
| `047a22b` | `chore/audit-index` | 15 | 0 | 2 | 0 | 0 |

## Controles

| ID | Control | Resultado | Evidencia |
|---|---|---|---|
| A-01 | Historial versionado con SHA | PASA | `047a22b` en `chore/audit-index` (3 ficheros sin commit) |
| A-02 | Ficheros de gobernanza presentes | PASA | AGENTS.md presente |
| A-03 | Política de seguridad publicada | PASA | SECURITY.md §riesgos aceptados |
| A-04 | Modelo de amenazas | PASA | docs/threat-model.md |
| A-05 | Decisiones de arquitectura registradas (ADR) | PASA | 7 ADR |
| B-01 | Credenciales en el árbol (gitleaks) | PASA | 0 hallazgos |
| B-02 | Secretos fuera del control de versiones | PASA | .env en .gitignore |
| C-01 | Análisis estático (semgrep/bash) | PASA | 0 hallazgos |
| C-02 | Misconfiguración/secretos (trivy) | riesgo declarado | 1 CRITICAL/HIGH; ver SECURITY.md |
| D-01 | Suite de aceptación ejecutada | PASA | PASS=13 FAIL=0 |
| D-02 | Informe de pruebas con salida real | PASA | docs/lab/LAST_TEST_REPORT.md |
| E-01 | Imagen identificable por digest | PASA | `sha256:529e87ddf6bb2b3d19f…` |
| E-02 | Contenedor no ejecuta como root | riesgo declarado | exige privileged; ver SECURITY.md §1 |
| F-01 | Runbook de operación | PASA | docs/operations/RUNBOOK.md |
| F-02 | Procedimiento de respuesta a incidentes | PASA | docs/incident-response/PLAYBOOK.md |
| F-03 | Procedimiento de despliegue y rollback | PASA | docs/deployment/ |
| F-04 | Autoría y asistencia de IA declaradas | PASA | AI_ASSISTANCE.md + NOTICE.md |

## Riesgos declarados

Los riesgos aceptados viven en `SECURITY.md` y **los firma el propietario**, no el agente.
Un agente mide y reporta; no decide riesgo. Referencias en SECURITY.md: 7.

## Anexos

- `evidence/gates.md` — salida cruda de los gates
- `evidence/tests.md` — salida de la suite de aceptación
- `evidence/supply.md` — imagen y digest

## Lo que este índice NO demuestra

Medición técnica fechada. No sustituye a un informe de auditoría firmado, ni a la
categorización de datos, ni al análisis de riesgo del negocio.
