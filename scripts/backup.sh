#!/usr/bin/env bash
# Backup database Guacamole (user, koneksi, izin) ke folder backups/.
# Aman dijalankan berulang; setiap backup adalah file baru bertanggal.
# Contoh: ./scripts/backup.sh
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f .env ]; then
  echo "File .env tidak ditemukan. Jalankan ./setup.sh dulu." >&2
  exit 1
fi

# shellcheck disable=SC1091
set -a; . ./.env; set +a

mkdir -p backups
stamp="$(date +%Y%m%d-%H%M%S)"
out="backups/guacamole-${stamp}.sql.gz"

docker compose exec -T postgres \
  pg_dump -U "${POSTGRES_USER:-guacamole_user}" "${POSTGRES_DB:-guacamole_db}" \
  | gzip > "$out"

chmod 600 "$out"
echo "Backup tersimpan: $out"
echo "Simpan salinannya di luar VM ini juga (backup di mesin yang sama bukan backup)."
