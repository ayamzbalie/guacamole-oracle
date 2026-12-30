<#
.SYNOPSIS
  Installer Guacamole di Windows Server yang sama (tanpa instance baru).

.DESCRIPTION
  Menjalankan Apache Guacamole di WSL2 Ubuntu + Docker di dalam Windows
  Server ini, lalu Guacamole RDP ke host Windows-nya sendiri. Hasilnya:
  buka browser, login, desktop Windows muncul - tanpa aplikasi RDP dan
  tanpa VM/instance tambahan.

  Script ini idempotent: aman dijalankan berulang. Bila Windows minta
  restart (fitur WSL baru diaktifkan), script berhenti dengan pesan
  jelas; restart lalu jalankan lagi file yang sama.

.PARAMETER TunnelToken
  Opsional. Token Cloudflare Tunnel agar Guacamole bisa dibuka dari
  browser mana saja tanpa membuka port publik. Buat tunnel di
  Cloudflare Zero Trust > Networks > Tunnels, arahkan public hostname
  ke http://guacamole:8080, lalu salin tokennya ke parameter ini.
  Tanpa token, Guacamole hanya bisa dibuka dari Windows ini sendiri
  di http://localhost:8080/guacamole/

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-windows.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -TunnelToken <token>

.NOTES
  Jalankan sebagai Administrator. Tidak ada password/IP yang ditanam
  di script ini; password database dibuat acak di dalam WSL (.env).
#>
[CmdletBinding()]
param(
    [string]$TunnelToken = ""
)

$ErrorActionPreference = "Stop"
$Distro = "Ubuntu"
$RepoUrl = "https://github.com/ayamzbalie/guacamole-oracle.git"
$RepoDirWsl = "/root/guacamole-oracle"

function Write-Step([string]$Text) {
    Write-Host ""
    Write-Host "==> $Text" -ForegroundColor Cyan
}

function Stop-WithRestartMessage {
    Write-Host ""
    Write-Host "RESTART DIPERLUKAN." -ForegroundColor Yellow
    Write-Host "Fitur WSL baru saja diaktifkan. Restart Windows Server ini,"
    Write-Host "lalu jalankan lagi perintah yang sama persis. Script ini"
    Write-Host "akan melanjutkan dari titik ini, tidak mengulang dari nol."
    exit 0
}

# --- 0. Harus Administrator ---------------------------------------------------
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Jalankan PowerShell sebagai Administrator dulu:" -ForegroundColor Red
    Write-Host "klik kanan PowerShell > Run as administrator, lalu ulangi perintahnya."
    exit 1
}

if ($TunnelToken -and $TunnelToken -notmatch '^[A-Za-z0-9._-]+$') {
    Write-Host "Format TunnelToken tidak dikenal. Salin token apa adanya dari Cloudflare." -ForegroundColor Red
    exit 1
}

# --- 0b. Versi Windows ---------------------------------------------------------
# WSL2 butuh Windows Server 2022 (build 20348) atau lebih baru, dan
# virtualisasi bersarang (nested virtualization) dari hypervisor cloud.
# Bila shape VM tidak mengekspos virtualisasi, distro WSL2 akan gagal
# start; jalur VM Linux terpisah di README adalah cadangannya.
$build = [int](Get-CimInstance Win32_OperatingSystem).BuildNumber
if ($build -lt 20348) {
    Write-Host "Windows build $build terlalu lama untuk WSL2 (butuh Server 2022+)." -ForegroundColor Red
    Write-Host "Pakai jalur VM Linux terpisah di README repo ini."
    exit 1
}
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
if ($cpu.VirtualizationFirmwareEnabled -eq $false) {
    Write-Host "Peringatan: virtualisasi CPU tidak terlihat aktif." -ForegroundColor Yellow
    Write-Host "WSL2 mungkin gagal start di shape VM ini; bila gagal, pakai"
    Write-Host "jalur VM Linux terpisah di README repo ini."
}

