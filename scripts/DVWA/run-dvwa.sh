#!/usr/bin/env bash
#
# Installa QEMU (se necessario) e avvia la VM DVWA (Damn Vulnerable Web
# Application) usata nel corso: Ubuntu Server 24.04 a 64 bit con DVWA in
# container Docker, esportata da VMware come OVF (DVWA_LATEST.zip).
# Supporta macOS (Intel/Apple Silicon) e Linux (apt, dnf/yum, pacman, zypper).
#
# L'immagine NON e' scaricabile pubblicamente: lo script cerca DVWA_LATEST.zip
# accanto a se' (scripts/DVWA/), oppure la scarica da DVWA_URL se impostata.
# L'integrita' del disco e' verificata con lo SHA256 del manifest (.mf) dello
# zip. Il disco viene convertito una volta in qcow2; le modifiche fatte durante
# l'uso finiscono in un overlay separato (--reset le cancella).
#
# DVWA e' una VM x86_64: su Apple Silicon / Linux ARM gira emulata (TCG).
#
# Uso:
#   ./run-dvwa.sh [--gui|--headless] [--mem SIZE] [--no-lab] [--reset]
#
# Accesso una volta avviata:
#   http://127.0.0.1:8080        DVWA (login admin / password; nel guest e' la porta 4280)
#   console della VM             ubuntu / ubuntu  (tastiera italiana)

set -euo pipefail

DVWA_ZIP_NAME="DVWA_LATEST.zip"
DVWA_URL="${DVWA_URL:-}"
# MAC della scheda nella VM originale: il netplan del guest attiva il DHCP
# solo sulla scheda con questo MAC (e la rinomina ens192). Con un MAC diverso
# la VM partirebbe senza rete.
DVWA_NAT_MAC="00:0c:29:be:19:e8"
# DVWA gira in un container Docker nel guest, pubblicato sulla porta 4280
# (default del docker-compose ufficiale di DVWA), non sulla 80.
DVWA_GUEST_PORT=4280
HTTP_PORT="${HTTP_PORT:-8080}"
SSH_PORT="${SSH_PORT:-2226}"
MEM="${MEM:-1024M}"
SMP="${SMP:-2}"
HEADLESS=0
USE_LAB=1
RESET=0

usage() {
  cat <<EOF
Uso: $0 [opzioni]

Prepara (se necessario), installa QEMU e avvia la VM DVWA del corso.

Opzioni:
  --gui           Finestra QEMU con la console della VM (default)
  --headless      Nessuna finestra: si usa solo via browser/SSH
  --mem SIZE      RAM della VM (default: 1024M)
  --no-lab        Non collegare la VM alla rete lab con Kali
  --reset         Scarta tutte le modifiche e riparti dall'immagine originale
  -h, --help      Mostra questo aiuto

Variabili d'ambiente:
  DVWA_URL        URL da cui scaricare $DVWA_ZIP_NAME se non e' in $(dirname "$0")

Porte sull'host (127.0.0.1): HTTP $HTTP_PORT, SSH $SSH_PORT
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --gui) HEADLESS=0; shift ;;
    --headless) HEADLESS=1; shift ;;
    --mem) MEM="$2"; shift 2 ;;
    --no-lab) USE_LAB=0; shift ;;
    --reset) RESET=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opzione sconosciuta: $1" >&2; usage; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lab-common.sh
source "$SCRIPT_DIR/../lab-common.sh"
lab_init_logging dvwa
lab_detect_host

INSTALL_DIR="$LAB_HOME/dvwa"
BASE_DISK="$INSTALL_DIR/dvwa-base.qcow2"
DISK="$INSTALL_DIR/dvwa.qcow2"

lab_select_accel amd64 max
echo "==> Sistema host: $OS/$HOST_ARCH_RAW - DVWA (Ubuntu x86_64): $ACCEL_DESC"

# ---------------------------------------------------------------------------
# 1) QEMU
# ---------------------------------------------------------------------------
lab_install_qemu

