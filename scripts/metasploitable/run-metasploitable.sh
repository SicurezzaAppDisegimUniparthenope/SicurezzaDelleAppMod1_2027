#!/usr/bin/env bash
#
# Installa QEMU (se necessario) e avvia Metasploitable 2 (Rapid7), la VM Linux
# volutamente vulnerabile usata come bersaglio per il penetration testing.
# Supporta macOS (Intel/Apple Silicon) e Linux (apt, dnf/yum, pacman, zypper).
#
# Immagine usata: la release ufficiale "metasploitable-linux-2.0.0.zip"
# (disco VMware .vmdk, Ubuntu 8.04 a 32 bit). Se non e' gia' presente accanto
# a questo script viene scaricata da SourceForge e verificata (MD5 ufficiale).
# Il disco viene convertito una sola volta in qcow2; le modifiche fatte durante
# l'uso finiscono in un overlay separato (--reset le cancella).
#
# Metasploitable e' solo x86: su Apple Silicon / Linux ARM gira emulata (TCG),
# comunque in tempi accettabili (boot ~30s su Apple M-series).
#
# Uso:
#   ./run-metasploitable.sh [--gui|--headless] [--mem SIZE] [--no-lab] [--reset]
#
# Accesso una volta avviata:
#   console della VM (finestra QEMU)       login msfadmin / msfadmin
#   ssh -p 2225 msfadmin@127.0.0.1         (vedi README: servono opzioni per
#                                           gli algoritmi SSH legacy)
#   http://127.0.0.1:8081                  (pagina web con le applicazioni)
#   Dalla rete lab (es. da Kali):          192.168.56.101 (dopo averlo impostato)

set -euo pipefail

MSF_ZIP_NAME="metasploitable-linux-2.0.0.zip"
MSF_ZIP_MD5="abb0a95bd4422397ed235a7284e2ed7f"  # da SourceForge (file info)
MSF_URL="${MSF_URL:-https://sourceforge.net/projects/metasploitable/files/Metasploitable2/${MSF_ZIP_NAME}/download}"
SSH_PORT="${SSH_PORT:-2225}"
HTTP_PORT="${HTTP_PORT:-8081}"
MEM="${MEM:-512M}"
HEADLESS=0
USE_LAB=1
RESET=0

