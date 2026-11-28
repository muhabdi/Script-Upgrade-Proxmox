#!/usr/bin/env bash
# Uji unit pve-6-ke-7/upgrade-proxmox.sh: repo buster -> bullseye, error apt yang wajar, kunci, aturan 6 -> 7,
# MAC bridge, dan indeks paket buster. Fixture tiruan: tanpa root, tanpa Proxmox.
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/upgrade-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
# Di gawk, --posix mendekati mawk (awk bawaan Debian/Proxmox): tanpa ekstensi gawk.
if awk --version 2>/dev/null | grep -q 'GNU Awk'; then awk() { command awk --posix "$@"; }; fi

ROOT=$(mktemp -d)
PASS=0; FAIL=0
check() { # $1 deskripsi, $2 kondisi (string untuk eval)
  if eval "$2"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi
}
setup() { # $1 nama fixture
  APT_ETC="$ROOT/$1/etc/apt"; BK="$ROOT/$1/bk"; TMPD="$ROOT/$1/tmp"; REPO_TABLE="$TMPD/repos.tsv"
  mkdir -p "$APT_ETC/sources.list.d" "$BK" "$TMPD"; WRITTEN_FILES=(); BLOCKS=(); WARNS=(); DEBIAN_ARCHIVE=0
}
cls_of() { awk -F'\t' -v u="$1" -v s="${2:-}" '$5 == u && (s == "" || $6 == s) { print $4; exit }' "$REPO_TABLE"; }
active() { grep -rh '^deb' "$APT_ETC" 2>/dev/null; }

declare -A PKG
dpkg-query() { local p="${!#}"; [ -n "${PKG[$p]:-}" ] && printf 'ii  %s\n' "${PKG[$p]}"; }
timeout() { shift; "$@"; }
dpkg() {
  case "$1" in
    --audit) printf '%s' "${STUB_AUDIT:-}" ;;
    --compare-versions)
      local a="$2" op="$3" b="$4" lo
      lo=$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)
      case "$op" in lt) [ "$a" != "$b" ] && [ "$lo" = "$a" ] ;; ge) [ "$a" = "$b" ] || [ "$lo" = "$b" ] ;; esac ;;
  esac
}

# ---------- A: klasifikasi repo Proxmox VE 6 ----------
setup A
printf '%s\n' \
  'deb http://ftp.debian.org/debian buster main contrib' \
  'deb http://ftp.debian.org/debian buster-updates main contrib' \
  '# security updates' \
  'deb http://security.debian.org buster/updates main contrib' \
  'deb http://download.proxmox.com/debian/pve buster pve-no-subscription' \
  'deb http://kartolo.sby.datautama.net.id/debian/ buster main' >"$APT_ETC/sources.list"
echo 'deb https://enterprise.proxmox.com/debian/pve buster pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
echo 'deb http://download.proxmox.com/debian/ceph-nautilus buster main' >"$APT_ETC/sources.list.d/ceph.list"
echo 'deb http://deb.debian.org/debian buster-backports main' >"$APT_ETC/sources.list.d/backports.list"
echo 'deb https://repo.zabbix.com/zabbix/5.0/debian buster main' >"$APT_ETC/sources.list.d/zabbix.list"
scan_repos buster
check "A: 9 entri terbaca" '[ "$(wc -l <"$REPO_TABLE")" -eq 9 ]'
check "A: ftp.debian.org buster = debian" '[ "$(cls_of http://ftp.debian.org/debian buster)" = debian ]'
check "A: buster-updates = debian" '[ "$(cls_of http://ftp.debian.org/debian buster-updates)" = debian ]'
check "A: security buster/updates = debian" '[ "$(cls_of http://security.debian.org buster/updates)" = debian ]'
check "A: mirror lokal .../debian/ = debian" '[ "$(cls_of http://kartolo.sby.datautama.net.id/debian/)" = debian ]'
check "A: pve no-subscription = pve" '[ "$(cls_of http://download.proxmox.com/debian/pve)" = pve ]'
check "A: pve enterprise = pve" '[ "$(cls_of https://enterprise.proxmox.com/debian/pve)" = pve ]'
check "A: ceph-nautilus = ceph" '[ "$(cls_of http://download.proxmox.com/debian/ceph-nautilus)" = ceph ]'
check "A: buster-backports = debian-backports" '[ "$(cls_of http://deb.debian.org/debian buster-backports)" = debian-backports ]'
check "A: zabbix = lain" '[ "$(cls_of https://repo.zabbix.com/zabbix/5.0/debian)" = lain ]'
OS_CODENAME=buster; STAGE=major; PVE_COMPS="pve-enterprise pve-no-subscription"
repo_rules >"$TMPD/rules.out"
check "A: major diblokir karena backports dan zabbix" 'grep -q backports "$TMPD/rules.out" && grep -q zabbix "$TMPD/rules.out"'
check "A: buster/updates tidak dianggap rilis lain" '! grep -q "bukan untuk rilis yang terpasang" "$TMPD/rules.out"'

