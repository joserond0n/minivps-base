[acceptance] compose de origen: /srv/eli-git/minivps-base/docker-compose.bridge.yml
[acceptance] T1 — arranque de ghcr.io/joserond0n/minivps-base:latest
[acceptance] PASS  T1 arranque, healthcheck y aprovisionamiento
[acceptance] T2 — acceso SSH
[acceptance] PASS  T2 SSH por clave autorizada entra como root
[acceptance] PASS  T2 control negativo: clave no autorizada rechazada
[acceptance] T3 — persistencia frente a compose down + up
[acceptance] PASS  T3 recreación vuelve a healthy
[acceptance] PASS  T3 /root sobrevive a la recreación
[acceptance] PASS  T3 /var/www sobrevive a la recreación
[acceptance] PASS  T3 /srv sobrevive a la recreación
[acceptance] PASS  T3 sites-available sobrevive a la recreación
[acceptance] T4 — authorized_keys tras recreación
[acceptance] PASS  T4 SSH por clave sigue entrando tras recrear
[acceptance] PASS  T4 una sola clave registrada (sin duplicados)
[acceptance] PASS  T4 el sync no importó claves ajenas a keys/
[acceptance] T5 — WAF (petición normal)
[acceptance] PASS  T5 petición normal 200
[acceptance] T6 — segunda instancia en paralelo (container_name)
[acceptance] PASS  T6 segunda instancia arranca en paralelo

PASS=13 FAIL=0
RESULTADO: ACEPTADO
