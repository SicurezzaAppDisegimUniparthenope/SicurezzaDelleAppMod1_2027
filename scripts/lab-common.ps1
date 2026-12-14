# Funzioni comuni agli script PowerShell del laboratorio di penetration testing:
#   kali_linux\run-kali.ps1, metasploitable\run-metasploitable.ps1, DVWA\run-dvwa.ps1
# Non va eseguito direttamente: viene incluso (dot-source) dagli script sopra.
# Gli script Phoenix/Nebula restano autonomi e non lo usano.
#
# Rete "lab": vedi la spiegazione completa in lab-common.sh. In breve: ogni VM
# ha una scheda NAT (Internet + port forwarding sull'host) e una scheda "lab"
# collegata via UDP su 127.0.0.1 al processo QEMU di Kali, che fa da switch.
# IP statici: Kali 192.168.56.10, Metasploitable .101, DVWA .102.

$script:LabBind = "127.0.0.1"
$script:LabNetPrefix = "192.168.56"
$script:LabLinkMetasploitable = @{ Target = 40201; Kali = 40101 }
$script:LabLinkDvwa           = @{ Target = 40202; Kali = 40102 }
$script:LabHome = if ($env:LAB_HOME) { $env:LAB_HOME } else { Join-Path $env:USERPROFILE ".sicurezza-lab" }
# Monitor QEMU su TCP locale (su Windows niente socket Unix).
$script:LabMonitorPorts = @{ kali = 45501; metasploitable = 45502; dvwa = 45503 }

function Start-LabLog($Name) {
    $script:LogDir = Join-Path $script:ScriptDir "logs"
    New-Item -ItemType Directory -Force -Path $script:LogDir | Out-Null
    $script:LogFile = Join-Path $script:LogDir "$Name-$(Get-Date -Format 'yyyyMMdd-HHmmss').log"
    try {
        Start-Transcript -Path $script:LogFile -Append | Out-Null
        Write-Host "==> Log dettagliato salvato in: $($script:LogFile)"
    } catch {
        Write-Warning "Impossibile avviare il log su file: $_"
    }
}

function Get-LabHostArch {
    if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "amd64" }
}

function Get-QemuExe($BinName) {
    $cmd = Get-Command $BinName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = Join-Path "C:\Program Files\qemu" $BinName
    if (Test-Path $fallback) { return $fallback }
    return $null
}

function Install-LabQemu {
    if ((Get-QemuExe "qemu-system-x86_64.exe") -and (Get-QemuExe "qemu-img.exe")) {
        Write-Host "==> QEMU gia' installato."
        return
    }
    Write-Host "==> Installazione di QEMU..."
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        winget install --id=SoftwareFreedomConservancy.QEMU -e --accept-source-agreements --accept-package-agreements
    } elseif (Get-Command choco -ErrorAction SilentlyContinue) {
        choco install qemu -y
    } else {
        Write-Error "Installa winget (App Installer) o Chocolatey, oppure QEMU manualmente da https://qemu.weilnetz.de/w64/ e rilancia lo script."
        exit 1
    }
}

function Get-LabHash($Algorithm, $Path) {
    (Get-FileHash -Algorithm $Algorithm -Path $Path).Hash.ToLower()
}

function Invoke-LabDownload($Url, $Dest) {
    Write-Host "==> Download: $Url"
    # curl.exe (incluso in Windows 10 1803+) e' molto piu' veloce di
    # Invoke-WebRequest su file di diversi GB e riprende i download interrotti.
    & curl.exe -L --fail -C - -o "$Dest.part" $Url
    if ($LASTEXITCODE -ne 0) { Write-Error "Download fallito: $Url"; exit 1 }
    Move-Item -Force "$Dest.part" $Dest
}

# Estrae zip (e, se possibile, 7z) con il tar.exe di Windows (bsdtar).
function Expand-LabArchive($Archive, $Dest) {
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    $sevenZip = @("C:\Program Files\7-Zip\7z.exe", (Get-Command 7z.exe -ErrorAction SilentlyContinue).Source) |
        Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if ($Archive -like "*.7z") {
        if (-not $sevenZip) {
            tar -xf $Archive -C $Dest
            if ($LASTEXITCODE -eq 0) { return }
            Write-Host "==> tar non gestisce questo 7z: installo 7-Zip..."
            if (Get-Command winget -ErrorAction SilentlyContinue) {
                winget install --id=7zip.7zip -e --accept-source-agreements --accept-package-agreements
            } elseif (Get-Command choco -ErrorAction SilentlyContinue) {
                choco install 7zip -y
            }
            $sevenZip = "C:\Program Files\7-Zip\7z.exe"
            if (-not (Test-Path $sevenZip)) { Write-Error "7-Zip non disponibile: estrai a mano $Archive in $Dest."; exit 1 }
        }
        & $sevenZip x -y "-o$Dest" $Archive
    } else {
        tar -xf $Archive -C $Dest
    }
    if ($LASTEXITCODE -ne 0) { Write-Error "Estrazione di $Archive fallita."; exit 1 }
}

