#!/usr/bin/env bash
# Uji stage_major: repo dipulihkan persis di setiap titik gagal sebelum pemasangan; jalur sukses memasang.
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/upgrade-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
ROOT=$(mktemp -d)
PASS=0; FAIL=0
ok_() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
bad_() { FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; }
t() { if eval "$2"; then ok_ "$1"; else bad_ "$1"; fi; }

declare -A PKG CAND
timeout() { shift; "$@"; }
dpkg-query() { local p="${!#}"; [ -n "${PKG[$p]:-}" ] && printf 'ii  %s\n' "${PKG[$p]}"; }
dpkg() { case "$1" in --audit) : ;; --compare-versions) return 1 ;; esac; }
apt-cache() { echo "  Candidate: ${CAND[${!#}]:-none}"; }
systemctl() { return 0; }
sshd() { return 0; }
pve7to8() { printf '= SUMMARY =\nWARNINGS: 0\nFAILURES: 0\n'; }
apt-get() {
  echo "apt-get $*" >>"$CALLS"
  case " $* " in
    *" update "*) cat "$UPD"; return "$UPD_RC" ;;
    *" -s "*) cat "$SIM"; return 0 ;;
    *" --download-only "*) return "$DL_RC" ;;
    *" dist-upgrade "*) cp "$STATE_FILE" "$D/state-saat-pasang" 2>/dev/null; PKG[pve-manager]=8.4.14; return "$INST_RC" ;;
  esac
}
# Sisi sistem yang tidak bisa disentuh di Windows: diganti versi sederhana.
ANSWER_PHRASE=1
ask_yn() { return 0; }
ask_phrase() { [ "$ANSWER_PHRASE" = 1 ]; }
make_backup() { BK="$D/bk"; mkdir -p "$BK"; cp -a "$APT_ETC" "$BK/apt"; : >"$BK/etc.tar.gz"; }
snapshot_root() { :; }
maybe_noout() { :; }
check_boot() { :; }

setup() {
  D="$ROOT/$1"; mkdir -p "$D/etc/apt/sources.list.d" "$D/tmp" "$D/work"
  APT_ETC="$D/etc/apt"; TMPD="$D/tmp"; REPO_TABLE="$TMPD/repos.tsv"; STATE_FILE="$D/work/state"
  UPD="$D/upd.log"; SIM="$D/sim.txt"; CALLS="$D/calls.txt"; UPD_RC=0; DL_RC=0; INST_RC=0; ANSWER_PHRASE=1
  : >"$UPD"; : >"$SIM"; : >"$CALLS"
  printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://ftp.debian.org/debian bullseye-updates main contrib' 'deb http://security.debian.org bullseye-security main contrib' >"$APT_ETC/sources.list"
  echo 'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list.d/pve-no-subscription.list"
  echo '# deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
  cp -a "$APT_ETC" "$D/asli"
  PKG=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1); CAND=([pve-manager]=8.4.14 [proxmox-ve]=8.4.0)
  WARNS=(); BLOCKS=(); WRITTEN_FILES=(); REPO_DIRTY=0
  PVE_MAJOR=7; TARGET=8; OS_CODENAME=bullseye; REPO_MODE=no-subscription; CEPH_HC=0; CEPH_REPO_REL=""
  STAGE=major; STAGE_ID=ke-pve8; STAGE_NAME="Upgrade Proxmox VE 7 -> 8"; SIGNED_BY=""
  ensure_key() { return 0; }
  printf '%s\n' 'Inst pve-manager [7.4-17] (8.4.14 Proxmox:8.4/stable [amd64])' 'Inst proxmox-ve [7.4-1] (8.4.0 Proxmox [all])' 'Remv libold1 [1.0]' >"$SIM"
}
same_as_original() { diff -r "$APT_ETC" "$D/asli" >/dev/null; }
run_stage() { ( stage_major ) >"$D/out.txt" 2>&1; echo $? >"$D/rc"; }

# M1: repo baru memberi kandidat versi 7 (repo salah) -> batal, repo kembali persis
setup M1; CAND=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
run_stage
t "M1: dibatalkan karena kandidat bukan 8" 'grep -q "Kandidat proxmox-ve = .7.4-1., bukan versi 8" "$D/out.txt"'
t "M1: repo kembali persis seperti semula" 'same_as_original'
t "M1: tidak ada dist-upgrade/unduhan" '! grep -Eq "download-only|-y dist-upgrade" "$CALLS"'
t "M1: exit 1" '[ "$(cat "$D/rc")" = 1 ]'

