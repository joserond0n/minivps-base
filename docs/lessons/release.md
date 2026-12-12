# Lección extendida — release y versionado de imágenes

Detalle de las lecciones de release de `AGENTS.md`.

## `docker inspect` dice `version: "latest"` con el tag `1.5.0`

### Síntoma medido

```bash
docker pull ghcr.io/joserond0n/minivps-base:1.5.0     # OK, descarga
docker inspect ghcr.io/joserond0n/minivps-base:1.5.0 \
  --format '{{index .Config.Labels "org.opencontainers.image.version"}}'
# latest        ← debería ser 1.5.0
```

Y el build local con el mismo ARG sí daba `1.5.0`. Esa divergencia es la pista.

### Causa

`docker/metadata-action` genera su propio juego de labels (incluido
`org.opencontainers.image.version`, derivado del **tag**) y el workflow los pasaba al build:

```yaml
labels: ${{ steps.meta.outputs.labels }}    # ← sobrescribe los del Dockerfile
```

Cuando el tag es `1.5.0` y también `latest`, el label acaba en `latest` según cuál gane.

### Acción

En el Dockerfile, la versión viene del ARG:

```dockerfile
ARG IMAGE_VERSION=0.0.0-dev
LABEL org.opencontainers.image.version="${IMAGE_VERSION}"
```

En el workflow, **una sola fuente**: quitar `labels:` del `build-push-action` y pasar solo el ARG.

```yaml
- name: Version desde el CHANGELOG
  id: ver
  run: |
    V=$(grep -m1 -oE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' CHANGELOG.md | tr -d '#[] ')
    echo "version=${V}" >> "$GITHUB_OUTPUT"

- name: Build y push
  uses: docker/build-push-action@v6
  with:
    tags: ${{ steps.meta.outputs.tags }}
    # sin labels: — el Dockerfile manda
    build-args: |
      IMAGE_VERSION=${{ steps.ver.outputs.version }}
```

### Verificación (la única válida)

```bash
docker logout ghcr.io
docker rmi ghcr.io/<owner>/<img>:<version>
docker pull ghcr.io/<owner>/<img>:<version>
docker inspect ghcr.io/<owner>/<img>:<version> \
  --format '{{index .Config.Labels "org.opencontainers.image.version"}}'
# debe imprimir la version exacta
```

**Verificar el build local no sirve**: un build local con el ARG correcto oculta el bug del CI.
Solo la imagen **descargada del registro** demuestra qué se publicó.

## La versión en tres sitios

| Sitio | Cómo se lee | Debe decir |
|---|---|---|
| Tag del registro | `docker pull ...:1.5.0` | `1.5.0` |
| CHANGELOG | `grep -m1 '^## \[' CHANGELOG.md` | `[1.5.0] — fecha` |
| Label OCI | `docker inspect ... org.opencontainers.image.version` | `1.5.0` |

`scripts/check-release-docs.sh --version 1.5.0` comprueba los tres y falla si divergen.

## Orden correcto de publicación

1. Cambio de código.
2. Entrada en CHANGELOG con **Impacto en despliegue**.
3. README / guía de despliegue si cambia el uso o la puesta en marcha.
4. `check-release-docs.sh --version x.y.z` → `RESULTADO: OK`.
5. Suite de aceptación sobre la imagen recién construida → `RESULTADO: ACEPTADO`.
6. PR. CI verde.
7. Merge → build de `main` → **descargar la imagen publicada y verificar el label**.

El paso 7 no es opcional: es el único que demuestra qué quedó realmente en el registro.
