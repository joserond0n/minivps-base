#!/usr/bin/env bash
# check-release-docs.sh — ninguna version de imagen sin su documentacion.
#
#   bash scripts/check-release-docs.sh            # valida el estado actual
#   bash scripts/check-release-docs.sh --version 1.5.0   # ademas exige esa version
#
# Regla: un cambio que produce una imagen nueva DEBE llegar con:
#   1. entrada en CHANGELOG.md con esa version y fecha
#   2. seccion de despliegue en docs/deployment/COOLIFY.md (si toca Coolify)
#   3. imagen autocontenida: `docker inspect` responde la version (label OCI)
#   4. AGENTS.md menciona la practica (para que el siguiente agente lo mantenga)
#
# Sale 0 si todo cuadra; 1 con la lista de lo que falta. Pensado para CI y para
# el paso previo a publicar.
set -uo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)
VERSION=""
FAILS=0
ok()   { printf '  OK    %s\n' "$*"; }
bad()  { printf '  FALTA %s\n' "$*"; FAILS=$((FAILS+1)); }

while [ $# -gt 0 ]; do
    case "$1" in
        --version) VERSION="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "opcion desconocida: $1" >&2; exit 2 ;;
    esac
done

cd "$REPO" || exit 2
echo "[release-docs] validando documentacion de la imagen en ${REPO##*/}"

# ── 1. CHANGELOG: primera version declarada ────────────────────────────────
CL_VER=$(grep -m1 -oE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' CHANGELOG.md 2>/dev/null | tr -d '#[] ')
CL_DATE=$(grep -m1 -oE '^## \[[0-9]+\.[0-9]+\.[0-9]+\] — [0-9]{4}-[0-9]{2}-[0-9]{2}' CHANGELOG.md 2>/dev/null | grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}')
if [ -z "$CL_VER" ]; then
    bad "CHANGELOG.md sin entrada '## [x.y.z]'"
else
    ok "CHANGELOG version ${CL_VER}"
fi
if [ -z "$CL_DATE" ]; then
    bad "CHANGELOG: la entrada mas reciente no lleva fecha '— YYYY-MM-DD'"
else
    ok "CHANGELOG fecha ${CL_DATE}"
fi

# ── 2. Version pedida vs CHANGELOG ─────────────────────────────────────────
if [ -n "$VERSION" ]; then
    if [ "$VERSION" = "$CL_VER" ]; then
        ok "version solicitada (${VERSION}) coincide con el CHANGELOG"
    else
        bad "version ${VERSION} no tiene entrada en CHANGELOG (ultima: ${CL_VER:-ninguna})"
    fi
fi

# ── 3. Dockerfile: version inyectable y labels OCI ─────────────────────────
if grep -qE '^ARG IMAGE_VERSION' Dockerfile 2>/dev/null; then
    ok "Dockerfile acepta IMAGE_VERSION"
else
    bad "Dockerfile sin 'ARG IMAGE_VERSION' (la imagen no puede declarar su version)"
fi
if grep -q 'org.opencontainers.image.version' Dockerfile 2>/dev/null; then
    ok "Dockerfile expone label OCI version"
else
    bad "Dockerfile sin label org.opencontainers.image.version"
fi

# ── 4. Despliegue documentado ──────────────────────────────────────────────
if [ -f docs/deployment/COOLIFY.md ]; then
    ok "docs/deployment/COOLIFY.md presente"
else
    bad "falta docs/deployment/COOLIFY.md (despliegue en Coolify)"
fi
if grep -qiE 'coolify' README.md 2>/dev/null; then
    ok "README menciona Coolify"
else
    bad "README no menciona Coolify (un humano no sabe que existe esa via)"
fi

# ── 5. Compose de Coolify disponible ───────────────────────────────────────
if [ -f docker-compose.coolify.yml ]; then
    ok "docker-compose.coolify.yml presente"
    # Solo cuenta la directiva real, no los comentarios que la mencionan:
    # grep sin filtrar comentarios daba un falso positivo (medido).
    if grep -vE '^\s*#' docker-compose.coolify.yml | grep -qE '^\s*network_mode\s*:'; then
        bad "docker-compose.coolify.yml usa network_mode (Coolify no lo soporta)"
    else
        ok "docker-compose.coolify.yml sin network_mode"
    fi
else
    bad "falta docker-compose.coolify.yml"
fi

# ── 6. AGENTS.md tiene la practica registrada ──────────────────────────────
if grep -qiE 'changelog|version de la imagen|release' AGENTS.md 2>/dev/null; then
    ok "AGENTS.md registra la practica de release"
else
    bad "AGENTS.md no registra la practica de changelog/version por imagen"
fi

# ── 7. Imagen construida: responder su version ─────────────────────────────
if command -v docker >/dev/null 2>&1; then
    IMG=$(docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null | grep -E "minivps-base" | grep -vE ':<none>' | head -1)
    if [ -n "$IMG" ]; then
        IV=$(docker inspect "$IMG" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null)
        if [ -z "$IV" ] || [ "$IV" = "<no value>" ]; then
            bad "imagen ${IMG} sin label de version (reconstruir con --build-arg IMAGE_VERSION)"
        elif [ "$IV" = "latest" ]; then
            # El tag no es la version: pasa cuando el build no recibio IMAGE_VERSION.
            bad "imagen ${IMG} declara version 'latest' (falta --build-arg IMAGE_VERSION)"
        elif [ -n "$VERSION" ] && [ "$IV" != "$VERSION" ]; then
            bad "imagen ${IMG} declara ${IV}, se esperaba ${VERSION}"
        else
            ok "imagen ${IMG} declara version ${IV} (label OCI)"
        fi
    else
        ok "sin imagen local: se valida el Dockerfile, no el binario"
    fi
fi

echo
if [ "$FAILS" -eq 0 ]; then
    echo "[release-docs] RESULTADO: OK"
    exit 0
fi
echo "[release-docs] RESULTADO: ${FAILS} problema(s) de documentacion de release"
exit 1
