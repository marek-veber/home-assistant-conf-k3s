# Home Assistant v k3s (uzel bez GPU)

Jednouzlový k3s na Debianu s Home Assistantem (HA), zigbee2mqtt (z2m) a
Mosquitto v namespace `home-automation`.

| Komponenta | Manifest | Přístup |
|---|---|---|
| Mosquitto (MQTT) | [`home-assistant/k8s/mosquitto.yaml`](home-assistant/k8s/mosquitto.yaml) | v clusteru `mosquitto:1883` |
| zigbee2mqtt | [`home-assistant/k8s/zigbee2mqtt.yaml`](home-assistant/k8s/zigbee2mqtt.yaml) | `http://z2m.jindra/` (Ingress) |
| Home Assistant | [`home-assistant/k8s/home-assistant.yaml`](home-assistant/k8s/home-assistant.yaml) | `http://<uzel>:8123/`, `http://ha.jindra/` (Ingress) |
| Ingress (Traefik z k3s) | [`home-assistant/k8s/ingress.yaml`](home-assistant/k8s/ingress.yaml) | port 80 uzlu |

## 1. Hostname

Nastavit **před** instalací k3s (k3s z něj bere jméno uzlu):

```bash
hostnamectl set-hostname <uzel>
sed -i 's/^\(127\.0\.1\.1[[:space:]]\+\)debian\b/\1<uzel>/' /etc/hosts
```

## 2. k3s

```bash
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION=v1.36.4+k3s1 sh -
kubectl get nodes        # do ~1 min Ready (hned po startu NotReady je normální)
mkdir -p /etc/bash_completion.d
kubectl completion bash > /etc/bash_completion.d/kubectl
```

Hláška `Host iptables-save/iptables-restore tools not found` nevadí.

## 3. Nasazení

Manifesty v `home-assistant/k8s/` jsou šablony s placeholdery `<NAZEV>`.
Dosadí je a nasadí [`home-assistant/install.sh`](home-assistant/install.sh)
(jako root):

```bash
# repozitář
git clone https://github.com/marek-veber/home-assistant-conf-k3s.git /opt/home-assistant-conf
cd /opt/home-assistant-conf

# nasazení
HA_HOST=ha.jindra Z2M_HOST=z2m.jindra ZIGBEE_USB_ID=$(cd /dev/serial/by-id/;ls usb-Silicon_Labs_*-if00-port0) ./home-assistant/install.sh
kubectl -n home-automation get pods -w     # 3 pody Running
```

Výchozí hodnoty ve skriptu odpovídají naší instalaci. Jiné hodnoty se dají
upravit na začátku skriptu nebo předat proměnnou prostředí
(`HA_HOST=ha.example ./home-assistant/install.sh`):

| Proměnná | Výchozí | Význam |
|---|---|---|
| `HA_VERSION`, `Z2M_VERSION`, `MOSQUITTO_VERSION` | `stable`, `latest`, `latest` | tagy image |
| `HA_CONFIG_DIR` | `/opt/ha/config` | konfigurace HA (`/config`) |
| `Z2M_DATA_DIR` | `/opt/z2m/data` | data z2m (`configuration.yaml`, síťový klíč Zigbee) |
| `MOSQUITTO_DATA_DIR` | `/opt/mosquitto/data` | persistence brokeru |
| `ZIGBEE_USB_ID` | `usb-Silicon_Labs_CP2102_USB_to_UART_Bridge_Controller_0001-if00-port0` | dongle v `/dev/serial/by-id/`, na všech našich serverech stejný |
| `HA_HOST`, `Z2M_HOST` | `ha.jindra`, `z2m.jindra` | jména pro Ingress |

Skript zkontroluje dongle, založí datové adresáře a dosazené manifesty
uloží do `/opt/k8s-ha`, odkud je aplikuje. Existující data v adresářích
použije tak, jak jsou. Nakonec počká, až HA naběhne, a povolí v něm
reverzní proxy (viz krok 5).

Příklad (jindra-hass, adresář `home-assistant/` zkopírovaný do
`/opt/home-assistant`, vlastní jména pro Ingress, dongle vyhledaný podle
výrobce). Jde o opakované spuštění se změněnými jmény - skript je
idempotentní, změnil se jen Ingress:

