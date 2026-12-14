#!/usr/bin/env bash
#
# Installa QEMU (se necessario), scarica Kali Linux (se non gia' presente) e
# la avvia. Supporta macOS (Intel/Apple Silicon) e Linux (apt, dnf/yum,
# pacman, zypper).
#
# Due modalita':
#   --arch amd64 (DEFAULT, anche su Apple Silicon)
#       Immagine ufficiale "Kali QEMU VM" (kali-linux-<ver>-qemu-amd64.7z):
#       sistema gia' installato e PERSISTENTE (le modifiche restano tra un
#       avvio e l'altro). Su host x86_64 e' accelerata (HVF/KVM); su Apple
#       Silicon / Linux ARM e' emulata via TCG: funziona, ma e' piu' lenta.
#   --arch arm64
#       Kali non pubblica un'immagine QEMU arm64 (e le ISO live sono solo via
#       torrent): si usa la ISO INSTALLER arm64 con un disco virtuale vuoto.
#       Al primo avvio parte l'installer (installazione guidata, ~15 minuti);
#       dagli avvii successivi parte la Kali installata sul disco, persistente.
#       Su Apple Silicon e' nativa e veloce (HVF).
#
# Versione: di default l'ultima pubblicata su cdimage.kali.org/current
# (KALI_VERSION=2026.3 per fissarne una). Gli archivi scaricati restano in
# questa cartella (esclusi da git); il disco di lavoro sta in ~/.sicurezza-lab.
#
# Uso:
#   ./run-kali.sh [--arch amd64|arm64] [--gui|--headless|--rdp] [--mem SIZE]
#                 [--cpus N] [--res WxH] [--no-lab] [--reset]
#
# Credenziali: kali / kali

set -euo pipefail

KALI_MIRROR="${KALI_MIRROR:-https://cdimage.kali.org}"
KALI_VERSION="${KALI_VERSION:-}"
SSH_PORT="${SSH_PORT:-2224}"
RDP_PORT="${RDP_PORT:-3390}"
VNC_DISPLAY="${VNC_DISPLAY:-1}"
MEM="${MEM:-4G}"
RES="${RES:-1920x1080}"
CPUS="${CPUS:-}"
ARCH="amd64"
HEADLESS=0
RDP=0
USE_LAB=1
RESET=0

usage() {
  cat <<EOF
Uso: $0 [opzioni]

Scarica (se necessario), installa QEMU e avvia Kali Linux.

Opzioni:
  --arch ARCH     amd64 (default): immagine QEMU ufficiale, persistente
                  arm64: installer + disco (nativa su Apple Silicon; al primo
                  avvio va completata l'installazione guidata)
  --gui           Finestra grafica con il desktop di Kali (default)
  --headless      Nessuna finestra: desktop via VNC su 127.0.0.1:$((5900 + VNC_DISPLAY))
  --rdp           Come --headless, ma per usare il desktop via RDP su
                  127.0.0.1:${RDP_PORT} (risoluzione decisa dal client RDP)
  --mem SIZE      RAM della VM (default: 4G)
  --cpus N        CPU virtuali (default: min(4, CPU dell'host))
  --res WxH       Risoluzione del desktop di Kali (default: 1920x1080); su
                  macOS la finestra si puo' ridimensionare/mettere a tutto
                  schermo e il contenuto viene scalato
  --no-lab        Non creare la rete lab verso Metasploitable/DVWA
  --reset         Scarta tutte le modifiche (amd64: torna all'immagine
                  originale; arm64: cancella il disco, si reinstalla)
  -h, --help      Mostra questo aiuto

Variabili d'ambiente: KALI_VERSION (es. 2026.3), KALI_MIRROR, SSH_PORT, RDP_PORT, MEM, RES
Credenziali: kali / kali
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --gui) HEADLESS=0; shift ;;
    --headless) HEADLESS=1; shift ;;
    --rdp) HEADLESS=1; RDP=1; shift ;;
    --mem) MEM="$2"; shift 2 ;;
    --cpus) CPUS="$2"; shift 2 ;;
    --res) RES="$2"; shift 2 ;;
    --no-lab) USE_LAB=0; shift ;;
    --reset) RESET=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Opzione sconosciuta: $1" >&2; usage; exit 1 ;;
  esac
done
case "$ARCH" in amd64|arm64) ;; *) echo "--arch deve essere amd64 o arm64" >&2; exit 1 ;; esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lab-common.sh
source "$SCRIPT_DIR/../lab-common.sh"
lab_init_logging "kali-$ARCH"
lab_detect_host

