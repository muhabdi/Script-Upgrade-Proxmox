#!/usr/bin/env bash
# Uji alur penuh "main --cek" pve-6-ke-7 dengan perintah Proxmox/Debian tiruan (fungsi bash), beberapa skenario.
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/upgrade-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
ROOT=$(mktemp -d)
PASS=0; FAIL=0
check() { if grep -Eq "$2" "$OUT"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }
check_not() { if grep -Eq "$2" "$OUT"; then FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; else PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; fi; }
t() { if eval "$2"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }

# ---- perintah tiruan ----
declare -A PKG
timeout() { shift; "$@"; }
id() { echo 0; }
flock() { return 0; }
uname() { case "$1" in -n) echo pve1.lan ;; -r) echo 5.4.203-1-pve ;; *) command uname "$@" ;; esac; }
pveversion() { echo "pve-manager/${PKG[pve-manager]}"; }
dpkg-query() { local p="${!#}"; [ -n "${PKG[$p]:-}" ] && printf 'ii  %s\n' "${PKG[$p]}"; }
dpkg() {
  case "$1" in
    --print-architecture) echo amd64 ;;
    --audit) printf '%s' "${STUB_AUDIT:-}" ;;
    --compare-versions)
      local a="$2" op="$3" b="$4" lo
      lo=$(printf '%s\n%s\n' "$a" "$b" | sort -V | head -n 1)
      case "$op" in lt) [ "$a" != "$b" ] && [ "$lo" = "$a" ] ;; ge) [ "$a" = "$b" ] || [ "$lo" = "$b" ] ;; esac ;;
  esac
}
apt-mark() { : ; }
apt-get() {
  local a
  case " $* " in
    *Dir::Etc::SourceList=*) # uji repo bullseye di folder sementara: simpan daftar repo yang diuji
      for a in "$@"; do case "$a" in Dir::Etc::SourceList=*) cp "${a#Dir::Etc::SourceList=}" "$ROOT/$CUR/pra-sources.list" ;; esac; done
      cat "$STUB_PRE"; return "${STUB_PRE_RC:-0}" ;;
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
passwd() { echo "root ${STUB_PW:-P} 01/01/2021 0 99999 7 -1"; }
lsmod() { : ; }
pve6to7() { printf 'FAIL: contoh gagal\n' | head -n "${STUB_CHK_FAIL:-0}"; printf 'WARN: 1 running guest(s) detected\n= SUMMARY =\n\nTOTAL:    30\nPASSED:   28\nSKIPPED:  1\nWARNINGS: 1\nFAILURES: %s\n' "${STUB_CHK_FAIL:-0}"; }
ceph() { case "$1" in health) echo HEALTH_OK ;; versions) printf '{\n "overall": {\n  "ceph version %s (abc) %s (stable)": 9\n }\n}\n' "$STUB_CEPH_VER" "$STUB_CEPH_NAME" ;; esac; }

