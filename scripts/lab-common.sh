# shellcheck shell=bash
#
# Funzioni comuni agli script del "laboratorio di penetration testing":
#   kali_linux/run-kali.sh, metasploitable/run-metasploitable.sh, DVWA/run-dvwa.sh
#
# Non va eseguito direttamente: viene incluso (source) dagli script sopra.
# Gli script Phoenix/Nebula restano autonomi e non lo usano.
#
# ---------------------------------------------------------------------------
# Rete "lab" (Kali <-> bersagli)
# ---------------------------------------------------------------------------
# Ogni VM ha DUE schede di rete:
#   1. "user" (NAT di QEMU): Internet + port forwarding verso l'host
#      (es. http://127.0.0.1:8080 per DVWA). Funziona sempre, anche da sola.
#   2. "lab": un segmento Ethernet privato tra le VM, NON visibile sulla LAN
#      fisica. Realizzato con link UDP punto-punto su 127.0.0.1 tra ogni
#      bersaglio e il processo QEMU di Kali, che li collega a un hub interno
#      (fa da "switch" del laboratorio). Kali deve quindi essere accesa perche'
#      i bersagli si vedano tra loro.
#      NB: il multicast di QEMU (-netdev socket,mcast=...) e' stato provato e
#      su macOS NON consegna i pacchetti su loopback; senza localaddr invece
#      uscirebbe sulla LAN fisica (inaccettabile per VM volutamente
#      vulnerabili). Da qui la scelta dei link UDP + hub.
#
# Indirizzi IP sul segmento lab (statici, nessun DHCP: vanno impostati nel
# guest, gli script stampano il comando esatto):
#   Kali            192.168.56.10
#   Metasploitable  192.168.56.101
#   DVWA            192.168.56.102

LAB_BIND="127.0.0.1"
LAB_NET_PREFIX="192.168.56"
# Porte UDP dei link lab: <bersaglio>=<porta lato bersaglio>:<porta lato Kali>
LAB_LINK_METASPLOITABLE="40201:40101"
LAB_LINK_DVWA="40202:40102"

LAB_HOME="${LAB_HOME:-$HOME/.sicurezza-lab}"

# ---------------------------------------------------------------------------
# Logging: tutto l'output su console + file, xtrace solo su file.
# ---------------------------------------------------------------------------
lab_init_logging() {
  local name="$1"
  LOG_DIR="$SCRIPT_DIR/logs"
  mkdir -p "$LOG_DIR"
  LOG_FILE="$LOG_DIR/${name}-$(date +%Y%m%d-%H%M%S).log"
  exec > >(tee -a "$LOG_FILE") 2>&1
  exec 19>>"$LOG_FILE"
  BASH_XTRACEFD=19
  # Niente command substitution in PS4: su bash 3.2 (macOS) rompe set -e/-x.
  PS4='+ [${SECONDS}s] '
  set -x
  echo "==> Log dettagliato salvato in: $LOG_FILE"
}

# ---------------------------------------------------------------------------
# Rilevamento host
# ---------------------------------------------------------------------------
lab_detect_host() {
  OS="$(uname -s)"
  HOST_ARCH_RAW="$(uname -m)"
  case "$HOST_ARCH_RAW" in
    x86_64|amd64) HOST_ARCH="amd64" ;;
    arm64|aarch64) HOST_ARCH="arm64" ;;
    *) echo "Architettura host non supportata: $HOST_ARCH_RAW" >&2; exit 1 ;;
  esac
}

lab_host_cpus() {
  if [[ "$OS" == "Darwin" ]]; then sysctl -n hw.ncpu; else nproc 2>/dev/null || echo 2; fi
}

# ---------------------------------------------------------------------------
# Installazione pacchetti (QEMU e, se serve, 7-Zip)
# ---------------------------------------------------------------------------
lab_ensure_brew() {
  command -v brew >/dev/null 2>&1 && return
  echo "==> Homebrew non trovato: installazione in corso..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
  if ! command -v brew >/dev/null 2>&1; then
    echo "Installazione di Homebrew non riuscita. Installalo manualmente da https://brew.sh e rilancia lo script." >&2
    exit 1
  fi
}

