#!/usr/bin/env bash
# Upgrade Proxmox VE 6.4 -> 7.4 terbaru dengan hati-hati (Debian 10 buster -> 11 bullseye), tanpa reboot otomatis.
# Mengikuti pve.proxmox.com/wiki/Upgrade_from_6.x_to_7.0. Setelah reboot ke Proxmox VE 7, lanjutkan dengan
# pve-7-ke-9/upgrade-proxmox.sh (7.4 -> 8.4 -> 9.x) memakai folder backup yang sama.
#
#   bash upgrade-proxmox.sh                  # CEK saja (bawaan): tidak mengubah konfigurasi atau paket
#   bash upgrade-proxmox.sh --jalankan       # kerjakan upgrade 6 -> 7 lalu berhenti (jalankan di tmux)
#   bash upgrade-proxmox.sh --pulihkan-repo /root/pve-upgrade/<folder>   # kembalikan daftar repo APT dari backup
#
# Repo Proxmox VE 6 dan Debian 10 (buster) sudah tidak dilayani; Debian 10 hanya tersisa di archive.debian.org.
# Langkah wiki "update dulu ke 6.4 terbaru" jadi tidak bisa dikerjakan lagi, dan error apt update dari repo buster
# itu wajar. Sebagai gantinya skrip mensyaratkan pve-manager 6.4 dan pemeriksa resmi pve6to7 yang sudah terpasang.
#
# Opsi: --repo enterprise|no-subscription   repo Proxmox tujuan (bawaan: otomatis dari langganan dan repo sekarang)
#       --izinkan-guest-jalan               boleh upgrade walau VM/CT di node ini masih berjalan
#       --debian-arsip                      tulis repo Debian 11 tujuan ke archive.debian.org (bila mirror menolak)
#       --apt-interaktif                    jawab sendiri pertanyaan file konfigurasi dpkg (bawaan: file yang pernah
#                                           Anda ubah dipertahankan, file yang tidak diubah diganti versi baru)
#       --folder DIR                        tempat backup dan catatan (bawaan /root/pve-upgrade, sama dengan pve-7-ke-9)
#
# Pengaman: menolak berjalan lewat SSH di luar tmux/screen atau dari Shell web UI; berhenti bila pve6to7 tidak ada
# atau melaporkan FAILURE, cluster tidak quorate, Ceph belum Octopus 15.2, ada repo pihak ketiga/backports, ada paket
# ditahan, root tanpa password, root ZFS boot legacy tanpa proxmox-boot-tool, atau simulasi apt akan menghapus paket
# inti. Sebelum mengubah apa pun: backup /etc, /etc/pve, daftar paket, peta NIC dan MAC bridge, indeks paket buster,
# dan snapshot root (ZFS otomatis, LVM bila disetujui). Semua paket diunduh dulu sebelum ada yang dipasang. Repo
# lama dipulihkan otomatis bila apt update, simulasi, atau unduhan gagal, atau Anda membatalkan. Setelah pemasangan
# paket dimulai tidak ada rollback otomatis.
set -uo pipefail
export LC_ALL=C
# umask normal untuk apt/dpkg dan maintainer script (mereka tidak mengatur umask sendiri); backup memakai 077.
umask 022

VERSION=2026.11.28.1
MODE=cek
REPO_OPT=auto
ALLOW_RUNNING=0
DEBIAN_ARCHIVE=0
APT_INTERACTIVE=0
WORKDIR=/root/pve-upgrade
RESTORE_FROM=""
APT_ETC=/etc/apt
APT_LISTS=/var/lib/apt/lists
SYS_NET=/sys/class/net
SYS_EFI=/sys/firmware/efi
PBT_UUIDS=/etc/kernel/proxmox-boot-uuids
STORAGE_CUSTOM=/usr/share/perl5/PVE/Storage/Custom
NET_IFACES=/etc/network/interfaces
OS_RELEASE=/etc/os-release
PROC_STAT=/proc/stat
STAMP="$(date +%Y%m%d-%H%M%S)"
MARK="# [dinonaktifkan upgrade-proxmox $STAMP] "
OLD_CN=buster
NEW_CN=bullseye
MIN_PVE6=6.4-1
CEPH_NEED_REL=octopus
CEPH_NEED_NUM=15.2

# Kunci rilis Proxmox VE 7, hanya diunduh bila belum ada di /etc/apt/trusted.gpg.d. Checksum sesuai dokumentasi
# Proxmox untuk proxmox-release-bullseye.gpg; beda sedikit = batal.
KEY_BULLSEYE=/etc/apt/trusted.gpg.d/proxmox-release-bullseye.gpg
KEY_BULLSEYE_URLS="https://enterprise.proxmox.com/debian/proxmox-release-bullseye.gpg http://download.proxmox.com/debian/proxmox-release-bullseye.gpg"
KEY_BULLSEYE_SHA512=7fb03ec8a1675723d2853b84aa4fdb49a46a3bb72b9951361488bfd19b29aab0a789a4f8c7406e71a69aabbc727c936d3549731c4659ffa1a08f44db8fdcebfa

# Error apt update yang wajar di Proxmox VE 6: semua repo buster sudah tidak dilayani.
DEAD_BUSTER_RE='[ /]buster([ /-]|$)'
# Mirror Debian yang sudah tidak melayani bullseye. Bentuk apt "404  Not Found", bukan sekadar "404": ID kunci
# bullseye 0E98404D386FA1D9 di baris NO_PUBKEY juga berisi 404.
ARCHIVED_RE='debian\.org.*bullseye.*(404 +Not Found|does not have a Release file)'

BLOCKS=()
WARNS=()
NODE_VERS=()
WRITTEN_FILES=()
BK=""
TMPD=""
REPO_DIRTY=0
APT_RUNNING=0
APT_RC=0
NOOUT_THIS_RUN=0
SNAP_THIS_RUN=""
SNAP_RM=""

# ---------------------------------------------------------------------------------------------------------------
# Tampilan dan pertanyaan
# ---------------------------------------------------------------------------------------------------------------
if [ -t 1 ]; then R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else R=""; G=""; Y=""; B=""; N=""; fi
say() { printf '%s\n' "$*"; }
title() { printf '\n%s== %s ==%s\n' "$B" "$*" "$N"; }
ok() { printf '  %s[OK]%s %s\n' "$G" "$N" "$*"; }
note() { printf '       %s\n' "$*"; }
caution() { WARNS+=("$*"); printf '  %s[PERHATIAN]%s %s\n' "$Y" "$N" "$*"; }
block() { BLOCKS+=("$*"); printf '  %s[BLOKIR]%s %s\n' "$R" "$N" "$*"; }
issue() { if [ "${STAGE:-}" = major ]; then block "$*"; else caution "$*"; fi; }  # BLOKIR khusus tahap major
indent() { sed 's/^/         /'; }
die() { printf '\n%sGAGAL:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

ask_yn() {
  local a
  printf '\n%s [y/N] ' "$1" >/dev/tty
  IFS= read -r a </dev/tty || return 1
  [[ "$a" =~ ^([yY]|[yY][aA])$ ]]
}
ask_phrase() {
  local a
  printf '\n%s\nKetik persis %s%s%s untuk lanjut (selain itu = batal): ' "$1" "$B" "$2" "$N" >/dev/tty
  IFS= read -r a </dev/tty || return 1
  [ "$a" = "$2" ]
}

# ---------------------------------------------------------------------------------------------------------------
# Versi, paket, status
# ---------------------------------------------------------------------------------------------------------------
pkg_ver() { dpkg-query -W -f='${db:Status-Abbrev} ${Version}\n' "$1" 2>/dev/null | awk '$1 ~ /^.i/ { print $2; exit }'; }
installed() { [ -n "$(pkg_ver "$1")" ]; }
major_of() { printf '%s' "${1%%[.-]*}"; }
cand_ver() { apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ { print $2; exit }'; }
codename_for() { case "$1" in 6) echo buster ;; 7) echo bullseye ;; *) echo "" ;; esac; }

STATE_FILE=""
state_get() { [ -f "$STATE_FILE" ] && awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2) } END { print v }' "$STATE_FILE"; }
state_set() {
  { [ -f "$STATE_FILE" ] && grep -v "^$1=" "$STATE_FILE"; printf '%s=%s\n' "$1" "$2"; } >"$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
}

# Di mana skrip berjalan: multiplexer (tmux/screen), webui (Shell di web UI), ssh, atau console.
session_kind() {
  if [ -n "${TMUX:-}" ] || [ -n "${STY:-}" ]; then echo multiplexer; return; fi
  local pid=$$ comm i seen_ssh=0
  for i in $(seq 1 40); do
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -n "$pid" ] && [ "$pid" -gt 1 ] || break
    comm=$(ps -o comm= -p "$pid" 2>/dev/null)
    case "$comm" in
      tmux* | screen* | SCREEN*) echo multiplexer; return ;;
      termproxy*) echo webui; return ;;
      sshd*) seen_ssh=1 ;;
    esac
  done
  if [ "$seen_ssh" = 1 ] || [ -n "${SSH_CONNECTION:-}" ]; then echo ssh; else echo console; fi
}

newest_kernel() { ls /boot/vmlinuz-*-pve 2>/dev/null | sed 's#^/boot/vmlinuz-##' | sort -V | tail -n 1; }

# Reboot tertunda: tahap sebelumnya selesai tetapi server belum reboot, atau kernel lebih baru dipasang SETELAH
# boot terakhir. Kernel lebih baru yang sudah ada sebelum boot terakhir tetapi tidak dipakai (GRUB_DEFAULT, pin,
# kernel opt-in yang tidak dipakai) hanya PERHATIAN, supaya tidak meminta reboot terus-menerus.
reboot_pending() {
  local t btime newest kt pk
  btime=$(awk '/^btime/ { print $2 }' "$PROC_STAT" 2>/dev/null)
  t=$(state_get STAGE_DONE_TIME)
  if [ "$(state_get REBOOT_NEEDED)" = 1 ] && [ -n "$t" ] && [ -n "$btime" ] && [ "$btime" -lt "$t" ]; then
    REBOOT_REASON="tahap '$(state_get LAST_STAGE)' sudah terpasang, server belum reboot"; return 0
  fi
  newest=$(newest_kernel)
  [ -n "$newest" ] && [ "$newest" != "$(uname -r)" ] || return 1
  pk=$(proxmox-boot-tool kernel list 2>/dev/null)
  if grep -qi 'pinned kernel' <<<"$pk"; then
    caution "Kernel yang jalan $(uname -r), terbaru terpasang $newest, tetapi ada kernel yang di-pin: pastikan ini disengaja"
    return 1
  fi
  # ctime, bukan mtime: dpkg mempertahankan mtime dari paket, ctime berubah saat file dipasang.
  kt=$(stat -c %Z "/boot/vmlinuz-$newest" 2>/dev/null)
  if [ -n "$kt" ] && [ -n "$btime" ] && [ "$kt" -lt "$btime" ]; then
    caution "Kernel terbaru $newest sudah terpasang sebelum boot terakhir, tetapi yang jalan $(uname -r). Bila disengaja (GRUB_DEFAULT atau kernel opt-in), abaikan; bila tidak, reboot dulu"
    return 1
  fi
  REBOOT_REASON="kernel terbaru $newest terpasang, yang jalan masih $(uname -r)"
  return 0
}