# --- 1. Fitur WSL2 -------------------------------------------------------------
Write-Step "Mengecek fitur WSL2"
$restartNeeded = $false
foreach ($feature in @("Microsoft-Windows-Subsystem-Linux", "VirtualMachinePlatform")) {
    $state = (Get-WindowsOptionalFeature -Online -FeatureName $feature).State
    if ($state -ne "Enabled") {
        Write-Host "Mengaktifkan fitur $feature ..."
        $result = Enable-WindowsOptionalFeature -Online -FeatureName $feature -All -NoRestart
        if ($result.RestartNeeded) { $restartNeeded = $true }
    } else {
        Write-Host "Fitur $feature sudah aktif."
    }
}
if ($restartNeeded) { Stop-WithRestartMessage }

# wsl.exe harus sudah ada setelah fitur aktif.
if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    Stop-WithRestartMessage
}

& wsl.exe --set-default-version 2 | Out-Null

# --- 2. Distro Ubuntu -----------------------------------------------------------
Write-Step "Mengecek distro $Distro di WSL"
$distroList = ((& wsl.exe --list --quiet) -join "`n") -replace "`0", ""
if ($distroList -notmatch "(?m)^$Distro\s*$") {
    Write-Host "Distro $Distro belum ada, menginstall (wsl --install)..."
    & wsl.exe --install -d $Distro --no-launch
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Install distro belum selesai. Bila Windows minta restart," -ForegroundColor Yellow
        Write-Host "restart lalu jalankan lagi script ini."
        exit 1
    }
}

# Inisialisasi distro sebagai root (tanpa membuat user interaktif)
# dan pastikan versinya WSL2.
& wsl.exe --set-version $Distro 2 | Out-Null
& wsl.exe -d $Distro -u root -- true
if ($LASTEXITCODE -ne 0) {
    Write-Host "Distro $Distro belum bisa dimulai. Coba restart Windows lalu ulangi script ini." -ForegroundColor Yellow
    exit 1
}
Write-Host "Distro $Distro siap (WSL2)."

# --- 3. Remote Desktop + firewall khusus WSL -----------------------------------
Write-Step "Mengaktifkan Remote Desktop (NLA) dan firewall khusus WSL"
$tsKey = "HKLM:\System\CurrentControlSet\Control\Terminal Server"
Set-ItemProperty -Path $tsKey -Name "fDenyTSConnections" -Value 0
$rdpTcpKey = "$tsKey\WinStations\RDP-Tcp"
if (Test-Path $rdpTcpKey) {
    # Network Level Authentication wajib.
    Set-ItemProperty -Path $rdpTcpKey -Name "UserAuthentication" -Value 1
}

# IP distro WSL saat ini; rule firewall RDP hanya untuk IP itu (/32),
# bukan untuk internet. IP WSL bisa berubah setelah restart: jalankan
# ulang script ini bila koneksi RDP dari Guacamole tiba-tiba timeout.
$wslIp = ((& wsl.exe -d $Distro -u root -- hostname -I) -join " ").Trim().Split(" ")[0]
if ($wslIp -match '^\d+\.\d+\.\d+\.\d+$') {
    foreach ($proto in @("TCP", "UDP")) {
        $ruleName = "Guacamole-WSL-RDP-$proto"
        Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound `
            -Protocol $proto -LocalPort 3389 -RemoteAddress "$wslIp/32" `
            -Action Allow -Profile Any | Out-Null
    }
    Write-Host "Firewall: RDP 3389 hanya dari WSL ($wslIp/32)."
} else {
    Write-Host "IP WSL tidak terbaca; lewati rule firewall khusus." -ForegroundColor Yellow
    Write-Host "Pastikan Windows Firewall mengizinkan Remote Desktop dari jaringan WSL."
}

# --- 4. Docker + repo + Guacamole di dalam WSL ---------------------------------
Write-Step "Menginstall Docker dan Guacamole di dalam WSL (bisa beberapa menit)"
# Script bash dikirim lewat stdin agar tidak ada masalah quoting.
# Token tunnel ikut lewat stdin, bukan argumen command line.
$bashScript = @'
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
TUNNEL_TOKEN="__TUNNEL_TOKEN__"
REPO_URL="__REPO_URL__"
REPO_DIR="__REPO_DIR__"

apt-get update -qq
apt-get install -y -qq ca-certificates curl git iproute2 >/dev/null

if ! command -v docker >/dev/null 2>&1; then
  echo "Menginstall Docker Engine di WSL..."
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  . /etc/os-release
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -qq
  apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
    docker-buildx-plugin docker-compose-plugin >/dev/null