# ---------- B: 6 -> 7 no-subscription + Ceph Octopus ----------
setup B
printf '%s\n' \
  'deb http://ftp.debian.org/debian buster main contrib non-free' \
  'deb http://ftp.debian.org/debian buster-updates main contrib' \
  '# security updates' \
  'deb http://security.debian.org buster/updates main contrib' \
  'deb-src http://security.debian.org/debian-security buster/updates main' \
  'deb [arch=amd64] http://download.proxmox.com/debian/pve buster pve-no-subscription' >"$APT_ETC/sources.list"
echo 'deb https://enterprise.proxmox.com/debian/pve buster pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
echo 'deb http://download.proxmox.com/debian/ceph-octopus buster main' >"$APT_ETC/sources.list.d/ceph.list"
cp -a "$APT_ETC" "$BK/apt"
rewrite_repos >/dev/null
write_proxmox_repos no-subscription octopus >/dev/null
check "B: Debian main jadi bullseye (non-free tetap)" 'grep -qx "deb http://ftp.debian.org/debian bullseye main contrib non-free" "$APT_ETC/sources.list"'
check "B: buster-updates jadi bullseye-updates" 'grep -qx "deb http://ftp.debian.org/debian bullseye-updates main contrib" "$APT_ETC/sources.list"'
check "B: buster/updates jadi bullseye-security (seperti sed di wiki)" 'grep -qx "deb http://security.debian.org bullseye-security main contrib" "$APT_ETC/sources.list"'
check "B: deb-src security ikut diubah" 'grep -qx "deb-src http://security.debian.org/debian-security bullseye-security main" "$APT_ETC/sources.list"'
check "B: baris pve lama (dengan opsi) dikomentari" 'grep -q "^# \[dinonaktifkan upgrade-proxmox .*\] deb \[arch=amd64\] http://download.proxmox.com/debian/pve buster" "$APT_ETC/sources.list"'
check "B: komentar di sources.list tetap" 'grep -qx "# security updates" "$APT_ETC/sources.list"'
check "B: pve-enterprise.list dan ceph.list lama dipindah ke backup" '[ -f "$BK/dipindahkan/pve-enterprise.list" ] && [ -f "$BK/dipindahkan/ceph.list" ]'
check "B: pve-no-subscription bullseye ditulis" 'grep -qx "deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription" "$APT_ETC/sources.list.d/pve-no-subscription.list"'
check "B: ceph-octopus bullseye main ditulis" 'grep -qx "deb http://download.proxmox.com/debian/ceph-octopus bullseye main" "$APT_ETC/sources.list.d/ceph.list"'
check "B: tidak ada entri aktif buster tersisa" '! active | grep -q buster'
check "B: tidak ada non-free-firmware (komponen itu baru ada sejak bookworm)" '! active | grep -q non-free-firmware'
scan_repos bullseye
check "B: hasil akhir 6 entri, hanya debian/pve/ceph" '[ -z "$(awk -F"\t" "\$4 != \"debian\" && \$4 != \"pve\" && \$4 != \"ceph\"" "$REPO_TABLE")" ] && [ "$(wc -l <"$REPO_TABLE")" -eq 6 ]'
check "B: WRITTEN_FILES tercatat 2" '[ ${#WRITTEN_FILES[@]} -eq 2 ]'
restore_repos "$BK" >/dev/null
check "B: restore mengembalikan semua file repo persis" 'diff -r "$APT_ETC" "$BK/apt" >/dev/null'

# ---------- C: enterprise + Ceph ----------
setup C
echo 'deb http://deb.debian.org/debian buster main' >"$APT_ETC/sources.list"
echo '# deb https://enterprise.proxmox.com/debian/pve buster pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
rewrite_repos >/dev/null
write_proxmox_repos enterprise octopus >/dev/null
check "C: enterprise bullseye ditulis walau file lama hanya komentar" 'grep -qx "deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise" "$APT_ETC/sources.list.d/pve-enterprise.list" && [ -f "$BK/dipindahkan/pve-enterprise.list" ]'
check "C: Ceph tetap dari download.proxmox.com (bullseye tanpa repo Ceph enterprise)" 'grep -qx "deb http://download.proxmox.com/debian/ceph-octopus bullseye main" "$APT_ETC/sources.list.d/ceph.list"'
echo 'deb http://example.org/x bullseye main' >"$APT_ETC/sources.list.d/pve-no-subscription.list"
write_proxmox_repos no-subscription "" >/dev/null 2>&1; rc=$?
check "C: menolak menimpa file berisi repo aktif" '[ $rc -ne 0 ] && grep -q example.org "$APT_ETC/sources.list.d/pve-no-subscription.list"'