lab_install_qemu() {
  if command -v qemu-system-x86_64 >/dev/null 2>&1 && command -v qemu-img >/dev/null 2>&1 \
     && { [[ "${LAB_NEEDS_AARCH64:-0}" -eq 0 ]] || command -v qemu-system-aarch64 >/dev/null 2>&1; }; then
    echo "==> QEMU gia' installato ($(qemu-system-x86_64 --version | head -n1))."
    return
  fi
  echo "==> Installazione di QEMU..."
  if [[ "$OS" == "Darwin" ]]; then
    lab_ensure_brew
    brew install qemu
  elif [[ "$OS" == "Linux" ]]; then
    if command -v apt-get >/dev/null 2>&1; then
      sudo apt-get update
      sudo apt-get install -y qemu-system-x86 qemu-system-arm qemu-efi-aarch64 qemu-utils
    elif command -v dnf >/dev/null 2>&1; then
      sudo dnf install -y qemu-system-x86 qemu-system-aarch64 edk2-aarch64 qemu-img
    elif command -v yum >/dev/null 2>&1; then
      sudo yum install -y qemu-system-x86 qemu-system-aarch64 qemu-img
    elif command -v pacman >/dev/null 2>&1; then
      sudo pacman -Sy --needed qemu-full
    elif command -v zypper >/dev/null 2>&1; then
      sudo zypper install -y qemu-x86 qemu-arm qemu-tools
    else
      echo "Package manager non riconosciuto. Installa QEMU manualmente (qemu-system-x86_64, qemu-img)." >&2
      exit 1
    fi
  else
    echo "Sistema operativo non supportato da questo script: $OS" >&2
    exit 1
  fi
}

# Estrae un archivio .7z in una cartella. Su macOS basta il tar di sistema
# (bsdtar/libarchive legge il 7z); altrove si usa 7-Zip, installandolo se manca.
lab_extract_7z() {
  local archive="$1" dest="$2"
  mkdir -p "$dest"
  if command -v 7zz >/dev/null 2>&1; then
    7zz x -y -o"$dest" "$archive"
  elif command -v 7z >/dev/null 2>&1; then
    7z x -y -o"$dest" "$archive"
  elif command -v bsdtar >/dev/null 2>&1; then
    bsdtar -xf "$archive" -C "$dest"
  elif [[ "$OS" == "Darwin" ]]; then
    tar -xf "$archive" -C "$dest"
  else
    echo "==> Serve 7-Zip per estrarre $archive: installazione in corso..."
    if command -v apt-get >/dev/null 2>&1; then
      sudo apt-get install -y 7zip || sudo apt-get install -y p7zip-full
    elif command -v dnf >/dev/null 2>&1; then
      sudo dnf install -y 7zip || sudo dnf install -y p7zip p7zip-plugins
    elif command -v pacman >/dev/null 2>&1; then
      sudo pacman -Sy --needed 7zip
    elif command -v zypper >/dev/null 2>&1; then
      sudo zypper install -y 7zip || sudo zypper install -y p7zip-full
    fi
    if command -v 7zz >/dev/null 2>&1; then 7zz x -y -o"$dest" "$archive"
    elif command -v 7z >/dev/null 2>&1; then 7z x -y -o"$dest" "$archive"
    else echo "Impossibile installare 7-Zip: estrai a mano $archive in $dest e rilancia." >&2; exit 1
    fi
  fi
}

# ---------------------------------------------------------------------------
# Checksum
# ---------------------------------------------------------------------------
lab_hash() {  # lab_hash <algo: md5|sha256> <file>
  local algo="$1" file="$2"
  case "$algo" in
    md5)
      if command -v md5sum >/dev/null 2>&1; then md5sum "$file" | awk '{print $1}'
      else md5 -q "$file"; fi ;;
    sha256)
      if command -v sha256sum >/dev/null 2>&1; then sha256sum "$file" | awk '{print $1}'
      else shasum -a 256 "$file" | awk '{print $1}'; fi ;;
  esac
}

lab_download() {  # lab_download <url> <dest>
  local url="$1" dest="$2"
  echo "==> Download: $url"
  # -C - : riprende un download interrotto (file .part lasciato a meta').
  curl -L --fail -C - -o "${dest}.part" "$url"
  mv "${dest}.part" "$dest"
}

