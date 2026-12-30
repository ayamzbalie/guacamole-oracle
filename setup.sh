#!/usr/bin/env bash
# Setup Apache Guacamole (Docker Compose) — idempotent dan aman diulang.
#
# Pemakaian:
#   ./setup.sh            # hanya guacd + postgres + guacamole (loopback)
#   ./setup.sh --tunnel   # tambah Cloudflare Tunnel (direkomendasikan)
#   ./setup.sh --caddy    # tambah Caddy HTTPS dengan domain sendiri
#
# Script ini TIDAK menimpa .env yang sudah ada dan TIDAK menghapus volume.
set -euo pipefail
cd "$(dirname "$0")"

PROFILE_ARGS=()
case "${1:-}" in
  "") ;;
  --tunnel) PROFILE_ARGS=(--profile tunnel) ;;
  --caddy)  PROFILE_ARGS=(--profile caddy) ;;
  *)
    echo "Argumen tidak dikenal: $1" >&2
    echo "Pakai: ./setup.sh [--tunnel|--caddy]" >&2
    exit 1
    ;;
esac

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
if [ "${1:-}" = "--tunnel" ] && ! grep -q '^CLOUDFLARE_TUNNEL_TOKEN=.\+' .env; then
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

# --- 4. Validasi lalu jalankan ----------------------------------------------
echo "Memvalidasi docker-compose.yml..."
docker compose "${PROFILE_ARGS[@]}" config -q

echo "Menarik image dan menjalankan container..."
docker compose "${PROFILE_ARGS[@]}" pull
docker compose "${PROFILE_ARGS[@]}" up -d

echo
docker compose "${PROFILE_ARGS[@]}" ps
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
   protocol RDP, hostname = IP privat Windows Server, port 3389.
4. Aktifkan TOTP: set TOTP_ENABLED=true di .env, lalu
   docker compose up -d dan enroll dari aplikasi authenticator.
NEXT
