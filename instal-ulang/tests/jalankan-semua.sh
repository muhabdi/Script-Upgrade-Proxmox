#!/usr/bin/env bash
# Menjalankan semua uji instal-ulang dengan perintah Proxmox/Debian tiruan (tanpa root, tanpa Proxmox).
# Pakai: bash tests/jalankan-semua.sh
#        TAMPILKAN_CONTOH=1 bash tests/jalankan-semua.sh   # ikut cetak contoh keluaran dan rencana restore
set -u
if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then
  echo "Perlu bash 4 atau lebih baru (uji memakai array asosiatif)." >&2
  exit 2
fi
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gagal=0
ringkas=()
for uji in uji-unit.sh uji-alur.sh; do
  printf '\n===== %s =====\n' "$uji"
  if bash "$DIR/$uji"; then
    ringkas+=("lulus  $uji")
  else
    ringkas+=("GAGAL  $uji")
    gagal=1
  fi
done
printf '\n===== ringkasan =====\n'
printf '%s\n' "${ringkas[@]}"
exit "$gagal"