scenario() { # $1 nama
  local d="$ROOT/$1"
  mkdir -p "$d/etc/apt/sources.list.d" "$d/work" "$d/net"
  APT_ETC="$d/etc/apt"; STUB_UPDATE="$d/update.log"; STUB_SIM="$d/sim.txt"; OUT="$d/out.txt"
  SYS_NET="$d/net"; NET_IFACES="$d/interfaces"; OS_RELEASE="$d/os-release"; APT_LISTS="$d/lists"
  STUB_PRE="$d/pre.log"; PROC_STAT="$d/stat"; KEY_BULLSEYE="$d/proxmox-release-bullseye.gpg"
  : >"$STUB_UPDATE"; : >"$STUB_SIM"; : >"$STUB_PRE"; echo 'btime 1000' >"$PROC_STAT"; echo kunci >"$KEY_BULLSEYE"
  BLOCKS=(); WARNS=(); NODE_VERS=(); STUB_QM=(); STUB_NODES='[{"node":"pve1","status":"online"}]'
  STUB_UPDATE_RC=0; STUB_PRE_RC=0; STUB_CHK_FAIL=0; STUB_PW=P; STUB_AUDIT=""
  declare -gA CAND=() NODEVER=()
  printf '\n=== %s ===\n' "$1"
}
os_release() { echo "VERSION_CODENAME=$1" >"$OS_RELEASE"; }
pve6_repos() { # repo bawaan instalasi Proxmox VE 6
  printf '%s\n' 'deb http://ftp.debian.org/debian buster main contrib' 'deb http://ftp.debian.org/debian buster-updates main contrib' 'deb http://security.debian.org buster/updates main contrib' >"$APT_ETC/sources.list"
  echo 'deb https://enterprise.proxmox.com/debian/pve buster pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
}
dead_log() { # apt update di Proxmox VE 6 sekarang: semua repo buster menolak
  printf '%s\n' \
    'Err:1 http://ftp.debian.org/debian buster Release' '  404  Not Found [IP: 151.101.2.132 80]' \
    'Err:2 http://security.debian.org buster/updates Release' '  404  Not Found [IP: 151.101.2.132 80]' \
    'Err:3 https://enterprise.proxmox.com/debian/pve buster InRelease' '  401  Unauthorized [IP: 1.2.3.4 443]' \
    "E: The repository 'http://ftp.debian.org/debian buster Release' does not have a Release file." \
    "E: The repository 'http://security.debian.org buster/updates Release' does not have a Release file." \
    'E: Failed to fetch https://enterprise.proxmox.com/debian/pve/dists/buster/InRelease  401  Unauthorized [IP: 1.2.3.4 443]' >"$STUB_UPDATE"
  STUB_UPDATE_RC=100
}
run_cek() { ( main --cek --folder "$ROOT/$CUR/work" "$@" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"; }

# S1: 6.4-15 dengan repo bawaan yang semuanya sudah mati
CUR=S1; scenario S1
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
run_cek
check "S1: tahap = upgrade 6 -> 7" 'Tahap berikutnya: Upgrade Proxmox VE 6 -> 7 \(Debian buster -> bullseye\)'
check "S1: error repo buster dianggap wajar" 'Wajar: repo Debian 10'
check "S1: pve6to7 dijalankan" 'pve6to7: 0 FAILURE, 1 WARNING'
check "S1: uji repo bullseye sementara lulus" 'Repo bullseye terjangkau dan tanda tangannya terverifikasi'
t "S1: daftar repo yang diuji = Debian bullseye + Proxmox bullseye, tanpa buster" 'grep -qx "deb http://ftp.debian.org/debian bullseye main contrib" "$ROOT/S1/pra-sources.list" && grep -qx "deb http://security.debian.org bullseye-security main contrib" "$ROOT/S1/pra-sources.list" && grep -qx "deb \[signed-by=$KEY_BULLSEYE\] http://download.proxmox.com/debian/pve bullseye pve-no-subscription" "$ROOT/S1/pra-sources.list" && ! grep -q buster "$ROOT/S1/pra-sources.list"'
t "S1: repo asli tidak disentuh uji itu" 'grep -qx "deb http://ftp.debian.org/debian buster main contrib" "$APT_ETC/sources.list" && [ "$(ls "$APT_ETC/sources.list.d")" = pve-enterprise.list ]'
check "S1: tanpa langganan -> repo no-subscription" 'Mode repo Proxmox untuk Proxmox VE 7: no-subscription'
check_not "S1: tanpa BLOKIR" '\[BLOKIR\]'
check "S1: menyarankan --jalankan" 'jalankan: bash .* --jalankan'
check "S1: exit 0" '^exit=0$'

# S2: pve6to7 tidak ada (6.4 dari ISO yang tidak pernah diperbarui)
CUR=S2; scenario S2
PKG=([pve-manager]=6.4-4 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve3)
os_release buster; pve6_repos; dead_log
pve6to7_def=$(declare -f pve6to7); unset -f pve6to7
run_cek
check "S2: pve6to7 tidak ada = BLOKIR dengan saran instal ulang" 'BLOKIR.*pve6to7 tidak ditemukan.*instal ulang'
check "S2: tanpa saran --jalankan" 'Selesaikan BLOKIR di atas'
eval "$pve6to7_def"

# S3: masih 6.3
CUR=S3; scenario S3
PKG=([pve-manager]=6.3-6 [proxmox-ve]=6.3-1 [ifupdown2]=3.0.0-1+pve3)
os_release buster; pve6_repos; dead_log
run_cek
check "S3: 6.3 = BLOKIR syarat 6.4" 'BLOKIR.*wiki mensyaratkan Proxmox VE 6.4 terbaru'

# S4: Ceph hyper-converged
CUR=S4; scenario S4
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
echo 'deb http://download.proxmox.com/debian/ceph-nautilus buster main' >"$APT_ETC/sources.list.d/ceph.list"
check_ceph_orig=$(declare -f check_ceph)
eval "${check_ceph_orig/\[ -f \/etc\/pve\/ceph.conf \]/true}"
STUB_CEPH_VER=14.2.22; STUB_CEPH_NAME=nautilus
run_cek
check "S4: Ceph Nautilus = BLOKIR (repo Octopus buster sudah tidak ada)" 'BLOKIR.*Octopus \(15.2\).*Nautilus tidak bisa lagi dinaikkan'
STUB_CEPH_VER=15.2.17; STUB_CEPH_NAME=octopus
run_cek
check "S4: Ceph Octopus 15.2 = OK" 'Semua daemon Ceph sudah octopus \(15.2\)'
check_not "S4: dengan Octopus tanpa BLOKIR" '\[BLOKIR\]'
eval "$check_ceph_orig"

# S5: cluster dengan node offline dan node 6.4 yang lebih lama
CUR=S5; scenario S5
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
STUB_NODES='[{"node":"pve1","status":"online"},{"node":"pve2","status":"online"},{"node":"pve3","status":"offline"}]'
NODEVER=([pve1]=6.4-15 [pve2]=6.4-13)
check_cluster_orig=$(declare -f check_cluster)
eval "${check_cluster_orig/\[ ! -f \/etc\/pve\/corosync.conf \]/false}"
run_cek
check "S5: node offline = BLOKIR" 'BLOKIR.*Node pve3 tidak online'
check "S5: node 6.4 yang lebih lama = PERHATIAN" 'PERHATIAN.*Node pve2 masih 6.4-13 \(node ini 6.4-15\)'
eval "$check_cluster_orig"

# S6: sudah Proxmox VE 7 dan sudah reboot; MAC bridge berubah
CUR=S6; scenario S6
PKG=([pve-manager]=7.4-19 [proxmox-ve]=7.4-1 [ifupdown2]=3.1.0-1+pmx3)
os_release bullseye
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://security.debian.org bullseye-security main contrib' >"$APT_ETC/sources.list"
echo 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list.d/pve-no-subscription.list"
echo 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' >"$STUB_UPDATE"
mkdir -p "$SYS_NET/vmbr0/bridge" "$ROOT/S6/bk"; echo '02:11:22:33:44:55' >"$SYS_NET/vmbr0/address"
echo 'vmbr0 aa:bb:cc:00:11:22' >"$ROOT/S6/bk/bridges.txt"
printf '%s\n' 'auto vmbr0' 'iface vmbr0 inet static' >"$NET_IFACES"
echo "LAST_BACKUP=$ROOT/S6/bk" >"$ROOT/S6/work/state"
run_cek
check "S6: selesai di skrip ini, diarahkan ke pve-7-ke-9" 'Tidak ada di skrip ini: sudah Proxmox VE 7 \(7.4-19\). Lanjutkan dengan pve-7-ke-9'
check "S6: MAC bridge yang berubah ditandai" 'PERHATIAN.*MAC bridge vmbr0 berubah: dulu aa:bb:cc:00:11:22'
check "S6: catatan setelah upgrade" 'Pekerjaan setelah upgrade ke 7'
check_not "S6: pve6to7 tidak dijalankan lagi" 'Pemeriksa resmi'
check "S6: exit 0" '^exit=0$'

# S7: --jalankan ditolak sebelum mengubah apa pun (VM berjalan)
CUR=S7; scenario S7
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
STUB_QM=("       100 web                  running    4096              32.00 1234")
cp -a "$APT_ETC" "$ROOT/S7/apt.before"
( main --jalankan --folder "$ROOT/S7/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S7: --jalankan berhenti karena BLOKIR" 'Masih ada 1 BLOKIR'
check "S7: exit 1" '^exit=1$'
t "S7: repo tidak berubah dan tidak ada backup dibuat" 'diff -r "$APT_ETC" "$ROOT/S7/apt.before" >/dev/null && [ -z "$(ls -A "$ROOT/S7/work" | grep -v -e "^\.lock$" -e "^pve6to7-")" ]'

# S8: pemasangan 6 -> 7 sebelumnya gagal dan masih ada paket tertunda
CUR=S8; scenario S8
PKG=([pve-manager]=7.4-19 [proxmox-ve]=7.4-1)
os_release bullseye
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"; echo 'Inst libc6 [1] (2 Debian [amd64])' >"$STUB_SIM"
echo 'LAST_STAGE=GAGAL-ke-pve7' >"$ROOT/S8/work/state"
run_cek
check "S8: tahap = bereskan yang gagal" "Tahap berikutnya: Bereskan dulu pemasangan tahap 'ke-pve7' yang gagal"
check "S8: BLOKIR dengan langkah pemulihan" 'BLOKIR.*JANGAN reboot dan JANGAN kembalikan repo lama'

# S9: Proxmox VE 8 ditolak
CUR=S9; scenario S9
PKG=([pve-manager]=8.4.14); os_release bookworm
run_cek
check "S9: Proxmox VE 8 diarahkan ke pve-7-ke-9" 'skrip ini hanya untuk 6 -> 7. Untuk 7.x ke atas pakai pve-7-ke-9'
check "S9: exit 1" '^exit=1$'

# S10: setengah ter-upgrade (pve-manager masih 6, Debian sudah bullseye)
CUR=S10; scenario S10
PKG=([pve-manager]=6.4-15); os_release bullseye
run_cek
check "S10: setengah ter-upgrade terdeteksi" "Sistem setengah ter-upgrade: pve-manager 6.4-15 tetapi Debian 'bullseye'"

# S11: error apt update di luar repo buster
CUR=S11; scenario S11
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
echo 'E: Failed to fetch https://packages.example.com/x/dists/stable/InRelease  Could not resolve host: packages.example.com' >>"$STUB_UPDATE"
run_cek
check "S11: error di luar buster = BLOKIR" 'BLOKIR.*di luar repo buster'

# S12: --debian-arsip, root tanpa password, repo pihak ketiga
CUR=S12; scenario S12
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log; STUB_PW=NP
echo 'deb https://repo.zabbix.com/zabbix/5.0/debian buster main' >"$APT_ETC/sources.list.d/zabbix.list"
run_cek --debian-arsip
check "S12: --debian-arsip dicatat" 'debian-arsip: repo Debian 11 tujuan ditulis ke archive.debian.org'
check "S12: root tanpa password = BLOKIR" 'BLOKIR.*root tanpa password'
check "S12: repo zabbix = BLOKIR" 'BLOKIR.*Repo berikut harus dinonaktifkan'
check "S12: ringkasan 2 BLOKIR" '^  2 BLOKIR'

# S13: --pulihkan-repo
CUR=S13; scenario S13
PKG=([pve-manager]=6.4-15); os_release buster
mkdir -p "$ROOT/S13/bk/apt/sources.list.d" "$ROOT/S13/bk/apt-lists" "$APT_LISTS"
echo 'deb http://ftp.debian.org/debian buster main' >"$ROOT/S13/bk/apt/sources.list"
echo '6.4-15' >"$ROOT/S13/bk/pve-manager-version"; echo buster-index >"$ROOT/S13/bk/apt-lists/x_buster_Packages"
echo 'deb http://ftp.debian.org/debian bullseye main' >"$APT_ETC/sources.list"
echo bullseye-index >"$APT_LISTS/x_bullseye_Packages"
echo 'LAST_STAGE=GAGAL-ke-pve7' >"$ROOT/S13/work/state"
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: ditolak setelah pemasangan gagal" 'sudah dimulai lalu gagal: repo lama akan mencampur rilis'
echo 'LAST_STAGE=ke-pve7' >"$ROOT/S13/work/state"
ask_yn_orig=$(declare -f ask_yn); ask_yn() { return 0; }
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: repo dan indeks buster dipulihkan" 'Repo dan indeks paket buster dipulihkan'
t "S13: isi repo dan indeks sama dengan backup" 'cmp -s "$APT_ETC/sources.list" "$ROOT/S13/bk/apt/sources.list" && [ -f "$APT_LISTS/x_buster_Packages" ] && [ ! -e "$APT_LISTS/x_bullseye_Packages" ]'
os_release bullseye
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: ditolak bila rilis Debian sekarang berbeda" 'Mengembalikan repo lama akan mencampur rilis Debian: ditolak'
os_release buster; STUB_AUDIT=$'The following packages have been unpacked but not yet configured.\n libc6\n'
( main --pulihkan-repo "$ROOT/S13/bk" --folder "$ROOT/S13/work" ) >"$OUT" 2>&1; echo "exit=$?" >>"$OUT"
check "S13: ditolak bila dpkg --audit melaporkan paket setengah terpasang" 'dpkg --audit melaporkan paket setengah terpasang'
STUB_AUDIT=""
eval "$ask_yn_orig"

# S14: keyring Debian terlalu lama untuk kunci Debian 11 (ketahuan saat --cek, sebelum ada yang diubah)
CUR=S14; scenario S14
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4 [debian-archive-keyring]=2019.1)
os_release buster; pve6_repos; dead_log
echo "W: GPG error: http://ftp.debian.org/debian bullseye InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 605C66F00D6C9793 NO_PUBKEY 0E98404D386FA1D9" >"$STUB_PRE"
run_cek
check "S14: keyring Debian lama = BLOKIR dengan cara memasang yang baru" 'BLOKIR.*Keyring Debian .*debian-archive-keyring 2019.1; butuh 2019.1\+deb10u1.*archive.debian.org/debian buster main'
check_not "S14: ID kunci berisi 404 tidak dianggap mirror menolak bullseye" 'Mirror Debian menolak'
check "S14: tepat 1 BLOKIR" '^  1 BLOKIR'

# S15: mirror Debian sudah menolak bullseye -> saran --debian-arsip; dengan --debian-arsip uji memakai arsip
CUR=S15; scenario S15
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
printf '%s\n' 'Err:1 http://ftp.debian.org/debian bullseye Release' '  404  Not Found' "E: The repository 'http://ftp.debian.org/debian bullseye Release' does not have a Release file." >"$STUB_PRE"; STUB_PRE_RC=100
run_cek
check "S15: mirror menolak bullseye = BLOKIR dengan saran --debian-arsip" 'BLOKIR.*Mirror Debian menolak bullseye.*--debian-arsip'
: >"$STUB_PRE"; STUB_PRE_RC=0
run_cek --debian-arsip
t "S15: dengan --debian-arsip uji memakai archive.debian.org" 'grep -qx "deb http://archive.debian.org/debian bullseye main contrib" "$ROOT/S15/pra-sources.list" && grep -qx "deb http://archive.debian.org/debian-security bullseye-security main contrib" "$ROOT/S15/pra-sources.list"'
check_not "S15: dengan --debian-arsip tanpa BLOKIR" '\[BLOKIR\]'

# S16: tanpa jaringan/DNS -> BLOKIR umum (dulu lolos sebagai "repo buster mati")
CUR=S16; scenario S16
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
printf '%s\n' "Err:1 http://ftp.debian.org/debian bullseye InRelease" "  Temporary failure resolving 'ftp.debian.org'" "W: Failed to fetch http://ftp.debian.org/debian/dists/bullseye/InRelease  Temporary failure resolving 'ftp.debian.org'" >"$STUB_PRE"
run_cek
check "S16: repo bullseye tak terjangkau = BLOKIR" 'BLOKIR.*Repo bullseye tidak bisa dijangkau'
check_not "S16: tanpa saran --jalankan" 'jalankan: bash .* --jalankan'

# S17: pemasangan 6 -> 7 gagal lalu dibereskan manual -> pemeriksaan setelah pasang dijalankan, minta reboot
CUR=S17; scenario S17
PKG=([pve-manager]=7.4-19 [proxmox-ve]=7.4-1 [ifupdown2]=3.1.0-1+pmx3)
os_release bullseye
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo 'Hit:1 x' >"$STUB_UPDATE"
printf '%s\n' 'LAST_STAGE=GAGAL-ke-pve7' "LAST_BACKUP=$ROOT/S17/bk" >"$ROOT/S17/work/state"
run_cek
check "S17: dikenali sudah dibereskan" "Tahap 'ke-pve7' yang sempat gagal sudah dibereskan"
check "S17: pemeriksaan setelah pemasangan dijalankan" 'Pemeriksaan setelah pemasangan'
check "S17: lalu diminta reboot" "Tahap berikutnya: Reboot dulu: tahap 'dipulihkan-ke-pve7' sudah terpasang"
t "S17: state diperbarui" 'grep -qx "LAST_STAGE=dipulihkan-ke-pve7" "$ROOT/S17/work/state" && grep -qx "REBOOT_NEEDED=1" "$ROOT/S17/work/state"'

# S18: pemasangan terputus (base-files masih buster, repo sudah bullseye, paket tertunda)
CUR=S18; scenario S18
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://security.debian.org bullseye-security main contrib' >"$APT_ETC/sources.list"
echo 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list.d/pve-no-subscription.list"
echo 'Hit:1 x' >"$STUB_UPDATE"; echo 'Inst libc6 [2.28-10+deb10u1] (2.31-13+deb11u11 Debian [amd64])' >"$STUB_SIM"
echo 'LAST_STAGE=GAGAL-ke-pve7' >"$ROOT/S18/work/state"
run_cek
check "S18: dikenali terputus, BLOKIR dengan langkah pemulihan" 'BLOKIR.*gagal atau terputus. JANGAN reboot dan JANGAN kembalikan repo lama'
check_not "S18: tidak menyarankan kembali ke repo buster" 'Kembalikan ke buster'
check_not "S18: tidak menawarkan upgrade 6 -> 7 lagi" 'Tahap berikutnya: Upgrade'

# S19: dpkg --audit hanya melaporkan md5sums yang hilang (paket vendor) -> bukan BLOKIR
CUR=S19; scenario S19
PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1 [ifupdown2]=3.0.0-1+pve4)
os_release buster; pve6_repos; dead_log
STUB_AUDIT=$'The following packages are missing the md5sums control file in their\ndatabase, they need to be reinstalled:\n vendor-agent         Vendor agent\n'
run_cek
check_not "S19: md5sums saja tidak memblokir" '\[BLOKIR\]'
check "S19: database paket dianggap konsisten" 'Database paket konsisten'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || { echo "--- keluaran terakhir ($OUT) ---"; cat "$OUT"; }
if [ "${TAMPILKAN_CONTOH:-0}" = 1 ]; then
  for s in S1 S6; do echo; echo "########## contoh keluaran $s ##########"; cat "$ROOT/$s/out.txt"; done
fi
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
