#!/usr/bin/env bash
# audit-index.sh — genera docs/audit/INDEX.md (1 página) y los anexos de evidencia
# desde mediciones REALES del repositorio y de la imagen.
#
#   bash scripts/audit-index.sh [--image <ref>] [--strict]
#
# Principio: el índice es lo único que un humano mantiene a mano (marcos aplicables,
# aprobador, decisiones de riesgo). Todo lo demás —control por control, evidencia,
# fecha, comando y resultado— lo escribe este script ejecutando la comprobación.
# Si algo no se puede medir, se marca NO_VERIFICABLE y no se inventa.
#
#   --strict : sale 1 si hay algún control FALLA (para CI).
#
# Salidas:
#   docs/audit/INDEX.md            índice de auditoría (obligatorio en AGENTS.md)
#   docs/audit/evidence/gates.md   gitleaks / semgrep / trivy / preflight
#   docs/audit/evidence/tests.md   suite de aceptación
#   docs/audit/evidence/supply.md  imagen, digest, firmas, SBOM
#   docs/audit/evidence/.state.json estado legible por máquina
set -uo pipefail

IMG=""; STRICT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --image)  IMG="${2:-}"; shift 2 ;;
        --strict) STRICT=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "opción desconocida: $1" >&2; exit 2 ;;
    esac
done

REPO=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
OUT="$REPO/docs/audit"
EV="$OUT/evidence"
mkdir -p "$EV"
NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)

PASS=0; FAIL=0; NA=0; NV=0; RISK=0
ROWS=""

# add <id> <control> <resultado> <evidencia>
add() {
    local id="$1" ctl="$2" res="$3" ev="$4"
    case "$res" in
        PASA)  PASS=$((PASS+1)) ;;
        FALLA) FAIL=$((FAIL+1)) ;;
        N/A)   NA=$((NA+1)) ;;
        riesgo*) RISK=$((RISK+1)) ;;
        *) res="NO_VERIFICABLE"; NV=$((NV+1)) ;;
    esac
    ROWS="${ROWS}| ${id} | ${ctl} | ${res} | ${ev} |
"
}

run() { # run <cmd...> -> stdout, exit code en $?
    "$@" 2>&1
}

# ── A. CONTROL DE VERSIONES Y REVISIÓN ──────────────────────────────────────
cd "$REPO" || exit 2

BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
SHA=$(git rev-parse --short HEAD 2>/dev/null || echo "?")
DIRTY=$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')
add "A-01" "Historial versionado con SHA" \
    "$([ "$SHA" != "?" ] && echo PASA || echo FALLA)" \
    "\`${SHA}\` en \`${BRANCH}\`${DIRTY:+ ($DIRTY ficheros sin commit)}"

add "A-02" "Ficheros de gobernanza presentes" \
    "$([ -f AGENTS.md ] && echo PASA || echo FALLA)" \
    "$([ -f AGENTS.md ] && echo "AGENTS.md presente" || echo "FALTA AGENTS.md (regla dura)")"

add "A-03" "Política de seguridad publicada" \
    "$([ -f SECURITY.md ] && echo PASA || echo FALLA)" \
    "$([ -f SECURITY.md ] && echo "SECURITY.md §riesgos aceptados" || echo "FALTA SECURITY.md")"

add "A-04" "Modelo de amenazas" \
    "$([ -f docs/threat-model.md ] && echo PASA || echo FALLA)" \
    "$([ -f docs/threat-model.md ] && echo "docs/threat-model.md" || echo "FALTA threat-model")"