# ---------------------------------------------------------------------------------------------------------------
# Repo APT: klasifikasi dan penulisan ulang (awk POSIX, aman untuk mawk di Debian)
# ---------------------------------------------------------------------------------------------------------------
# Kelas entri: debian | debian-backports | debian-lain (suite bukan rilis lama) | pve | ceph | proxmox-lain
# (pbs, pmg, dll.) | ceph-com | lain (pihak ketiga). Debian dikenali dari host *.debian.org, path /debian atau
# /debian-security, mirror Hetzner (/debian/packages, /debian/security), atau proxy gaya apt-cacher-ng
# (.../deb.debian.org/debian). Buster memakai suite keamanan "buster/updates"; mulai bullseye "bullseye-security".
AWK_LIB='
function host_of(u,  h) { h = u; sub(/^[A-Za-z0-9+.-]+:\/\//, "", h); sub(/\/.*$/, "", h); sub(/^.*@/, "", h); sub(/:[0-9]+$/, "", h); return tolower(h) }
function path_of(u,  p) { p = u; if (!sub(/^[A-Za-z0-9+.-]+:\/\/[^\/]*/, "", p)) return u; if (p == "") p = "/"; return p }
function deb_comps(c,  n, a, i) { n = split(c, a, /[ \t]+/); for (i = 1; i <= n; i++) if (a[i] != "" && a[i] !~ /^(main|contrib|non-free|non-free-firmware)$/) return 0; return 1 }
function classify(u, s, c,  h, p) {
  h = host_of(u); p = path_of(u)
  if (h ~ /(^|\.)proxmox\.com$/) {
    if (p ~ /^\/debian\/pve\/?$/) return "pve"
    if (p ~ /^\/debian\/ceph-[a-z]+\/?$/) return "ceph"
    return "proxmox-lain"
  }
  if (h ~ /(^|\.)ceph\.com$/) return "ceph-com"
  if ((h ~ /(^|\.)debian\.org$/ || p ~ /^\/debian(-security)?\/?$/ || p ~ /^\/debian\/(packages|security)\/?$/ || p ~ /\/(deb|ftp|security)\.debian\.org(\/debian(-security)?)?\/?$/) && deb_comps(c)) {
    if (s == OLD || s == (OLD "-updates") || s == (OLD "-security") || s == (OLD "/updates") || s == (OLD "-proposed-updates")) return "debian"
    if (s == (OLD "-backports") || s == (OLD "-backports-sloppy")) return "debian-backports"
    return "debian-lain"
  }
  return "lain"
}
function parse(line,  n, f, i) {
  sub(/#.*/, "", line); gsub(/^[ \t]+|[ \t]+$/, "", line)
  if (line == "") return 0
  n = split(line, f, /[ \t]+/)
  if (f[1] != "deb" && f[1] != "deb-src") return 0
  P_TYPE = f[1]; P_OPTS = ""; i = 2
  if (f[2] ~ /^\[/) {
    while (i < n && f[i] !~ /\]$/) { P_OPTS = P_OPTS (P_OPTS == "" ? "" : " ") f[i]; i++ }
    P_OPTS = P_OPTS (P_OPTS == "" ? "" : " ") f[i]; i++
  }
  if (i + 1 > n) return 0
  P_URI = f[i]; P_SUITE = f[i + 1]; P_COMPS = ""
  for (i = i + 2; i <= n; i++) P_COMPS = P_COMPS (P_COMPS == "" ? "" : " ") f[i]
  return 1
}
'
SCAN_LIST='{ if (parse($0)) print FILENAME "\t" FNR "\tlist\t" classify(P_URI, P_SUITE, P_COMPS) "\t" P_URI "\t" P_SUITE "\t" P_COMPS }'
SCAN_SOURCES='
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function flush(  nu, ns, au, as, i, j) {
  if (S_URIS != "" && tolower(S_EN) !~ /^(no|false|off|without|disable)$/) {
    nu = split(S_URIS, au, /[ \t]+/); ns = split(S_SUITES, as, /[ \t]+/)
    for (i = 1; i <= nu; i++) for (j = 1; j <= ns; j++) if (au[i] != "" && as[j] != "")
      print S_FILE "\t" S_LINE "\tsources\t" classify(au[i], as[j], S_COMPS) "\t" au[i] "\t" as[j] "\t" trim(S_COMPS)
  }
  S_URIS = ""; S_SUITES = ""; S_COMPS = ""; S_EN = ""; S_LINE = ""; LASTK = ""
}
FNR == 1 { flush() }
/^[ \t]*#/ { next }
/^[ \t]*$/ { flush(); next }
/^[ \t]/ { v = trim($0); if (LASTK == "uris") S_URIS = S_URIS " " v; else if (LASTK == "suites") S_SUITES = S_SUITES " " v; else if (LASTK == "components") S_COMPS = S_COMPS " " v; next }
{
  k = $0; sub(/:.*/, "", k); k = tolower(trim(k)); v = $0; sub(/^[^:]*:/, "", v); v = trim(v); LASTK = k
  if (S_LINE == "") { S_LINE = FNR; S_FILE = FILENAME }
  if (k == "uris") S_URIS = v; else if (k == "suites") S_SUITES = v; else if (k == "components") S_COMPS = v; else if (k == "enabled") S_EN = v
}
END { flush() }
'
# Entri Debian buster pindah ke bullseye (buster/updates -> bullseye-security, seperti sed di wiki); entri Proxmox
# (pve/ceph) dinonaktifkan karena diganti file baru. ARCHIVE=1: tujuan Debian ditulis ke archive.debian.org.
# Entri dari archive.debian.org kembali ke deb.debian.org / security.debian.org bila ARCHIVE=0.
REWRITE_LIST='
function out(uri, suite, comps) { return P_TYPE (P_OPTS == "" ? "" : " " P_OPTS) " " uri " " suite (comps == "" ? "" : " " comps) }
{
  o = $0
  if (!parse(o)) { print o; next }
  c = classify(P_URI, P_SUITE, P_COMPS); h = host_of(P_URI)
  if (c == "pve" || c == "ceph") { print MARK o; next }
  if (c == "debian") {
    u = P_URI
    if (P_SUITE == (OLD "/updates")) s = NEW "-security"; else s = NEW substr(P_SUITE, length(OLD) + 1)
    if (ARCHIVE == 1) u = (s ~ /-security$/ ? "http://archive.debian.org/debian-security" : "http://archive.debian.org/debian")
    else if (h == "archive.debian.org") u = (s ~ /-security$/ ? "http://security.debian.org/debian-security" : "http://deb.debian.org/debian")
    print out(u, s, P_COMPS); next
  }
  print o
}
'
HAS_ACTIVE='{ if (parse($0)) { found = 1; exit } } END { exit !found }'

scan_repos() { # $1 = codename yang dianggap "lama"; hasil: $REPO_TABLE (tab: file baris format kelas uri suite komponen)
  local f lists=() srcs=()
  [ -f "$APT_ETC/sources.list" ] && lists+=("$APT_ETC/sources.list")
  for f in "$APT_ETC"/sources.list.d/*.list; do [ -f "$f" ] && lists+=("$f"); done
  for f in "$APT_ETC"/sources.list.d/*.sources; do [ -f "$f" ] && srcs+=("$f"); done
  : >"$REPO_TABLE"
  if [ ${#lists[@]} -gt 0 ]; then awk -v OLD="$1" "$AWK_LIB$SCAN_LIST" "${lists[@]}" >>"$REPO_TABLE"; fi
  if [ ${#srcs[@]} -gt 0 ]; then awk -v OLD="$1" "$AWK_LIB$SCAN_SOURCES" "${srcs[@]}" >>"$REPO_TABLE"; fi
}

print_repos() {
  local file line fmt cls uri suite comps
  while IFS=$'\t' read -r file line fmt cls uri suite comps; do
    printf '       %-16s %s %s %s  (%s:%s)\n' "$cls" "$uri" "$suite" "$comps" "${file#"$APT_ETC"/}" "$line"
  done <"$REPO_TABLE"
}

# Ubah file repo .list yang ada; file di sources.list.d yang semua entrinya jadi nonaktif dipindah ke $BK/dipindahkan.
# File .sources yang hanya berisi repo Proxmox ikut dipindah (repo Debian .sources diblokir di repo_rules).
rewrite_repos() {
  local f classes moved="$BK/dipindahkan"
  mkdir -p "$moved" || return 1
  for f in "$APT_ETC/sources.list" "$APT_ETC"/sources.list.d/*.list; do
    [ -f "$f" ] || continue
    awk -v OLD="$OLD_CN" -v NEW="$NEW_CN" -v ARCHIVE="$DEBIAN_ARCHIVE" -v MARK="$MARK" "$AWK_LIB$REWRITE_LIST" "$f" >"$TMPD/rw" || return 1
    cmp -s "$f" "$TMPD/rw" && continue
    if [ "$f" != "$APT_ETC/sources.list" ] && ! awk "$AWK_LIB$HAS_ACTIVE" "$TMPD/rw"; then
      mv "$f" "$moved/" || return 1
      note "dipindah ke backup: ${f#"$APT_ETC"/}"
    else
      cat "$TMPD/rw" >"$f" || return 1
      note "diubah: ${f#"$APT_ETC"/}"
    fi
  done
  for f in "$APT_ETC"/sources.list.d/*.sources; do
    [ -f "$f" ] || continue
    classes=$(awk -v OLD="$OLD_CN" "$AWK_LIB$SCAN_SOURCES" "$f" | awk -F'\t' '{ print $4 }' | sort -u | tr '\n' ' ')
    [ -n "$classes" ] || continue
    if [ -z "$(printf '%s' "$classes" | tr ' ' '\n' | grep -Ev '^(pve|ceph)$' | grep .)" ]; then
      mv "$f" "$moved/" || return 1; note "dipindah ke backup: ${f#"$APT_ETC"/}"
    fi
  done
}

file_has_entries() { # $1 file repo: 0 bila ada entri aktif
  case "$1" in
    *.sources) [ -n "$(awk -v OLD=x "$AWK_LIB$SCAN_SOURCES" "$1")" ] ;;
    *) awk "$AWK_LIB$HAS_ACTIVE" "$1" ;;
  esac
}

put_file() { # $1 path, $2 isi. File lama yang hanya berisi komentar dipindah ke backup; yang berisi repo aktif = gagal.
  mkdir -p "$BK/dipindahkan" || return 1
  if [ -e "$1" ]; then
    if file_has_entries "$1"; then say "File $1 sudah berisi repo aktif, tidak ditimpa"; return 1; fi
    mv "$1" "$BK/dipindahkan/" || return 1
    note "dipindah ke backup (hanya komentar): ${1#"$APT_ETC"/}"
  fi
  printf '%s\n' "$2" >"$TMPD/new" && install -m 644 "$TMPD/new" "$1" || return 1
  WRITTEN_FILES+=("$1")
  note "ditulis: ${1#"$APT_ETC"/}"
}

# Tulis repo Proxmox VE 7 dengan mode $1 (enterprise|no-subscription), plus Ceph Octopus bila $2 tidak kosong.
# Isi sama dengan wiki 6.x ke 7.0. Bullseye tidak punya repo Ceph enterprise: Ceph selalu dari download.proxmox.com.
write_proxmox_repos() {
  local mode="$1" ceph="$2" d="$APT_ETC/sources.list.d" hdr
  hdr="# Ditulis oleh upgrade-proxmox.sh $STAMP"
  if [ "$mode" = enterprise ]; then put_file "$d/pve-enterprise.list" "$hdr"$'\n'"deb https://enterprise.proxmox.com/debian/pve $NEW_CN pve-enterprise" || return 1
  else put_file "$d/pve-no-subscription.list" "$hdr"$'\n'"deb http://download.proxmox.com/debian/pve $NEW_CN pve-no-subscription" || return 1; fi
  if [ -n "$ceph" ]; then put_file "$d/ceph.list" "$hdr"$'\n'"deb http://download.proxmox.com/debian/ceph-$ceph $NEW_CN main" || return 1; fi
}

restore_repos() { # $1 folder backup: kembalikan sources.list dan sources.list.d (paket tidak ikut kembali)
  local src="$1/apt" keep
  [ -d "$src" ] || { say "Tidak ada $src"; return 1; }
  keep=$(mktemp -d "$1/apt-sebelum-pulih-XXXXXX") || return 1
  if [ -e "$APT_ETC/sources.list" ]; then mv "$APT_ETC/sources.list" "$keep/" || return 1; fi
  if [ -e "$APT_ETC/sources.list.d" ]; then mv "$APT_ETC/sources.list.d" "$keep/" || return 1; fi
  if [ -e "$src/sources.list" ]; then cp -a "$src/sources.list" "$APT_ETC/sources.list" || return 1; fi
  if [ -d "$src/sources.list.d" ]; then cp -a "$src/sources.list.d" "$APT_ETC/sources.list.d" || return 1
  else install -d -m 755 "$APT_ETC/sources.list.d" || return 1; fi
}

# Indeks paket buster tidak bisa diunduh ulang (repo sudah mati), jadi disimpan sebelum repo diganti.
save_lists() { # $1 folder backup
  local need have
  [ -d "$APT_LISTS" ] || return 1
  need=$(( $(du -sk "$APT_LISTS" 2>/dev/null | awk '{ print $1 }') + 102400 ))
  have=$(df -Pk "$1" | awk 'NR == 2 { print $4 }')
  [ "${have:-0}" -gt "$need" ] || return 1
  cp -a "$APT_LISTS" "$1/apt-lists.tmp" && mv "$1/apt-lists.tmp" "$1/apt-lists"
}
restore_lists() { # $1 folder backup; 2 = tidak ada backup indeks, 1 = gagal. Indeks sekarang disimpan di $1/apt-lists-sebelum-pulih-*
  [ -d "$1/apt-lists" ] || return 2
  local keep
  keep=$(mktemp -d "$1/apt-lists-sebelum-pulih-XXXXXX") || return 1
  if [ -e "$APT_LISTS" ]; then mv "$APT_LISTS" "$keep/" || return 1; fi
  cp -a "$1/apt-lists" "$APT_LISTS"
}

fetch_key() { # $1 daftar url (dipisah spasi) $2 sha512 $3 tujuan
  local f="$TMPD/key" sum u got=""
  for u in $1; do
    : >"$f"
    if wget -q -O "$f" "$u" 2>/dev/null || curl -fsSL -o "$f" "$u" 2>/dev/null; then
      sum=$(sha512sum "$f" | awk '{ print $1 }')
      if [ "$sum" = "$2" ]; then got="$u"; break; fi
      say "Checksum kunci dari $u tidak cocok ($sum)"
    else say "Gagal mengunduh $u"; fi
  done
  [ -n "$got" ] || { say "Kunci repo Proxmox $NEW_CN tidak bisa diunduh dan diverifikasi"; return 1; }
  # Folder dan file kunci harus terbaca user _apt, apa pun umask saat itu.
  install -d -m 755 "${3%/*}" && install -m 644 "$f" "$3" && ok "Kunci repo diunduh dari $got dan terverifikasi: $3"
}

ensure_key() {
  if [ -s "$KEY_BULLSEYE" ]; then ok "Kunci repo Proxmox $NEW_CN sudah ada ($KEY_BULLSEYE)"; return 0; fi
  fetch_key "$KEY_BULLSEYE_URLS" "$KEY_BULLSEYE_SHA512" "$KEY_BULLSEYE"
}

# ---------------------------------------------------------------------------------------------------------------
# apt
# ---------------------------------------------------------------------------------------------------------------
apt_errors() { grep -E '^(Err:|E: |Error: |(W|Warning): (Failed to fetch|GPG error|The repository|An error occurred))|NO_PUBKEY|EXPKEYSIG' "$1"; }
apt_update() { # $1 log; 0 bila bersih
  apt-get update >"$1" 2>&1
  APT_RC=$?
  [ "$APT_RC" -eq 0 ] && [ -z "$(apt_errors "$1")" ]
}
show_apt_errors() { apt_errors "$1" | head -n 20 | indent; }
# Masalah nyata dari dpkg --audit. Paragraf "missing the md5sums control file" (umum pada paket .deb vendor) tidak
# membuat paket setengah terpasang dan tidak diperbaiki dpkg --configure -a, jadi diabaikan.
dpkg_audit_problems() { dpkg --audit 2>&1 | awk 'BEGIN { RS = "" } !/missing the md5sums control file/ { print; print "" }'; }

simulate() { # $1 file hasil; mengisi SIM_INST SIM_REMV SIM_REMOVED
  apt-get -s -o Debug::NoLocking=1 dist-upgrade >"$1" 2>&1 || return 1
  SIM_INST=$(grep -c '^Inst ' "$1")
  SIM_REMV=$(grep -Ec '^(Remv|Purg) ' "$1")   # Purg bila APT::Get::Purge aktif
  SIM_REMOVED=$(awk '/^(Remv|Purg) / { sub(/:.*/, "", $2); print $2 }' "$1" | tr '\n' ' ')
}
critical_removed() {
  local crit p c
  crit="proxmox-ve pve-manager pve-cluster qemu-server pve-container pve-firewall pve-ha-manager libpve-storage-perl corosync lvm2 zfsutils-linux zfs-initramfs pve-kernel-helper openssh-server ifupdown2 grub-common"
  [ "${CEPH_HC:-0}" = 1 ] && crit="$crit ceph-mon ceph-osd ceph-mgr ceph-common"
  installed ifupdown2 || crit="$crit ifupdown"   # ifupdown lama yang sedang dipakai jaringan
  for p in $SIM_REMOVED; do for c in $crit; do [ "$p" = "$c" ] && printf '%s ' "$p"; done; done
}

# Bawaan: tanpa pertanyaan; file konfigurasi yang pernah diubah dipertahankan (confold), yang tidak diubah diganti
# versi paket (confdef). Wiki: "pilih yang paling sesuai"; --apt-interaktif untuk menjawab sendiri.
apt_run() {
  if [ "$APT_INTERACTIVE" = 1 ]; then APT_LISTCHANGES_FRONTEND=none apt-get "$@"
  else
    DEBIAN_FRONTEND=noninteractive APT_LISTCHANGES_FRONTEND=none NEEDRESTART_MODE=l \
      apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
  fi
}

run_upgrade() {
  title "Mengunduh semua paket lebih dulu (belum ada yang dipasang)"
  apt_run -y --download-only dist-upgrade || abort_restore "Unduhan paket gagal; belum ada paket yang diubah"
  ok "Semua paket sudah terunduh"
  title "Memasang paket: jangan tutup sesi ini (log lengkap: /var/log/apt/term.log)"
  # Dicatat SEBELUM pemasangan: bila terputus (Ctrl+C, SIGKILL, listrik padam), skrip berikutnya tahu node ini
  # setengah ter-upgrade dan menolak mengembalikan repo lama. finish_stage menimpanya bila berhasil.
  state_set LAST_STAGE "GAGAL-$STAGE_ID"
  REPO_DIRTY=0
  APT_RUNNING=1
  apt_run -y dist-upgrade
  local rc=$?
  APT_RUNNING=0
  [ $rc -eq 0 ] || upgrade_failed
}

upgrade_failed() {
  state_set LAST_STAGE "GAGAL-$STAGE_ID"
  say
  say "${R}apt dist-upgrade berhenti dengan error. JANGAN reboot dulu.${N}"
  say "Langkah pemulihan (sesuai wiki Proxmox):"
  say "  1. Baca pesan error di atas, atau: tail -n 100 /var/log/apt/term.log"
  say "  2. Jalankan: dpkg --configure -a   lalu   apt -f install"
  say "  3. Ulangi: apt dist-upgrade   (repo bullseye tetap dipakai; JANGAN kembalikan repo buster setelah paket mulai terpasang)"
  say "  4. Setelah bersih (dpkg --audit kosong), jalankan skrip ini lagi dengan --cek"
  say "Backup konfigurasi: $BK"
  exit 1
}

abort_restore() {
  trap '' INT TERM HUP   # Ctrl+C kedua tidak boleh memotong pemulihan
  local lrc
  say
  say "${R}Dibatalkan:${N} $1"
  if [ "$REPO_DIRTY" = 1 ]; then
    say "Memulihkan repo APT dari $BK/apt ..."
    if restore_repos "$BK"; then
      REPO_DIRTY=0
      if [ "${OS_CODENAME:-}" = "$OLD_CN" ]; then
        # apt update dengan repo buster hanya menghasilkan error (repo mati), jadi indeks lama dikembalikan dari backup.
        restore_lists "$BK"; lrc=$?
        if [ $lrc = 0 ]; then ok "Repo dan indeks paket buster kembali seperti semula; tidak ada paket yang diubah"
        elif [ $lrc = 2 ]; then ok "Repo kembali seperti semula; tidak ada paket yang diubah"; note "Indeks paket buster lama tidak tersimpan dan tidak bisa diunduh ulang; ini tidak memengaruhi sistem yang berjalan"
        else ok "Repo kembali seperti semula; tidak ada paket yang diubah"; caution "Indeks paket buster gagal dikembalikan (ruang kosong?). Salinannya utuh di $BK/apt-lists; salin manual ke $APT_LISTS bila perlu"; fi
      elif apt_update "$TMPD/apt-restore.log"; then ok "Repo dan indeks paket kembali seperti semula; tidak ada paket yang diubah"
      else say "Repo dipulihkan, tetapi apt update masih error:"; show_apt_errors "$TMPD/apt-restore.log"; fi
    else
      say "${R}Pemulihan otomatis gagal. Jalankan: bash $0 --pulihkan-repo $BK${N}"
    fi
  fi
  if [ "$NOOUT_THIS_RUN" = 1 ]; then
    say "Flag Ceph 'noout' dipasang di awal tahap ini dan masih aktif."
    if ask_yn "Hapus lagi flag noout sekarang (ceph osd unset noout)?"; then
      timeout 30 ceph osd unset noout && state_set NOOUT_SET 0 && ok "noout dihapus"
    else say "  Ingat menghapusnya nanti: ceph osd unset noout"; fi
  fi
  [ -n "$SNAP_THIS_RUN" ] && say "Snapshot root dari tahap ini masih ada: $SNAP_THIS_RUN (hapus bila tidak perlu: $SNAP_RM)"
  exit 1
}

on_signal() {
  if [ "$APT_RUNNING" = 1 ]; then
    say; say "${R}Terhenti saat apt memasang paket.${N} Jangan reboot. Jalankan: dpkg --configure -a && apt -f install && apt dist-upgrade"
    exit 130
  fi
  [ "$REPO_DIRTY" = 1 ] && abort_restore "dihentikan (Ctrl+C / sinyal)"
  exit 130
}

# ---------------------------------------------------------------------------------------------------------------
# Backup, snapshot, jaringan
# ---------------------------------------------------------------------------------------------------------------
nic_mac() { # MAC permanen: anggota bond memakai MAC bond, jadi MAC asli anggota bond didahulukan
  local m
  m=$(cat "$SYS_NET/$1/bonding_slave/perm_hwaddr" 2>/dev/null)
  [ -n "$m" ] || m=$(ip -o link show dev "$1" 2>/dev/null | sed -n 's/.* permaddr \([0-9a-f:]*\).*/\1/p')
  [ -n "$m" ] || m=$(cat "$SYS_NET/$1/address" 2>/dev/null)
  printf '%s' "$m"
}
save_nics() { local d n; for d in "$SYS_NET"/*; do n=${d##*/}; [ -e "$d/device" ] && printf '%s %s\n' "$n" "$(nic_mac "$n")"; done >"$1"; }
nic_by_mac() { local d n; for d in "$SYS_NET"/*; do n=${d##*/}; [ -e "$d/device" ] && [ "$(nic_mac "$n")" = "$1" ] && { printf '%s' "$n"; return; }; done; }
# MAC bridge (vmbr*) sekarang: di Proxmox VE 7 systemd menghitung MAC bridge dengan cara baru.
list_bridges() { local d; for d in "$SYS_NET"/*; do [ -d "$d/bridge" ] && printf '%s %s\n' "${d##*/}" "$(cat "$d/address" 2>/dev/null)"; done; }