# ---------- D: --debian-arsip untuk tujuan bullseye ----------
setup D; DEBIAN_ARCHIVE=1
printf '%s\n' 'deb http://ftp.debian.org/debian buster main contrib' 'deb http://ftp.debian.org/debian buster-updates main contrib' 'deb http://security.debian.org buster/updates main contrib' >"$APT_ETC/sources.list"
rewrite_repos >/dev/null
check "D: main dan updates ke archive.debian.org/debian" 'grep -qx "deb http://archive.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://archive.debian.org/debian bullseye-updates main contrib" "$APT_ETC/sources.list"'
check "D: security ke archive.debian.org/debian-security" 'grep -qx "deb http://archive.debian.org/debian-security bullseye-security main contrib" "$APT_ETC/sources.list"'
scan_repos bullseye
check "D: entri arsip bullseye dikenali sebagai debian" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 3 ]'
DEBIAN_ARCHIVE=0

# ---------- E: sumber buster sudah di archive.debian.org ----------
setup E
printf '%s\n' 'deb http://archive.debian.org/debian buster main contrib' 'deb http://archive.debian.org/debian buster-updates main' 'deb http://archive.debian.org/debian-security buster/updates main contrib' >"$APT_ETC/sources.list"
scan_repos buster
check "E: entri archive.debian.org buster = debian" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 3 ]'
rewrite_repos >/dev/null
check "E: dari arsip kembali ke deb.debian.org" 'grep -qx "deb http://deb.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://deb.debian.org/debian bullseye-updates main" "$APT_ETC/sources.list"'
check "E: security dari arsip ke security.debian.org/debian-security" 'grep -qx "deb http://security.debian.org/debian-security bullseye-security main contrib" "$APT_ETC/sources.list"'

# ---------- G: format deb822 ----------
setup G
printf '%s\n' 'Types: deb' 'URIs: http://deb.debian.org/debian' 'Suites: buster buster-updates' 'Components: main' >"$APT_ETC/sources.list.d/debian.sources"
printf '%s\n' 'Types: deb' 'URIs: http://download.proxmox.com/debian/pve' 'Suites: buster' 'Components: pve-no-subscription' >"$APT_ETC/sources.list.d/proxmox.sources"
echo 'deb http://deb.debian.org/debian buster main' >"$APT_ETC/sources.list"
scan_repos buster; OS_CODENAME=buster; STAGE=major; PVE_COMPS=pve-no-subscription
repo_rules >"$TMPD/rules.out"
check "G: repo Debian .sources diblokir di tahap major" 'grep -q "format .sources (.*debian.sources" "$TMPD/rules.out"'
check "G: proxmox.sources tidak ikut disebut di blokir itu" '! grep "format .sources" "$TMPD/rules.out" | grep -q proxmox.sources'
rm "$APT_ETC/sources.list.d/debian.sources"
rewrite_repos >/dev/null
check "G: proxmox.sources (hanya Proxmox) dipindah ke backup" '[ -f "$BK/dipindahkan/proxmox.sources" ] && [ ! -e "$APT_ETC/sources.list.d/proxmox.sources" ]'

# ---------- H: error apt update di Proxmox VE 6 ----------
setup H
STUB_UPD="$TMPD/u.log"; STUB_RC=100
apt-get() { cat "$STUB_UPD"; return "$STUB_RC"; }
printf '%s\n' \
  'Err:1 http://ftp.debian.org/debian buster Release' '  404  Not Found [IP: 151.101.2.132 80]' \
  'Err:2 http://security.debian.org buster/updates Release' '  404  Not Found [IP: 151.101.2.132 80]' \
  'Err:3 http://download.proxmox.com/debian/pve buster Release' '  404  Not Found [IP: 1.2.3.4 80]' \
  'Err:4 https://enterprise.proxmox.com/debian/pve buster InRelease' '  401  Unauthorized [IP: 1.2.3.4 443]' \
  "E: The repository 'http://ftp.debian.org/debian buster Release' does not have a Release file." \
  "E: The repository 'http://security.debian.org buster/updates Release' does not have a Release file." \
  "E: The repository 'http://download.proxmox.com/debian/pve buster Release' does not have a Release file." \
  'E: Failed to fetch https://enterprise.proxmox.com/debian/pve/dists/buster/InRelease  401  Unauthorized [IP: 1.2.3.4 443]' \
  'E: Some index files failed to download. They have been ignored, or old ones used instead.' >"$STUB_UPD"
