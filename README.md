# Sicurezza delle Applicazioni Modulo 1

Materiale per le esercitazioni pratiche del corso: un container Docker
(**vulnbox**) con gli esempi vulnerabili delle slide, e script per avviare
in locale le VM didattiche di [exploit.education](https://exploit.education)
(**Phoenix** e **Nebula**) e il laboratorio di penetration testing
(**Kali Linux**, **Metasploitable 2**, **DVWA**) tramite QEMU, senza dover
installare manualmente VirtualBox/VMware. Ogni script QEMU installa QEMU se manca, scarica
l'immagine ufficiale e avvia la VM con il forwarding SSH già configurato.

Compatibili con **macOS (Intel e Apple Silicon)**, **Linux** (distro apt,
dnf/yum, pacman, zypper) e **Windows**.

## Struttura

```
docker/
  vulnbox/             # esempi delle slide (memory corruption, format
                        # string, ROP, static/dynamic analysis, contromisure)
scripts/
  phoenix/
    run-phoenix.sh    # macOS + Linux
    run-phoenix.ps1   # Windows
  nebula/
    run-nebula.sh      # macOS + Linux
    run-nebula.ps1      # Windows
  kali_linux/
    run-kali.sh / .ps1             # Kali Linux (attaccante)
  metasploitable/
    run-metasploitable.sh / .ps1   # Metasploitable 2 (bersaglio)
  DVWA/
    run-dvwa.sh / .ps1             # DVWA del corso (bersaglio web)
  lab-common.sh / .ps1   # funzioni comuni ai tre script del laboratorio
```

## vulnbox (Docker)

Container Debian con gli esempi C delle slide del corso (memory corruption,
format string, return-to-libc/ROP, static/dynamic analysis, contromisure —
NX, stack canary, ASLR): a differenza di Phoenix/Nebula, non è
exploit.education ma materiale specifico di questo corso, pensato per
esercitarsi in aula insieme al docente.

Non serve clonare il repo né buildare nulla: l'immagine è pubblicata su
GitHub Container Registry.

```bash
docker pull ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest
docker run -d --name vulnbox -p 127.0.0.1:2201:22 --cap-add=SYS_PTRACE \
    ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest
ssh -p 2201 student@localhost   # password: student
```

**Su Mac Apple Silicon (o qualunque host arm64)** il comando sopra fallisce
con `no image found in image index for architecture "arm64"`: il tag
`:latest` contiene solo l'immagine amd64 e Docker/Podman non ripiegano da
soli sull'emulazione. Usare invece la variante arm64 nativa (consigliata,
gdb live/strace/ASLR reale funzionanti):

```bash
docker pull ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest-arm64
docker run -d --name vulnbox-arm64 -p 127.0.0.1:2202:22 --cap-add=SYS_PTRACE \
    --security-opt seccomp=unconfined \
    ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest-arm64
ssh -p 2202 student@localhost   # password: student
```

oppure, se servono gli esempi a 32 bit (`bin/i386/`), usare l'immagine
amd64 in emulazione, indicando `--platform linux/amd64` sia su `docker pull`
che su `docker run` (gdb live/strace non funzionano sotto emulazione):

```bash
docker pull --platform linux/amd64 ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest
docker run -d --platform linux/amd64 --name vulnbox -p 127.0.0.1:2201:22 \
    --cap-add=SYS_PTRACE --security-opt seccomp=unconfined \
    ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest
ssh -p 2201 student@localhost   # password: student
```

Le due varianti possono girare in parallelo (porte 2201 e 2202). Se `docker
run` segnala `the container name "vulnbox" is already in use`, esiste già un
container con quel nome (es. da un avvio precedente o da `docker compose`):
rimuoverlo con `docker rm vulnbox` oppure usare un altro `--name`.

### Chiudere vulnbox a fine sessione

Il container resta acceso in background finché non viene fermato
(`exit` nella sessione SSH chiude solo la connessione, non il container):

```bash
docker stop vulnbox          # ferma il container (riavviabile con: docker start vulnbox)
docker rm vulnbox            # opzionale: lo elimina (al prossimo uso si rifà docker run)
```