usage() {
  cat <<EOF
Uso: $0 [opzioni]

Scarica (se necessario), installa QEMU e avvia Metasploitable 2.

Opzioni:
  --gui           Finestra QEMU con la console della VM (default)
  --headless      Nessuna finestra: si usa solo via SSH/HTTP
  --mem SIZE      RAM della VM (default: 512M)
  --no-lab        Non collegare la VM alla rete lab con Kali
  --reset         Scarta tutte le modifiche e riparti dall'immagine originale
  -h, --help      Mostra questo aiuto

Porte sull'host (127.0.0.1): SSH $SSH_PORT, HTTP $HTTP_PORT
Credenziali: msfadmin / msfadmin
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
lab_init_logging metasploitable
lab_detect_host

INSTALL_DIR="$LAB_HOME/metasploitable"
BASE_DISK="$INSTALL_DIR/metasploitable-base.qcow2"
DISK="$INSTALL_DIR/metasploitable.qcow2"

lab_select_accel amd64 ""
echo "==> Sistema host: $OS/$HOST_ARCH_RAW - Metasploitable (x86 32 bit): $ACCEL_DESC"

# ---------------------------------------------------------------------------
# 1) QEMU
# ---------------------------------------------------------------------------
lab_install_qemu

# ---------------------------------------------------------------------------
# 2) Immagine: zip locale (accanto allo script) o download, poi qcow2 base
# ---------------------------------------------------------------------------
mkdir -p "$INSTALL_DIR"
if [[ ! -f "$BASE_DISK" ]]; then
  ZIP="$SCRIPT_DIR/$MSF_ZIP_NAME"
  if [[ ! -f "$ZIP" ]]; then
    echo "==> $MSF_ZIP_NAME non trovato in $SCRIPT_DIR: lo scarico (~830 MB)."
    lab_download "$MSF_URL" "$ZIP"
  fi
  echo "==> Verifica MD5 di $MSF_ZIP_NAME..."
  ACTUAL_MD5="$(lab_hash md5 "$ZIP")"
  if [[ "$ACTUAL_MD5" != "$MSF_ZIP_MD5" ]]; then
    echo "ATTENZIONE: MD5 non corrispondente (atteso $MSF_ZIP_MD5, trovato $ACTUAL_MD5)." >&2
    echo "Il file potrebbe essere corrotto o incompleto: cancella $ZIP e rilancia." >&2
    exit 1
  fi
  TMP_DIR="$INSTALL_DIR/extract.tmp"
  rm -rf "$TMP_DIR"; mkdir -p "$TMP_DIR"
  echo "==> Estrazione e conversione del disco in qcow2 (una sola volta, ~1 minuto)..."
  unzip -q -o "$ZIP" 'Metasploitable2-Linux/Metasploitable.vmdk' -d "$TMP_DIR"
  qemu-img convert -p -O qcow2 "$TMP_DIR/Metasploitable2-Linux/Metasploitable.vmdk" "$BASE_DISK.tmp"
  mv "$BASE_DISK.tmp" "$BASE_DISK"
  rm -rf "$TMP_DIR"
fi
lab_prepare_overlay "$BASE_DISK" "$DISK" "$RESET"

# ---------------------------------------------------------------------------
# 3) Avvio QEMU
# ---------------------------------------------------------------------------
lab_check_ports metasploitable "$SSH_PORT" "$HTTP_PORT"

LAB_NET_ARGS=()
if [[ "$USE_LAB" -eq 1 ]]; then
  # pcnet/e1000: entrambi supportati dal kernel 2.6.24 di Ubuntu 8.04; e1000
  # e' piu' veloce. Il guest non ha regole udev legate al MAC, quindi la prima
  # scheda e' sempre eth0 (DHCP) e quella lab sempre eth1.
  lab_target_net_args "$LAB_LINK_METASPLOITABLE" e1000 "52:54:00:56:01:01"
fi

DISPLAY_ARGS=()
[[ "$HEADLESS" -eq 1 ]] && DISPLAY_ARGS=(-display none)

echo "==> Avvio Metasploitable ($( [[ $HEADLESS -eq 1 ]] && echo headless || echo GUI ))"
echo "    Login:  msfadmin / msfadmin"
echo "    SSH:    ssh -p $SSH_PORT -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa msfadmin@127.0.0.1"
echo "    Web:    http://127.0.0.1:$HTTP_PORT"
if [[ "$USE_LAB" -eq 1 ]]; then
  echo "    Rete lab con Kali: nella VM esegui una volta per sessione"
  echo "      sudo ifconfig eth1 ${LAB_NET_PREFIX}.101 netmask 255.255.255.0 up"
fi
[[ "$HEADLESS" -eq 1 ]] && echo "    (headless: per spegnerla  ssh ... 'sudo poweroff'  oppure Ctrl-C qui)"

lab_monitor_args "$INSTALL_DIR"

run_qemu() {
  qemu-system-x86_64 \
    -name metasploitable \
    "${MONITOR_ARGS[@]}" \
    "$@" \
    -m "$MEM" \
    -drive "file=$DISK,if=ide,format=qcow2" \
    -netdev "user,id=nat,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22,hostfwd=tcp:127.0.0.1:${HTTP_PORT}-:80" \
    -device e1000,netdev=nat \
    "${LAB_NET_ARGS[@]+"${LAB_NET_ARGS[@]}"}" \
    "${DISPLAY_ARGS[@]+"${DISPLAY_ARGS[@]}"}"
}

lab_run_with_fallback