OS_CODENAME=buster; check_apt >"$TMPD/out"
check "H: error repo buster yang mati = wajar, tanpa BLOKIR" '[ "$APT_DEAD_BUSTER" = 1 ] && [ ${#BLOCKS[@]} -eq 0 ] && grep -q "Wajar" "$TMPD/out"'
printf '%s\n' 'Err:9 https://packages.example.com/repo stable InRelease' '  Could not resolve host' 'E: Failed to fetch https://packages.example.com/repo/dists/stable/InRelease  Could not resolve host: packages.example.com' >>"$STUB_UPD"
BLOCKS=(); check_apt >"$TMPD/out"
check "H: error lain di luar buster = BLOKIR" '[ ${#BLOCKS[@]} -eq 1 ] && grep -q "di luar repo buster" "$TMPD/out"'
echo 'E: Release file for http://archive.debian.org/debian-security/dists/buster/updates/InRelease is expired (invalid since 500d 2h). Updates for this repository will not be applied.' >"$STUB_UPD"
BLOCKS=(); check_apt >"$TMPD/out"
check "H: Release buster kedaluwarsa di arsip = wajar" '[ ${#BLOCKS[@]} -eq 0 ] && [ "$APT_DEAD_BUSTER" = 1 ]'
printf 'Reading package lists...\n' >"$STUB_UPD"
BLOCKS=(); check_apt >"$TMPD/out"
check "H: kode != 0 tanpa pesan dikenali = BLOKIR" 'grep -q "apt update gagal (kode 100)" "$TMPD/out" && [ ${#BLOCKS[@]} -eq 1 ]'
echo "E: The repository 'http://deb.debian.org/debian bullseye Release' does not have a Release file." >"$STUB_UPD"
OS_CODENAME=bullseye; BLOCKS=(); check_apt >"$TMPD/out"
check "H: di Proxmox VE 7 error apa pun = BLOKIR" '[ ${#BLOCKS[@]} -eq 1 ]'
STUB_RC=0; echo 'Hit:1 http://deb.debian.org/debian bullseye InRelease' >"$STUB_UPD"
BLOCKS=(); check_apt >"$TMPD/out"
check "H: apt update bersih" '[ "$APT_OK" = 1 ] && [ ${#BLOCKS[@]} -eq 0 ]'
unset -f apt-get

# ---------- I: kunci repo bullseye ----------
setup I
KEYTXT="kunci-uji"; GOOD=$(printf '%s' "$KEYTXT" | sha512sum | awk '{ print $1 }')
wget() {
  local out="" u=""
  while [ $# -gt 0 ]; do case "$1" in -O) out="$2"; shift 2 ;; -q) shift ;; *) u="$1"; shift ;; esac; done
  echo "$u" >>"$TMPD/wget.log"
  case "$u" in *enterprise*) printf '%s' "${STUB_ENT:-$KEYTXT}" >"$out" ;; *) printf '%s' "$KEYTXT" >"$out" ;; esac
}
curl() { return 1; }
dest="$ROOT/I/keys/trusted.gpg.d/proxmox-release-bullseye.gpg"
check "I: checksum kunci bullseye berbentuk sha512 (128 heksadesimal)" '[[ "$KEY_BULLSEYE_SHA512" =~ ^[0-9a-f]{128}$ ]]'
check "I: URL kunci dari enterprise dulu, lalu download.proxmox.com" '[ "$KEY_BULLSEYE_URLS" = "https://enterprise.proxmox.com/debian/proxmox-release-bullseye.gpg http://download.proxmox.com/debian/proxmox-release-bullseye.gpg" ]'
fetch_key "https://enterprise.proxmox.com/k http://download.proxmox.com/k" "$GOOD" "$dest" >"$TMPD/out"
check "I: kunci terverifikasi dari URL pertama" '[ -s "$dest" ] && grep -q "dari https://enterprise" "$TMPD/out" && [ "$(wc -l <"$TMPD/wget.log")" -eq 1 ]'
rm -f "$dest"; : >"$TMPD/wget.log"; STUB_ENT="palsu"
fetch_key "https://enterprise.proxmox.com/k http://download.proxmox.com/k" "$GOOD" "$dest" >"$TMPD/out"
check "I: checksum URL pertama salah -> coba URL kedua" '[ -s "$dest" ] && grep -q "tidak cocok" "$TMPD/out" && [ "$(wc -l <"$TMPD/wget.log")" -eq 2 ]'
rm -f "$dest"
fetch_key "https://enterprise.proxmox.com/k" "$GOOD" "$dest" >"$TMPD/out"; rc=$?
check "I: semua checksum salah -> gagal, kunci tidak dipasang" '[ $rc -ne 0 ] && [ ! -e "$dest" ]'
KEY_BULLSEYE="$dest"; echo ada >"$dest"; : >"$TMPD/wget.log"
ensure_key >"$TMPD/out"
check "I: kunci yang sudah ada tidak diunduh ulang" '[ ! -s "$TMPD/wget.log" ] && grep -q "sudah ada" "$TMPD/out"'
unset -f wget curl; unset STUB_ENT