# M2: apt update dengan repo baru error -> batal, repo kembali
setup M2; printf '%s\n' 'Err:3 http://download.proxmox.com/debian/pve bookworm InRelease' 'E: Failed to fetch http://download.proxmox.com/debian/pve/dists/bookworm/InRelease  Could not resolve' >"$UPD"; UPD_RC=100
run_stage
t "M2: dibatalkan karena apt update error" 'grep -q "apt update dengan repo bookworm error" "$D/out.txt"'
t "M2: repo kembali persis seperti semula" 'same_as_original'

# M3: simulasi akan menghapus proxmox-ve -> batal, repo kembali
setup M3; printf '%s\n' 'Inst pve-manager [7.4-17] (8.4.14 Proxmox:8.4/stable [amd64])' 'Remv proxmox-ve [7.4-1]' >"$SIM"
run_stage
t "M3: dibatalkan karena paket inti dihapus" 'grep -q "MENGHAPUS paket inti: proxmox-ve" "$D/out.txt"'
t "M3: repo kembali persis seperti semula" 'same_as_original'
t "M3: tidak ada dist-upgrade" '! grep -q "download-only" "$CALLS"'

# M4: pengguna tidak mengetik frasa terakhir -> batal, repo kembali
setup M4; ANSWER_PHRASE=0
ask_phrase() { case "$2" in "SUDAH BACKUP") return 0 ;; *) [ "$ANSWER_PHRASE" = 1 ] ;; esac; }
run_stage
t "M4: dibatalkan pengguna" 'grep -q "Dibatalkan:.* dibatalkan" "$D/out.txt"'
t "M4: repo kembali persis seperti semula" 'same_as_original'
ask_phrase() { [ "$ANSWER_PHRASE" = 1 ]; }

# M5: unduhan gagal -> batal, repo kembali, belum ada pemasangan
setup M5; DL_RC=100
run_stage
t "M5: dibatalkan karena unduhan gagal" 'grep -q "Unduhan paket gagal" "$D/out.txt"'
t "M5: repo kembali persis seperti semula" 'same_as_original'
t "M5: pemasangan tidak dijalankan" '[ "$(grep -c "dist-upgrade" "$CALLS")" -eq 2 ]'

# M6: jalur sukses
setup M6
run_stage
t "M6: unduh dulu, lalu pasang (urutan benar)" '[ "$(grep -E "download-only|-y dist-upgrade" "$CALLS" | head -n 1 | grep -c download-only)" = 1 ] && grep -q "force-confold -y dist-upgrade" "$CALLS"'
t "M6: opsi conffile aman dipakai" 'grep -q "Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold" "$CALLS"'
t "M6: repo sekarang bookworm" 'grep -qx "deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription" "$APT_ETC/sources.list.d/pve-no-subscription.list" && grep -qx "deb http://ftp.debian.org/debian bookworm main contrib" "$APT_ETC/sources.list"'
t "M6: selama paket dipasang state sudah GAGAL-ke-pve8 (aman bila terputus)" 'grep -qx "LAST_STAGE=GAGAL-ke-pve8" "$D/state-saat-pasang"'
t "M6: state mencatat tahap dan perlu reboot" 'grep -qx "LAST_STAGE=ke-pve8" "$STATE_FILE" && grep -qx "REBOOT_NEEDED=1" "$STATE_FILE"'
t "M6: pesan selesai dan instruksi reboot" 'grep -q "Selesai terpasang: Proxmox VE 8" "$D/out.txt" && grep -q "Reboot sambil memantau" "$D/out.txt"'
t "M6: exit 0" '[ "$(cat "$D/rc")" = 0 ]'
t "M6: daftar paket yang dihapus ditampilkan" 'grep -q "Dihapus: libold1" "$D/out.txt"'