Per la variante arm64 sostituire `vulnbox` con `vulnbox-arm64`. Per vedere
quali container sono attivi: `docker ps` (`docker ps -a` include quelli fermi).
Rimuovere il container **non** cancella l'immagine scaricata: per liberare
anche lo spazio su disco, `docker rmi ghcr.io/sicurezzaappdisegimuniparthenope/vulnbox:latest`
(o `:latest-arm64`).

Dettagli, credenziali, elenco esempi e limiti noti (es. `ptrace`/gdb live
sotto emulazione su Apple Silicon) in [`docker/vulnbox/README.md`](docker/vulnbox/README.md).

## Prerequisiti (Phoenix / Nebula via QEMU)

- **macOS / Linux**: `bash`, `curl`, `tar`. Su macOS non serve installare
  Homebrew a mano: se assente, lo script lo installa automaticamente (script
  ufficiale da [brew.sh](https://brew.sh)) prima di usarlo per installare
  QEMU — verrà chiesta la password amministratore. Su Linux serve un package
  manager supportato (apt, dnf/yum, pacman, zypper) per l'installazione
  automatica di QEMU.
- **Windows**: PowerShell 5.1+ (incluso in Windows 10/11), `tar` (incluso di
  default da Windows 10 1803+). [winget](https://learn.microsoft.com/it-it/windows/package-manager/winget/)
  o [Chocolatey](https://chocolatey.org/) per l'installazione automatica di
  QEMU — se assenti, installa QEMU manualmente da
  [qemu.weilnetz.de/w64](https://qemu.weilnetz.de/w64/) e rilancia lo script.
- Circa **1–2 GB di spazio libero** per ciascuna VM scaricata (le immagini
  vengono salvate in `~/.exploit-education/` e riusate ai run successivi).

Gli script vanno eseguiti **individualmente da ogni studente sulla propria
macchina** — non richiedono clonare il repository con permessi speciali, solo
gli script stessi.

## Log (Phoenix / Nebula via QEMU)

Ogni esecuzione degli script bash (macOS/Linux) scrive un log dettagliato
(tutto l'output a schermo più la traccia dei comandi eseguiti) in una
cartella `logs/` creata accanto allo script stesso
(`scripts/phoenix/logs/phoenix-AAAAMMGG-HHMMSS.log`,
`scripts/nebula/logs/nebula-AAAAMMGG-HHMMSS.log`). Utile per diagnosticare un
problema (es. da allegare quando si chiede supporto). I file `*.log` sono
esclusi dal repository via `.gitignore`.

## Phoenix

Livelli su buffer overflow, format string ed heap exploitation su un sistema
"old-style" senza mitigazioni moderne.

### macOS / Linux

```bash
chmod +x scripts/phoenix/run-phoenix.sh   # solo la prima volta
./scripts/phoenix/run-phoenix.sh
```

### Windows (PowerShell)

```powershell
.\scripts\phoenix\run-phoenix.ps1
```

> Se PowerShell blocca l'esecuzione: apri PowerShell come utente normale e
> lancia una volta `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`,
> oppure esegui lo script con
> `powershell -ExecutionPolicy Bypass -File .\scripts\phoenix\run-phoenix.ps1`.

### Accesso

In modalità `--headless` (default) il log di boot scorre direttamente nel
terminale: la VM è pronta quando compare il prompt di login, es.:

```
Phoenix - brought to you by https://exploit.education/phoenix/
phoenix-arm64 login:
```

A quel punto, da un altro terminale:

```bash
ssh -p 2222 user@127.0.0.1     # password: user
ssh -p 2222 root@127.0.0.1     # password: root
```

I livelli si trovano in `/opt/phoenix/<architettura>` (es. `/opt/phoenix/amd64`
o `/opt/phoenix/arm64` a seconda dell'immagine scaricata).

### Opzioni disponibili (identiche su bash e PowerShell)

| Opzione (bash) | Opzione (PowerShell) | Descrizione | Default |
|---|---|---|---|
| `--headless` | *(default)* | Nessuna finestra grafica, output su console | attivo |
| `--gui` | `-Gui` | Avvia con finestra grafica QEMU | — |
| `--port PORT` | `-Port PORT` | Porta locale per SSH | 2222 |
| `--mem SIZE` | `-Mem SIZE` | RAM della VM (es. `1024M`, `2G`) | 1024M |
| `--arch amd64\|arm64` | `-Arch amd64\|arm64` | Forza l'architettura immagine | auto-rilevata |

Esempio:

```bash
./scripts/phoenix/run-phoenix.sh --gui --port 2200 --mem 2G
```

Su **Apple Silicon** e **Linux arm64** l'immagine `arm64` viene scaricata ed
eseguita **nativamente** (accelerazione hardware via HVF/KVM): nessuna perdita
di prestazioni rispetto a una VM "vera".

## Nebula

20 livelli classici di privilege escalation locale su Linux. A differenza di
Phoenix, è distribuita **solo** come ISO x86 a 32 bit avviabile direttamente
(nessuna installazione richiesta) — viene quindi sempre eseguita in emulazione
x86 via QEMU (nativa/accelerata su host x86_64, via TCG — più lenta ma
funzionante — su host arm64 come Apple Silicon).

### macOS / Linux

```bash
chmod +x scripts/nebula/run-nebula.sh   # solo la prima volta
./scripts/nebula/run-nebula.sh
```

### Windows (PowerShell)

```powershell
.\scripts\nebula\run-nebula.ps1
```

### Accesso

Attendere il boot della VM (10–30 secondi circa), poi:

```bash
ssh -p 2223 level00@127.0.0.1   # password: level00, per iniziare dal livello 0
ssh -p 2223 nebula@127.0.0.1    # password: nebula, poi "sudo -s" (password: nebula) per root
```

### Opzioni disponibili

| Opzione (bash) | Opzione (PowerShell) | Descrizione | Default |
|---|---|---|---|
| `--headless` | *(default)* | Nessuna finestra grafica | attivo |
| `--gui` | `-Gui` | Avvia con finestra grafica QEMU | — |
| `--port PORT` | `-Port PORT` | Porta locale per SSH | 2223 |
| `--mem SIZE` | `-Mem SIZE` | RAM della VM | 512M |

### Nota sulla scheda di rete

exploit.education non pubblica un comando QEMU ufficiale per Nebula (a
differenza di Phoenix): lo script usa il modello di rete `rtl8139`, il più
comune nei walkthrough della community. Se dopo il boot la VM non ottiene un
indirizzo IP via DHCP (SSH non risponde), prova un modello alternativo:

```bash
# macOS/Linux
NIC_MODEL=e1000 ./scripts/nebula/run-nebula.sh
# in alternativa: pcnet
```

```powershell
# Windows
.\scripts\nebula\run-nebula.ps1 -NicModel e1000
```

## Laboratorio di penetration testing: Kali, Metasploitable, DVWA

Tre VM che lavorano insieme: **Kali Linux** (attaccante), **Metasploitable 2**
e **DVWA** (bersagli volutamente vulnerabili). Gli script hanno la stessa
struttura di quelli di Phoenix/Nebula: installano QEMU se manca, preparano
l'immagine la prima volta e avviano la VM. Requisiti come sopra; su Linux,
per Kali, serve anche 7-Zip (lo script lo installa se manca).

```bash
# macOS / Linux (in tre terminali, in qualunque ordine)
./scripts/kali_linux/run-kali.sh
./scripts/metasploitable/run-metasploitable.sh
./scripts/DVWA/run-dvwa.sh
```

```powershell
# Windows
powershell -ExecutionPolicy Bypass -File .\scripts\kali_linux\run-kali.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\metasploitable\run-metasploitable.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\DVWA\run-dvwa.ps1
```

| VM | Immagine | Credenziali | Dall'host (127.0.0.1) |
|----|----------|-------------|-----------------------|
| Kali | immagine QEMU ufficiale, scaricata da cdimage.kali.org (~3,7 GB, ~16 GB estratta) | `kali` / `kali` | SSH 2224 |
| Metasploitable 2 | `metasploitable-linux-2.0.0.zip` ufficiale (scaricata da SourceForge se manca) | `msfadmin` / `msfadmin` | SSH 2225, HTTP 8081 |
| DVWA | `DVWA_LATEST.zip` del corso, **da copiare in `scripts/DVWA/`** (o `DVWA_URL=...`) | console `ubuntu` / `ubuntu`; web `admin` / `password` | HTTP 8080, SSH 2226 |

- Gli archivi stanno nella cartella di ciascuno script (esclusi da git: sono
  oltre il limite di 100 MB per file di GitHub). I dischi di lavoro stanno in
  `~/.sicurezza-lab/` (`%USERPROFILE%\.sicurezza-lab` su Windows): l'immagine
  originale non viene mai modificata, le modifiche finiscono in un overlay.
  **`--reset` / `-Reset`** riporta la VM allo stato originale in un istante.
- Le integrità sono verificate: SHA256 ufficiale per Kali, MD5 di SourceForge
  per Metasploitable, SHA256 del manifest `.mf` per DVWA.
- Opzioni comuni: `--gui` (default) / `--headless`, `--mem SIZE`, `--no-lab`,
  `--reset`; Kali anche `--cpus N`, `--arch amd64|arm64`, `--res WxH`
  (risoluzione del desktop, default `1920x1080`; su macOS la finestra è
  ridimensionabile e scala il contenuto) e `--rdp` (vedi sotto) (PowerShell:
  `-Headless`, `-Mem`, `-NoLab`, `-Reset`, `-Cpus`, `-Arch`, `-Res`, `-Rdp`).

### Kali via RDP (consigliato: nessuna finestra QEMU)

`--rdp` / `-Rdp` avvia Kali senza finestra e inoltra la porta RDP su
`127.0.0.1:3390` (`RDP_PORT` / `-RdpPort` per cambiarla): ci si collega con
un client RDP (Windows App su macOS, Connessione Desktop remoto su Windows,
Remmina su Linux) come utente `kali` / `kali`, e la risoluzione la decide il
client (finestra ridimensionabile, tutto schermo, tastiera del client).

xrdp non è incluso nell'immagine ufficiale: va installato **una volta sola**
(resta nell'overlay; `--reset` lo cancella). Avviare Kali con `--gui` (o
`--headless` + VNC), aprire un terminale ed eseguire:

```bash
sudo apt-get update && sudo apt-get install -y xrdp xorgxrdp
sudo adduser xrdp ssl-cert    # senza, xrdp non legge la chiave TLS
# 24 bit invece di 32: disattiva la pipeline grafica GFX (H.264/RFX), con
# cui Windows App su macOS mostra solo uno schermo nero (o resta fermo al
# primo fotogramma) anche se il desktop in Kali e' disegnato correttamente
sudo sed -i 's/^max_bpp=32/max_bpp=24/' /etc/xrdp/xrdp.ini
sudo systemctl enable --now xrdp
```

Poi spegnere Kali e riavviarla con `--rdp`. Non riavviare xrdp con una
sessione RDP aperta: la sessione resta orfana e le connessioni successive
danno schermo nero (Xfce rifiuta una seconda sessione per lo stesso utente);
in quel caso fare logout o `pkill -x -u kali xfce4-session` via SSH. Non fare login sul desktop locale
(finestra/VNC) con lo stesso utente mentre si usa RDP: la sessione RDP
fallirebbe.

Su Apple Silicon (Kali amd64 emulata) dopo il login la finestra RDP resta
**nera per ~40 secondi** mentre parte la sessione Xfce: è normale, basta
attendere. Conviene disattivare gli effetti grafici di Xfce (in emulazione li
calcola la CPU e rallentano molto RDP), una volta sola, da un terminale in
Kali: `xfconf-query -c xfwm4 -p /general/use_compositing -s false`.

### Kali su Apple Silicon: amd64 (default) o arm64

- **`--arch amd64` (default ovunque)**: l'immagine QEMU ufficiale, già
  installata e persistente. Su Apple Silicon gira **emulata** (TCG): funziona
  (testato: desktop al login in ~2 minuti, nmap/curl regolari), ma è più lenta
  di una VM nativa.
- **`--arch arm64`**: Kali non pubblica un'immagine QEMU arm64 e le ISO live
  2026.x sono solo via torrent, quindi lo script usa la **ISO installer**
  arm64 con un disco virtuale vuoto: al primo avvio si completa
  l'installazione guidata ("Graphical install", ~15 minuti); dagli avvii
  successivi parte la Kali installata, **nativa e veloce** (HVF).

Metasploitable e DVWA esistono solo per x86: su Apple Silicon sono sempre
emulate (Metasploitable fa il boot in ~30 s, DVWA in 1–2 minuti).

### Rete tra le VM

Ogni VM ha due schede di rete:

1. **NAT** (sempre attiva): Internet e port forwarding verso l'host (tabella
   sopra). Da Kali i servizi esposti sull'host si raggiungono anche su
   `10.0.2.2` (es. DVWA: `http://10.0.2.2:8080`).
2. **lab** (`192.168.56.0/24`): un segmento Ethernet privato fra le tre VM,
   **non visibile sulla LAN fisica**, realizzato con link UDP su `127.0.0.1`
   verso il processo QEMU di Kali, che fa da switch: **Kali deve essere
   accesa** perché i bersagli si vedano. Gli IP sono statici e vanno impostati
   nei guest (gli script stampano i comandi):

| VM | IP lab | Comando nel guest |
|----|--------|-------------------|
| Kali | 192.168.56.10 | `sudo nmcli con add type ethernet ifname eth1 con-name lab ipv4.method manual ipv4.addresses 192.168.56.10/24 ipv6.method disabled && sudo nmcli con up lab` (una volta sola, resta salvato) |
| Metasploitable | 192.168.56.101 | `sudo ifconfig eth1 192.168.56.101 netmask 255.255.255.0 up` (a ogni avvio) |
| DVWA | 192.168.56.102 | `sudo ip addr add 192.168.56.102/24 dev ens4 && sudo ip link set ens4 up` (a ogni avvio); DVWA è su `http://192.168.56.102:4280` |

Verificato: da Kali `nmap 192.168.56.101` vede tutti i servizi di
Metasploitable e `http://192.168.56.102:4280` risponde.

#### Procedura: Kali → Metasploitable sulla rete lab

1. **Avviare Kali e Metasploitable** (Kali fa da switch della rete lab: deve
   essere accesa perché i bersagli si vedano; conviene avviarla per prima):
   ```bash
   ./scripts/kali_linux/run-kali.sh --rdp          # oppure --gui
   ./scripts/metasploitable/run-metasploitable.sh
   ```
2. **In Kali** (terminale del desktop o `ssh -p 2224 kali@127.0.0.1`), una
   volta sola — la configurazione resta salvata:
   ```bash
   sudo nmcli con add type ethernet ifname eth1 con-name lab \
     ipv4.method manual ipv4.addresses 192.168.56.10/24 ipv6.method disabled
   sudo nmcli con up lab
   ```
3. **In Metasploitable** (console della VM, oppure dal Mac/PC con
   `ssh -p 2225 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa msfadmin@127.0.0.1`,
   password `msfadmin`), **a ogni avvio**:
   ```bash
   sudo ifconfig eth1 192.168.56.101 netmask 255.255.255.0 up
   ```
4. **Verifica e scansioni da Kali**:
   ```bash
   ping -c 3 192.168.56.101
   nmap -sV 192.168.56.101
   nikto -h http://192.168.56.101
   ```

Se `192.168.56.101` non risponde: controllare con `ip -br addr` che `eth1`
abbia l'IP in entrambe le VM e che Kali sia accesa (se il problema persiste,
riavviare Metasploitable dopo Kali). In alternativa, per la
sola parte web, da Kali Metasploitable è raggiungibile anche via NAT su
`http://10.0.2.2:8081` (es. `nikto -h http://10.0.2.2:8081`), ma così si vede
solo la porta inoltrata, non gli altri servizi.

#### Procedura: Kali → DVWA sulla rete lab

1. **Avviare Kali e DVWA** (stessa regola: Kali accesa, conviene per prima;
   DVWA impiega 1–2 minuti al boot in emulazione):
   ```bash
   ./scripts/kali_linux/run-kali.sh --rdp          # oppure --gui
   ./scripts/DVWA/run-dvwa.sh
   ```
2. **In Kali**: se la connessione `lab` è già stata creata (passo 2 della
   procedura per Metasploitable) non serve altro; altrimenti eseguire gli stessi
   comandi `nmcli`.
3. **In DVWA** (console della VM, utente `ubuntu` / `ubuntu`, tastiera
   italiana; oppure dal Mac/PC con `ssh -p 2226 ubuntu@127.0.0.1`), **a ogni
   avvio** — l'interfaccia lab si chiama `ens4`:
   ```bash
   sudo ip addr add 192.168.56.102/24 dev ens4 && sudo ip link set ens4 up
   ```
4. **Verifica e scansioni da Kali** — DVWA risponde sulla porta **4280**, non
   sulla 80:
   ```bash
   ping -c 3 192.168.56.102
   curl -I http://192.168.56.102:4280/login.php
   nikto -h http://192.168.56.102:4280
   ```
   Nel browser di Kali: `http://192.168.56.102:4280`, login `admin` /
   `password`.

Se `192.168.56.102` non risponde: controllare con `ip -br addr` che `ens4`
abbia l'IP in DVWA e `eth1` in Kali, e che Kali sia accesa. In alternativa, da
Kali DVWA è raggiungibile anche via NAT su `http://10.0.2.2:8080` (il port
forwarding dell'host verso la 4280 della VM).

### Note e particolarità

- **SSH verso Metasploitable**: il server (Ubuntu 8.04) usa solo algoritmi
  legacy, i client recenti vanno istruiti:
  `ssh -p 2225 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa msfadmin@127.0.0.1`.
- **DVWA**: la console usa il **layout di tastiera italiano**; DVWA gira in un
  container Docker nella VM, sulla porta **4280** (il forwarding 8080 → 4280 è
  già impostato). La scheda NAT ha il MAC della VM originale
  (`00:0c:29:be:19:e8`): il netplan del guest attiva il DHCP solo su quel MAC.
- **Spegnimento**: chiudere la finestra di QEMU o `Ctrl-C` nel terminale. Ogni
  VM espone anche un monitor QEMU (`~/.sicurezza-lab/<vm>/monitor.sock` su
  macOS/Linux, TCP 45501–45503 su Windows) per uno spegnimento pulito:
  `echo system_powerdown | nc -U ~/.sicurezza-lab/kali/monitor.sock`.
- **Log**: come per Phoenix/Nebula, in `scripts/<vm>/logs/`.

## Uscire dalla VM (modalità headless)

In modalità `--headless`/default, la console seriale della VM è collegata al
terminale. Per terminare QEMU: premi `Ctrl-A` seguito da `X`. In alternativa,
lavora sempre via SSH in un altro terminale e chiudi quello con QEMU con
`Ctrl-C`.

> **Nebula: non usare `sudo shutdown -h now` (o `poweroff`/`halt`) dentro la
> VM per terminare la sessione.** Il kernel Linux i386 della ISO Nebula (del
> 2010) non invia a QEMU il segnale ACPI di spegnimento: il sistema operativo
> si ferma ma il processo QEMU resta acceso "a vuoto", inutilizzabile (SSH
> non risponde più e sulla console/nel log compaiono ripetuti
> `Slirp: Failed to send packet, ret: -1`). Per terminare la sessione usa
> sempre `Ctrl-C` nel terminale dello script (o `Ctrl-A` poi `X` come sopra).
> Se ti ritrovi già in questa situazione, individua e chiudi il processo
> rimasto appeso:
>
> ```bash
> pkill -f qemu-system-i386
> ```
>
> Su Phoenix questo problema non si presenta: l'immagine ufficiale ha un
> kernel moderno con supporto ACPI corretto, quindi `shutdown -h now` fa
> terminare QEMU regolarmente.

## Problemi comuni

- **Il download si interrompe**: rilanciare semplicemente lo script — i file
  parziali vengono scaricati con estensione `.part` e sostituiti solo a
  download completato, quindi un run interrotto non lascia file corrotti.
- **`ssh: connect to host 127.0.0.1 port XXXX: Connection refused`**: la VM
  non ha ancora finito il boot, attendere qualche secondo e riprovare.
- **Porta già in uso**: un'altra istanza è già in ascolto su quella porta —
  usa `--port`/`-Port` con un valore diverso, oppure chiudi l'istanza
  precedente.
- **Windows Defender / SmartScreen blocca lo script**: click destro sul file
  `.ps1` → Proprietà → "Sblocca", oppure usa il flag `-ExecutionPolicy Bypass`
  indicato sopra.
- **macOS, primo avvio senza Homebrew**: lo script installa Homebrew da solo
  ed è normale che l'installazione richieda un paio di minuti e la password
  dell'utente (necessaria a `sudo` per completare il setup). I run successivi
  non ripetono questo passaggio.