# ---------- J: aturan tahap 6 -> 7 ----------
setup J
SYS_NET="$ROOT/J/net"; mkdir -p "$SYS_NET/vmbr0/bridge" "$SYS_NET/eno1/device"
echo 'aa:bb:cc:00:11:22' >"$SYS_NET/vmbr0/address"; echo 'aa:bb:cc:00:11:22' >"$SYS_NET/eno1/address"
STORAGE_CUSTOM="$ROOT/J/custom"; mkdir -p "$STORAGE_CUSTOM"
SYS_EFI="$ROOT/J/efi"; PBT_UUIDS="$ROOT/J/pbt-uuids"
FS=ext4; BOOTFS=""; findmnt() { case "$*" in *" /boot") echo "$BOOTFS" ;; *) echo "$FS" ;; esac; }
PWST=P; passwd() { echo "root $PWST 01/01/2021 0 99999 7 -1"; }
lsmod() { :; }
rules() { BLOCKS=(); WARNS=(); stage_rules >"$TMPD/rules.out" 2>&1; }
STAGE=major; NODE=pve1; PVE_VER=6.4-15; ROOT_FREE_GB=20; HOLDS=""; NODE_VERS=()
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
rules
check "J: 6.4-15 bersih tanpa BLOKIR" '[ ${#BLOCKS[@]} -eq 0 ]'
check "J: ifupdown2 -> MAC bridge aman" 'grep -q "ifupdown2 terpasang" "$TMPD/rules.out"'
PVE_VER=6.3-6; rules
check "J: 6.3 = BLOKIR dengan saran instal ulang" '[ ${#BLOCKS[@]} -eq 1 ] && grep -q "instal ulang" "$TMPD/rules.out"'
PVE_VER=6.4-15; PWST=NP; rules
check "J: root tanpa password = BLOKIR" 'grep -q "BLOKIR.*root tanpa password" "$TMPD/rules.out"'
PWST=L; rules
check "J: root terkunci = BLOKIR" '[ ${#BLOCKS[@]} -eq 1 ]'
PWST=P
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown]=0.8.35+pve1); rules
check "J: ifupdown lama -> PERHATIAN dengan baris hwaddress per bridge" 'grep -q "PERHATIAN.*ifupdown lama" "$TMPD/rules.out" && grep -q "vmbr0: hwaddress aa:bb:cc:00:11:22" "$TMPD/rules.out" && ! grep -q "eno1: hwaddress" "$TMPD/rules.out"'
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
touch "$STORAGE_CUSTOM/LinstorPlugin.pm"; rules
check "J: plugin storage pihak ketiga = PERHATIAN" 'grep -q "PERHATIAN.*Plugin storage pihak ketiga" "$TMPD/rules.out" && [ ${#BLOCKS[@]} -eq 0 ]'
rm "$STORAGE_CUSTOM/LinstorPlugin.pm"
FS=zfs; rules
check "J: root ZFS boot legacy tanpa proxmox-boot-tool = BLOKIR" 'grep -q "BLOKIR.*Root di ZFS" "$TMPD/rules.out"'
echo 1234-ABCD >"$PBT_UUIDS"; rules
check "J: root ZFS dengan proxmox-boot-tool = tidak diblokir" '[ ${#BLOCKS[@]} -eq 0 ]'
rm "$PBT_UUIDS"; mkdir -p "$SYS_EFI"; rules
check "J: root ZFS boot UEFI = tidak diblokir" '[ ${#BLOCKS[@]} -eq 0 ]'
rmdir "$SYS_EFI"; BOOTFS=ext4; rules
check "J: root ZFS dengan /boot ext4 terpisah = tidak diblokir" '[ ${#BLOCKS[@]} -eq 0 ]'
BOOTFS=""; FS=ext4
# Regresi SIGPIPE: dengan 3 bridge, "list_bridges | grep -q ." dulu bernilai salah karena pipefail.
mkdir -p "$SYS_NET/vmbr1/bridge" "$SYS_NET/vmbr2/bridge"; echo 'aa:bb:cc:00:11:33' >"$SYS_NET/vmbr1/address"; echo 'aa:bb:cc:00:11:44' >"$SYS_NET/vmbr2/address"
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown]=0.8.35+pve1); rules
check "J: ifupdown lama dengan 3 bridge tetap diperingatkan, semua bridge tercantum" 'grep -q "PERHATIAN.*ifupdown lama" "$TMPD/rules.out" && grep -q "vmbr0: hwaddress" "$TMPD/rules.out" && grep -q "vmbr1: hwaddress aa:bb:cc:00:11:33" "$TMPD/rules.out" && grep -q "vmbr2: hwaddress aa:bb:cc:00:11:44" "$TMPD/rules.out"'
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
lsmod() { echo "Module Size Used by"; for i in $(seq 1 300); do echo "mod$i 16384 0"; done; echo "nvidia 100 0"; }
rules
check "J: modul nvidia terdeteksi walau keluaran lsmod panjang" 'grep -q "PERHATIAN.*Driver NVIDIA" "$TMPD/rules.out"'
lsmod() { :; }
PKG[grub-pc]=2.02+dfsg1-20+deb10u4; touch "$ROOT/J/disk-ada"
debconf-show() { echo "* grub-pc/install_devices: $STUB_DEVS"; echo "  grub-pc/timeout: 5"; }
STUB_DEVS="$ROOT/J/disk-ada, /dev/disk/by-id/ata-HILANG"; rules
check "J: disk GRUB yang hilang = BLOKIR, yang ada tidak" 'grep -q "BLOKIR.*Disk GRUB /dev/disk/by-id/ata-HILANG" "$TMPD/rules.out" && [ ${#BLOCKS[@]} -eq 1 ]'
STUB_DEVS=""; rules
check "J: install_devices grub-pc kosong = BLOKIR" 'grep -q "BLOKIR.*grub-pc belum tahu disk" "$TMPD/rules.out"'
STUB_DEVS="$ROOT/J/disk-ada"; rules
check "J: disk GRUB yang ada = tidak diblokir" '[ ${#BLOCKS[@]} -eq 0 ]'
unset 'PKG[grub-pc]'; unset -f debconf-show
mountpoint() { [ "$2" = /var ]; }
df() { echo "Filesystem 1024-blocks Used Available Capacity Mounted on"; echo "/dev/sdb1 10000000 9000000 1048576 90% /var"; }
rules
check "J: /var terpisah dengan 1 GB kosong = BLOKIR" 'grep -q "BLOKIR.*Ruang kosong /var" "$TMPD/rules.out"'
unset -f mountpoint df
PKG[linux-image-amd64]=4.19+105+deb10u20; rules
check "J: linux-image-amd64 = BLOKIR" 'grep -q "BLOKIR.*linux-image-amd64" "$TMPD/rules.out"'
unset 'PKG[linux-image-amd64]'
PKG[proxmox-backup-server]=1.1.14-1; rules
check "J: PBS di node yang sama = BLOKIR" 'grep -q "BLOKIR.*Proxmox Backup Server" "$TMPD/rules.out"'
unset 'PKG[proxmox-backup-server]'
NODE_VERS=("pve1 6.4-15" "pve2 6.4-13" "pve3 6.3-3" "pve4 8.1.4" "pve5 7.4-19"); rules
check "J: node 6.4 lebih lama = PERHATIAN" 'grep -q "PERHATIAN.*Node pve2 masih 6.4-13" "$TMPD/rules.out"'
check "J: node 6.3 = BLOKIR" 'grep -q "BLOKIR.*Node pve3 masih 6.3-3" "$TMPD/rules.out"'
check "J: node 8 = BLOKIR (cluster campuran)" 'grep -q "BLOKIR.*Node pve4 sudah Proxmox VE 8.1.4" "$TMPD/rules.out"'
check "J: node yang sudah 7 tidak dipermasalahkan, total 2 BLOKIR" '! grep -q pve5 "$TMPD/rules.out" && [ ${#BLOCKS[@]} -eq 2 ]'
NODE_VERS=()
ROOT_FREE_GB=4; rules
check "J: ruang / < 5 GB = BLOKIR" 'grep -q "BLOKIR.*Ruang kosong" "$TMPD/rules.out"'
ROOT_FREE_GB=20; STAGE=done; FS=zfs; PWST=NP; rules
check "J: di luar tahap major aturan 6 -> 7 tidak dijalankan" '[ ${#BLOCKS[@]} -eq 0 ]'
FS=ext4; PWST=P