```
root@jindra-hass:/opt/home-assistant# HA_HOST=ha.jindra Z2M_HOST=z2m.jindra ZIGBEE_USB_ID=$(cd /dev/serial/by-id/;ls usb-Silicon_Labs_*-if00-port0) ./install.sh
namespace/home-automation unchanged
namespace/home-automation unchanged
deployment.apps/home-assistant unchanged
service/home-assistant-svc unchanged
ingress.networking.k8s.io/home-automation-ingress configured
configmap/mqtt-config unchanged
deployment.apps/mosquitto unchanged
service/mosquitto unchanged
deployment.apps/zigbee2mqtt unchanged
service/zigbee2mqtt-ui unchanged
NAME                              READY   STATUS    RESTARTS   AGE
home-assistant-68c7f968cf-8qpjw   1/1     Running   0          142m
mosquitto-69f5c7cf6-7g58j         1/1     Running   0          142m
zigbee2mqtt-7dc647fc6d-f8jqp      1/1     Running   0          142m
Hotovo. Manifesty: /opt/k8s-ha, sledovat: kubectl -n home-automation get pods -w
```

## 4. zigbee2mqtt

MQTT server, sériový port, typ adaptéru (`zstack`), integraci s HA a web
frontend (port 8080, adresa `https://<Z2M_HOST>/`) nastavuje manifest
(env `ZIGBEE2MQTT_CONFIG_*`).
Jiný dongle: upravit `ZIGBEE2MQTT_CONFIG_SERIAL_ADAPTER` v
`home-assistant/k8s/zigbee2mqtt.yaml` (`zstack` pro TI CC2652/CC1352,
`ember` pro Silabs EFR32).

U prázdného datového adresáře z2m při prvním startu nabídne onboarding na
`http://z2m.jindra/`. Web UI je bez hesla, případně nastavit
`frontend: auth_token:`.

V onboardingu:

- **Devices found:** `/dev/ttyUSB0` (dongle připojený manifestem;
  `/dev/ttyS*` jsou sériové porty desky, `undefined`/`unknown` je normální).
- **Serial → adapter:** `zstack` (jako v manifestu).
- **Network:** pro novou síť nechat vygenerované hodnoty. Pro existující
  síť zapnout **Restore mode** a použít původní `configuration.yaml` a
  `coordinator_backup.json`, jinak je nutné zařízení znovu spárovat.
- **Closest WiFi Channel:** nepovinné, pomůže zvolit Zigbee kanál mimo Wi-Fi.

Po dokončení onboarding přesměruje na `localhost:8080` - ručně otevřít
`https://z2m.jindra/`.

## 5. Home Assistant

Aby HA fungoval přes Ingress (jinak HTTP 400), musí mít povolenou reverzní
proxy (`use_x_forwarded_for` a `trusted_proxies: 10.42.0.0/16`). Nastavení
HTTP je v `/opt/ha/config/.storage/http` (blok `http:` v `configuration.yaml`
HA ignoruje). Nastaví ho `install.sh`: počká na start HA, zastaví ho
(`--replicas=0`), upraví soubor a HA znovu spustí.

Kontrola v UI na `http://<IP-uzlu>:8123/config/network`, sekce **Reverzní
proxy**:

- zaškrtnuté důvěřovat hlavičce (X-Forwarded-For),
- v seznamu důvěryhodných proxy serverů `10.42.0.0/16`.

MQTT integrace (Nastavení → Zařízení a služby → MQTT): broker
`mosquitto.home-automation.svc.cluster.local`, port `1883`, bez hesla.
Zařízení ze z2m se pak objeví samy.

`ha.jindra` a `z2m.jindra` musí klientům ukazovat na IP uzlu (lokální DNS nebo
`/etc/hosts`).

## 6. Zálohy

- **HA:** zapnout automatické zálohy v UI (Nastavení → Systém → Zálohy).
  Ukládají se do `/opt/ha/config/backups/`; šifrovací klíč uschovat
  stranou, bez něj zálohu nelze obnovit. Obnova při onboardingu nové
  instalace.
- **zigbee2mqtt** v zálohách HA není. Zálohovat `/opt/z2m/data` (síťový
  klíč Zigbee, `coordinator_backup.json` - bez nich nutné všechna zařízení
  znovu spárovat); jde kopírovat i za běhu.
- Mosquitto (`/opt/mosquitto/data`) zálohovat netřeba.

Obojí kopírovat mimo uzel, např.:

```bash
rsync -aR /opt/ha/config/backups /opt/z2m/data <zalohovaci-server>:<cil>/
```

## 7. Aktualizace

Pody mají `imagePullPolicy: IfNotPresent`, novou verzi stáhnou jen po
ručním pullu:

```bash
k3s crictl pull ghcr.io/home-assistant/home-assistant:stable
kubectl -n home-automation rollout restart deploy/home-assistant
```

Obdobně `koenkk/zigbee2mqtt:latest` (`deploy/zigbee2mqtt`) a
`eclipse-mosquitto:latest` (`deploy/mosquitto`). Před upgradem zálohovat.
