<#
.SYNOPSIS
    Installa QEMU (se necessario) e avvia la VM DVWA del corso su Windows.

.DESCRIPTION
    Usa DVWA_LATEST.zip (OVF esportato da VMware, Ubuntu 24.04 + DVWA in
    Docker), da copiare accanto a questo script oppure da scaricare da
    $env:DVWA_URL. Verifica lo SHA256 del disco col manifest .mf dello zip,
    converte il disco una volta in qcow2; le modifiche finiscono in un overlay
    separato (-Reset le cancella). Equivalente di run-dvwa.sh.

.PARAMETER Headless
    Nessuna finestra: la VM si usa solo via browser/SSH (default: finestra con console).

.PARAMETER Mem
    RAM della VM (default: 1024M).

.PARAMETER NoLab
    Non collegare la VM alla rete lab con Kali.

.PARAMETER Reset
    Scarta tutte le modifiche e riparti dall'immagine originale.

.NOTES
    Web:      http://127.0.0.1:8080  (DVWA: admin / password)
    Console:  ubuntu / ubuntu (layout tastiera italiano)
#>

[CmdletBinding()]
param(
    [switch]$Headless,
    [string]$Mem = "1024M",
    [switch]$NoLab,
    [switch]$Reset,
    [int]$HttpPort = 8080,
    [int]$SshPort = 2226
)

$ErrorActionPreference = "Stop"
$script:ScriptDir = $PSScriptRoot
. (Join-Path $PSScriptRoot "..\lab-common.ps1")
Start-LabLog "dvwa"

$ZipName = "DVWA_LATEST.zip"
# MAC della scheda nella VM originale: il netplan del guest attiva il DHCP solo
# sulla scheda con questo MAC (rinominata ens192).
$NatMac = "00:0c:29:be:19:e8"
# DVWA gira in Docker nel guest, pubblicato sulla porta 4280 (non sulla 80).
$GuestPort = 4280

$InstallDir = Join-Path $script:LabHome "dvwa"
$BaseDisk = Join-Path $InstallDir "dvwa-base.qcow2"
$Disk = Join-Path $InstallDir "dvwa.qcow2"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

Select-LabAccel "amd64" "max"
Write-Host "==> DVWA (Ubuntu x86_64): $($script:AccelDesc)"

# 1) QEMU
Install-LabQemu
$QemuExe = Get-QemuExe "qemu-system-x86_64.exe"
$script:QemuImg = Get-QemuExe "qemu-img.exe"
if (-not $QemuExe -or -not $script:QemuImg) {
    Write-Error "QEMU non trovato dopo l'installazione. Riavvia il terminale o verifica il PATH."
    exit 1
}

# 2) Immagine
if (-not (Test-Path $BaseDisk)) {
    $Zip = Join-Path $PSScriptRoot $ZipName
    if (-not (Test-Path $Zip)) {
        if (-not $env:DVWA_URL) {
            Write-Error "Non trovo $Zip. La VM DVWA del corso non e' scaricabile pubblicamente: copia $ZipName (fornito dal docente) in $PSScriptRoot, oppure imposta DVWA_URL e rilancia."
            exit 1
        }
        Invoke-LabDownload $env:DVWA_URL $Zip
    }
    $Tmp = Join-Path $InstallDir "extract.tmp"
    if (Test-Path $Tmp) { Remove-Item -Recurse -Force $Tmp }
    Write-Host "==> Estrazione dello zip (~2,3 GB)..."
    Expand-LabArchive $Zip $Tmp
    $Vmdk = Get-ChildItem -Path $Tmp -Recurse -Filter "*.vmdk" | Select-Object -First 1
    $Mf = Get-ChildItem -Path $Tmp -Recurse -Filter "*.mf" | Select-Object -First 1
    if (-not $Vmdk) { Write-Error "Nessun disco .vmdk dentro $Zip."; exit 1 }
    if ($Mf) {
        $line = Select-String -Path $Mf.FullName -SimpleMatch $Vmdk.Name | Select-Object -First 1
        if ($line) {
            $expected = ($line.Line -replace '.*=\s*', '').Trim().ToLower()
            Write-Host "==> Verifica SHA256 del disco (dal manifest $($Mf.Name))..."
            $actual = Get-LabHash SHA256 $Vmdk.FullName
            if ($actual -ne $expected) {
                Remove-Item -Recurse -Force $Tmp
                Write-Error "SHA256 del disco non corrispondente al manifest (atteso $expected, trovato $actual): zip corrotto?"
                exit 1
            }
        }
    }
    Write-Host "==> Conversione del disco in qcow2 (una sola volta, qualche minuto)..."
    & $script:QemuImg convert -p -O qcow2 $Vmdk.FullName "$BaseDisk.tmp"
    if ($LASTEXITCODE -ne 0) { Write-Error "Conversione del disco fallita."; exit 1 }
    Move-Item -Force "$BaseDisk.tmp" $BaseDisk
    Remove-Item -Recurse -Force $Tmp
}
Initialize-LabOverlay $BaseDisk $Disk $Reset.IsPresent

# 3) Avvio
Assert-LabPortsFree "dvwa" @($HttpPort, $SshPort)
$LabArgs = @()
if (-not $NoLab) {
    # Slot PCI fisso (addr=0x4) => nel guest l'interfaccia si chiama sempre ens4.
    $LabArgs = Get-LabTargetNetArgs $script:LabLinkDvwa "virtio-net-pci,addr=0x4" "52:54:00:56:01:02"
}
$DisplayArgs = if ($Headless) { @("-display", "none") } else { @() }

Write-Host "==> Avvio DVWA ($(if ($Headless) {'headless'} else {'GUI'})) - il boot emulato richiede 1-2 minuti"
Write-Host "    Web:      http://127.0.0.1:$HttpPort   (DVWA: admin / password)"
Write-Host "    Console:  ubuntu / ubuntu   (layout tastiera italiano)"
Write-Host "    SSH:      ssh -p $SshPort ubuntu@127.0.0.1"
if (-not $NoLab) {
    Write-Host "    Rete lab con Kali: nella VM esegui una volta per sessione"
    Write-Host "      sudo ip addr add $($script:LabNetPrefix).102/24 dev ens4 && sudo ip link set ens4 up"
    Write-Host "    poi da Kali: http://$($script:LabNetPrefix).102:$GuestPort"
}

$QemuArgs = @("-name", "dvwa") + (Get-LabMonitorArgs "dvwa") + @(
    "-smp", "2",
    "-m", $Mem,
    "-drive", "file=$Disk,if=virtio,format=qcow2",
    "-netdev", "user,id=nat,hostfwd=tcp:127.0.0.1:${HttpPort}-:${GuestPort},hostfwd=tcp:127.0.0.1:${SshPort}-:22",
    "-device", "virtio-net-pci,addr=0x3,netdev=nat,mac=$NatMac"
) + $LabArgs + $DisplayArgs

$Status = Invoke-LabQemuWithFallback $QemuExe $QemuArgs
exit $Status