# ---------- K: jaringan setelah naik ke 7 ----------
setup K
STATE_FILE="$ROOT/K/state"; SYS_NET="$ROOT/K/net"; NET_IFACES="$ROOT/K/interfaces"
mkdir -p "$SYS_NET/vmbr0/bridge" "$SYS_NET/vmbr1/bridge" "$SYS_NET/eno1/device" "$ROOT/K/bk-lama"
echo 'aa:bb:cc:00:11:22' >"$SYS_NET/vmbr0/address"; echo '02:00:00:00:00:01' >"$SYS_NET/vmbr1/address"; echo 'aa:bb:cc:00:11:22' >"$SYS_NET/eno1/address"
printf '%s\n' 'vmbr0 aa:bb:cc:00:11:22' 'vmbr1 aa:bb:cc:00:11:33' >"$ROOT/K/bk-lama/bridges.txt"
echo 'eno1 aa:bb:cc:00:11:22' >"$ROOT/K/bk-lama/nics.txt"
printf '%s\n' 'auto lo' 'iface lo inet loopback' 'iface eno1 inet manual' 'auto vmbr0' 'iface vmbr0 inet static' '  bridge-ports eno1' 'auto vmbr1' 'iface vmbr1 inet manual' '  bridge-ports none' 'auto vmbr2' 'iface vmbr2 inet manual' >"$NET_IFACES"
state_set LAST_BACKUP "$ROOT/K/bk-lama"
ip() { return 1; }   # tanpa permaddr: pakai address dari sysfs
PVE_MAJOR=7; check_network >"$TMPD/net.out"
check "K: MAC bridge yang berubah ditandai dengan saran hwaddress" 'grep -q "MAC bridge vmbr1 berubah: dulu aa:bb:cc:00:11:33, sekarang 02:00:00:00:00:01.*hwaddress aa:bb:cc:00:11:33" "$TMPD/net.out"'
check "K: MAC bridge yang sama = OK" 'grep -q "MAC bridge vmbr0 tetap" "$TMPD/net.out"'
check "K: antarmuka yang hilang (vmbr2) ditandai" 'grep -q "Antarmuka .vmbr2. ada di" "$TMPD/net.out"'
check "K: NIC yang tidak berganti nama tidak ditandai" '! grep -q "berganti nama" "$TMPD/net.out"'
PVE_MAJOR=6; check_network >"$TMPD/net.out"
check "K: di Proxmox VE 6 MAC bridge belum dibandingkan" '! grep -q "MAC bridge" "$TMPD/net.out"'
unset -f ip
list_bridges >"$TMPD/br.txt"
check "K: list_bridges hanya bridge, bukan NIC fisik" '[ "$(cut -d" " -f1 "$TMPD/br.txt" | tr "\n" " ")" = "vmbr0 vmbr1 " ]'

