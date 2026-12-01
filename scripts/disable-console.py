#!/usr/bin/env python3
"""Elimina el bloque «online_client» de /etc/crowdsec/config.yaml.

Por qué: `cscli console disable` no siempre quita la referencia, y si el fichero
de credenciales no existe, crowdsec muere al arrancar con
  FATAL loading online client credentials: open …online_api_credentials.yaml
Un template propio no debe telefonear a api.crowdsec.net.

Salida: 0 si el bloque ya no está; 1 si sigue presente (para romper el build).
"""
import re
import sys
import pathlib

CONF = pathlib.Path("/etc/crowdsec/config.yaml")

if not CONF.exists():
    print(f"[disable-console] no existe {CONF}")
    sys.exit(1)

text = CONF.read_text()

# Elimina «online_client:» y, si existe, la línea siguiente con credentials_path.
pattern = re.compile(
    r"^[ \t]*online_client:.*\n(?:[ \t]*credentials_path:.*online_api_credentials\.yaml.*\n)?",
    re.MULTILINE,
)
new_text, n = pattern.subn("", text)

if n == 0:
    print("[disable-console] bloque online_client no encontrado (nada que hacer)")
else:
    CONF.write_text(new_text)
    print(f"[disable-console] bloque online_client eliminado ({n} coincidencia/s)")

if re.search(r"^[ \t]*online_client:", CONF.read_text(), re.MULTILINE):
    print("[disable-console] ERROR: el bloque sigue presente")
    sys.exit(1)

sys.exit(0)
