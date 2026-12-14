<#
.SYNOPSIS
    Installa QEMU (se necessario) e avvia Metasploitable 2 su Windows.

.DESCRIPTION
    Usa la release ufficiale metasploitable-linux-2.0.0.zip (Rapid7): se non e'
    accanto a questo script la scarica da SourceForge e ne verifica l'MD5. Il
    disco viene convertito una volta in qcow2; le modifiche finiscono in un
    overlay separato (-Reset le cancella). Equivalente di run-metasploitable.sh.

.PARAMETER Headless
    Nessuna finestra: la VM si usa solo via SSH/HTTP (default: finestra con console).

.PARAMETER Mem
    RAM della VM (default: 512M).

.PARAMETER NoLab
    Non collegare la VM alla rete lab con Kali.

.PARAMETER Reset
    Scarta tutte le modifiche e riparti dall'immagine originale.

.NOTES
    Credenziali: msfadmin / msfadmin
    SSH:  ssh -p 2225 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa msfadmin@127.0.0.1
    Web:  http://127.0.0.1:8081
#>

[CmdletBinding()]
param(
    [switch]$Headless,
    [string]$Mem = "512M",
    [switch]$NoLab,
    [switch]$Reset,
    [int]$SshPort = 2225,
    [int]$HttpPort = 8081
)

$ErrorActionPreference = "Stop"
$script:ScriptDir = $PSScriptRoot
. (Join-Path $PSScriptRoot "..\lab-common.ps1")
Start-LabLog "metasploitable"

$ZipName = "metasploitable-linux-2.0.0.zip"
$ZipMd5 = "abb0a95bd4422397ed235a7284e2ed7f"   # da SourceForge (file info)
$Url = if ($env:MSF_URL) { $env:MSF_URL } else { "https://sourceforge.net/projects/metasploitable/files/Metasploitable2/$ZipName/download" }

$InstallDir = Join-Path $script:LabHome "metasploitable"
$BaseDisk = Join-Path $InstallDir "metasploitable-base.qcow2"
$Disk = Join-Path $InstallDir "metasploitable.qcow2"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null

Select-LabAccel "amd64" $null
Write-Host "==> Metasploitable (x86 32 bit): $($script:AccelDesc)"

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
        Write-Host "==> $ZipName non trovato in $PSScriptRoot`: lo scarico (~830 MB)."
        Invoke-LabDownload $Url $Zip
    }
    Write-Host "==> Verifica MD5 di $ZipName..."
    $actual = Get-LabHash MD5 $Zip
    if ($actual -ne $ZipMd5) {
        Write-Error "MD5 non corrispondente (atteso $ZipMd5, trovato $actual): cancella $Zip e rilancia."
        exit 1
    }
    $Tmp = Join-Path $InstallDir "extract.tmp"
    if (Test-Path $Tmp) { Remove-Item -Recurse -Force $Tmp }
    Write-Host "==> Estrazione e conversione del disco in qcow2 (una sola volta)..."
    Expand-LabArchive $Zip $Tmp
    $Vmdk = Get-ChildItem -Path $Tmp -Recurse -Filter "Metasploitable.vmdk" | Select-Object -First 1
    & $script:QemuImg convert -p -O qcow2 $Vmdk.FullName "$BaseDisk.tmp"
    if ($LASTEXITCODE -ne 0) { Write-Error "Conversione del disco fallita."; exit 1 }
    Move-Item -Force "$BaseDisk.tmp" $BaseDisk
    Remove-Item -Recurse -Force $Tmp
}
Initialize-LabOverlay $BaseDisk $Disk $Reset.IsPresent

# 3) Avvio
Assert-LabPortsFree "metasploitable" @($SshPort, $HttpPort)
$LabArgs = @()
if (-not $NoLab) {
    $LabArgs = Get-LabTargetNetArgs $script:LabLinkMetasploitable "e1000" "52:54:00:56:01:01"
}
$DisplayArgs = if ($Headless) { @("-display", "none") } else { @() }

Write-Host "==> Avvio Metasploitable ($(if ($Headless) {'headless'} else {'GUI'}))"
Write-Host "    Login:  msfadmin / msfadmin"
Write-Host "    SSH:    ssh -p $SshPort -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa msfadmin@127.0.0.1"
Write-Host "    Web:    http://127.0.0.1:$HttpPort"
if (-not $NoLab) {
    Write-Host "    Rete lab con Kali: nella VM esegui una volta per sessione"
    Write-Host "      sudo ifconfig eth1 $($script:LabNetPrefix).101 netmask 255.255.255.0 up"
}

$QemuArgs = @("-name", "metasploitable") + (Get-LabMonitorArgs "metasploitable") + @(
    "-m", $Mem,
    "-drive", "file=$Disk,if=ide,format=qcow2",
    "-netdev", "user,id=nat,hostfwd=tcp:127.0.0.1:${SshPort}-:22,hostfwd=tcp:127.0.0.1:${HttpPort}-:80",
    "-device", "e1000,netdev=nat"
) + $LabArgs + $DisplayArgs

$Status = Invoke-LabQemuWithFallback $QemuExe $QemuArgs
exit $Status