# ---------- L: simulasi apt ----------
setup L
printf '%s\n' 'Inst pve-manager [6.4-15] (7.4-19 Proxmox:7.4/stable [amd64])' 'Inst proxmox-ve [6.4-1] (7.4-1 Proxmox [all])' 'Remv libpve-old-perl [1]' 'Purg corosync [3.1.5-pve2~bpo10+1]' >"$TMPD/sim.txt"
apt-get() { cat "$TMPD/sim.txt"; }
simulate "$TMPD/s.txt"; CEPH_HC=0
check "L: Purg corosync terdeteksi sebagai paket inti, libpve-old-perl tidak" '[ "$(critical_removed)" = "corosync " ] && [ "$SIM_REMV" -eq 2 ]'
check "L: pola 'pve-manager naik ke 7' cocok" 'grep -q "^Inst pve-manager .*(7\." "$TMPD/s.txt"'
echo 'Inst pve-manager [6.4-13] (6.4-15 Proxmox [amd64])' >"$TMPD/sim.txt"; simulate "$TMPD/s.txt"
check "L: pola tidak cocok untuk update di dalam 6.4" '! grep -q "^Inst pve-manager .*(7\." "$TMPD/s.txt"'
unset -f apt-get

# ---------- M: versi dan state ----------
setup M
check "M: major_of 6.4-15 = 6" '[ "$(major_of 6.4-15)" = 6 ]'
check "M: codename 6 = buster, 7 = bullseye, 8 = kosong" '[ "$(codename_for 6)" = buster ] && [ "$(codename_for 7)" = bullseye ] && [ -z "$(codename_for 8)" ]'
STATE_FILE="$ROOT/M/state"
state_set A 1; state_set B "x=y z"; state_set A 2
check "M: state_set menimpa kunci, nilai boleh berisi =" '[ "$(state_get A)" = 2 ] && [ "$(state_get B)" = "x=y z" ] && [ "$(grep -c "^A=" "$STATE_FILE")" -eq 1 ]'

# ---------- N: indeks paket buster ----------
setup N
APT_LISTS="$ROOT/N/lists"; mkdir -p "$APT_LISTS/partial"
echo buster-index >"$APT_LISTS/deb.debian.org_debian_dists_buster_main_binary-amd64_Packages"
save_lists "$BK"
check "N: indeks buster disimpan utuh" '[ -f "$BK/apt-lists/deb.debian.org_debian_dists_buster_main_binary-amd64_Packages" ] && [ ! -e "$BK/apt-lists.tmp" ]'
rm "$APT_LISTS"/*_Packages; echo bullseye-index >"$APT_LISTS/deb.debian.org_debian_dists_bullseye_main_binary-amd64_Packages"
restore_lists "$BK"
check "N: indeks buster kembali, indeks bullseye disimpan terpisah" '[ -f "$APT_LISTS/deb.debian.org_debian_dists_buster_main_binary-amd64_Packages" ] && [ ! -e "$APT_LISTS/deb.debian.org_debian_dists_bullseye_main_binary-amd64_Packages" ] && ls "$BK"/apt-lists-sebelum-pulih-*/*/ | grep -q bullseye'
restore_lists "$ROOT/N/tidak-ada"; rc=$?
check "N: tanpa backup indeks restore_lists = kode 2" '[ $rc -eq 2 ]'
restore_lists "$BK" && restore_lists "$BK"
check "N: dua kali pulih dalam detik yang sama tidak bentrok (folder simpan unik)" '[ "$(ls -d "$BK"/apt-lists-sebelum-pulih-* | wc -l)" -eq 3 ] && [ -f "$APT_LISTS/deb.debian.org_debian_dists_buster_main_binary-amd64_Packages" ]'

# ---------- O: dpkg --audit ----------
setup O
STUB_AUDIT=$'The following packages are missing the md5sums control file in their\ndatabase, they need to be reinstalled:\n vendor-tool          Vendor tool\n\n'
check "O: hanya md5sums yang hilang = bukan masalah" '[ -z "$(dpkg_audit_problems)" ]'
STUB_AUDIT="$STUB_AUDIT"$'The following packages are only half configured, probably due to problems\nconfiguring them the first time.\n pve-manager          The Proxmox Virtual Environment\n'
check "O: paket setengah terkonfigurasi tetap dilaporkan, md5sums tidak" 'dpkg_audit_problems | grep -q "half configured" && ! dpkg_audit_problems | grep -q md5sums'
STUB_AUDIT=""