# ---------------------------------------------------------------------------
# 2) Immagine: zip locale (o DVWA_URL) -> verifica SHA256 -> qcow2 base
# ---------------------------------------------------------------------------
mkdir -p "$INSTALL_DIR"
if [[ ! -f "$BASE_DISK" ]]; then
  ZIP="$SCRIPT_DIR/$DVWA_ZIP_NAME"
  if [[ ! -f "$ZIP" ]]; then
    if [[ -z "$DVWA_URL" ]]; then
      echo "Non trovo $ZIP." >&2
      echo "La VM DVWA del corso non e' scaricabile pubblicamente: copia $DVWA_ZIP_NAME" >&2
      echo "(fornito dal docente) in $SCRIPT_DIR, oppure imposta DVWA_URL e rilancia." >&2
      exit 1
    fi
    lab_download "$DVWA_URL" "$ZIP"
  fi
  TMP_DIR="$INSTALL_DIR/extract.tmp"
  rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
  echo "==> Estrazione dello zip (~2,3 GB)..."
  unzip -q -o "$ZIP" -d "$TMP_DIR"
  VMDK="$(find "$TMP_DIR" -type f -name '*.vmdk' | head -n1)"
  MF="$(find "$TMP_DIR" -type f -name '*.mf' | head -n1)"
  if [[ -z "$VMDK" ]]; then
    echo "Nessun disco .vmdk dentro $ZIP: archivio inatteso." >&2
    exit 1
  fi
  if [[ -n "$MF" ]]; then
    EXPECTED="$(grep "$(basename "$VMDK")" "$MF" | sed -E 's/.*= *//' | tr 'A-F' 'a-f')"
    echo "==> Verifica SHA256 del disco (dal manifest $(basename "$MF"))..."
    ACTUAL="$(lab_hash sha256 "$VMDK")"
    if [[ -n "$EXPECTED" && "$ACTUAL" != "$EXPECTED" ]]; then
      echo "ATTENZIONE: SHA256 del disco non corrispondente al manifest (zip corrotto?)." >&2
      echo "  atteso:  $EXPECTED" >&2
      echo "  trovato: $ACTUAL" >&2
      rm -rf "$TMP_DIR"
      exit 1
    fi
  fi
  echo "==> Conversione del disco in qcow2 (una sola volta, qualche minuto)..."
  qemu-img convert -p -O qcow2 "$VMDK" "$BASE_DISK.tmp"
  mv "$BASE_DISK.tmp" "$BASE_DISK"
  rm -rf "$TMP_DIR"
fi
lab_prepare_overlay "$BASE_DISK" "$DISK" "$RESET"

# ---------------------------------------------------------------------------
# 3) Avvio QEMU
# ---------------------------------------------------------------------------
lab_check_ports dvwa "$HTTP_PORT" "$SSH_PORT"

LAB_NET_ARGS=()
if [[ "$USE_LAB" -eq 1 ]]; then
  # Slot PCI fisso (addr=0x4) => nel guest l'interfaccia si chiama sempre ens4.
  lab_target_net_args "$LAB_LINK_DVWA" "virtio-net-pci,addr=0x4" "52:54:00:56:01:02"
fi

DISPLAY_ARGS=()
[[ "$HEADLESS" -eq 1 ]] && DISPLAY_ARGS=(-display none)

echo "==> Avvio DVWA ($( [[ $HEADLESS -eq 1 ]] && echo headless || echo GUI )) - il boot emulato richiede 1-2 minuti"
echo "    Web:      http://127.0.0.1:$HTTP_PORT   (DVWA: admin / password)"
echo "    Console:  ubuntu / ubuntu   (layout tastiera italiano)"
echo "    SSH:      ssh -p $SSH_PORT ubuntu@127.0.0.1"
if [[ "$USE_LAB" -eq 1 ]]; then
  echo "    Rete lab con Kali: nella VM esegui una volta per sessione"
  echo "      sudo ip addr add ${LAB_NET_PREFIX}.102/24 dev ens4 && sudo ip link set ens4 up"
  echo "    poi da Kali: http://${LAB_NET_PREFIX}.102:${DVWA_GUEST_PORT}"
fi

lab_monitor_args "$INSTALL_DIR"

run_qemu() {
  qemu-system-x86_64 \
    -name dvwa \
    "${MONITOR_ARGS[@]}" \
    "$@" \
    -smp "$SMP" \
    -m "$MEM" \
    -drive "file=$DISK,if=virtio,format=qcow2" \
    -netdev "user,id=nat,hostfwd=tcp:127.0.0.1:${HTTP_PORT}-:${DVWA_GUEST_PORT},hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22" \
    -device "virtio-net-pci,addr=0x3,netdev=nat,mac=${DVWA_NAT_MAC}" \
    "${LAB_NET_ARGS[@]+"${LAB_NET_ARGS[@]}"}" \
    "${DISPLAY_ARGS[@]+"${DISPLAY_ARGS[@]}"}"
}

lab_run_with_fallback
