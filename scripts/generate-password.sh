#!/usr/bin/env bash
# Membuat satu password acak kuat (48 karakter) dan mencetaknya ke stdout.
# Contoh: ./scripts/generate-password.sh
set -euo pipefail

if command -v openssl >/dev/null 2>&1; then
  openssl rand -base64 36 | tr -d '\n' | tr '+/' '-_' | cut -c1-48
  echo
elif [ -r /dev/urandom ]; then
  head -c 48 /dev/urandom | od -An -tx1 | tr -d ' \n' | cut -c1-48
  echo
else
  echo "openssl dan /dev/urandom tidak tersedia." >&2
  exit 1
fi