# ---------------------------------------------------------------------------
# Dischi: immagine base (mai modificata) + overlay qcow2 con le modifiche.
# "--reset" cancella solo l'overlay: la VM torna allo stato originale in un
# istante, senza riscaricare/riconvertire nulla.
# ---------------------------------------------------------------------------
lab_prepare_overlay() {  # lab_prepare_overlay <base.qcow2> <overlay.qcow2> <reset 0|1>
  local base="$1" overlay="$2" reset="$3"
  if [[ "$reset" -eq 1 && -f "$overlay" ]]; then
    echo "==> --reset: elimino le modifiche ($overlay), la VM ripartira' pulita."
    rm -f "$overlay"
  fi
  if [[ ! -f "$overlay" ]]; then
    qemu-img create -q -f qcow2 -F qcow2 -b "$base" "$overlay"
  fi
}

# ---------------------------------------------------------------------------
# Porte TCP in ascolto sull'host
# ---------------------------------------------------------------------------
lab_port_in_use() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1
  elif command -v ss >/dev/null 2>&1; then
    ss -ltn 2>/dev/null | grep -qE "[:.]${port}[[:space:]]"
  else
    return 1
  fi
}

lab_udp_port_in_use() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -iUDP:"$port" >/dev/null 2>&1
  elif command -v ss >/dev/null 2>&1; then
    ss -lun 2>/dev/null | grep -qE "[:.]${port}[[:space:]]"
  else
    return 1
  fi
}