function Initialize-LabOverlay($Base, $Overlay, [bool]$Reset) {
    if ($Reset -and (Test-Path $Overlay)) {
        Write-Host "==> -Reset: elimino le modifiche ($Overlay), la VM ripartira' pulita."
        Remove-Item -Force $Overlay
    }
    if (-not (Test-Path $Overlay)) {
        & $script:QemuImg create -q -f qcow2 -F qcow2 -b $Base $Overlay
        if ($LASTEXITCODE -ne 0) { Write-Error "qemu-img create fallito."; exit 1 }
    }
}

function Test-LabTcpPort([int]$Port) {
    [bool](Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
}
function Test-LabUdpPort([int]$Port) {
    [bool](Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue)
}

function Assert-LabPortsFree($Name, [int[]]$Ports) {
    $busy = $false
    foreach ($p in $Ports) {
        if (Test-LabTcpPort $p) {
            Write-Warning "La porta TCP $p e' gia' in uso: QEMU non potra' impostare il port forwarding."
            $busy = $true
        }
    }
    if ($busy) {
        Write-Error "Probabilmente una VM $Name e' gia' accesa (o un QEMU e' rimasto appeso): chiudila e riprova."
        exit 1
    }
}

# Imposta $script:AccelArgs/$script:CpuArgs/$script:TcgArgs per un guest x86_64 o arm64.
function Select-LabAccel($GuestArch, $TcgCpu) {
    $hostArch = Get-LabHostArch
    $script:TcgArgs = @("-accel", "tcg,thread=multi,tb-size=512")
    if ($TcgCpu) { $script:TcgArgs += @("-cpu", $TcgCpu) }
    $script:AccelArgs = @()
    if ($GuestArch -eq "amd64" -and $hostArch -eq "amd64" -and (Test-Path "C:\Windows\System32\WindowsHypervisorPlatform.dll")) {
        $script:AccelArgs = @("-accel", "whpx,kernel-irqchip=off", "-cpu", "host")
        $script:AccelDesc = "nativa, accelerata (WHPX)"
    } elseif ($GuestArch -eq $hostArch) {
        $script:AccelArgs = $script:TcgArgs
        $script:AccelDesc = "emulata via TCG (Windows Hypervisor Platform non disponibile)"
    } else {
        $script:AccelArgs = $script:TcgArgs
        $script:AccelDesc = "emulata via TCG su host $hostArch (piu' lenta)"
    }
}

function Get-LabMonitorArgs($Name) {
    $port = $script:LabMonitorPorts[$Name]
    @("-monitor", "tcp:127.0.0.1:${port},server,nowait")
}

function Get-LabTargetNetArgs($Link, $Nic, $Mac) {
    if (Test-LabUdpPort $Link.Target) {
        Write-Error "La porta UDP $($Link.Target) (rete lab) e' gia' in uso: questa VM e' forse gia' accesa?"
        exit 1
    }
    @("-netdev", "socket,id=lab,udp=$($script:LabBind):$($Link.Kali),localaddr=$($script:LabBind):$($Link.Target)",
      "-device", "$Nic,netdev=lab,mac=$Mac")
}

function Get-LabKaliNetArgs($Nic, $Mac) {
    $netArgs = @("-netdev", "hubport,id=labk,hubid=1", "-device", "$Nic,netdev=labk,mac=$Mac")
    $i = 0
    foreach ($link in @($script:LabLinkMetasploitable, $script:LabLinkDvwa)) {
        $i++
        if (Test-LabUdpPort $link.Kali) {
            Write-Error "La porta UDP $($link.Kali) (rete lab) e' gia' in uso: Kali e' forse gia' accesa?"
            exit 1
        }
        $netArgs += @("-netdev", "socket,id=lablink$i,udp=$($script:LabBind):$($link.Target),localaddr=$($script:LabBind):$($link.Kali)",
                      "-netdev", "hubport,id=labhub$i,hubid=1,netdev=lablink$i")
    }
    $netArgs
}

# Avvia QEMU catturandone l'output nel log (stesso schema di run-phoenix.ps1:
# transcript in pausa durante l'esecuzione, EAP locale a Continue, Out-Host).
function Invoke-LabQemu($QemuExe, [string[]]$QemuArgs) {
    $PrevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { Stop-Transcript | Out-Null } catch {}
    try {
        & $QemuExe @QemuArgs 2>&1 | Tee-Object -FilePath $script:LogFile -Append | Out-Host
    } finally {
        $ErrorActionPreference = $PrevEAP
        try { Start-Transcript -Path $script:LogFile -Append | Out-Null } catch {}
    }
    return $LASTEXITCODE
}

# Prova con l'accelerazione scelta; se era WHPX e QEMU fallisce, riprova in TCG.
function Invoke-LabQemuWithFallback($QemuExe, [string[]]$QemuArgs) {
    $status = Invoke-LabQemu $QemuExe ($script:AccelArgs + $QemuArgs)
    if ($status -ne 0 -and ($script:AccelArgs -join " ") -ne ($script:TcgArgs -join " ")) {
        Write-Warning "QEMU si e' interrotto con l'accelerazione hardware (WHPX) attiva."
        Write-Warning "Riprovo senza accelerazione hardware (emulazione via TCG, piu' lenta)..."
        $status = Invoke-LabQemu $QemuExe ($script:TcgArgs + $QemuArgs)
    }
    try { Stop-Transcript | Out-Null } catch {}
    return $status
}