info_cmd() { printf '\n$ %s\n' "$*"; timeout 30 "$@" 2>&1; }

make_backup() { # $1 label
  local need have rc old_umask
  old_umask=$(umask)
  umask 077   # backup berisi kunci privat /etc/pve/priv: hanya root
  BK="$WORKDIR/$STAMP-$1"
  mkdir -p "$BK" || die "Tidak bisa membuat $BK"
  title "Backup konfigurasi ke $BK"
  need=$(( $(du -sxk /etc 2>/dev/null | awk '{ print $1 }') * 2 + 204800 ))
  have=$(df -Pk "$WORKDIR" | awk 'NR == 2 { print $4 }')
  [ "$have" -gt "$need" ] || die "Ruang kosong di $WORKDIR tidak cukup untuk backup"
  tar --one-file-system -czf "$BK/etc.tar.gz" -C / etc 2>"$BK/tar-etc.log"; rc=$?
  [ $rc -le 1 ] || die "Backup /etc gagal (lihat $BK/tar-etc.log)"
  tar -czf "$BK/etc-pve.tar.gz" -C /etc pve 2>"$BK/tar-pve.log"; rc=$?
  [ $rc -le 1 ] || die "Backup /etc/pve gagal (lihat $BK/tar-pve.log)"
  tar -tzf "$BK/etc.tar.gz" >/dev/null && tar -tzf "$BK/etc-pve.tar.gz" >/dev/null || die "Arsip backup tidak bisa dibaca ulang"
  cp -a "$APT_ETC" "$BK/apt" || die "Backup /etc/apt gagal"
  if [ -f /var/lib/pve-cluster/config.db ]; then
    if has sqlite3; then sqlite3 /var/lib/pve-cluster/config.db ".backup '$BK/config.db'"; else cp -a /var/lib/pve-cluster/config.db* "$BK/"; fi
  fi
  pkg_ver pve-manager >"$BK/pve-manager-version"
  dpkg --get-selections >"$BK/dpkg-selections.txt"
  apt-mark showmanual >"$BK/apt-manual.txt"
  dpkg -l >"$BK/dpkg-l.txt"
  save_nics "$BK/nics.txt"
  list_bridges >"$BK/bridges.txt"
  {
    info_cmd pveversion -v; info_cmd uname -a; info_cmd cat /proc/cmdline; info_cmd lsblk -f; info_cmd df -hT
    info_cmd ip -d addr; info_cmd ip route; info_cmd cat /etc/network/interfaces; info_cmd qm list; info_cmd pct list
    info_cmd pvesm status; info_cmd pvecm status; info_cmd ha-manager status; info_cmd zpool status; info_cmd zfs list
    info_cmd pvs; info_cmd vgs; info_cmd lvs; info_cmd proxmox-boot-tool status; info_cmd efibootmgr -v
    info_cmd systemctl --failed; [ -f /etc/pve/ceph.conf ] && { info_cmd ceph -s; info_cmd ceph versions; }
  } >"$BK/info-sistem.txt" 2>&1
  (cd "$BK" && sha256sum etc.tar.gz etc-pve.tar.gz >SHA256SUMS)
  umask "$old_umask"
  state_set LAST_BACKUP "$BK"
  ok "Backup selesai ($(du -sh "$BK" | awk '{ print $1 }'))"
  note "Salin ke luar server SEKARANG, mis. dari laptop: scp -r root@$(hostname -I 2>/dev/null | awk '{ print $1 }'):$BK ."
}

