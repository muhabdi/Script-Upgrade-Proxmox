#!/usr/bin/env bash
# Uji alur penuh "main --cek" dengan perintah Proxmox/Debian tiruan (fungsi bash), beberapa skenario.
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/upgrade-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
ROOT=$(mktemp -d)
PASS=0; FAIL=0
check() { if grep -Eq "$2" "$OUT"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }
check_not() { if grep -Eq "$2" "$OUT"; then FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; else PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; fi; }

# ---- perintah tiruan ----
declare -A PKG
timeout() { shift; "$@"; }
id() { echo 0; }
flock() { return 0; }
uname() { case "$1" in -n) echo pve1.lan ;; -r) echo 5.15.0-1-pve ;; *) command uname "$@" ;; esac; }
pveversion() { echo "pve-manager/${PKG[pve-manager]}"; }
dpkg-query() { local p="${!#}"; [ -n "${PKG[$p]:-}" ] && printf 'ii  %s\n' "${PKG[$p]}"; }
dpkg() {
  case "$1" in
    --print-architecture) echo amd64 ;;
    --audit) printf '%s' "${STUB_AUDIT:-}" ;;
    --compare-versions)
      local a="$2" op="$3" b="$4" lo
      lo=$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)
      case "$op" in
        lt) [ "$a" != "$b" ] && [ "$lo" = "$a" ] ;;
        ge) [ "$a" = "$b" ] || [ "$lo" = "$b" ] ;;
      esac ;;
  esac
}
apt-mark() { : ; }
apt-get() {
  case " $* " in
    *" update "*) cat "$STUB_UPDATE"; return "${STUB_UPDATE_RC:-0}" ;;
    *" -s "*) cat "$STUB_SIM"; return 0 ;;
  esac
}
apt-cache() { echo "  Candidate: ${CAND[${!#}]:-none}"; }
pvesubscription() { echo "status: ${STUB_SUB:-notfound}"; }
pgrep() { return 1; }
systemctl() { [ "$1" = is-system-running ] && echo running; return 0; }
timedatectl() { echo yes; }
mountpoint() { return 1; }
findmnt() { echo ext4; }
qm() { echo "      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID"; printf '%s\n' "${STUB_QM[@]}"; }
pct() { echo "VMID       Status     Lock         Name"; }
pvecm() { echo "Quorate:          Yes"; }
pvesh() {
  case "$2" in
    /nodes) printf '%s' "$STUB_NODES" ;;
    /nodes/*/version) local n=${2#/nodes/}; n=${n%/version}; printf '{"version":"%s"}' "${NODEVER[$n]}" ;;
    /nodes/*/tasks) echo '[{"starttime":1764100000,"status":"OK"}]' ;;
  esac
}
ha-manager() { : ; }
pve7to8() { printf 'FAIL: contoh gagal\n' | head -n "${STUB_CHK_FAIL:-0}"; printf 'WARN: 1 running guest(s) detected\n= SUMMARY =\nTOTAL: 40\nPASSED: 38\nSKIPPED: 1\nWARNINGS: 1\nFAILURES: %s\n' "${STUB_CHK_FAIL:-0}"; }
pve8to9() { printf '= SUMMARY =\nTOTAL: 40\nWARNINGS: 0\nFAILURES: 0\n'; }
detect_version() { NODE=pve1; PVE_VER=${PKG[pve-manager]}; PVE_MAJOR=$(major_of "$PVE_VER"); OS_CODENAME=$(codename_for "$PVE_MAJOR"); }