fi

if ! docker info >/dev/null 2>&1; then
  systemctl start docker 2>/dev/null || service docker start || true
  for i in $(seq 1 30); do
    docker info >/dev/null 2>&1 && break
    sleep 2
  done
fi
docker info >/dev/null

if [ -d "$REPO_DIR/.git" ]; then
  echo "Repo sudah ada, memperbarui..."
  git -C "$REPO_DIR" pull --ff-only
else
  git clone "$REPO_URL" "$REPO_DIR"
fi
cd "$REPO_DIR"
chmod +x setup.sh scripts/*.sh

# Setup pertama: membuat .env password acak + skema DB + container jalan.
./setup.sh --windows

if [ -n "$TUNNEL_TOKEN" ]; then
  if grep -q '^CLOUDFLARE_TUNNEL_TOKEN=' .env; then
    sed -i "s|^CLOUDFLARE_TUNNEL_TOKEN=.*|CLOUDFLARE_TUNNEL_TOKEN=${TUNNEL_TOKEN}|" .env
  else
    echo "CLOUDFLARE_TUNNEL_TOKEN=${TUNNEL_TOKEN}" >> .env
  fi
  chmod 600 .env
  echo "Token Cloudflare Tunnel tersimpan di .env (izin 600)."
fi

# Start final: perbarui IP host + aktifkan tunnel bila token ada.
./scripts/start-windows.sh
'@
$bashScript = $bashScript.Replace("__TUNNEL_TOKEN__", $TunnelToken)
$bashScript = $bashScript.Replace("__REPO_URL__", $RepoUrl)
$bashScript = $bashScript.Replace("__REPO_DIR__", $RepoDirWsl)

$bashScript | & wsl.exe -d $Distro -u root -- bash -s
if ($LASTEXITCODE -ne 0) {
    Write-Host "Setup di dalam WSL gagal (kode $LASTEXITCODE). Baca pesan error di atas," -ForegroundColor Red
    Write-Host "perbaiki, lalu jalankan lagi script ini - aman diulang."
    exit 1
}

# --- 5. Auto-start saat Windows boot --------------------------------------------
Write-Step "Membuat Scheduled Task auto-start Guacamole"
$taskName = "GuacamoleWSL"
$action = New-ScheduledTaskAction -Execute "wsl.exe" `
    -Argument "-d $Distro -u root -- bash -lc `"$RepoDirWsl/scripts/start-windows.sh`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$principalTask = New-ScheduledTaskPrincipal -UserId "SYSTEM" `
    -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger `
    -Principal $principalTask -Force | Out-Null
Write-Host "Scheduled Task '$taskName' terdaftar (jalan tiap Windows boot)."

# --- 6. Selesai ------------------------------------------------------------------
Write-Host ""
Write-Host "SELESAI. Guacamole jalan di Windows Server ini, tanpa instance baru." -ForegroundColor Green
Write-Host ""
Write-Host "Langkah berikutnya:"
Write-Host "1. Di Windows ini buka: http://localhost:8080/guacamole/"
if ($TunnelToken) {
    Write-Host "   Dari perangkat lain buka hostname Cloudflare Tunnel yang"
    Write-Host "   diarahkan ke http://guacamole:8080, path /guacamole/"
} else {
    Write-Host "   Untuk dibuka dari perangkat lain, buat Cloudflare Tunnel"
    Write-Host "   lalu jalankan ulang script ini dengan -TunnelToken <token>."
}
Write-Host "2. Login pertama: guacadmin / guacadmin - SEGERA ganti password-nya."
Write-Host "3. Buat koneksi RDP: Settings > Connections > New Connection,"
Write-Host "   protocol RDP, hostname: windows-host, port: 3389,"
Write-Host "   security mode: NLA, username: user Windows ini."
Write-Host ""
Write-Host "PERINGATAN KEAMANAN:" -ForegroundColor Yellow
Write-Host "Setelah Guacamole + tunnel terbukti jalan, TUTUP akses RDP publik:"
Write-Host "hapus aturan ingress 3389 dari 0.0.0.0/0 di security list/NSG Oracle."
Write-Host "RDP yang terbuka ke internet adalah target brute force nomor satu."
Write-Host "Guacamole + tunnel membuat port itu tidak perlu terbuka sama sekali."