write_rollback_note() {
  {
    say "Cara kembali bila upgrade tahap ini gagal parah ($STAMP)"
    say
    say "A. Sebelum paket mulai terpasang: skrip sudah memulihkan repo sendiri. Manual: bash upgrade-proxmox.sh --pulihkan-repo $BK"
    say "B. Konfigurasi saja: arsip $BK/etc.tar.gz dan etc-pve.tar.gz (ekstrak ke folder lain, salin file yang perlu)."
    [ -n "${1:-}" ] && say "C. Seluruh disk root: $1"
    say
    say "Disk VM/CT tidak ikut snapshot root; pakai backup vzdump/PBS untuk guest."
  } >"$BK/CARA-ROLLBACK.txt"
}

snapshot_root() { # $1=1: tawarkan snapshot LVM (tahap major)
  local fs src vg lv seg free_m size_m name
  fs=$(findmnt -no FSTYPE / 2>/dev/null)
  src=$(findmnt -no SOURCE / 2>/dev/null)
  if [ "$fs" = zfs ]; then
    name="$src@pve-upgrade-$STAMP"
    if zfs snapshot "$name"; then
      ok "Snapshot ZFS root: $name"
      state_set ROOT_SNAPSHOT "$name"
      SNAP_THIS_RUN="$name"; SNAP_RM="zfs destroy $name"
      write_rollback_note "boot ISO Proxmox (Advanced > Rescue/Debug), lalu: zpool import -f -N rpool; zfs rollback -r $name; zpool export rpool; reboot. Bila menu boot menawarkan kernel lama, pilih kernel lama."
    else caution "Snapshot ZFS root gagal dibuat"; write_rollback_note; fi
    return 0
  fi
  write_rollback_note
  [ "${1:-0}" = 1 ] && has lvs || return 0
  read -r vg lv seg <<<"$(lvs --noheadings -o vg_name,lv_name,segtype "$src" 2>/dev/null)"
  [ -n "${lv:-}" ] && [ "${seg:-}" = linear ] || return 0
  free_m=$(vgs --noheadings --nosuffix --units m -o vg_free "$vg" 2>/dev/null | awk '{ printf "%d", $1 }')
  if [ "${free_m:-0}" -lt 6144 ]; then note "Ruang kosong VG $vg ${free_m:-0} MiB: kurang untuk snapshot LVM root (butuh >= 6 GiB), dilewati."; return 0; fi
  size_m=$((free_m - 1024)); [ "$size_m" -gt 20480 ] && size_m=20480
  ask_yn "Buat snapshot LVM $vg/$lv ($size_m MiB dari ruang kosong VG) sebagai titik kembali? (hapus setelah yakin berhasil)" || return 0
  name="${lv}-pra-upgrade-${STAMP%%-*}"
  if lvcreate -s -n "$name" -L "${size_m}m" "$vg/$lv" >/dev/null; then
    ok "Snapshot LVM root: $vg/$name"
    state_set ROOT_SNAPSHOT "lvm:$vg/$name"
    SNAP_THIS_RUN="$vg/$name"; SNAP_RM="lvremove $vg/$name"
    write_rollback_note "lvconvert --merge $vg/$name lalu reboot (penggabungan terjadi saat boot). Hapus bila tidak perlu: lvremove $vg/$name"
  else caution "Snapshot LVM gagal dibuat"; fi
}

maybe_noout() {
  local fl
  [ "${CEPH_HC:-0}" = 1 ] && [ -n "$(ls -A /var/lib/ceph/osd/ 2>/dev/null)" ] || return 0
  # Tanpa "| grep -q": dengan pipefail, grep yang berhenti lebih dulu membuat ceph kena SIGPIPE dan hasilnya salah.
  fl=$(timeout 30 ceph osd dump 2>/dev/null | grep '^flags')
  if [[ "$fl" == *noout* ]]; then ok "Flag noout Ceph sudah aktif"; return 0; fi
  if ask_yn "Node ini punya OSD Ceph. Set flag 'noout' agar Ceph tidak memindahkan data saat node reboot?"; then
    timeout 30 ceph osd set noout && NOOUT_THIS_RUN=1 && state_set NOOUT_SET 1 && ok "noout aktif. Hapus dengan 'ceph osd unset noout' setelah SEMUA node selesai."
  fi
}

check_network() {
  title "Jaringan"
  [ -f "$NET_IFACES" ] || { note "$NET_IFACES tidak ada"; return; }
  local names n mac now saved missing=0 bsaved b bmac bnow
  saved="$(state_get LAST_BACKUP)/nics.txt"
  if [ -f "$saved" ]; then
    while read -r n mac; do
      [ -n "$mac" ] || continue
      now=$(nic_by_mac "$mac")
      if [ -n "$now" ] && [ "$now" != "$n" ]; then caution "NIC berganti nama: '$n' sekarang '$now' (MAC $mac)"; fi
    done <"$saved"
  fi
  # Setelah naik ke 7: bandingkan MAC bridge dengan yang tercatat sebelum upgrade.
  bsaved="$(state_get LAST_BACKUP)/bridges.txt"
  if [ "$PVE_MAJOR" = 7 ] && [ -f "$bsaved" ]; then
    while read -r b bmac; do
      [ -n "$bmac" ] && [ -e "$SYS_NET/$b" ] || continue
      bnow=$(cat "$SYS_NET/$b/address" 2>/dev/null)
      if [ "$bnow" != "$bmac" ]; then
        caution "MAC bridge $b berubah: dulu $bmac, sekarang $bnow. Bila penyedia/switch memfilter MAC, tambahkan 'hwaddress $bmac' di stanza $b pada $NET_IFACES lalu: ifreload -a"
      else ok "MAC bridge $b tetap $bmac"; fi
    done <"$bsaved"
  fi
  names=$(awk '$1 == "iface" || $1 == "auto" || $1 == "allow-hotplug" { for (i = 2; i <= NF; i++) print $i }
               $1 ~ /^(bridge[-_]ports|bond[-_]slaves|bond-primary)$/ { for (i = 2; i <= NF; i++) print $i }' \
          "$NET_IFACES" "$NET_IFACES".d/* 2>/dev/null | sort -u)
  for n in $names; do
    case "$n" in lo | none | inet | inet6 | static | manual | dhcp | loopback | auto) continue ;; esac
    [ -e "$SYS_NET/$n" ] && continue
    missing=1
    caution "Antarmuka '$n' ada di $NET_IFACES tetapi tidak ada di sistem (ganti nama di file itu lalu: ifreload -a)"
  done
  [ $missing = 0 ] && ok "Semua antarmuka di $NET_IFACES ada"
}

# ---------------------------------------------------------------------------------------------------------------
# Pemeriksaan
# ---------------------------------------------------------------------------------------------------------------
detect_version() {
  NODE=$(uname -n); NODE=${NODE%%.*}
  PVE_VER=$(pkg_ver pve-manager)
  [ -n "$PVE_VER" ] || die "pve-manager tidak terpasang"
  PVE_MAJOR=$(major_of "$PVE_VER")
  OS_CODENAME=$(. "$OS_RELEASE" 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}")
  case "$PVE_MAJOR" in
    6 | 7) ;;
    *) [ "$PVE_MAJOR" -gt 7 ] 2>/dev/null && die "pve-manager $PVE_VER: skrip ini hanya untuk 6 -> 7. Untuk 7.x ke atas pakai pve-7-ke-9/upgrade-proxmox.sh"
       die "pve-manager $PVE_VER tidak didukung skrip ini (hanya Proxmox VE 6.4 -> 7)" ;;
  esac
  local expect
  expect=$(codename_for "$PVE_MAJOR")
  if [ "$OS_CODENAME" != "$expect" ]; then
    die "Sistem setengah ter-upgrade: pve-manager $PVE_VER tetapi Debian '$OS_CODENAME'. JANGAN reboot.
       Pastikan repo sudah untuk '$OS_CODENAME', lalu: dpkg --configure -a && apt -f install && apt dist-upgrade
       Lihat juga /var/log/apt/term.log. Setelah bersih, jalankan skrip ini lagi."
  fi
}

check_basics() {
  title "Dasar"
  local busy aud free_k boot_k st
  ok "Node $NODE, Proxmox VE $PVE_VER, Debian $OS_CODENAME, kernel $(uname -r)"
  busy=$(pgrep -a -x 'apt|apt-get|dpkg|aptitude|unattended-upgr' 2>/dev/null)
  if [ -z "$busy" ]; then ok "Tidak ada proses apt/dpkg lain"; else block "Ada proses apt/dpkg yang sedang berjalan: $busy"; fi
  aud=$(dpkg_audit_problems)
  if [ -z "$aud" ]; then ok "Database paket konsisten (dpkg --audit)"; else block "Ada paket setengah terpasang: jalankan dpkg --configure -a && apt -f install"; printf '%s\n' "$aud" | head -n 10 | indent; fi
  HOLDS=$(apt-mark showhold 2>/dev/null | tr '\n' ' ')
  free_k=$(df -Pk / | awk 'NR == 2 { print $4 }')
  ROOT_FREE_GB=$((free_k / 1048576))
  boot_k=""
  mountpoint -q /boot 2>/dev/null && boot_k=$(df -Pk /boot | awk 'NR == 2 { print $4 }')
  if [ -n "$boot_k" ] && [ "$boot_k" -lt 204800 ]; then block "/boot hanya $((boot_k / 1024)) MiB kosong: hapus kernel lama dulu"; fi
  st=$(systemctl is-system-running 2>/dev/null)
  case "$st" in
    running) ok "systemd: running" ;;
    *) caution "systemd: $st"; systemctl --failed --no-legend 2>/dev/null | head -n 10 | indent ;;
  esac
  if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = no ]; then caution "Jam belum tersinkron NTP (tanda tangan repo bisa ditolak bila jam salah)"; fi
}