scenario() { # $1 nama
  local d="$ROOT/$1"
  mkdir -p "$d/etc/apt/sources.list.d" "$d/work"
  APT_ETC="$d/etc/apt"; STUB_UPDATE="$d/update.log"; STUB_SIM="$d/sim.txt"; OUT="$d/out.txt"
  PROC_STAT="$d/stat"; echo 'btime 1000' >"$PROC_STAT"; STUB_AUDIT=""
  : >"$STUB_UPDATE"; : >"$STUB_SIM"
  BLOCKS=(); WARNS=(); NODE_VERS=(); STUB_QM=(); STUB_NODES='[{"node":"pve1","status":"online"}]'; STUB_UPDATE_RC=0; STUB_CHK_FAIL=0
  declare -gA CAND=() NODEVER=()
  printf '\n=== %s ===\n' "$1"
}
run_cek() { ( main --cek --folder "$ROOT/$CUR/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"; }

# S1: PVE 7.4-3 baru dipasang, repo enterprise tanpa langganan
CUR=S1; scenario S1
PKG=([pve-manager]=7.4-3 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://security.debian.org bullseye-security main contrib' >"$APT_ETC/sources.list"
echo 'deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
printf '%s\n' 'Err:4 https://enterprise.proxmox.com/debian/pve bullseye InRelease' '  401  Unauthorized' 'E: Failed to fetch https://enterprise.proxmox.com/debian/pve/dists/bullseye/InRelease  401  Unauthorized' >"$STUB_UPDATE"
STUB_UPDATE_RC=100
run_cek
check "S1: tahap = update 7.4 terbaru" 'Tahap berikutnya: Update ke Proxmox VE 7.4 terbaru'
check "S1: tawarkan ganti ke no-subscription" 'akan menawarkan ganti ke repo no-subscription'
check_not "S1: tanpa BLOKIR" '\[BLOKIR\]'
check "S1: menyarankan --jalankan" 'jalankan: bash .* --jalankan'
check "S1: exit 0" '^exit=0$'

# S2: 7.4-17 terbaru, tanpa update tertunda, ada VM berjalan, checker 1 WARN
CUR=S2; scenario S2
PKG=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' >"$STUB_UPDATE"
STUB_QM=("       100 web                  running    4096              32.00 1234" "       101 db                   stopped    4096              32.00 0")
run_cek
check "S2: tahap = upgrade 7 -> 8" 'Tahap berikutnya: Upgrade Proxmox VE 7 -> 8 \(Debian bullseye -> bookworm\)'
check "S2: VM berjalan diblokir" 'BLOKIR.*1 VM/CT masih berjalan'
check "S2: daftar VM berjalan ditampilkan" 'VM 100 \(web\)'
check "S2: pve7to8 dijalankan, WARN jadi PERHATIAN" 'pve7to8: 1 WARNING'
check "S2: ringkasan 1 BLOKIR" '1 BLOKIR'
check_not "S2: VM yang stopped tidak dihitung" 'VM 101'

# S3: seperti S2 tanpa VM berjalan, tetapi pve7to8 FAILURE dan ada pihak ketiga
CUR=S3; scenario S3
PKG=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'deb https://repo.zabbix.com/zabbix/6.0/debian bullseye main' >"$APT_ETC/sources.list.d/zabbix.list"
echo 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' >"$STUB_UPDATE"
STUB_CHK_FAIL=1
run_cek
check "S3: FAILURE pve7to8 = BLOKIR" 'BLOKIR.*pve7to8 melaporkan 1 FAILURE'
check "S3: repo zabbix = BLOKIR" 'repo.zabbix.com'
check "S3: tanpa saran --jalankan" 'Selesaikan BLOKIR di atas'

# S4: 7.4-17 tapi masih ada update tertunda (dist-upgrade belum dijalankan)
CUR=S4; scenario S4
PKG=([pve-manager]=7.4-10 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' >"$STUB_UPDATE"
printf '%s\n' 'Inst pve-manager [7.4-10] (7.4-20 Proxmox:7.4/stable [amd64])' 'Inst libc6 [2.31-13] (2.31-13+deb11u11 Debian:11.11/oldoldstable [amd64])' >"$STUB_SIM"
run_cek
check "S4: tahap = update 7.4 terbaru" 'Tahap berikutnya: Update ke Proxmox VE 7.4 terbaru'
check "S4: jumlah paket tertunda" '2 paket menunggu update'
check_not "S4: pve7to8 tidak dijalankan" 'Pemeriksa resmi'

# S5: 8.4.14 di cluster; node lain masih 7.4
CUR=S5; scenario S5
PKG=([pve-manager]=8.4.14 [proxmox-ve]=8.4.0)
printf '%s\n' 'deb http://ftp.debian.org/debian bookworm main contrib' 'deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 http://ftp.debian.org/debian bookworm InRelease' >"$STUB_UPDATE"
STUB_NODES='[{"node":"pve1","status":"online"},{"node":"pve2","status":"online"},{"node":"pve3","status":"offline"}]'
NODEVER=([pve1]=8.4.14 [pve2]=7.4-20)
mkdir -p "$ROOT/S5/fakepve"
check_cluster_orig=$(declare -f check_cluster)
eval "${check_cluster_orig/\[ ! -f \/etc\/pve\/corosync.conf \]/false}"
run_cek
check "S5: tahap = upgrade 8 -> 9" 'Tahap berikutnya: Upgrade Proxmox VE 8 -> 9'
check "S5: node offline diblokir" 'BLOKIR.*Node pve3 tidak online'
check "S5: node 7.4 diblokir" 'BLOKIR.*Node pve2 masih Proxmox VE 7.4-20'
check "S5: pve8to9 dijalankan" 'pve8to9: 0 FAILURE'

# S6: sudah 9 terbaru
CUR=S6; scenario S6
eval "$(printf '%s' "$check_cluster_orig")"
PKG=([pve-manager]=9.2.3 [proxmox-ve]=9.1.0)
printf '%s\n' 'deb http://ftp.debian.org/debian trixie main contrib' >"$APT_ETC/sources.list"
printf '%s\n' 'Types: deb' 'URIs: http://download.proxmox.com/debian/pve' 'Suites: trixie' 'Components: pve-no-subscription' >"$APT_ETC/sources.list.d/proxmox.sources"
echo 'Hit:1 http://ftp.debian.org/debian trixie InRelease' >"$STUB_UPDATE"
run_cek
check "S6: selesai" 'Tidak ada: sudah Proxmox VE 9 terbaru \(9.2.3\)'
check "S6: catatan setelah upgrade" 'Pekerjaan setelah upgrade'
check "S6: exit 0" '^exit=0$'

# S7: --jalankan tanpa terminal ditolak sebelum mengubah apa pun (blokir VM berjalan)
CUR=S7; scenario S7
PKG=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' >"$STUB_UPDATE"
STUB_QM=("       100 web                  running    4096              32.00 1234")
cp "$APT_ETC/sources.list" "$ROOT/S7/sources.before"
( main --jalankan --folder "$ROOT/S7/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S7: --jalankan berhenti karena BLOKIR" 'Masih ada 1 BLOKIR'
check "S7: exit 1" '^exit=1$'
if cmp -s "$APT_ETC/sources.list" "$ROOT/S7/sources.before" && [ -z "$(ls -A "$ROOT/S7/work" | grep -v -e '^\.lock$' -e '^pve7to8-')" ]; then PASS=$((PASS + 1)); echo "ok   S7: tidak ada file yang diubah/backup dibuat"; else FAIL=$((FAIL + 1)); echo "GAGAL S7: ada perubahan"; ls -A "$ROOT/S7/work"; fi

# S8: tahap sebelumnya gagal di tengah pemasangan dan masih ada paket tertunda -> BLOKIR, tidak menyarankan reboot
CUR=S8; scenario S8
PKG=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"; echo 'Inst libc6 [1] (2 Debian [amd64])' >"$STUB_SIM"
mkdir -p "$ROOT/S8/work"; echo 'LAST_STAGE=GAGAL-ke-pve8' >"$ROOT/S8/work/state"
run_cek
check "S8: tahap = bereskan yang gagal" "Tahap berikutnya: Bereskan dulu pemasangan tahap 'ke-pve8' yang gagal"
check "S8: BLOKIR dengan langkah pemulihan" 'BLOKIR.*JANGAN reboot dan JANGAN kembalikan repo lama'
check_not "S8: tidak menyarankan --jalankan" 'jalankan: bash .* --jalankan'

# S9: tahap gagal tetapi sudah dibereskan manual -> status dibersihkan, lanjut normal
CUR=S9; scenario S9
PKG=([pve-manager]=7.4-20 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"
mkdir -p "$ROOT/S9/work"; echo 'LAST_STAGE=GAGAL-update-pve7' >"$ROOT/S9/work/state"
run_cek
check "S9: dikenali sudah dibereskan" "Tahap 'update-pve7' yang sempat gagal sudah dibereskan"
if grep -q '^LAST_STAGE=dipulihkan-update-pve7$' "$ROOT/S9/work/state"; then PASS=$((PASS + 1)); echo "ok   S9: state diperbarui"; else FAIL=$((FAIL + 1)); echo "GAGAL S9: state tidak diperbarui"; fi
check "S9: lanjut ke 7 -> 8" 'Tahap berikutnya: Upgrade Proxmox VE 7 -> 8'

# S10: update minor tetapi repo menawarkan pve-manager rilis berikutnya -> BLOKIR
CUR=S10; scenario S10
PKG=([pve-manager]=8.4.14 [proxmox-ve]=8.4.0); CAND=([pve-manager]=9.2.3)
printf '%s\n' 'deb http://ftp.debian.org/debian bookworm main contrib' 'deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"; echo 'Inst pve-manager [8.4.14] (9.2.3 Proxmox [amd64])' >"$STUB_SIM"
run_cek
check "S10: kandidat rilis lain di tahap minor = BLOKIR" 'BLOKIR.*Repo menawarkan pve-manager 9.2.3'

# S11: apt update gagal dengan awalan apt 3.0 dan kode != 0 -> BLOKIR
CUR=S11; scenario S11
PKG=([pve-manager]=9.1.4 [proxmox-ve]=9.1.0)
printf '%s\n' 'deb http://ftp.debian.org/debian trixie main contrib' >"$APT_ETC/sources.list"
echo "Error: The repository 'http://ftp.debian.org/debian trixie Release' no longer has a Release file." >"$STUB_UPDATE"; STUB_UPDATE_RC=100
run_cek
check "S11: error apt 3.0 = BLOKIR" 'BLOKIR.*apt update error'
printf 'Reading package lists...\n' >"$STUB_UPDATE"
run_cek
check "S11: kode != 0 tanpa pesan dikenali = BLOKIR" 'BLOKIR.*apt update gagal \(kode 100\)'

# S12: pinning APT pada tahap major = BLOKIR
CUR=S12; scenario S12
PKG=([pve-manager]=7.4-20 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"
mkdir -p "$APT_ETC/preferences.d"; printf '%s\n' 'Package: zfsutils-linux' 'Pin: version 2.1.*' 'Pin-Priority: 1001' >"$APT_ETC/preferences.d/zfs"
run_cek
check "S12: pinning = BLOKIR di tahap major" 'BLOKIR.*Ada pinning APT'

# S13: --pulihkan-repo ditolak setelah pemasangan gagal / rilis Debian berbeda
CUR=S13; scenario S13
PKG=([pve-manager]=7.4-20)
mkdir -p "$ROOT/S13/work" "$ROOT/S13/bk/apt"; echo '7.4-20' >"$ROOT/S13/bk/pve-manager-version"
echo 'LAST_STAGE=GAGAL-ke-pve8' >"$ROOT/S13/work/state"
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: ditolak setelah pemasangan gagal" 'sudah dimulai lalu gagal: repo lama akan mencampur rilis'
echo 'LAST_STAGE=ke-pve8' >"$ROOT/S13/work/state"
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: ditolak bila rilis Debian sekarang berbeda (di sini os-release tidak ada)" 'Mengembalikan repo lama akan mencampur rilis Debian: ditolak'

# S14: 8 -> 9 gagal lalu dibereskan manual -> pemeriksaan setelah pasang (hanya membaca), lalu minta reboot
CUR=S14; scenario S14
PKG=([pve-manager]=9.1.4 [proxmox-ve]=9.1.0)
printf '%s\n' 'deb http://ftp.debian.org/debian trixie main contrib' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"
mkdir -p "$ROOT/S14/bk"; echo 'net.ipv4.ip_forward=1' >"$ROOT/S14/bk/sysctl.conf"
printf '%s\n' 'LAST_STAGE=GAGAL-ke-pve9' "LAST_BACKUP=$ROOT/S14/bk" >"$ROOT/S14/work/state"
ask_yn_orig=$(declare -f ask_yn); ask_yn() { echo "$1" >>"$ROOT/S14/ditanya"; return 1; }
run_cek
check "S14: dikenali sudah dibereskan" "Tahap 'ke-pve9' yang sempat gagal sudah dibereskan"
check "S14: pemeriksaan setelah pemasangan dijalankan, sysctl.conf diingatkan" 'PERHATIAN.*sysctl.conf lama belum dipindah'
check "S14: lalu diminta reboot" "Tahap berikutnya: Reboot dulu: tahap 'dipulihkan-ke-pve9' sudah terpasang"
if [ ! -e "$ROOT/S14/ditanya" ]; then PASS=$((PASS + 1)); echo "ok   S14: mode cek tidak menawarkan perubahan apa pun"; else FAIL=$((FAIL + 1)); echo "GAGAL S14: ada pertanyaan di mode cek"; cat "$ROOT/S14/ditanya"; fi
eval "$ask_yn_orig"

# S15: 7 -> 8 terputus di tengah (repo sudah bookworm, paket tertunda) -> BLOKIR, tanpa saran kembali ke repo lama
CUR=S15; scenario S15
PKG=([pve-manager]=7.4-20 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bookworm main contrib' 'deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"; echo 'Inst libc6 [2.31-13+deb11u11] (2.36-9+deb12u9 Debian [amd64])' >"$STUB_SIM"
echo 'LAST_STAGE=GAGAL-ke-pve8' >"$ROOT/S15/work/state"
run_cek
check "S15: BLOKIR gagal atau terputus" 'BLOKIR.*gagal atau terputus. JANGAN reboot dan JANGAN kembalikan repo lama'
check_not "S15: tidak menyarankan kembali ke repo bullseye" 'Kembalikan ke bullseye'

# S16: dpkg --audit hanya md5sums yang hilang (paket vendor) -> bukan BLOKIR
CUR=S16; scenario S16
PKG=([pve-manager]=7.4-20 [proxmox-ve]=7.4-1)
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"
STUB_AUDIT=$'The following packages are missing the md5sums control file in their\ndatabase, they need to be reinstalled:\n vendor-agent         Vendor agent\n'
run_cek
check "S16: md5sums saja tidak memblokir" 'Database paket konsisten'
check_not "S16: tanpa BLOKIR" '\[BLOKIR\]'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || { echo "--- keluaran terakhir ($OUT) ---"; cat "$OUT"; }
if [ "${TAMPILKAN_CONTOH:-0}" = 1 ]; then
  for s in S1 S2; do echo; echo "########## contoh keluaran $s ##########"; cat "$ROOT/$s/out.txt"; done
fi
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