INSTALL_DIR="$LAB_HOME/kali"
mkdir -p "$INSTALL_DIR"

if [[ -z "$CPUS" ]]; then
  CPUS="$(lab_host_cpus)"; [[ "$CPUS" -gt 4 ]] && CPUS=4
fi

if [[ "$ARCH" == "arm64" ]]; then
  LAB_NEEDS_AARCH64=1
  lab_select_accel arm64 max
else
  lab_select_accel amd64 max
fi
echo "==> Sistema host: $OS/$HOST_ARCH_RAW - Kali $ARCH: $ACCEL_DESC"
if [[ "$ARCH" == "amd64" && "$HOST_ARCH" == "arm64" ]]; then
  echo "    Nota: amd64 emulata e' sensibilmente piu' lenta (primo boot 2-4 minuti)."
  echo "    Per una Kali nativa e veloce (da installare al primo avvio): $0 --arch arm64"
fi

# ---------------------------------------------------------------------------
# 1) QEMU
# ---------------------------------------------------------------------------
lab_install_qemu

# ---------------------------------------------------------------------------
# 2) Download (solo se manca) e verifica SHA256
# ---------------------------------------------------------------------------
# Restituisce in KALI_VERSION l'ultima versione pubblicata (dalla pagina
# "current" del mirror ufficiale), se non e' gia' stata fissata.
resolve_kali_version() {
  [[ -n "$KALI_VERSION" ]] && return
  echo "==> Ricerca dell'ultima versione di Kali su $KALI_MIRROR/current/ ..."
  KALI_VERSION="$(curl -fsSL "$KALI_MIRROR/current/" \
    | grep -oE "kali-linux-[0-9]{4}\.[0-9]+[a-z]?-$1" | head -n1 \
    | sed -E 's/^kali-linux-//; s/-.*$//')"
  if [[ -z "$KALI_VERSION" ]]; then
    echo "Impossibile determinare la versione corrente di Kali (rete assente?)." >&2
    echo "Fissala a mano, es.:  KALI_VERSION=2026.3 $0" >&2
    exit 1
  fi
  echo "==> Ultima versione: $KALI_VERSION"
}

# Scarica (se manca) il file indicato e lo verifica con SHA256SUMS ufficiale.
fetch_kali_file() {  # fetch_kali_file <nome-file>  -> percorso in KALI_FILE
  local name="$1" sums expected actual
  KALI_FILE="$SCRIPT_DIR/$name"
  if [[ ! -f "$KALI_FILE" ]]; then
    lab_download "$KALI_MIRROR/kali-$KALI_VERSION/$name" "$KALI_FILE"
  fi
  echo "==> Verifica SHA256 di $name..."
  sums="$(curl -fsSL "$KALI_MIRROR/kali-$KALI_VERSION/SHA256SUMS" 2>/dev/null || true)"
  expected="$(printf '%s\n' "$sums" | awk -v f="$name" '$2 == f {print $1}')"
  if [[ -z "$expected" ]]; then
    echo "    (SHA256SUMS non raggiungibile: verifica saltata)"
    return
  fi
  actual="$(lab_hash sha256 "$KALI_FILE")"
  if [[ "$actual" != "$expected" ]]; then
    echo "ATTENZIONE: SHA256 non corrispondente per $name!" >&2
    echo "  atteso:  $expected" >&2
    echo "  trovato: $actual" >&2
    echo "Il file potrebbe essere corrotto: cancella $KALI_FILE e rilancia." >&2
    exit 1
  fi
  echo "    OK"
}

# Cerca un file gia' presente nella cartella dello script (es. scaricato a mano).
find_local() {  # find_local <glob>
  local f
  # shellcheck disable=SC2086
  f="$(ls -1 "$SCRIPT_DIR"/$1 2>/dev/null | sort | tail -n1 || true)"
  printf '%s' "$f"
}

