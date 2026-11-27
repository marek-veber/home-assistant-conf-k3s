#!/bin/bash
# Nasazení Home Assistant + zigbee2mqtt + mosquitto do k3s (HomeAssistanIn-k3s.md).
# Dosadí hodnoty níže do šablon k8s/*.yaml, výsledek uloží do $RENDER_DIR
# a aplikuje. Idempotentní, dá se pouštět opakovaně.
#
# Usage (jako root): upravit hodnoty níže, nebo je přepsat proměnnou prostředí:
#   ./install.sh
#   HA_HOST=ha.example ./install.sh
set -euo pipefail

# --- hodnoty (výchozí = naše instalace) -------------------------------------
HA_VERSION="${HA_VERSION:-stable}"             # tag ghcr.io/home-assistant/home-assistant
Z2M_VERSION="${Z2M_VERSION:-latest}"           # tag koenkk/zigbee2mqtt
MOSQUITTO_VERSION="${MOSQUITTO_VERSION:-latest}" # tag eclipse-mosquitto

HA_CONFIG_DIR="${HA_CONFIG_DIR:-/opt/ha/config}"            # /config HA
Z2M_DATA_DIR="${Z2M_DATA_DIR:-/opt/z2m/data}"               # /app/data z2m (configuration.yaml, síťový klíč)
MOSQUITTO_DATA_DIR="${MOSQUITTO_DATA_DIR:-/opt/mosquitto/data}"

# Zigbee dongle - na všech našich serverech stejný (ls -l /dev/serial/by-id/)
ZIGBEE_USB_ID="${ZIGBEE_USB_ID:-usb-Silicon_Labs_CP2102_USB_to_UART_Bridge_Controller_0001-if00-port0}"

HA_HOST="${HA_HOST:-ha.jindra}"     # jména pro Ingress (Traefik, port 80)
Z2M_HOST="${Z2M_HOST:-z2m.jindra}"

RENDER_DIR="${RENDER_DIR:-/opt/k8s-ha}"        # kam uložit dosazené manifesty
# -----------------------------------------------------------------------------

die() { echo "CHYBA: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "spusť jako root"
export KUBECONFIG="${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}"
kubectl get nodes >/dev/null || die "k3s neběží (kubectl get nodes)"

SRC_DIR="$(cd "$(dirname "$0")/k8s" && pwd)"

[ -c "/dev/serial/by-id/${ZIGBEE_USB_ID}" ] \
    || die "dongle /dev/serial/by-id/${ZIGBEE_USB_ID} nenalezen, k dispozici: $(ls /dev/serial/by-id/ 2>/dev/null | tr '\n' ' ')"

mkdir -p "$HA_CONFIG_DIR" "$Z2M_DATA_DIR" "$MOSQUITTO_DATA_DIR"
chown 1883:1883 "$MOSQUITTO_DATA_DIR"   # mosquitto v kontejneru běží jako uid 1883

mkdir -p "$RENDER_DIR"
for f in "$SRC_DIR"/*.yaml; do
    sed -e "s|<HA_VERSION>|${HA_VERSION}|g" \
        -e "s|<Z2M_VERSION>|${Z2M_VERSION}|g" \
        -e "s|<MOSQUITTO_VERSION>|${MOSQUITTO_VERSION}|g" \
        -e "s|<HA_CONFIG_DIR>|${HA_CONFIG_DIR}|g" \
        -e "s|<Z2M_DATA_DIR>|${Z2M_DATA_DIR}|g" \
        -e "s|<MOSQUITTO_DATA_DIR>|${MOSQUITTO_DATA_DIR}|g" \
        -e "s|<ZIGBEE_USB_ID>|${ZIGBEE_USB_ID}|g" \
        -e "s|<HA_HOST>|${HA_HOST}|g" \
        -e "s|<Z2M_HOST>|${Z2M_HOST}|g" \
        "$f" > "$RENDER_DIR/$(basename "$f")"
done
if grep -n '<[A-Z0-9_]*>' "$RENDER_DIR"/*.yaml; then
    die "nedosazené placeholdery (výše)"
fi

kubectl apply -f "$RENDER_DIR/00-namespace.yaml"
kubectl apply -f "$RENDER_DIR"

# HA za Traefikem (Ingress): povolit reverzní proxy, jinak HTTP 400.
# Nastavení HTTP je v .storage/http (YAML blok http: HA ignoruje); soubor
# vytvoří HA při startu a přepisuje ho, proto úprava při zastaveném HA.
HA_HTTP="$HA_CONFIG_DIR/.storage/http"
PROXY_NET=10.42.0.0/16    # podová síť k3s
kubectl -n home-automation rollout status deploy/home-assistant --timeout=10m
echo "Čekám na $HA_HTTP ..."
for _ in $(seq 60); do [ -f "$HA_HTTP" ] && break; sleep 5; done
[ -f "$HA_HTTP" ] || die "$HA_HTTP nevznikl do 5 min"

if python3 -c "
import json, sys
s = json.load(open('$HA_HTTP'))['data']['stable']
sys.exit(0 if s.get('use_x_forwarded_for') and '$PROXY_NET' in s.get('trusted_proxies', []) else 1)"; then
    echo "HA: reverzní proxy už povolená"
else
    echo "HA: povoluji reverzní proxy ($PROXY_NET)"
    kubectl -n home-automation scale deploy/home-assistant --replicas=0
    kubectl -n home-automation wait --for=delete pod -l app=home-assistant --timeout=2m
    python3 -c "
import json
p = '$HA_HTTP'; d = json.load(open(p)); s = d['data']['stable']
s['use_x_forwarded_for'] = True
s['trusted_proxies'] = sorted(set(s.get('trusted_proxies', [])) | {'$PROXY_NET'})
json.dump(d, open(p, 'w'), indent=2)"
    kubectl -n home-automation scale deploy/home-assistant --replicas=1
    kubectl -n home-automation rollout status deploy/home-assistant --timeout=10m
fi

kubectl -n home-automation get pods
echo "Hotovo. Manifesty: $RENDER_DIR, sledovat: kubectl -n home-automation get pods -w"
