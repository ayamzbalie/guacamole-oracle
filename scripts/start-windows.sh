#!/usr/bin/env bash
# Start Guacamole di WSL2 (jalur Windows yang sama, tanpa instance baru).
# Aman diulang; dipanggil installer PowerShell dan Scheduled Task boot.
#
# Tugasnya:
# 1. Deteksi IP host Windows dari WSL (gateway default) dan tulis ke
#    .env sebagai WINDOWS_HOST_IP — IP ini bisa berubah tiap restart.
# 2. Pastikan daemon Docker jalan di dalam WSL.
# 3. docker compose up dengan override Windows (+ tunnel bila token ada).
set -euo pipefail
cd "$(dirname "$0")/.."

# --- 1. IP host Windows ------------------------------------------------------
host_ip="$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}')"
if [ -z "${host_ip:-}" ]; then
  host_ip="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf)"
fi
if [ -z "${host_ip:-}" ]; then
  echo "Tidak bisa mendeteksi IP host Windows dari WSL." >&2
  exit 1
fi
echo "IP host Windows dari WSL: ${host_ip}"

touch .env
chmod 600 .env
if grep -q '^WINDOWS_HOST_IP=' .env; then
  sed -i "s|^WINDOWS_HOST_IP=.*|WINDOWS_HOST_IP=${host_ip}|" .env
else
  echo "WINDOWS_HOST_IP=${host_ip}" >> .env
fi

# --- 2. Daemon Docker ---------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  echo "Docker belum terinstall di WSL. Jalankan install-windows.ps1 dulu." >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Menjalankan daemon Docker..."
  if command -v systemctl >/dev/null 2>&1 && systemctl is-system-running >/dev/null 2>&1; then
    sudo systemctl start docker || systemctl start docker || true
  fi
  if ! docker info >/dev/null 2>&1; then
    sudo service docker start || service docker start || true
  fi
  for _ in $(seq 1 30); do
    docker info >/dev/null 2>&1 && break
    sleep 2
  done
fi
if ! docker info >/dev/null 2>&1; then
  echo "Daemon Docker tidak kunjung jalan. Cek: sudo service docker status" >&2
  exit 1
fi

# --- 3. Compose up -------------------------------------------------------------
COMPOSE=(docker compose -f docker-compose.yml -f docker-compose.windows.yml)
if grep -q '^CLOUDFLARE_TUNNEL_TOKEN=.\+' .env; then
  COMPOSE+=(--profile tunnel)
  echo "Token Cloudflare Tunnel ditemukan, profile tunnel diaktifkan."
fi

"${COMPOSE[@]}" config -q
"${COMPOSE[@]}" up -d
"${COMPOSE[@]}" ps
echo
echo "Guacamole jalan. Di Windows buka: http://localhost:8080/guacamole/"
echo "Hostname koneksi RDP di UI Guacamole: windows-host (port 3389)"