if [[ "$ARCH" == "amd64" ]]; then
  BASE_DISK="$INSTALL_DIR/kali-amd64-base.qcow2"
  DISK="$INSTALL_DIR/kali-amd64.qcow2"
  if [[ ! -f "$BASE_DISK" ]]; then
    LOCAL_ARCHIVE="$(find_local 'kali-linux-*-qemu-amd64.7z')"
    if [[ -n "$LOCAL_ARCHIVE" && -z "$KALI_VERSION" ]]; then
      KALI_VERSION="$(basename "$LOCAL_ARCHIVE" | sed -E 's/^kali-linux-//; s/-qemu-amd64\.7z$//')"
      echo "==> Trovato archivio locale: $(basename "$LOCAL_ARCHIVE")"
    fi
    resolve_kali_version qemu-amd64
    echo "==> Immagine QEMU Kali $KALI_VERSION amd64 (~3,7 GB da scaricare, ~16 GB estratta)"
    fetch_kali_file "kali-linux-${KALI_VERSION}-qemu-amd64.7z"
    TMP_DIR="$INSTALL_DIR/extract.tmp"
    rm -rf "$TMP_DIR"
    echo "==> Estrazione (una sola volta, qualche minuto)..."
    lab_extract_7z "$KALI_FILE" "$TMP_DIR"
    QCOW="$(find "$TMP_DIR" -type f -name '*.qcow2' | head -n1)"
    if [[ -z "$QCOW" ]]; then
      echo "Nessun .qcow2 nell'archivio $KALI_FILE: formato cambiato?" >&2
      exit 1
    fi
    mv "$QCOW" "$BASE_DISK"
    rm -rf "$TMP_DIR"
  fi
  lab_prepare_overlay "$BASE_DISK" "$DISK" "$RESET"
else
  DISK="$INSTALL_DIR/kali-arm64.qcow2"
  DISK_SIZE="${DISK_SIZE:-80G}"
  LOCAL_ISO="$(find_local 'kali-linux-*-installer-arm64.iso')"
  if [[ -n "$LOCAL_ISO" && -z "$KALI_VERSION" ]]; then
    KALI_VERSION="$(basename "$LOCAL_ISO" | sed -E 's/^kali-linux-//; s/-installer-arm64\.iso$//')"
    echo "==> Trovata ISO locale: $(basename "$LOCAL_ISO")"
  fi
  resolve_kali_version installer-arm64
  echo "==> ISO installer Kali $KALI_VERSION arm64 (~3,8 GB)"
  fetch_kali_file "kali-linux-${KALI_VERSION}-installer-arm64.iso"
  ISO="$KALI_FILE"
  if [[ "$RESET" -eq 1 && -f "$DISK" ]]; then
    echo "==> --reset: elimino il disco $DISK (Kali andra' reinstallata)."
    rm -f "$DISK"
  fi
  if [[ ! -f "$DISK" ]]; then
    # qcow2 cresce solo con i dati scritti: 80G e' il massimo, non l'occupazione.
    qemu-img create -q -f qcow2 "$DISK" "$DISK_SIZE"
    echo "==> Creato disco vuoto $DISK ($DISK_SIZE max): al primo avvio parte l'installer."
    echo "    Nell'installer scegli 'Graphical install'; al termine la VM si riavvia dal disco."
  fi
  # Variabili UEFI scrivibili (ordine di boot ecc.), una copia per questa VM.
  UEFI_VARS="$INSTALL_DIR/kali-arm64-efivars.fd"

  # Firmware UEFI per la macchina "virt" (la ISO arm64 avvia solo via UEFI).
  QEMU_PREFIX="$(cd "$(dirname "$(command -v qemu-system-aarch64)")/.." && pwd)"
  UEFI_CODE=""
  for f in "$QEMU_PREFIX/share/qemu/edk2-aarch64-code.fd" \
           /usr/share/qemu/edk2-aarch64-code.fd \
           /usr/share/qemu-efi-aarch64/QEMU_EFI.fd \
           /usr/share/AAVMF/AAVMF_CODE.fd \
           /usr/share/edk2/aarch64/QEMU_EFI.fd; do
    [[ -f "$f" ]] && { UEFI_CODE="$f"; break; }
  done
  if [[ -z "$UEFI_CODE" ]]; then
    echo "Firmware UEFI per aarch64 non trovato (pacchetto qemu-efi-aarch64 / edk2-aarch64)." >&2
    exit 1
  fi
  if [[ ! -f "$UEFI_VARS" ]]; then
    # Il file delle variabili deve avere la stessa dimensione del firmware.
    qemu-img create -q -f raw "$UEFI_VARS" "$(wc -c < "$UEFI_CODE" | tr -d ' ')"
  fi
fi

# ---------------------------------------------------------------------------
# 3) Avvio QEMU
# ---------------------------------------------------------------------------
lab_check_ports kali "$SSH_PORT" "$RDP_PORT"

LAB_NET_ARGS=()
if [[ "$USE_LAB" -eq 1 ]]; then
  lab_kali_net_args "virtio-net-pci" "52:54:00:56:00:10"
fi

if [[ "$HEADLESS" -eq 1 ]]; then
  DISPLAY_ARGS=(-display none -vnc "127.0.0.1:${VNC_DISPLAY}")
