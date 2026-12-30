#!/usr/bin/env bash
# Setup Apache Guacamole (Docker Compose) — idempotent dan aman diulang.
#
# Pemakaian:
#   ./setup.sh            # hanya guacd + postgres + guacamole (loopback)
#   ./setup.sh --tunnel   # tambah Cloudflare Tunnel (direkomendasikan)
#   ./setup.sh --caddy    # tambah Caddy HTTPS dengan domain sendiri
#   ./setup.sh --windows  # jalur WSL2 di Windows yang sama (tanpa VM baru);
#                         # bisa digabung: ./setup.sh --windows --tunnel
#
# Script ini TIDAK menimpa .env yang sudah ada dan TIDAK menghapus volume.
set -euo pipefail
cd "$(dirname "$0")"

PROFILE_ARGS=()
COMPOSE_FILES=(-f docker-compose.yml)
WINDOWS_MODE=0
TUNNEL_MODE=0
for arg in "$@"; do
  case "$arg" in
    --tunnel) PROFILE_ARGS+=(--profile tunnel); TUNNEL_MODE=1 ;;
    --caddy)  PROFILE_ARGS+=(--profile caddy) ;;
    --windows)
      WINDOWS_MODE=1
      COMPOSE_FILES+=(-f docker-compose.windows.yml)
      ;;
    *)
      echo "Argumen tidak dikenal: $arg" >&2
      echo "Pakai: ./setup.sh [--windows] [--tunnel|--caddy]" >&2
      exit 1
      ;;
  esac
done
COMPOSE=(docker compose "${COMPOSE_FILES[@]}" "${PROFILE_ARGS[@]}")

# --- 1. Cek Docker -----------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  echo "Docker belum terinstall. Lihat bagian 'Install Docker' di README.md." >&2
  exit 1
fi
if ! docker compose version >/dev/null 2>&1; then
  echo "Plugin Docker Compose belum ada. Lihat README.md." >&2
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "Docker daemon tidak bisa diakses. Coba: sudo systemctl start docker" >&2
  echo "atau tambahkan user ke grup docker lalu login ulang." >&2
  exit 1
fi

# --- 2. Buat .env bila belum ada (password acak, izin 600) -------------------
if [ ! -f .env ]; then
  echo "Membuat .env baru dengan password database acak..."
  db_password="$(./scripts/generate-password.sh)"
  umask 077
  cat > .env <<EOF
POSTGRES_PASSWORD=${db_password}
POSTGRES_DB=guacamole_db
POSTGRES_USER=guacamole_user
GUACAMOLE_BIND=127.0.0.1
GUACAMOLE_PORT=8080
TOTP_ENABLED=false
GUACAMOLE_DOMAIN=remote.contoh.com
CLOUDFLARE_TUNNEL_TOKEN=
EOF
  chmod 600 .env
  echo ".env dibuat. Isi GUACAMOLE_DOMAIN / CLOUDFLARE_TUNNEL_TOKEN bila perlu,"
  echo "lalu jalankan ulang script ini dengan --caddy atau --tunnel."
else
  echo ".env sudah ada, tidak diubah."
fi

# Tolak password contoh dari .env.example.
if grep -q '^POSTGRES_PASSWORD=ganti-dengan' .env; then
  echo "POSTGRES_PASSWORD di .env masih nilai contoh. Ganti dulu:" >&2
  echo "  ./scripts/generate-password.sh" >&2
  exit 1
fi

# Untuk profile tunnel, token wajib terisi.
if [ "$TUNNEL_MODE" = "1" ] && ! grep -q '^CLOUDFLARE_TUNNEL_TOKEN=.\+' .env; then
  echo "CLOUDFLARE_TUNNEL_TOKEN di .env masih kosong." >&2
  echo "Buat tunnel di Cloudflare Zero Trust, salin tokennya ke .env, ulangi." >&2
  exit 1
fi

# --- 3. Buat skema database Guacamole bila belum ada -------------------------
# PostgreSQL menjalankan file ini hanya pada start pertama (volume kosong),
# jadi file harus ada SEBELUM container postgres pertama kali jalan.
mkdir -p initdb
if [ ! -s initdb/001-initdb.sql ]; then
  echo "Mengambil skema database dari image guacamole/guacamole:1.6.0..."
  docker run --rm guacamole/guacamole:1.6.0 \
    /opt/guacamole/bin/initdb.sh --postgresql > initdb/001-initdb.sql.tmp
  mv initdb/001-initdb.sql.tmp initdb/001-initdb.sql
  echo "Skema tersimpan di initdb/001-initdb.sql"
else
  echo "initdb/001-initdb.sql sudah ada, tidak dibuat ulang."
fi

# Jalur Windows: IP host dari WSL wajib ada untuk override compose.
if [ "$WINDOWS_MODE" = "1" ] && ! grep -q '^WINDOWS_HOST_IP=.\+' .env; then
  host_ip="$(ip route show default 2>/dev/null | awk '/default/ {print $3; exit}')"
  if [ -z "${host_ip:-}" ]; then
    echo "Tidak bisa mendeteksi IP host Windows. Isi WINDOWS_HOST_IP di .env manual." >&2
    exit 1
  fi
  echo "WINDOWS_HOST_IP=${host_ip}" >> .env
  echo "WINDOWS_HOST_IP=${host_ip} ditulis ke .env"
fi

# --- 4. Validasi lalu jalankan ----------------------------------------------
echo "Memvalidasi docker-compose.yml..."
"${COMPOSE[@]}" config -q

echo "Menarik image dan menjalankan container..."
"${COMPOSE[@]}" pull
"${COMPOSE[@]}" up -d

echo
"${COMPOSE[@]}" ps
cat <<'NEXT'

Selesai. Langkah berikutnya:
1. Buka Guacamole lewat jalur yang dipilih:
   - Tunnel : https://<hostname-tunnel>/guacamole/
   - Caddy  : https://<domain-sendiri>/guacamole/
   - Lokal  : ssh -L 8080:127.0.0.1:8080 <user>@<vm> lalu
              http://127.0.0.1:8080/guacamole/
2. Login pertama: guacadmin / guacadmin — SEGERA ganti password-nya
   (Settings > Preferences), lalu buat user admin kedua sebagai cadangan.
3. Buat koneksi RDP: Settings > Connections > New Connection,
   protocol RDP, port 3389, hostname = IP privat Windows Server
   (jalur --windows: hostname = windows-host).
4. Aktifkan TOTP: set TOTP_ENABLED=true di .env, lalu
   docker compose up -d dan enroll dari aplikasi authenticator.
NEXT
