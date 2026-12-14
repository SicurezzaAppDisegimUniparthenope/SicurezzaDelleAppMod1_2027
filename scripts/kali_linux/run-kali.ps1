<#
.SYNOPSIS
    Installa QEMU (se necessario), scarica Kali Linux (se non gia' presente) e
    la avvia su Windows. Equivalente di run-kali.sh.

.DESCRIPTION
    -Arch amd64 (default): immagine ufficiale "Kali QEMU VM", gia' installata e
    persistente; accelerata con WHPX su Windows x64, emulata (TCG) su Windows ARM.
    -Arch arm64: ISO installer arm64 + disco virtuale vuoto (Kali non pubblica
    un'immagine QEMU arm64 e le ISO live sono solo via torrent): al primo avvio
    si completa l'installazione guidata, poi parte la Kali installata.

    Versione: l'ultima su cdimage.kali.org/current, oppure $env:KALI_VERSION.
    Gli archivi scaricati restano in questa cartella (esclusi da git); il disco
    di lavoro sta in %USERPROFILE%\.sicurezza-lab\kali.

.PARAMETER Arch
    amd64 (default) | arm64

.PARAMETER Headless
    Nessuna finestra: desktop via VNC su 127.0.0.1:5901.

.PARAMETER Rdp
    Come -Headless, ma per usare il desktop via RDP su 127.0.0.1:<RdpPort>
    (default 3390; la risoluzione la decide il client RDP). Richiede xrdp nel
    guest (vedi README).

.PARAMETER Mem
    RAM della VM (default: 4G).

.PARAMETER Cpus
    CPU virtuali (default: min(4, CPU dell'host)).

.PARAMETER Res
    Risoluzione del desktop di Kali, LARGHEZZAxALTEZZA (default: 1920x1080).
    In GTK (View > Zoom To Fit) la finestra puo' anche scalare il contenuto.

.PARAMETER NoLab
    Non creare la rete lab verso Metasploitable/DVWA.

.PARAMETER Reset
    amd64: scarta le modifiche e torna all'immagine originale.
    arm64: cancella il disco (Kali andra' reinstallata).

.NOTES
    Credenziali: kali / kali
#>

[CmdletBinding()]
param(
    [ValidateSet("amd64", "arm64")]
    [string]$Arch = "amd64",
    [switch]$Headless,
    [switch]$Rdp,
    [string]$Mem = "4G",
    [int]$Cpus = 0,
    [ValidatePattern("^[0-9]+x[0-9]+$")]
    [string]$Res = "1920x1080",
    [switch]$NoLab,
    [switch]$Reset,
    [int]$SshPort = 2224,
    [int]$RdpPort = 3390
)

$ErrorActionPreference = "Stop"
$script:ScriptDir = $PSScriptRoot
. (Join-Path $PSScriptRoot "..\lab-common.ps1")
Start-LabLog "kali-$Arch"

$Mirror = if ($env:KALI_MIRROR) { $env:KALI_MIRROR } else { "https://cdimage.kali.org" }
$KaliVersion = $env:KALI_VERSION
$InstallDir = Join-Path $script:LabHome "kali"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

if ($Cpus -le 0) { $Cpus = [Math]::Min(4, [Environment]::ProcessorCount) }

Select-LabAccel $Arch "max"
Write-Host "==> Kali ${Arch}: $($script:AccelDesc)"
if ($Arch -eq "amd64" -and (Get-LabHostArch) -eq "arm64") {
    Write-Host "    Nota: amd64 emulata e' sensibilmente piu' lenta (primo boot 2-4 minuti)."
}

# 1) QEMU
Install-LabQemu
$QemuBin = if ($Arch -eq "arm64") { "qemu-system-aarch64.exe" } else { "qemu-system-x86_64.exe" }
$QemuExe = Get-QemuExe $QemuBin
$script:QemuImg = Get-QemuExe "qemu-img.exe"
if (-not $QemuExe -or -not $script:QemuImg) {
    Write-Error "$QemuBin / qemu-img non trovati dopo l'installazione. Riavvia il terminale o verifica il PATH."
    exit 1
}

# 2) Download e verifica
function Resolve-KaliVersion($Flavor) {
    if ($script:KaliVersion) { return }
    Write-Host "==> Ricerca dell'ultima versione di Kali su $Mirror/current/ ..."
    $page = (Invoke-WebRequest -UseBasicParsing -Uri "$Mirror/current/").Content
    $m = [regex]::Match($page, "kali-linux-(\d{4}\.\d+[a-z]?)-$Flavor")
    if (-not $m.Success) {
        Write-Error "Impossibile determinare la versione corrente di Kali: impostala a mano, es. `$env:KALI_VERSION='2026.3'"
        exit 1
    }
    $script:KaliVersion = $m.Groups[1].Value
    Write-Host "==> Ultima versione: $($script:KaliVersion)"
}

function Get-KaliFile($Name) {
    $path = Join-Path $PSScriptRoot $Name
    if (-not (Test-Path $path)) {
        Invoke-LabDownload "$Mirror/kali-$($script:KaliVersion)/$Name" $path
    }
    Write-Host "==> Verifica SHA256 di $Name..."
    try {
        $sums = (Invoke-WebRequest -UseBasicParsing -Uri "$Mirror/kali-$($script:KaliVersion)/SHA256SUMS").Content
    } catch { $sums = "" }
    $line = ($sums -split "`n") | Where-Object { $_ -match "\s$([regex]::Escape($Name))\s*$" } | Select-Object -First 1
    if (-not $line) { Write-Host "    (SHA256SUMS non raggiungibile: verifica saltata)"; return $path }
    $expected = ($line -split '\s+')[0].ToLower()
    $actual = Get-LabHash SHA256 $path
    if ($actual -ne $expected) {
        Write-Error "SHA256 non corrispondente per $Name (atteso $expected, trovato $actual): cancella $path e rilancia."
        exit 1
    }
    Write-Host "    OK"
    return $path
}

function Find-LocalFile($Pattern) {
    Get-ChildItem -Path $PSScriptRoot -Filter $Pattern -ErrorAction SilentlyContinue |
        Sort-Object Name | Select-Object -Last 1
}

if ($Arch -eq "amd64") {
    $BaseDisk = Join-Path $InstallDir "kali-amd64-base.qcow2"
    $Disk = Join-Path $InstallDir "kali-amd64.qcow2"
    if (-not (Test-Path $BaseDisk)) {
        $local = Find-LocalFile "kali-linux-*-qemu-amd64.7z"
        if ($local -and -not $script:KaliVersion) {
            $script:KaliVersion = $local.Name -replace '^kali-linux-', '' -replace '-qemu-amd64\.7z$', ''
            Write-Host "==> Trovato archivio locale: $($local.Name)"
        }
        Resolve-KaliVersion "qemu-amd64"
        Write-Host "==> Immagine QEMU Kali $($script:KaliVersion) amd64 (~3,7 GB da scaricare, ~16 GB estratta)"
        $archive = Get-KaliFile "kali-linux-$($script:KaliVersion)-qemu-amd64.7z"
        $Tmp = Join-Path $InstallDir "extract.tmp"
        if (Test-Path $Tmp) { Remove-Item -Recurse -Force $Tmp }
        Write-Host "==> Estrazione (una sola volta, qualche minuto)..."
        Expand-LabArchive $archive $Tmp
        $qcow = Get-ChildItem -Path $Tmp -Recurse -Filter "*.qcow2" | Select-Object -First 1
        if (-not $qcow) { Write-Error "Nessun .qcow2 nell'archivio $archive."; exit 1 }
        Move-Item -Force $qcow.FullName $BaseDisk
        Remove-Item -Recurse -Force $Tmp
    }
    Initialize-LabOverlay $BaseDisk $Disk $Reset.IsPresent
} else {
    $Disk = Join-Path $InstallDir "kali-arm64.qcow2"
    $local = Find-LocalFile "kali-linux-*-installer-arm64.iso"
    if ($local -and -not $script:KaliVersion) {
        $script:KaliVersion = $local.Name -replace '^kali-linux-', '' -replace '-installer-arm64\.iso$', ''
        Write-Host "==> Trovata ISO locale: $($local.Name)"
    }
    Resolve-KaliVersion "installer-arm64"
    Write-Host "==> ISO installer Kali $($script:KaliVersion) arm64 (~3,8 GB)"
    $Iso = Get-KaliFile "kali-linux-$($script:KaliVersion)-installer-arm64.iso"
    if ($Reset -and (Test-Path $Disk)) {
        Write-Host "==> -Reset: elimino il disco $Disk (Kali andra' reinstallata)."
        Remove-Item -Force $Disk
    }
    if (-not (Test-Path $Disk)) {
        & $script:QemuImg create -q -f qcow2 $Disk 80G
        Write-Host "==> Creato disco vuoto $Disk (80G max): al primo avvio parte l'installer ('Graphical install')."
    }
    $UefiCode = @(
        (Join-Path (Split-Path $QemuExe) "share\edk2-aarch64-code.fd"),
        "C:\Program Files\qemu\share\edk2-aarch64-code.fd"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $UefiCode) { Write-Error "Firmware UEFI edk2-aarch64-code.fd non trovato nella cartella di QEMU."; exit 1 }
    $UefiVars = Join-Path $InstallDir "kali-arm64-efivars.fd"
    if (-not (Test-Path $UefiVars)) {
        & $script:QemuImg create -q -f raw $UefiVars ((Get-Item $UefiCode).Length)
    }
}

# 3) Avvio
if ($Rdp) { $Headless = [switch]$true }
Assert-LabPortsFree "kali" @($SshPort, $RdpPort)
$LabArgs = @()
if (-not $NoLab) { $LabArgs = Get-LabKaliNetArgs "virtio-net-pci" "52:54:00:56:00:10" }
$ResW, $ResH = $Res.Split("x")
$GpuRes = "xres=$ResW,yres=$ResH"
$DisplayArgs = if ($Headless) { @("-display", "none", "-vnc", "127.0.0.1:1") } else { @("-display", "default") }

Write-Host "==> Avvio Kali $Arch ($(if ($Headless) {'headless, VNC su 127.0.0.1:5901'} else {'GUI'}))"
Write-Host "    Login:  kali / kali   (desktop $Res; tastiera italiana: setxkbmap it)"
Write-Host "    SSH:    ssh -p $SshPort kali@127.0.0.1   (prima abilitalo in Kali: sudo systemctl enable --now ssh)"
Write-Host "    RDP:    127.0.0.1:$RdpPort   (utente kali / kali; richiede xrdp nel guest, vedi README)"
Write-Host "    Dalla Kali, i servizi esposti sull'host sono raggiungibili su 10.0.2.2"
Write-Host "    (es. DVWA: http://10.0.2.2:8080, Metasploitable: 10.0.2.2:8081/2225)."
if (-not $NoLab) {
    Write-Host "    Rete lab (Kali $($script:LabNetPrefix).10, Metasploitable .101, DVWA .102): in Kali, una volta sola:"
    Write-Host "      sudo nmcli con add type ethernet ifname eth1 con-name lab ipv4.method manual ipv4.addresses $($script:LabNetPrefix).10/24 ipv6.method disabled && sudo nmcli con up lab"
}

$Common = @("-name", "kali") + (Get-LabMonitorArgs "kali") + @(
    "-smp", "$Cpus", "-m", $Mem,
    "-netdev", "user,id=nat,hostfwd=tcp:127.0.0.1:${SshPort}-:22,hostfwd=tcp:127.0.0.1:${RdpPort}-:3389",
    "-device", "virtio-net-pci,netdev=nat"
) + $LabArgs + @("-device", "qemu-xhci", "-device", "usb-tablet", "-device", "usb-kbd") + $DisplayArgs

if ($Arch -eq "amd64") {
    $QemuArgs = @("-M", "q35", "-drive", "file=$Disk,if=virtio,format=qcow2", "-device", "virtio-vga,$GpuRes") + $Common
} else {
    $QemuArgs = @(
        "-M", "virt",
        "-drive", "if=pflash,format=raw,readonly=on,file=$UefiCode",
        "-drive", "if=pflash,format=raw,file=$UefiVars",
        "-drive", "if=none,id=hd,format=qcow2,file=$Disk",
        "-device", "virtio-blk-pci,drive=hd,bootindex=0",
        "-device", "virtio-scsi-pci,id=scsi",
        "-drive", "if=none,id=cd,format=raw,media=cdrom,readonly=on,file=$Iso",
        "-device", "scsi-cd,drive=cd,bus=scsi.0,bootindex=1",
        "-device", "virtio-gpu-pci,$GpuRes"
    ) + $Common
}

$Status = Invoke-LabQemuWithFallback $QemuExe $QemuArgs
exit $Status