# M7: 8 -> 9 sukses dengan deb822 dan kunci keyring standar
setup M7
printf '%s\n' 'deb http://ftp.debian.org/debian bookworm main contrib' 'deb http://security.debian.org bookworm-security main contrib' >"$APT_ETC/sources.list"
rm -f "$APT_ETC/sources.list.d/"*; echo 'deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription' >"$APT_ETC/sources.list.d/pve-no-subscription.list"
PKG=([pve-manager]=8.4.14 [proxmox-ve]=8.4.0); CAND=([pve-manager]=9.2.3 [proxmox-ve]=9.1.0)
PVE_MAJOR=8; TARGET=9; OS_CODENAME=bookworm; STAGE_ID=ke-pve9
ensure_key() { SIGNED_BY=/usr/share/keyrings/proxmox-archive-keyring.gpg; }
apt-get() { echo "apt-get $*" >>"$CALLS"; case " $* " in *" update "*) return 0 ;; *" -s "*) printf '%s\n' 'Inst pve-manager [8.4.14] (9.2.3 Proxmox:9.2/stable [amd64])' ;; *" dist-upgrade "*) PKG[pve-manager]=9.2.3 ;; esac; return 0; }
pve8to9() { printf '= SUMMARY =\nWARNINGS: 0\nFAILURES: 0\n'; }
run_stage
t "M7: proxmox.sources trixie ditulis, .list lama dipindah" 'grep -qx "Suites: trixie" "$APT_ETC/sources.list.d/proxmox.sources" && [ ! -e "$APT_ETC/sources.list.d/pve-no-subscription.list" ]'
t "M7: Debian trixie" 'grep -qx "deb http://security.debian.org trixie-security main contrib" "$APT_ETC/sources.list"'
t "M7: selesai 9" 'grep -q "Selesai terpasang: Proxmox VE 9" "$D/out.txt"'

# M8: noout dipasang tahap ini lalu dibatalkan -> ditawari hapus noout, snapshot diingatkan
setup M8; CAND=([pve-manager]=7.4-17 [proxmox-ve]=7.4-1)
maybe_noout() { NOOUT_THIS_RUN=1; }
snapshot_root() { SNAP_THIS_RUN="pve/root-pra-upgrade-x"; SNAP_RM="lvremove pve/root-pra-upgrade-x"; }
ceph() { echo "ceph $*" >>"$CALLS"; return 0; }
run_stage
t "M8: noout dihapus setelah batal" 'grep -q "ceph osd unset noout" "$CALLS" && grep -q "noout dihapus" "$D/out.txt"'
t "M8: snapshot yang tertinggal disebutkan" 'grep -q "Snapshot root dari tahap ini masih ada: pve/root-pra-upgrade-x (hapus bila tidak perlu: lvremove pve/root-pra-upgrade-x)" "$D/out.txt"'
t "M8: repo tetap dipulihkan" 'same_as_original'

# M9: pemasangan gagal di tengah -> state GAGAL, repo bookworm TIDAK dikembalikan ke bullseye
maybe_noout() { :; }; snapshot_root() { :; }
setup M9; INST_RC=100
apt-get() {
  echo "apt-get $*" >>"$CALLS"
  case " $* " in
    *" update "*) cat "$UPD"; return "$UPD_RC" ;;
    *" -s "*) cat "$SIM"; return 0 ;;
    *" --download-only "*) return "$DL_RC" ;;
    *" dist-upgrade "*) return "$INST_RC" ;;
  esac
}
run_stage
t "M9: state GAGAL-ke-pve8 dan langkah pemulihan ditampilkan" 'grep -qx "LAST_STAGE=GAGAL-ke-pve8" "$STATE_FILE" && grep -q "JANGAN reboot dulu" "$D/out.txt"'
t "M9: repo tetap bookworm (tidak dicampur kembali ke bullseye)" 'grep -qx "deb http://ftp.debian.org/debian bookworm main contrib" "$APT_ETC/sources.list" && ! grep -q "Memulihkan repo" "$D/out.txt"'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || for m in M1 M2 M3 M4 M5 M6 M7 M8 M9; do echo "--- $m ---"; tail -n 25 "$ROOT/$m/out.txt" 2>/dev/null; done
if [ "${TAMPILKAN_CONTOH:-0}" = 1 ]; then echo; echo "########## contoh keluaran M6 ##########"; cat "$ROOT/M6/out.txt"; fi
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