lab_check_ports() {  # lab_check_ports <nome-vm> <porta>...
  local name="$1"; shift
  local p busy=0
  for p in "$@"; do
    if lab_port_in_use "$p"; then
      echo "==> La porta TCP $p e' gia' in uso: QEMU non potra' impostare il port forwarding." >&2
      busy=1
    fi
  done
  if [[ $busy -eq 1 ]]; then
    echo "    Probabilmente una VM $name e' gia' accesa (o un QEMU e' rimasto appeso)." >&2
    echo "    Chiudila, oppure termina il processo:  pkill -f 'qemu-system.*-name $name'" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# Accelerazione hardware
# ---------------------------------------------------------------------------
# Imposta ACCEL_ARGS e CPU_ARGS per un guest dell'architettura indicata.
# Guest della stessa architettura dell'host: HVF (macOS) / KVM (Linux).
# Altrimenti emulazione TCG multi-thread (piu' lenta, ma funziona ovunque:
# e' il caso di Kali/Metasploitable/DVWA x86 su Apple Silicon).
lab_select_accel() {  # lab_select_accel <amd64|arm64> <cpu-model-per-tcg>
  local guest_arch="$1" tcg_cpu="$2"
  ACCEL_ARGS=(); CPU_ARGS=(); TCG_ARGS=(-accel "tcg,thread=multi,tb-size=512")
  [[ -n "$tcg_cpu" ]] && TCG_CPU_ARGS=(-cpu "$tcg_cpu") || TCG_CPU_ARGS=()
  if [[ "$guest_arch" == "$HOST_ARCH" ]]; then
    if [[ "$OS" == "Darwin" ]]; then
      ACCEL_ARGS=(-accel hvf); CPU_ARGS=(-cpu host)
      ACCEL_DESC="nativa, accelerata (HVF)"
      return
    elif [[ "$OS" == "Linux" && -e /dev/kvm ]]; then
      if [[ -r /dev/kvm && -w /dev/kvm ]]; then
        ACCEL_ARGS=(-accel kvm); CPU_ARGS=(-cpu host)
        ACCEL_DESC="nativa, accelerata (KVM)"
        return
      fi
      echo "==> /dev/kvm presente ma non accessibile dall'utente '$(id -un)': uso l'emulazione software (TCG)." >&2
      echo "    Per abilitare KVM (molto piu' veloce): sudo usermod -aG kvm $(id -un)   # poi logout/login" >&2
    fi
  fi
  ACCEL_ARGS=("${TCG_ARGS[@]}"); CPU_ARGS=("${TCG_CPU_ARGS[@]+"${TCG_CPU_ARGS[@]}"}")
  if [[ "$guest_arch" == "$HOST_ARCH" ]]; then
    ACCEL_DESC="emulata via TCG (accelerazione hardware non disponibile)"
  else
    ACCEL_DESC="emulata via TCG su host $HOST_ARCH (piu' lenta)"
  fi
}

# Esegue la funzione run_qemu con l'accelerazione scelta; se QEMU esce con
# errore e l'accelerazione era hardware, riprova in TCG (stesso schema e stessi
# messaggi degli script Phoenix/Nebula: su macOS beta l'Hypervisor.framework
# puo' rifiutare il binario QEMU di Homebrew).
lab_run_with_fallback() {
  local status
  set +e
  run_qemu "${ACCEL_ARGS[@]+"${ACCEL_ARGS[@]}"}" "${CPU_ARGS[@]+"${CPU_ARGS[@]}"}"
  status=$?
  set -e
  if [[ $status -ne 0 && "${ACCEL_ARGS[*]-}" != "${TCG_ARGS[*]}" && ${#ACCEL_ARGS[@]} -gt 0 ]]; then
    echo "==> QEMU si e' interrotto con l'accelerazione hardware attiva (${ACCEL_ARGS[*]})." >&2
    if [[ "$OS" == "Darwin" ]]; then
      echo "    Su alcune versioni recenti/beta di macOS l'Hypervisor.framework rifiuta il" >&2
      echo "    binario QEMU di Homebrew: vedi 'Problemi comuni' nel README." >&2
    else
      echo "    Su Linux di solito l'utente non ha accesso a /dev/kvm (gruppo 'kvm')." >&2
    fi
    echo "==> Riprovo senza accelerazione hardware (emulazione TCG, piu' lenta)..." >&2
    set +e
    run_qemu "${TCG_ARGS[@]}" "${TCG_CPU_ARGS[@]+"${TCG_CPU_ARGS[@]}"}"
    status=$?
    set -e
  fi
  return "$status"
}

# ---------------------------------------------------------------------------
# Argomenti QEMU per la rete lab
# ---------------------------------------------------------------------------
# Lato bersaglio: una scheda collegata via UDP al processo di Kali.
lab_target_net_args() {  # lab_target_net_args <link "porta_bersaglio:porta_kali"> <nic-model> <mac>
  local link="$1" nic="$2" mac="$3"
  local tport="${link%%:*}" kport="${link##*:}"
  if lab_udp_port_in_use "$tport"; then
    echo "==> La porta UDP $tport (rete lab) e' gia' in uso: questa VM e' forse gia' accesa?" >&2
    exit 1
  fi
  LAB_NET_ARGS=(
    -netdev "socket,id=lab,udp=${LAB_BIND}:${kport},localaddr=${LAB_BIND}:${tport}"
    -device "${nic},netdev=lab,mac=${mac}"
  )
}

# Lato Kali: un hub a cui sono collegati la scheda lab di Kali e un link UDP
# per ciascun bersaglio.
lab_kali_net_args() {  # lab_kali_net_args <nic-model> <mac>
  local nic="$1" mac="$2" i=0 link tport kport
  LAB_NET_ARGS=(
    -netdev "hubport,id=labk,hubid=1"
    -device "${nic},netdev=labk,mac=${mac}"
  )
  for link in "$LAB_LINK_METASPLOITABLE" "$LAB_LINK_DVWA"; do
    i=$((i + 1))
    tport="${link%%:*}"; kport="${link##*:}"
    if lab_udp_port_in_use "$kport"; then
      echo "==> La porta UDP $kport (rete lab) e' gia' in uso: Kali e' forse gia' accesa?" >&2
      exit 1
    fi
    LAB_NET_ARGS+=(
      -netdev "socket,id=lablink${i},udp=${LAB_BIND}:${tport},localaddr=${LAB_BIND}:${kport}"
      -netdev "hubport,id=labhub${i},hubid=1,netdev=lablink${i}"
    )
  done
}

# Socket del monitor QEMU (per diagnostica e spegnimento pulito), es.:
#   echo system_powerdown | nc -U ~/.sicurezza-lab/<vm>/monitor.sock
lab_monitor_args() {  # lab_monitor_args <install-dir>
  MONITOR_SOCK="$1/monitor.sock"
  rm -f "$MONITOR_SOCK"
  MONITOR_ARGS=(-monitor "unix:${MONITOR_SOCK},server,nowait")
}