check_repos() {
  title "Repo APT"
  PVE_COMPS=""; CEPH_REPO_REL=""; SUB_ACTIVE=0; REPO_MODE=no-subscription
  scan_repos "$OS_CODENAME"
  if [ ! -s "$REPO_TABLE" ]; then block "Tidak ada repo APT aktif"; return; fi
  print_repos
  PVE_COMPS=$(awk -F'\t' '$4 == "pve" { print $7 }' "$REPO_TABLE" | tr ' ' '\n' | sort -u | tr '\n' ' ')
  CEPH_REPO_REL=$(awk -F'\t' '$4 == "ceph" { p = $5; sub(/.*ceph-/, "", p); sub(/\/.*/, "", p); print p; exit }' "$REPO_TABLE")
  SUB_ACTIVE=0
  local sub
  sub=$(pvesubscription get 2>/dev/null)
  grep -qiE '^status: *active' <<<"$sub" && SUB_ACTIVE=1
  if [ "$REPO_OPT" != auto ]; then REPO_MODE="$REPO_OPT"
  elif [ "$SUB_ACTIVE" = 1 ] && ! { [[ " $PVE_COMPS " == *" pve-no-subscription "* ]] && [[ " $PVE_COMPS " != *" pve-enterprise "* ]]; }; then REPO_MODE=enterprise
  else REPO_MODE=no-subscription; fi
  if [ "$SUB_ACTIVE" = 1 ]; then ok "Langganan Proxmox aktif"; else note "Tidak ada langganan aktif"; fi
  ok "Mode repo Proxmox untuk Proxmox VE 7: $REPO_MODE"
  [ "$REPO_MODE" = enterprise ] && [ "$SUB_ACTIVE" != 1 ] && block "Repo enterprise butuh langganan aktif; pakai --repo no-subscription"
  [ "$DEBIAN_ARCHIVE" = 1 ] && note "--debian-arsip: repo Debian 11 tujuan ditulis ke archive.debian.org"
}

# Aturan repo yang bergantung tahap (dipanggil setelah tahap diketahui).
repo_rules() {
  local bad
  # Setelah pemasangan gagal/terputus, repo baru memang harus tetap dipakai (lihat BLOKIR tahap "rusak").
  [ "$STAGE" = rusak ] && return 0
  # Semua tahap: repo Debian/Proxmox harus untuk rilis yang terpasang, supaya tidak mencampur rilis Debian
  # (mis. setelah sed buster->bullseye manual yang belum selesai, atau suite "stable").
  bad=$(awk -F'\t' '$4 == "debian-lain" || (($4 == "pve" || $4 == "ceph") && $6 != OLD)' OLD="$OS_CODENAME" "$REPO_TABLE")
  if [ -n "$bad" ]; then
    block "Repo berikut bukan untuk rilis yang terpasang ($OS_CODENAME), sehingga bisa mencampur rilis Debian. Kembalikan ke $OS_CODENAME atau nonaktifkan dulu:"
    printf '%s\n' "$bad" | awk -F'\t' '{ print $4 ": " $5 " " $6 " " $7 "  (" $1 ":" $2 ")" }' | indent
  fi
  [ "$STAGE" = major ] || return 0
  bad=$(awk -F'\t' '$4 ~ /^(lain|debian-backports|ceph-com|proxmox-lain)$/' "$REPO_TABLE")
  if [ -n "$bad" ]; then
    block "Repo berikut harus dinonaktifkan dulu (pihak ketiga, backports, PBS/PMG, ceph.com, atau rilis lain). Beri tanda # di depan barisnya atau ubah nama filenya jadi .disabled, upgrade/ganti setelah node ini selesai:"
    printf '%s\n' "$bad" | awk -F'\t' '{ print $4 ": " $5 " " $6 " " $7 "  (" $1 ":" $2 ")" }' | indent
    note "Bila salah satunya sebenarnya mirror Debian dengan path tidak baku, ganti ke http://deb.debian.org/debian (security: http://security.debian.org) lalu cek lagi"
  fi
  [[ " $PVE_COMPS " == *" pvetest "* ]] && block "Repo pvetest aktif: nonaktifkan dulu"
  [ -n "$(awk -F'\t' '$4 == "debian"' "$REPO_TABLE")" ] || block "Tidak ada repo Debian $OS_CODENAME yang dikenali"
  bad=$(awk -F'\t' '$3 == "sources" && $4 == "debian" { print $1 }' "$REPO_TABLE" | sort -u | tr '\n' ' ')
  [ -n "${bad// /}" ] && block "Repo Debian dalam format .sources ($bad) tidak diubah otomatis oleh skrip ini: tulis ulang sebagai baris 'deb ...' di /etc/apt/sources.list lalu cek lagi"
}

check_apt() {
  title "Indeks paket (apt update: hanya menyegarkan daftar paket)"
  APT_OK=0; APT_DEAD_BUSTER=0
  local log="$TMPD/apt-update.log" other errs
  if apt_update "$log"; then APT_OK=1; ok "apt update bersih"; return; fi
  errs=$(apt_errors "$log")
  if [ "$OS_CODENAME" = "$OLD_CN" ]; then
    grep -Eq "$DEAD_BUSTER_RE" <<<"$errs" && APT_DEAD_BUSTER=1
    other=$(grep -Ev "$DEAD_BUSTER_RE" <<<"$errs" | grep -v 'Some index files failed to download')
  else
    other=$(grep -v 'Some index files failed to download' <<<"$errs")
  fi
  show_apt_errors "$log"
  [ "$APT_DEAD_BUSTER" = 1 ] && note "Wajar: repo Debian 10 dan Proxmox VE 6 (buster) sudah tidak dilayani. Upgrade ke 7 menggantinya dengan repo bullseye."
  if [ -n "$other" ]; then block "apt update error di luar repo buster yang sudah mati (lihat pesan di atas). Perbaiki repo/jaringan dulu."
  elif [ "$APT_DEAD_BUSTER" = 0 ]; then
    block "apt update gagal (kode $APT_RC) tanpa pesan error yang dikenali. Baris terakhir log:"
    tail -n 5 "$log" | indent
  fi
}