elif [[ "$(uname -s)" == "Darwin" ]]; then
  # zoom-to-fit: la finestra Cocoa diventa ridimensionabile (anche a tutto
  # schermo, Cmd-F) e scala il desktop invece di restare fissa alla
  # risoluzione del guest.
  DISPLAY_ARGS=(-display cocoa,zoom-to-fit=on)
else
  DISPLAY_ARGS=(-display default)
fi

# Risoluzione preferita annunciata al guest via EDID dalla scheda virtio
# (senza, il desktop parte a 1280x800 e QEMU non permette di ingrandirlo).
if [[ ! "$RES" =~ ^[0-9]+x[0-9]+$ ]]; then
  echo "Errore: --res deve essere nel formato LARGHEZZAxALTEZZA (es. 1920x1080)" >&2
  exit 1
fi
GPU_RES="xres=${RES%x*},yres=${RES#*x}"

echo "==> Avvio Kali $ARCH ($( [[ $HEADLESS -eq 1 ]] && echo "headless, VNC su 127.0.0.1:$((5900 + VNC_DISPLAY))" || echo GUI ))"
echo "    Login:  kali / kali   (desktop ${RES}; tastiera italiana: setxkbmap it)"
echo "    SSH:    ssh -p $SSH_PORT kali@127.0.0.1   (prima abilitalo in Kali: sudo systemctl enable --now ssh)"
echo "    RDP:    127.0.0.1:$RDP_PORT   (utente kali / kali; richiede xrdp nel guest, vedi README)"
echo "    Dalla Kali, i servizi esposti sull'host sono raggiungibili su 10.0.2.2"
echo "    (es. DVWA: http://10.0.2.2:8080, Metasploitable: 10.0.2.2:8081/2225)."
if [[ "$USE_LAB" -eq 1 ]]; then
  echo "    Rete lab (Kali ${LAB_NET_PREFIX}.10, Metasploitable .101, DVWA .102): in Kali, una volta sola:"
  echo "      sudo nmcli con add type ethernet ifname eth1 con-name lab ipv4.method manual ipv4.addresses ${LAB_NET_PREFIX}.10/24 ipv6.method disabled && sudo nmcli con up lab"
fi

lab_monitor_args "$INSTALL_DIR"

run_qemu_amd64() {
  qemu-system-x86_64 \
    -name kali \
    "${MONITOR_ARGS[@]}" \
    "$@" \
    -M q35 \
    -smp "$CPUS" \
    -m "$MEM" \
    -drive "file=$DISK,if=virtio,format=qcow2" \
    -netdev "user,id=nat,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22,hostfwd=tcp:127.0.0.1:${RDP_PORT}-:3389" \
    -device "virtio-net-pci,netdev=nat" \
    "${LAB_NET_ARGS[@]+"${LAB_NET_ARGS[@]}"}" \
    -device "virtio-vga,${GPU_RES}" \
    -device qemu-xhci -device usb-tablet -device usb-kbd \
    "${DISPLAY_ARGS[@]}"
}

run_qemu_arm64() {
  qemu-system-aarch64 \
    -name kali \
    "${MONITOR_ARGS[@]}" \
    "$@" \
    -M virt \
    -smp "$CPUS" \
    -m "$MEM" \
    -drive "if=pflash,format=raw,readonly=on,file=$UEFI_CODE" \
    -drive "if=pflash,format=raw,file=$UEFI_VARS" \
    -drive "if=none,id=hd,format=qcow2,file=$DISK" \
    -device virtio-blk-pci,drive=hd,bootindex=0 \
    -device virtio-scsi-pci,id=scsi \
    -drive "if=none,id=cd,format=raw,media=cdrom,readonly=on,file=$ISO" \
    -device scsi-cd,drive=cd,bus=scsi.0,bootindex=1 \
    -netdev "user,id=nat,hostfwd=tcp:127.0.0.1:${SSH_PORT}-:22,hostfwd=tcp:127.0.0.1:${RDP_PORT}-:3389" \
    -device "virtio-net-pci,netdev=nat" \
    "${LAB_NET_ARGS[@]+"${LAB_NET_ARGS[@]}"}" \
    -device "virtio-gpu-pci,${GPU_RES}" \
    -device qemu-xhci -device usb-tablet -device usb-kbd \
    "${DISPLAY_ARGS[@]}"
}

run_qemu() {
  if [[ "$ARCH" == "arm64" ]]; then run_qemu_arm64 "$@"; else run_qemu_amd64 "$@"; fi
}

lab_run_with_fallback