# ---------- P: reboot tertunda ----------
setup P
STATE_FILE="$ROOT/P/state"; PROC_STAT="$ROOT/P/stat"; echo 'btime 2000' >"$PROC_STAT"
nk_def=$(declare -f newest_kernel)
KV=5.4.203-1-pve; RUN=5.4.106-1-pve; CT=3000; STUB_PBT=""
newest_kernel() { echo "$KV"; }
uname() { case "$1" in -r) echo "$RUN" ;; *) command uname "$@" ;; esac; }
proxmox-boot-tool() { echo "$STUB_PBT"; }
stat() { echo "$CT"; }
rp() { WARNS=(); reboot_pending >/dev/null; RC=$?; }
rp; check "P: kernel baru dipasang setelah boot terakhir = perlu reboot" '[ $RC -eq 0 ]'
CT=1000; rp; check "P: kernel baru sudah ada sebelum boot (disengaja) = PERHATIAN saja" '[ $RC -ne 0 ] && [ ${#WARNS[@]} -eq 1 ]'
CT=3000; STUB_PBT='Pinned kernel:'; rp; check "P: kernel di-pin = PERHATIAN saja" '[ $RC -ne 0 ] && [ ${#WARNS[@]} -eq 1 ]'
STUB_PBT=""; RUN=$KV; rp; check "P: kernel terbaru sudah jalan = tidak perlu reboot" '[ $RC -ne 0 ] && [ ${#WARNS[@]} -eq 0 ]'
state_set REBOOT_NEEDED 1; state_set STAGE_DONE_TIME 2500; rp
check "P: tahap selesai setelah boot terakhir = perlu reboot" '[ $RC -eq 0 ]'
state_set STAGE_DONE_TIME 1500; rp
check "P: tahap selesai sebelum boot terakhir = sudah reboot" '[ $RC -ne 0 ]'
unset -f uname proxmox-boot-tool stat; eval "$nk_def"

# ---------- Q: noout Ceph yang sudah aktif ----------
setup Q
CEPH_HC=1
ls() { echo ceph-0; }
ceph() { case "$1 $2" in "osd dump") echo "epoch 1"; echo "flags noout,sortbitwise"; for i in $(seq 1 3000); do echo "osd.$i up in weight 1"; done ;; esac; }
ask_def=$(declare -f ask_yn); ask_yn() { echo tanya >>"$TMPD/ask"; return 1; }
maybe_noout >"$TMPD/q.out"
check "Q: noout aktif terdeteksi walau keluaran ceph panjang, tidak ditanya lagi" 'grep -q "sudah aktif" "$TMPD/q.out" && [ ! -e "$TMPD/ask" ]'
unset -f ls ceph; eval "$ask_def"; CEPH_HC=0

# ---------- R: MAC anggota bond ----------
setup R
SYS_NET="$ROOT/R/net"; mkdir -p "$SYS_NET/eno1/bonding_slave" "$SYS_NET/eno2/bonding_slave"
echo 'aa:aa:aa:aa:aa:01' >"$SYS_NET/eno1/address"; echo 'aa:aa:aa:aa:aa:01' >"$SYS_NET/eno2/address"
echo 'aa:aa:aa:aa:aa:01' >"$SYS_NET/eno1/bonding_slave/perm_hwaddr"; echo 'aa:aa:aa:aa:aa:02' >"$SYS_NET/eno2/bonding_slave/perm_hwaddr"
ip() { return 1; }
check "R: anggota bond memakai MAC aslinya, bukan MAC bond" '[ "$(nic_mac eno2)" = aa:aa:aa:aa:aa:02 ] && [ "$(nic_mac eno1)" = aa:aa:aa:aa:aa:01 ]'
unset -f ip

# ---------- S: mirror Debian dengan path tidak baku ----------
setup S
printf '%s\n' 'deb http://mirror.hetzner.com/debian/packages buster main contrib' 'deb http://mirror.hetzner.com/debian/security buster/updates main' 'deb http://10.0.0.5:3142/deb.debian.org/debian buster main' 'deb http://10.0.0.5:3142/security.debian.org buster/updates main' 'deb https://repo.zabbix.com/zabbix/5.0/debian buster main' >"$APT_ETC/sources.list"
scan_repos buster
check "S: mirror Hetzner dan proxy apt-cacher-ng = debian, zabbix tetap lain" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 4 ] && [ "$(cls_of https://repo.zabbix.com/zabbix/5.0/debian)" = lain ]'
rewrite_repos >/dev/null
check "S: mirror Hetzner ikut dipindah ke bullseye" 'grep -qx "deb http://mirror.hetzner.com/debian/packages bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://mirror.hetzner.com/debian/security bullseye-security main" "$APT_ETC/sources.list"'

# ---------- T: paket inti yang tidak boleh terhapus ----------
setup T
CEPH_HC=0; PKG=(); SIM_REMOVED="ifupdown zfs-initramfs pve-kernel-helper libfoo1"
check "T: ifupdown (yang dipakai), zfs-initramfs, pve-kernel-helper = paket inti" '[ "$(critical_removed)" = "ifupdown zfs-initramfs pve-kernel-helper " ]'
PKG=([ifupdown2]=3.0.0-1+pve4)
check "T: dengan ifupdown2, ifupdown lama boleh terhapus" '[ "$(critical_removed)" = "zfs-initramfs pve-kernel-helper " ]'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