# Uji repo tujuan tanpa mengubah sistem: apt update dengan daftar repo bullseye, indeks, dan cache di folder
# sementara (repo dan indeks asli tidak disentuh). Menangkap jaringan/DNS, mirror yang menolak bullseye, langganan
# enterprise, dan keyring Debian yang belum mengenal kunci Debian 11, sebelum backup atau repo diubah.
preflight_new_repos() {
  title "Uji repo $NEW_CN (folder sementara, sistem tidak diubah)"
  local d="$TMPD/pra" f log errs gpg key hint=0
  mkdir -p "$d/parts" "$d/lists/partial" "$d/cache/archives/partial" || { caution "Folder uji sementara gagal dibuat"; return; }
  : >"$d/sources.list"
  for f in "$APT_ETC/sources.list" "$APT_ETC"/sources.list.d/*.list; do
    [ -f "$f" ] || continue
    awk -v OLD="$OLD_CN" -v NEW="$NEW_CN" -v ARCHIVE="$DEBIAN_ARCHIVE" -v MARK="# " "$AWK_LIB$REWRITE_LIST" "$f" >"$d/rw" || continue
    awk -v OLD="$NEW_CN" "$AWK_LIB"'{ if (parse($0) && classify(P_URI, P_SUITE, P_COMPS) == "debian") print }' "$d/rw" >>"$d/sources.list"
  done
  key="$KEY_BULLSEYE"
  if [ ! -s "$key" ]; then
    key="$d/proxmox-release-bullseye.gpg"
    if ! fetch_key "$KEY_BULLSEYE_URLS" "$KEY_BULLSEYE_SHA512" "$key" >"$d/key.log" 2>&1; then
      indent <"$d/key.log"; block "Kunci repo Proxmox $NEW_CN tidak bisa diunduh dan diverifikasi (jaringan?)"; return
    fi
    note "Kunci Proxmox $NEW_CN belum terpasang; uji ini memakai salinan sementara yang sudah dicocokkan checksum-nya"
  fi
  if [ "$REPO_MODE" = enterprise ]; then echo "deb [signed-by=$key] https://enterprise.proxmox.com/debian/pve $NEW_CN pve-enterprise" >>"$d/sources.list"
  else echo "deb [signed-by=$key] http://download.proxmox.com/debian/pve $NEW_CN pve-no-subscription" >>"$d/sources.list"; fi
  if [ "$CEPH_HC" = 1 ] || [ -n "$CEPH_REPO_REL" ]; then echo "deb [signed-by=$key] http://download.proxmox.com/debian/ceph-$CEPH_NEED_REL $NEW_CN main" >>"$d/sources.list"; fi
  indent <"$d/sources.list"
  log="$d/apt-update.log"
  apt-get update -o Dir::Etc::SourceList="$d/sources.list" -o Dir::Etc::SourceParts="$d/parts" \
    -o Dir::State::Lists="$d/lists" -o Dir::Cache="$d/cache" -o APT::Sandbox::User=root >"$log" 2>&1
  APT_RC=$?
  errs=$(apt_errors "$log")
  if [ "$APT_RC" -eq 0 ] && [ -z "$errs" ]; then ok "Repo $NEW_CN terjangkau dan tanda tangannya terverifikasi"; return; fi
  [ -n "$errs" ] && printf '%s\n' "$errs" | head -n 15 | indent
  gpg=$(grep -E 'NO_PUBKEY|GPG error|not signed|EXPKEYSIG' <<<"$errs")
  if grep -q 'debian\.org' <<<"$gpg"; then
    hint=1
    block "Keyring Debian di node ini belum mengenal kunci Debian 11 (debian-archive-keyring $(pkg_ver debian-archive-keyring); butuh 2019.1+deb10u1 atau lebih baru). Pasang dari arsip Debian 10: echo 'deb http://archive.debian.org/debian buster main' > /etc/apt/sources.list.d/arsip-keyring.list; apt-get update; apt-get install debian-archive-keyring; rm /etc/apt/sources.list.d/arsip-keyring.list"
  fi
  if grep -q 'proxmox\.com' <<<"$gpg"; then hint=1; block "Tanda tangan repo Proxmox $NEW_CN ditolak: periksa kunci $key"; fi
  if [ "$DEBIAN_ARCHIVE" = 0 ] && grep -Eq "$ARCHIVED_RE" <<<"$errs"; then
    hint=1; block "Mirror Debian menolak $NEW_CN (sudah diarsipkan): jalankan dengan --debian-arsip"
  fi
  if grep -Eq 'enterprise\.proxmox\.com.*40[13] +(Unauthorized|Forbidden)' <<<"$errs"; then hint=1; block "Repo enterprise $NEW_CN menolak akses: periksa langganan, atau pakai --repo no-subscription"; fi
  if [ "$hint" = 0 ]; then
    block "Repo $NEW_CN tidak bisa dijangkau atau error (kode $APT_RC): periksa jaringan, DNS, proxy, atau mirror"
    [ -z "$errs" ] && tail -n 5 "$log" | indent
  fi
}

decide_stage() {
  STAGE=""; TARGET=""; REBOOT_REASON=""
  local last
  last=$(state_get LAST_STAGE)
  # Pemasangan paket sebelumnya gagal atau terputus: jangan lanjut tahap apa pun sampai dibereskan manual dengan
  # repo yang sekarang.
  if [[ "$last" == GAGAL-* ]]; then
    if [ -z "$(dpkg_audit_problems)" ] && [ "$APT_OK" = 1 ] && simulate "$TMPD/pending.txt" && [ "$SIM_INST" -eq 0 ]; then
      state_set LAST_STAGE "dipulihkan-${last#GAGAL-}"
      ok "Tahap '${last#GAGAL-}' yang sempat gagal sudah dibereskan (dpkg --audit bersih, tidak ada paket tertunda)"
      # Pemeriksaan setelah pemasangan terlewat karena tahap itu tidak selesai normal: jalankan sekarang
      # (hanya membaca), lalu minta reboot seperti tahap yang selesai normal.
      BK=$(state_get LAST_BACKUP)
      POST_READONLY=1 post_checks
      state_set STAGE_DONE_TIME "$(date +%s)"; state_set REBOOT_NEEDED 1
    else
      STAGE=rusak
      block "Pemasangan paket tahap '${last#GAGAL-}' sebelumnya gagal atau terputus. JANGAN reboot dan JANGAN kembalikan repo lama. Bereskan dengan repo yang sekarang: dpkg --configure -a && apt -f install && apt dist-upgrade, sampai dpkg --audit kosong, lalu --cek lagi."
    fi
  fi
  # Tidak ada tahap "update 6.4 terbaru": repo buster sudah mati, jadi tidak ada yang bisa diperbarui.
  if [ -n "$STAGE" ]; then :
  elif reboot_pending; then STAGE=reboot
  elif [ "$PVE_MAJOR" = 7 ]; then STAGE=done
  else STAGE=major; TARGET=7; fi
  case "$STAGE" in
    major) STAGE_ID="ke-pve7"; STAGE_NAME="Upgrade Proxmox VE 6 -> 7 (Debian $OLD_CN -> $NEW_CN)" ;;
    reboot) STAGE_ID=reboot; STAGE_NAME="Reboot dulu: $REBOOT_REASON" ;;
    rusak) STAGE_ID=rusak; STAGE_NAME="Bereskan dulu pemasangan tahap '${last#GAGAL-}' yang gagal" ;;
    done) STAGE_ID=selesai; STAGE_NAME="Tidak ada di skrip ini: sudah Proxmox VE 7 ($PVE_VER). Lanjutkan dengan pve-7-ke-9/upgrade-proxmox.sh" ;;
  esac
  title "Tahap berikutnya"
  say "  $STAGE_NAME"
}

stage_rules() {
  local nv n v mj st plug b mac br mods mp fk bootfs devs d
  if [ "$STAGE" = major ]; then
    if [ "$ROOT_FREE_GB" -lt 5 ]; then block "Ruang kosong / hanya ${ROOT_FREE_GB} GB (butuh >= 5 GB; wiki minimal 4 GiB)"
    elif [ "$ROOT_FREE_GB" -lt 10 ]; then caution "Ruang kosong / ${ROOT_FREE_GB} GB (lebih lega >= 10 GB)"
    else ok "Ruang kosong / ${ROOT_FREE_GB} GB"; fi
    # /var (unduhan paket) dan /usr (isi paket) yang terpisah dari / ikut diperiksa.
    for mp in /var /usr; do
      mountpoint -q "$mp" 2>/dev/null || continue
      fk=$(df -Pk "$mp" | awk 'NR == 2 { print $4 }')
      if [ "${fk:-0}" -lt 2097152 ]; then block "Ruang kosong $mp (partisi terpisah) hanya $(( ${fk:-0} / 1024 )) MiB: butuh >= 2 GB"; fi
    done
  fi
  if [ -n "${HOLDS// /}" ]; then
    if [ "$STAGE" = major ]; then block "Paket ditahan (apt-mark showhold): $HOLDS. Lepas dulu: apt-mark unhold <paket>"; else caution "Paket ditahan: $HOLDS"; fi
  fi
  local pinf
  pinf=$(grep -lEi '^[[:space:]]*Pin:' "$APT_ETC/preferences" "$APT_ETC"/preferences.d/* 2>/dev/null | tr '\n' ' ')
  [ -n "${pinf// /}" ] && issue "Ada pinning APT ($pinf) yang bisa menahan paket di rilis lama. Untuk upgrade major, pindahkan dulu file itu (mis. ke /root) lalu cek lagi"
  [ "$STAGE" = major ] || return 0

  if dpkg --compare-versions "$PVE_VER" lt "$MIN_PVE6"; then
    block "pve-manager $PVE_VER: wiki mensyaratkan Proxmox VE 6.4 terbaru, dan repo buster sudah tidak ada sehingga node ini tidak bisa dinaikkan ke 6.4 lagi. Jalan yang aman: instal ulang dengan ISO Proxmox VE terbaru lalu restore VM/CT dari backup"
  else
    note "Wiki mensyaratkan 6.4 terbaru; repo buster sudah tidak ada, jadi pve-manager $PVE_VER dipakai apa adanya (pve6to7 wajib bersih)"
  fi
  installed proxmox-ve || block "Paket meta proxmox-ve tidak terpasang: pasang dulu (apt install proxmox-ve)"
  installed linux-image-amd64 && block "Kernel Debian linux-image-amd64 terpasang; wiki: apt remove linux-image-amd64 sebelum upgrade (kalau tidak, upgrade ingin menghapus proxmox-ve)"
  installed proxmox-backup-server && block "Proxmox Backup Server terpasang di node ini: ikuti juga panduan upgrade PBS 1.1 ke 2.x, skrip ini tidak menanganinya"
  # Keluaran perintah ditampung dulu: "perintah | grep -q" dengan pipefail bisa salah karena SIGPIPE.
  mods=$(lsmod 2>/dev/null)
  grep -q '^nvidia' <<<"$mods" && caution "Driver NVIDIA aktif: pastikan driver/vGPU tersedia untuk kernel Proxmox VE 7 sebelum upgrade"

  # Wiki: tanpa password root, sudo ikut terhapus saat upgrade sehingga tidak ada jalan masuk sebagai root.
  st=$(passwd -S root 2>/dev/null | awk '{ print $2 }')
  case "$st" in
    P) ok "Akun root punya password" ;;
    "") caution "Status password root tidak terbaca (passwd -S root)" ;;
    *) block "Akun root tanpa password yang bisa dipakai (passwd -S: $st). Wiki: sudo ikut terhapus saat upgrade sehingga Anda bisa tidak bisa masuk sebagai root. Atur dulu: passwd root" ;;
  esac

  # Wiki: systemd di Debian 11 menghitung MAC bridge dengan cara baru; ifupdown2 versi PVE 7 mempertahankan MAC lama.
  br=$(list_bridges)
  if installed ifupdown2; then ok "ifupdown2 terpasang: versi dari repo Proxmox VE 7 mempertahankan MAC bridge"
  elif [ -n "$br" ]; then
    caution "Jaringan memakai ifupdown lama (bukan ifupdown2): MAC bridge akan berubah setelah upgrade. Bila penyedia/switch memfilter MAC, tambahkan baris berikut di stanza bridge pada $NET_IFACES sebelum reboot:"
    while read -r b mac; do note "$b: hwaddress $mac"; done <<<"$br"
  fi

  plug=$(ls "$STORAGE_CUSTOM"/*.pm 2>/dev/null | tr '\n' ' ')
  [ -n "${plug// /}" ] && caution "Plugin storage pihak ketiga: $plug. API storage berubah di Proxmox VE 7: pastikan pembuat plugin sudah menyediakan versi untuk PVE 7"

  # Wiki: root ZFS yang boot legacy BIOS lewat GRUB (instalasi sebelum ISO 6.4) harus pindah ke proxmox-boot-tool.
  # /boot terpisah yang bukan ZFS dibaca GRUB tanpa menyentuh pool, jadi tidak berisiko.
  bootfs=$(findmnt -no FSTYPE /boot 2>/dev/null)
  if [ "$(findmnt -no FSTYPE / 2>/dev/null)" = zfs ] && [ ! -d "$SYS_EFI" ] && [ ! -s "$PBT_UUIDS" ] && { [ -z "$bootfs" ] || [ "$bootfs" = zfs ]; }; then
    block "Root di ZFS, boot legacy BIOS lewat GRUB tanpa proxmox-boot-tool: GRUB bisa gagal membaca pool setelah upgrade. Pindah dulu: https://pve.proxmox.com/wiki/ZFS:_Switch_Legacy-Boot_to_Proxmox_Boot_Tool"
  fi

  # Boot BIOS lewat grub-pc: disk tujuan grub-install harus masih ada. Bila tidak, postinst grub-pc gagal di tengah
  # upgrade (mode tanpa pertanyaan) atau GRUB lama tertinggal di disk mirror.
  if [ ! -d "$SYS_EFI" ] && [ ! -s "$PBT_UUIDS" ] && installed grub-pc; then
    devs=$(debconf-show grub-pc 2>/dev/null | awk -F': ' '/grub-pc\/install_devices:/ { print $2 }' | tr ',' ' ')
    if [ -z "${devs// /}" ]; then block "grub-pc belum tahu disk tempat GRUB dipasang (debconf grub-pc/install_devices kosong): jalankan dpkg-reconfigure grub-pc dan pilih disk boot"
    else for d in $devs; do [ -e "$d" ] || block "Disk GRUB $d (debconf grub-pc/install_devices) tidak ada lagi: jalankan dpkg-reconfigure grub-pc dan pilih disk boot yang benar"; done; fi
  fi

  # Node lain: minimal 6.4. Selisih versi di dalam 6.4 tidak bisa lagi disamakan (repo buster mati) -> PERHATIAN.
  for nv in "${NODE_VERS[@]}"; do
    read -r n v <<<"$nv"
    [ "$n" = "$NODE" ] && continue
    mj=$(major_of "$v")
    if [ "$mj" -lt 6 ]; then block "Node $n masih Proxmox VE $v: terlalu lama untuk cluster yang naik ke 7"
    elif [ "$mj" -gt 7 ]; then block "Node $n sudah Proxmox VE $v: cluster campuran 6 dan $mj tidak didukung"
    elif [ "$mj" = 6 ] && dpkg --compare-versions "$v" lt "$MIN_PVE6"; then block "Node $n masih $v: semua node minimal 6.4 sebelum node mana pun naik ke 7"
    elif [ "$mj" = 6 ] && dpkg --compare-versions "$v" lt "$PVE_VER"; then caution "Node $n masih $v (node ini $PVE_VER). Repo buster sudah tidak ada sehingga versinya tidak bisa disamakan: pastikan pve6to7 di node itu juga bersih"
    fi
  done
}

check_cluster() {
  title "Cluster"
  CLUSTER=0
  if [ ! -f /etc/pve/corosync.conf ]; then ok "Node tunggal (bukan cluster)"; return; fi
  CLUSTER=1
  local nodes n st v ha q
  q=$(timeout 20 pvecm status 2>/dev/null)
  if grep -Eq '^Quorate:[[:space:]]+Yes' <<<"$q"; then ok "Cluster quorate"; else block "Cluster tidak quorate (pvecm status): perbaiki dulu"; fi
  nodes=$(timeout 20 pvesh get /nodes --output-format json 2>/dev/null </dev/null | perl -MJSON::PP -e 'my $d = eval { decode_json(join("", <STDIN>)) } || []; printf "%s %s\n", $_->{node}, ($_->{status} // "unknown") for @$d')
  [ -n "$nodes" ] || { issue "Daftar node cluster tidak terbaca (pvesh get /nodes): versi node lain tidak bisa dipastikan"; return; }
  while read -r n st; do
    [ "$st" = online ] || { block "Node $n tidak online ($st)"; continue; }
    v=$(timeout 20 pvesh get "/nodes/$n/version" --output-format json 2>/dev/null </dev/null | perl -MJSON::PP -e 'my $d = eval { decode_json(join("", <STDIN>)) } || {}; print $d->{version} // ""')
    if [ -n "$v" ]; then note "node $n: pve-manager $v"; NODE_VERS+=("$n $v"); else issue "Versi node $n tidak terbaca"; fi
  done <<<"$nodes"
  if has ha-manager; then
    ha=$(timeout 20 ha-manager status 2>/dev/null | awk -v n="$NODE" '$1 == "service" && index($3, "(" n ",") == 1 { print $2 }' | tr '\n' ' ')
    [ -n "${ha// /}" ] && caution "Resource HA di node ini: $ha. Pindahkan dulu (mis. migrasi atau ha-manager set <sid> --state stopped)"
  fi
}

check_guests() {
  title "VM dan container di node ini"
  local running cnt last
  running=$( { qm list 2>/dev/null | awk 'NR > 1 && $3 == "running" { print "VM " $1 " (" $2 ")" }'; pct list 2>/dev/null | awk 'NR > 1 && $2 == "running" { print "CT " $1 " (" $NF ")" }'; } )
  if [ -z "$running" ]; then ok "Tidak ada VM/CT yang berjalan"
  else
    cnt=$(printf '%s\n' "$running" | wc -l)
    if [ "$STAGE" = major ] && [ "$ALLOW_RUNNING" != 1 ]; then
      block "$cnt VM/CT masih berjalan. Shutdown atau migrasikan dulu (di cluster: migrasi ke node lain), atau pakai --izinkan-guest-jalan"
    elif [ "$STAGE" = major ]; then caution "$cnt VM/CT masih berjalan (--izinkan-guest-jalan); reboot nanti akan mematikannya"
    else caution "$cnt VM/CT berjalan: reboot nanti akan mematikannya"; fi
    printf '%s\n' "$running" | head -n 30 | indent
  fi
  last=$(timeout 20 pvesh get "/nodes/$NODE/tasks" --typefilter vzdump --limit 1 --output-format json 2>/dev/null | perl -MJSON::PP -e 'my $d = eval { decode_json(join("", <STDIN>)) } || []; my $t = $d->[0] or exit; printf "%s (status: %s)", scalar(localtime($t->{starttime})), $t->{status} // "berjalan"')
  if [ -n "$last" ]; then note "Tugas backup vzdump terakhir di node ini: $last"
  else caution "Tidak terlihat tugas backup vzdump di node ini: pastikan semua VM/CT sudah dibackup (vzdump/PBS) dan diuji restore"; fi
}

check_ceph() {
  CEPH_HC=0
  [ -f /etc/pve/ceph.conf ] || return 0
  CEPH_HC=1
  title "Ceph (hyper-converged)"
  has ceph || { block "/etc/pve/ceph.conf ada tetapi perintah ceph tidak ada"; return; }
  local h vers
  h=$(timeout 30 ceph health 2>/dev/null | awk '{ print $1 }')
  case "$h" in
    HEALTH_OK) ok "Ceph HEALTH_OK" ;;
    HEALTH_WARN) caution "Ceph HEALTH_WARN (boleh hanya bila karena flag noout yang disengaja):"; timeout 30 ceph health detail 2>/dev/null | head -n 15 | indent ;;
    *) block "Ceph tidak sehat atau tidak menjawab (${h:-tanpa jawaban}): perbaiki dulu" ;;
  esac
  vers=$(timeout 30 ceph versions 2>/dev/null | grep -o 'ceph version [0-9]*\.[0-9]*' | awk '{ print $3 }' | sort -u | tr '\n' ' ')
  vers=${vers% }
  note "Versi daemon Ceph: ${vers:-tidak terbaca}"
  [ "$STAGE" = major ] || return 0
  if [ "$vers" = "$CEPH_NEED_NUM" ]; then ok "Semua daemon Ceph sudah $CEPH_NEED_REL ($CEPH_NEED_NUM)"
  else
    block "Semua daemon Ceph harus Octopus ($CEPH_NEED_NUM) sebelum naik ke Proxmox VE 7 (wiki: https://pve.proxmox.com/wiki/Ceph_Nautilus_to_Octopus). Repo Ceph Octopus untuk buster sudah tidak ada di download.proxmox.com, jadi Nautilus tidak bisa lagi dinaikkan di node Proxmox VE 6: upgrade di tempat untuk cluster ini tidak aman"
  fi
}

check_zfs() {
  has zpool || return 0
  [ -n "$(zpool list -H -o name 2>/dev/null)" ] || return 0
  title "ZFS"
  local x
  x=$(zpool status -x 2>/dev/null)
  if [ "$x" = "all pools are healthy" ]; then ok "Semua pool ZFS sehat"; else caution "Ada pool ZFS bermasalah:"; printf '%s\n' "$x" | head -n 15 | indent; fi
}

run_checker() { # $1 1=setelah upgrade (hanya informasi)
  local name=pve6to7 after="${1:-0}" f
  f="$WORKDIR/$name-$STAMP$([ "$after" = 1 ] && echo -setelah).txt"
  title "Pemeriksa resmi: $name --full"
  if ! has "$name"; then
    if [ "$after" = 1 ]; then note "$name tidak tersedia"
    else block "pve6to7 tidak ditemukan. Pemeriksa ini hanya ada di paket 6.4 yang sudah diperbarui, dan repo buster sudah tidak ada sehingga tidak bisa diambil lagi. Skrip tidak menjalankan upgrade tanpa pemeriksa resmi; jalan yang aman: instal ulang dengan ISO Proxmox VE terbaru lalu restore VM/CT dari backup"; fi
    return
  fi
  note "Menjalankan $name --full (bisa 1-2 menit)... hasil lengkap: $f"
  timeout 900 "$name" --full 2>&1 | sed 's/\x1b\[[0-9;]*m//g' >"$f"
  CHK_FAIL=$(awk '/^FAILURES:/ { v = $2 } END { print v }' "$f")
  CHK_WARN=$(awk '/^WARNINGS:/ { v = $2 } END { print v }' "$f")
  grep -E '^(FAIL|WARN):' "$f" | indent
  if [ -z "$CHK_FAIL" ]; then
    if [ "$after" = 1 ]; then caution "Ringkasan $name tidak terbaca: baca $f"; else block "Ringkasan $name tidak terbaca: baca $f"; fi
    return
  fi
  if [ "$CHK_FAIL" = 0 ]; then ok "$name: 0 FAILURE, ${CHK_WARN:-0} WARNING"
  elif [ "$after" = 1 ]; then caution "$name setelah upgrade: $CHK_FAIL FAILURE, tangani sebelum reboot"
  else block "$name melaporkan $CHK_FAIL FAILURE: perbaiki sesuai pesan di atas lalu cek lagi"; fi
  if [ "${CHK_WARN:-0}" != 0 ]; then caution "$name: $CHK_WARN WARNING, baca satu per satu (daftar di atas; misalnya container lama yang belum mendukung cgroup v2)"; fi
}

summary() {
  local x
  title "Ringkasan"
  say "  Node $NODE: Proxmox VE $PVE_VER (Debian $OS_CODENAME)"
  say "  Tahap berikutnya: $STAGE_NAME"
  if [ ${#BLOCKS[@]} -gt 0 ]; then
    say "  ${R}${#BLOCKS[@]} BLOKIR${N} (wajib selesai dulu):"
    for x in "${BLOCKS[@]}"; do say "    - $x"; done
  fi
  if [ ${#WARNS[@]} -gt 0 ]; then
    say "  ${Y}${#WARNS[@]} PERHATIAN${N}:"
    for x in "${WARNS[@]}"; do say "    - $x"; done
  fi
}

after_notes() { # catatan setelah node ini sampai di Proxmox VE 7
  local s
  title "Pekerjaan setelah upgrade ke 7"
  note "- Bersihkan cache browser untuk web UI (Ctrl+Shift+R)."
  note "- Lanjut ke Proxmox VE 8 dan 9: pve-7-ke-9/upgrade-proxmox.sh (folder backup dan catatan yang sama)."
  [ "${CEPH_HC:-0}" = 1 ] && note "- Ceph: Octopus -> Pacific (wiki Ceph Octopus to Pacific), lalu Pacific -> Quincy sebelum tahap 7 ke 8."
  [ "$(state_get NOOUT_SET)" = 1 ] && note "- Ceph: setelah SEMUA node selesai dan HEALTH_OK: ceph osd unset noout"
  s=$(state_get ROOT_SNAPSHOT)
  if [ -n "$s" ]; then
    case "$s" in lvm:*) note "- Bila sudah yakin berhasil, hapus snapshot LVM root: lvremove ${s#lvm:}" ;; *) note "- Bila sudah yakin berhasil, hapus snapshot: zfs list -t snapshot | grep pve-upgrade; zfs destroy <nama>" ;; esac
  fi
  note "- Role kustom dengan hak Pool.Allocate: setelah SEMUA node di 7, tambahkan Pool.Audit: pveum role modify <role> --append --privs Pool.Audit"
  note "- Jangan 'zpool upgrade rpool' bila boot memakai GRUB tanpa proxmox-boot-tool."
  [ "${CLUSTER:-0}" = 1 ] && note "- Cluster: lanjutkan node berikutnya dengan skrip ini sampai semua node di 7."
}

# ---------------------------------------------------------------------------------------------------------------
# Setelah paket terpasang
# ---------------------------------------------------------------------------------------------------------------
check_boot() {
  local nk st
  nk=$(newest_kernel)
  [ -n "$nk" ] && ok "Kernel terbaru terpasang: $nk"
  if [ -s "$PBT_UUIDS" ]; then
    st=$(proxmox-boot-tool status 2>&1)
    printf '%s\n' "$st" | indent
    if [ -n "$nk" ] && ! grep -q "${nk%-pve}" <<<"$st"; then caution "Kernel $nk belum tercatat di ESP: jalankan proxmox-boot-tool refresh sebelum reboot"; fi
  elif [ -f /boot/grub/grub.cfg ] && [ -n "$nk" ]; then
    if grep -q "vmlinuz-$nk" /boot/grub/grub.cfg; then ok "Kernel $nk ada di menu GRUB"; else caution "Kernel $nk belum ada di /boot/grub/grub.cfg: jalankan update-grub sebelum reboot"; fi
  fi
  if [ -d "$SYS_EFI" ] && [ ! -s "$PBT_UUIDS" ] && ! installed grub-efi-amd64; then
    caution "Boot UEFI dengan GRUB tanpa paket grub-efi-amd64: GRUB di partisi EFI tidak ikut diperbarui. Wiki Proxmox (7 ke 8) menyarankan: apt install grub-efi-amd64 (boleh sekarang atau saat tahap 7 ke 8)"
  fi
}

post_checks() {
  local left nv aud v
  title "Pemeriksaan setelah pemasangan"
  aud=$(dpkg_audit_problems)
  if [ -z "$aud" ]; then ok "Tidak ada paket setengah terpasang"; else caution "dpkg --audit melaporkan masalah:"; printf '%s\n' "$aud" | head -n 10 | indent; fi
  left=$(apt-get -s dist-upgrade 2>/dev/null | grep -c '^Inst ')
  [ "$left" -gt 0 ] && caution "Masih ada $left paket belum ter-upgrade (apt-get -s dist-upgrade)"
  nv=$(pkg_ver pve-manager)
  ok "pve-manager sekarang $nv"
  for s in pve-cluster pvedaemon pveproxy; do systemctl is-active --quiet "$s" || caution "Layanan $s tidak aktif"; done
  if has sshd; then
    if sshd -t 2>"$TMPD/sshd.err"; then ok "Konfigurasi SSH valid (sshd -t)"
    else caution "sshd -t GAGAL: SSH bisa tidak jalan setelah reboot. Perbaiki /etc/ssh/sshd_config (bandingkan .dpkg-dist) SEBELUM reboot"; indent <"$TMPD/sshd.err"; fi
  fi
  if has ifquery && ! ifquery -a >/dev/null 2>"$TMPD/ifq.err"; then caution "ifquery -a melaporkan masalah di konfigurasi jaringan:"; head -n 10 "$TMPD/ifq.err" | indent; fi
  if installed ifupdown2; then
    v=$(pkg_ver ifupdown2)
    if dpkg --compare-versions "$v" ge 3.1.0-1+pmx1; then ok "ifupdown2 $v: MAC bridge dipertahankan"
    else caution "ifupdown2 $v di bawah 3.1.0-1+pmx1: MAC bridge bisa berubah setelah reboot (tambahkan hwaddress, lihat wiki)"; fi
  fi
  check_boot
  run_checker 1
  local news
  news=$(find /etc -xdev \( -name '*.dpkg-dist' -o -name '*.dpkg-new' -o -name '*.ucf-dist' \) -newer "$BK/etc.tar.gz" 2>/dev/null)
  if [ -n "$news" ]; then
    note "Versi baru file konfigurasi yang TIDAK dipasang (file lama Anda dipertahankan); bandingkan dengan diff bila perlu:"
    printf '%s\n' "$news" | indent
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# Tahap
# ---------------------------------------------------------------------------------------------------------------
gate_session() {
  case "$(session_kind)" in
    multiplexer) ok "Berjalan di dalam tmux/screen" ;;
    console) ok "Berjalan dari konsol lokal/IPMI" ;;
    webui) die "Jangan jalankan dari Shell web UI Proxmox: sesi itu putus saat layanan web di-restart di tengah upgrade.
       Masuk lewat SSH atau konsol, lalu: tmux new -s upgrade   dan jalankan ulang di dalamnya." ;;
    ssh) die "Lewat SSH wajib di dalam tmux/screen agar upgrade tidak ikut putus bila koneksi putus.
       Repo buster sudah mati, jadi bila tmux belum ada, pasang dari arsip Debian 10:
         echo 'deb http://archive.debian.org/debian buster main' > /etc/apt/sources.list.d/arsip-tmux.list
         apt-get update; apt-get install tmux; rm /etc/apt/sources.list.d/arsip-tmux.list
       (error apt-get update dari repo buster lain wajar). Lalu: tmux new -s upgrade, dan jalankan ulang skrip ini.
       Bila koneksi putus: tmux attach -t upgrade. Atau jalankan dari konsol lokal/IPMI." ;;
  esac
}

finish_stage() { # $1 = 1 bila perlu reboot
  state_set LAST_STAGE "$STAGE_ID"
  state_set STAGE_DONE_TIME "$(date +%s)"
  state_set REBOOT_NEEDED "$1"
}

stage_major() {
  local ceph=""
  title "Tahap: $STAGE_NAME"
  say "  Urutan: backup -> repo $NEW_CN -> apt update dan cek kandidat -> simulasi -> unduh -> pasang -> pemeriksaan."
  say "  TIDAK ada reboot otomatis. Sampai pemasangan dimulai, semua langkah bisa dibatalkan dan repo dikembalikan."
  ask_phrase "Pastikan SEMUA VM/CT penting sudah dibackup (vzdump/PBS) ke luar node ini dan restore-nya pernah diuji." "SUDAH BACKUP" || exit 1
  if ! ask_yn "Ada akses konsol cadangan (IPMI/iKVM/monitor fisik) bila jaringan tidak naik setelah reboot?"; then
    ask_phrase "Tanpa konsol cadangan, NIC berganti nama, MAC bridge berubah, atau gagal boot bisa membuat server tak terjangkau sampai ada orang di lokasi." "TANPA KONSOL" || exit 1
  fi
  if [ ${#WARNS[@]} -gt 0 ]; then ask_yn "Ada ${#WARNS[@]} PERHATIAN di ringkasan. Sudah dibaca semua dan tetap lanjut?" || exit 1; fi
  make_backup "$STAGE_ID"
  if save_lists "$BK"; then note "Indeks paket buster disimpan (repo buster sudah mati, jadi tidak bisa diunduh ulang bila batal)"
  else caution "Indeks paket buster tidak tersimpan (ruang kurang?). Bila batal, indeks itu tidak bisa dipulihkan; sistem yang berjalan tidak terpengaruh"; fi
  snapshot_root 1
  maybe_noout
  title "Ganti repo APT: $OLD_CN -> $NEW_CN (mode $REPO_MODE)"
  ensure_key || abort_restore "Kunci repo Proxmox untuk $NEW_CN tidak tersedia atau tidak terverifikasi"
  REPO_DIRTY=1
  rewrite_repos || abort_restore "Gagal mengubah file repo"
  if [ "$CEPH_HC" = 1 ] || [ -n "$CEPH_REPO_REL" ]; then ceph="$CEPH_NEED_REL"; fi
  write_proxmox_repos "$REPO_MODE" "$ceph" || abort_restore "Gagal menulis repo Proxmox $NEW_CN"
  scan_repos "$NEW_CN"
  print_repos
  if [ -n "$(awk -F'\t' '$4 != "debian" && $4 != "pve" && $4 != "ceph"' "$REPO_TABLE")" ]; then abort_restore "Repo baru tidak sesuai harapan (lihat daftar di atas)"; fi
  note "apt update dengan repo $NEW_CN..."
  if ! apt_update "$BK/apt-update-$NEW_CN.log"; then
    show_apt_errors "$BK/apt-update-$NEW_CN.log"
    if [ "$DEBIAN_ARCHIVE" = 0 ] && grep -Eq "$ARCHIVED_RE" <<<"$(apt_errors "$BK/apt-update-$NEW_CN.log")"; then
      abort_restore "Mirror Debian menolak $NEW_CN (sudah diarsipkan): jalankan lagi dengan --debian-arsip"
    fi
    abort_restore "apt update dengan repo $NEW_CN error"
  fi
  local p c
  for p in proxmox-ve pve-manager; do
    c=$(cand_ver "$p")
    [ "$(major_of "$c")" = 7 ] || abort_restore "Kandidat $p = '$c', bukan versi 7: repo $NEW_CN tidak benar"
  done
  ok "apt update bersih; kandidat proxmox-ve $(cand_ver proxmox-ve), pve-manager $(cand_ver pve-manager)"
  simulate "$BK/simulasi.txt" || { tail -n 15 "$BK/simulasi.txt" | indent; abort_restore "Simulasi dist-upgrade gagal"; }
  local crit
  crit=$(critical_removed)
  [ -z "$crit" ] || abort_restore "Simulasi akan MENGHAPUS paket inti: $crit"
  grep -q '^Inst pve-manager .*(7\.' "$BK/simulasi.txt" || abort_restore "Simulasi tidak menaikkan pve-manager ke 7"
  say "Simulasi: $SIM_INST paket dipasang/di-upgrade, $SIM_REMV dihapus. Daftar lengkap: $BK/simulasi.txt"
  [ "$SIM_REMV" -gt 0 ] && note "Dihapus: $SIM_REMOVED"
  ask_phrase "Siap memasang $SIM_INST paket Proxmox VE 7. Setelah ini dimulai tidak ada rollback otomatis (hanya backup/snapshot)." "UPGRADE KE 7" || abort_restore "dibatalkan"
  run_upgrade
  [ "$(major_of "$(pkg_ver pve-manager)")" = 7 ] || caution "pve-manager belum versi 7: periksa log di atas"
  post_checks
  finish_stage 1
  title "Selesai terpasang: Proxmox VE 7"
  say "  1. Selesaikan dulu [PERHATIAN] di atas, terutama SSH, bootloader, MAC bridge, dan FAILURE dari pve6to7."
  say "  2. Reboot sambil memantau lewat konsol/IPMI (nama NIC atau MAC bridge bisa berubah): reboot"
  say "  3. Setelah hidup: Ctrl+Shift+R di browser, lalu: bash $0 --cek"
  say "  4. Lanjut ke 8 dan 9 dengan pve-7-ke-9/upgrade-proxmox.sh"
  say "  Backup tahap ini: $BK"
}

cmd_restore() {
  local d="${RESTORE_FROM%/}" was now osc
  [ -d "$d/apt" ] || die "$d/apt tidak ada: bukan folder backup skrip ini"
  if [[ "$(state_get LAST_STAGE)" == GAGAL-* ]]; then
    die "Pemasangan paket tahap sebelumnya sudah dimulai lalu gagal: repo lama akan mencampur rilis Debian, ditolak.
       Bereskan dengan repo yang sekarang: dpkg --configure -a && apt -f install && apt dist-upgrade"
  fi
  [ -z "$(dpkg_audit_problems)" ] || die "dpkg --audit melaporkan paket setengah terpasang: mengembalikan repo lama sekarang bisa mencampur rilis Debian, ditolak.
       Bereskan dulu: dpkg --configure -a && apt -f install"
  was=$(cat "$d/pve-manager-version" 2>/dev/null)
  now=$(pkg_ver pve-manager)
  osc=$(. "$OS_RELEASE" 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}")
  [ -n "$was" ] || die "$d/pve-manager-version tidak ada: rilis backup tidak bisa dipastikan, ditolak"
  if [ "$(major_of "$was")" != "$(major_of "$now")" ] || [ "$osc" != "$(codename_for "$(major_of "$was")")" ]; then
    die "Backup ini dari pve-manager $was (Debian $(codename_for "$(major_of "$was")")), sekarang pve-manager $now di Debian $osc.
       Mengembalikan repo lama akan mencampur rilis Debian: ditolak."
  fi
  say "Akan mengembalikan $APT_ETC/sources.list dan sources.list.d dari $d/apt."
  say "Ini hanya mengembalikan DAFTAR REPO (dan indeks paket buster bila tersimpan), bukan paket."
  ask_yn "Lanjut?" || exit 0
  restore_repos "$d" || die "Pemulihan gagal"
  if [ "$osc" = "$OLD_CN" ]; then
    if restore_lists "$d"; then ok "Repo dan indeks paket buster dipulihkan"; else ok "Repo dipulihkan (indeks paket buster tidak tersimpan di backup ini)"; fi
  elif apt_update "$TMPD/apt.log"; then ok "Repo dipulihkan, apt update bersih"
  else say "Repo dipulihkan, tetapi apt update error:"; show_apt_errors "$TMPD/apt.log"; fi
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --cek) MODE=cek; shift ;;
      --jalankan) MODE=jalankan; shift ;;
      --pulihkan-repo) [ $# -ge 2 ] || die "--pulihkan-repo butuh folder backup"; RESTORE_FROM="$2"; shift 2 ;;
      --repo) [ $# -ge 2 ] || die "--repo butuh nilai"
              case "$2" in enterprise | no-subscription) REPO_OPT="$2" ;; *) die "--repo harus enterprise atau no-subscription" ;; esac
              shift 2 ;;
      --izinkan-guest-jalan) ALLOW_RUNNING=1; shift ;;
      --debian-arsip) DEBIAN_ARCHIVE=1; shift ;;
      --apt-interaktif) APT_INTERACTIVE=1; shift ;;
      --folder) [ $# -ge 2 ] || die "--folder butuh nilai"; WORKDIR="$2"; shift 2 ;;
      -h | --help) usage; exit 0 ;;
      *) printf 'Opsi tidak dikenal: %s\n\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
  done
  case "$WORKDIR" in /*) ;; *) die "--folder harus path absolut" ;; esac
  [ "$(id -u)" = 0 ] || die "Jalankan sebagai root"
  has pveversion || die "Ini bukan host Proxmox VE (pveversion tidak ada)"
  [ "$(dpkg --print-architecture)" = amd64 ] || die "Hanya untuk amd64"
  # Folder yang sudah ada tidak diubah izinnya (mis. --folder /tmp); backup sendiri selalu dibuat 700.
  if [ ! -d "$WORKDIR" ]; then mkdir -p -m 700 "$WORKDIR" || die "Tidak bisa membuat $WORKDIR"; fi
  [ "$(findmnt -no FSTYPE -T "$WORKDIR" 2>/dev/null)" = tmpfs ] && die "$WORKDIR ada di tmpfs (hilang saat reboot): pilih folder di disk"
  STATE_FILE="$WORKDIR/state"
  exec 9>"$WORKDIR/.lock"
  flock -n 9 || die "Skrip ini sedang berjalan di sesi lain"
  TMPD=$(mktemp -d) || die "mktemp gagal"
  REPO_TABLE="$TMPD/repos.tsv"
  trap 'rm -rf "$TMPD"' EXIT
  trap on_signal INT TERM HUP

  if [ -n "$RESTORE_FROM" ]; then cmd_restore; exit; fi

  say "${B}upgrade-proxmox.sh (6 ke 7) $VERSION${N} - mode: $MODE"
  detect_version
  check_basics
  check_repos
  check_apt
  decide_stage
  check_cluster
  check_ceph
  check_guests
  check_zfs
  check_network
  title "Syarat tahap ini"
  repo_rules
  stage_rules
  [ "$STAGE" = major ] && preflight_new_repos
  [ "$STAGE" = major ] && run_checker
  if [ "$MODE" = cek ]; then
    case "$(session_kind)" in
      webui | ssh)
        if has tmux || has screen; then caution "Untuk --jalankan: pakai tmux/screen (bukan Shell web UI, bukan SSH langsung)"
        else caution "Untuk --jalankan lewat SSH perlu tmux/screen, dan belum terpasang. Repo buster sudah mati: pasang tmux dari archive.debian.org (caranya di README atau di pesan --jalankan), atau jalankan dari konsol lokal/IPMI"; fi ;;
    esac
  fi
  summary

  if [ "$STAGE" = done ]; then after_notes; exit 0; fi
  if [ "$MODE" = cek ]; then
    if [ ${#BLOCKS[@]} -gt 0 ]; then say; say "Selesaikan BLOKIR di atas, lalu jalankan --cek lagi."
    elif [ "$STAGE" = reboot ]; then say; say "Reboot dulu, lalu jalankan --cek lagi."
    else say; say "Siap. Di dalam tmux/screen jalankan: bash $0 --jalankan"; fi
    exit 0
  fi
  [ ${#BLOCKS[@]} -eq 0 ] || die "Masih ada ${#BLOCKS[@]} BLOKIR (lihat ringkasan). Tidak ada yang diubah."
  [ "$STAGE" = reboot ] && die "Reboot dulu ($REBOOT_REASON), lalu jalankan --cek lagi."
  { : </dev/tty; } 2>/dev/null || die "--jalankan butuh terminal interaktif"
  gate_session
  [ "$STAGE" = major ] && stage_major
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