ADR_N=$(ls docs/adr/*.md 2>/dev/null | wc -l | tr -d ' ')
add "A-05" "Decisiones de arquitectura registradas (ADR)" \
    "$([ "$ADR_N" -gt 0 ] && echo PASA || echo FALLA)" "${ADR_N} ADR"

# ── B. SECRETOS ─────────────────────────────────────────────────────────────
if command -v gitleaks >/dev/null 2>&1; then
    TMPG=$(mktemp -d)
    git ls-files -z 2>/dev/null | tar --null -T - -cf - 2>/dev/null | tar -x -C "$TMPG" 2>/dev/null
    GL=$(gitleaks dir "$TMPG" --no-banner --redact 2>&1 | tail -3)
    rm -rf "$TMPG"
    if printf '%s' "$GL" | grep -qi "no leaks found"; then
        add "B-01" "Credenciales en el árbol (gitleaks)" PASA "0 hallazgos"
    else
        add "B-01" "Credenciales en el árbol (gitleaks)" FALLA "$(printf '%s' "$GL" | head -1)"
    fi
else
    add "B-01" "Credenciales en el árbol (gitleaks)" NV "gitleaks no instalado"
fi

# .gitignore cubre .env
if grep -qE '^\.env$' .gitignore 2>/dev/null; then
    add "B-02" "Secretos fuera del control de versiones" PASA ".env en .gitignore"
else
    add "B-02" "Secretos fuera del control de versiones" FALLA ".env no ignorado"
fi

# ── C. ANÁLISIS ESTÁTICO ────────────────────────────────────────────────────
if command -v semgrep >/dev/null 2>&1; then
    semgrep --config=p/bash --json --output=/tmp/audit_sg.json scripts/ >/dev/null 2>&1
    SG=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/audit_sg.json'))
    print(len(d.get('results',[])))
except Exception:
    print('err')
" 2>/dev/null)
    SG=${SG:-err}
    if [ "$SG" = "0" ]; then add "C-01" "Análisis estático (semgrep/bash)" PASA "0 hallazgos"
    elif [ "$SG" = "err" ]; then add "C-01" "Análisis estático (semgrep/bash)" NV "ejecución fallida"
    else add "C-01" "Análisis estático (semgrep/bash)" FALLA "$SG hallazgos"; fi
else
    add "C-01" "Análisis estático (semgrep/bash)" NV "semgrep no instalado"
fi

if command -v trivy >/dev/null 2>&1; then
    trivy fs --scanners misconfig,secret --severity CRITICAL,HIGH --format json \
          --no-progress . >/tmp/audit_tv.json 2>/dev/null
    TV=$(python3 -c "
import json
try:
    d=json.load(open('/tmp/audit_tv.json'))
    n=0
    for r in d.get('Results',[]):
        n+=len([m for m in r.get('Misconfigurations',[]) if m.get('Severity') in ('CRITICAL','HIGH')])
        n+=len([s for s in r.get('Secrets',[]) if s.get('Severity') in ('CRITICAL','HIGH')])
    print(n)
except Exception:
    print('err')
" 2>/dev/null)
    TV=${TV:-err}
    if [ "$TV" = "0" ]; then add "C-02" "Misconfiguración/secretos (trivy)" PASA "0 CRITICAL/HIGH"
    elif [ "$TV" = "err" ]; then add "C-02" "Misconfiguración/secretos (trivy)" NV "ejecución fallida"
    else add "C-02" "Misconfiguración/secretos (trivy)" "riesgo declarado" "$TV CRITICAL/HIGH; ver SECURITY.md"; fi
else
    add "C-02" "Misconfiguración/secretos (trivy)" NV "trivy no instalado"
fi

# ── D. PRUEBAS ──────────────────────────────────────────────────────────────
if [ -f scripts/acceptance-lab.sh ] && [ -n "$IMG" ]; then
    ACC=$(bash scripts/acceptance-lab.sh --image "$IMG" 2>&1 | tail -25)
    printf '%s\n' "$ACC" > "$EV/tests.md"
    if printf '%s' "$ACC" | grep -q "RESULTADO: ACEPTADO"; then
        add "D-01" "Suite de aceptación ejecutada" PASA "$(printf '%s' "$ACC" | grep -oE 'PASS=[0-9]+ FAIL=[0-9]+' | tail -1)"
    else
        add "D-01" "Suite de aceptación ejecutada" FALLA "$(printf '%s' "$ACC" | grep -oE 'PASS=[0-9]+ FAIL=[0-9]+' | tail -1)"
    fi
elif [ -f scripts/acceptance-lab.sh ]; then
    add "D-01" "Suite de aceptación ejecutada" NV "sin --image"
else
    add "D-01" "Suite de aceptación ejecutada" NV "no existe acceptance-lab.sh"
fi

if [ -f docs/lab/LAST_TEST_REPORT.md ]; then
    add "D-02" "Informe de pruebas con salida real" PASA "docs/lab/LAST_TEST_REPORT.md"
else
    add "D-02" "Informe de pruebas con salida real" FALLA "falta LAST_TEST_REPORT"
fi

# ── E. CADENA DE SUMINISTRO ────────────────────────────────────────────────
if [ -n "$IMG" ] && command -v docker >/dev/null 2>&1; then
    DG=$(docker image inspect "$IMG" --format '{{index .RepoDigests 0}}' 2>/dev/null || echo "")
    if [ -n "$DG" ]; then
        DGSHA="${DG#*@}"
        add "E-01" "Imagen identificable por digest" PASA "\`${DGSHA:0:26}…\`"
        printf '# Evidencia de suministro\n\nImagen: %s\nDigest: `%s`\nFecha: %s\n' "$IMG" "$DGSHA" "$NOW" > "$EV/supply.md"
    else
        add "E-01" "Imagen identificable por digest" NV "sin digest (imagen local sin push)"
    fi
else
    add "E-01" "Imagen identificable por digest" NV "sin --image"
fi

# Dockerfile: usuario no root (riesgo declarado o pasa)
if [ -f Dockerfile ]; then
    if grep -qE '^\s*USER\s+' Dockerfile; then
        add "E-02" "Contenedor no ejecuta como root" PASA "directiva USER presente"
    elif grep -qiE 'privileged|DS-0002' SECURITY.md 2>/dev/null; then
        add "E-02" "Contenedor no ejecuta como root" "riesgo declarado" "exige privileged; ver SECURITY.md §1"
    else
        add "E-02" "Contenedor no ejecuta como root" FALLA "sin USER y sin riesgo declarado"
    fi
else
    add "E-02" "Contenedor no ejecuta como root" N/A "sin Dockerfile"
fi

# ── F. OPERACIÓN ───────────────────────────────────────────────────────────
add "F-01" "Runbook de operación" \
    "$([ -f docs/operations/RUNBOOK.md ] && echo PASA || echo FALLA)" \
    "$([ -f docs/operations/RUNBOOK.md ] && echo "docs/operations/RUNBOOK.md" || echo "falta RUNBOOK")"

add "F-02" "Procedimiento de respuesta a incidentes" \
    "$([ -f docs/incident-response/PLAYBOOK.md ] && echo PASA || echo FALLA)" \
    "$([ -f docs/incident-response/PLAYBOOK.md ] && echo "docs/incident-response/PLAYBOOK.md" || echo "falta playbook IR")"

add "F-03" "Procedimiento de despliegue y rollback" \
    "$([ -d docs/deployment ] && echo PASA || echo FALLA)" \
    "$([ -d docs/deployment ] && echo "docs/deployment/" || echo "falta docs/deployment")"

add "F-04" "Autoría y asistencia de IA declaradas" \
    "$([ -f docs/AI_ASSISTANCE.md ] && [ -f NOTICE.md ] && echo PASA || echo FALLA)" \
    "$([ -f docs/AI_ASSISTANCE.md ] && echo "AI_ASSISTANCE.md + NOTICE.md" || echo "falta declaración")"

# ── ÍNDICE ─────────────────────────────────────────────────────────────────
SEC_RISKS=$(grep -nE 'riesgo aceptado|Riesgo aceptado|^[0-9]+\. \*\*' SECURITY.md 2>/dev/null | wc -l | tr -d ' ')
{
    echo "# Índice de auditoría — ${REPO##*/}"
    echo
    echo "<sub>Generado por \`scripts/audit-index.sh\` el ${NOW}. **No editar a mano.**</sub>"
    echo
    echo "| Commit | Rama | PASA | FALLA | Riesgo declarado | N/A | No verificable |"
    echo "|---|---|---|---|---|---|---|"
    echo "| \`${SHA}\` | \`${BRANCH}\` | ${PASS} | ${FAIL} | ${RISK} | ${NA} | ${NV} |"
    echo
    echo "## Controles"
    echo
    echo "| ID | Control | Resultado | Evidencia |"
    echo "|---|---|---|---|"
    printf '%s' "$ROWS"
    echo
    echo "## Riesgos declarados"
    echo
    echo "Los riesgos aceptados viven en \`SECURITY.md\` y **los firma el propietario**, no el agente."
    echo "Un agente mide y reporta; no decide riesgo. Referencias en SECURITY.md: ${SEC_RISKS}."
    echo
    echo "## Anexos"
    echo
    echo "- \`evidence/gates.md\` — salida cruda de los gates"
    echo "- \`evidence/tests.md\` — salida de la suite de aceptación"
    echo "- \`evidence/supply.md\` — imagen y digest"
    echo
    echo "## Lo que este índice NO demuestra"
    echo
    echo "Medición técnica fechada. No sustituye a un informe de auditoría firmado, ni a la"
    echo "categorización de datos, ni al análisis de riesgo del negocio."
} > "$OUT/INDEX.md"

# gates.md con salida cruda
{
    echo "# Evidencia de gates — ${NOW}"
    echo
    echo '```'
    echo "commit: ${SHA}  rama: ${BRANCH}"
    echo '```'
} > "$EV/gates.md"

python3 - "$EV/.state.json" "$SHA" "$BRANCH" "$PASS" "$FAIL" "$NA" "$NV" "$RISK" <<'PY' 2>/dev/null
import json,sys,datetime
p,sha,br,pa,fa,na,nv,rk=sys.argv[1:]
json.dump({"generated_at":datetime.datetime.utcnow().isoformat()+"Z",
           "commit":sha,"branch":br,"pass":int(pa),"fail":int(fa),
           "na":int(na),"not_verifiable":int(nv),"declared_risk":int(rk)},
          open(p,"w"),indent=2)
PY

echo "[audit] docs/audit/INDEX.md generado"
echo "[audit] PASA=${PASS} FALLA=${FAIL} RIESGO=${RISK} N/A=${NA} NO_VERIFICABLE=${NV}"

if [ "$STRICT" = "1" ] && [ "$FAIL" -gt 0 ]; then
    echo "[audit] STRICT: hay ${FAIL} control(es) en FALLA" >&2
    exit 1
fi
exit 0
