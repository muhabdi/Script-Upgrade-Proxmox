#!/usr/bin/env bash
# Uji stage_major pve-6-ke-7: repo dan indeks paket buster dipulihkan persis di setiap titik gagal sebelum
# pemasangan; jalur sukses memasang dengan repo bullseye yang benar.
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
pve6to7() { printf '= SUMMARY =\nWARNINGS: 0\nFAILURES: 0\n'; }
apt-get() {
  echo "apt-get $*" >>"$CALLS"
  case " $* " in
    *" update "*) # apt mengganti indeks: indeks buster hilang, indeks bullseye datang
      rm -f "$APT_LISTS"/*buster*; echo bullseye >"$APT_LISTS/deb.debian.org_debian_dists_bullseye_InRelease"
      cat "$UPD"; return "$UPD_RC" ;;
    *" -s "*) cat "$SIM"; return 0 ;;
    *" --download-only "*) return "$DL_RC" ;;
    *" dist-upgrade "*) cp "$STATE_FILE" "$D/state-saat-pasang" 2>/dev/null; PKG[pve-manager]=7.4-19; return "$INST_RC" ;;
  esac
}
# Sisi sistem yang tidak bisa disentuh di Windows: diganti versi sederhana.
ANSWER_PHRASE=1; KEY_OK=1
ask_yn() { return 0; }
ask_phrase() { [ "$ANSWER_PHRASE" = 1 ]; }
make_backup() { BK="$D/bk"; mkdir -p "$BK"; cp -a "$APT_ETC" "$BK/apt"; : >"$BK/etc.tar.gz"; }
snapshot_root() { :; }
maybe_noout() { :; }
check_boot() { :; }
ensure_key() { echo "ensure_key" >>"$CALLS"; [ "$KEY_OK" = 1 ]; }

setup() {
  D="$ROOT/$1"; mkdir -p "$D/etc/apt/sources.list.d" "$D/tmp" "$D/work" "$D/lists/partial"
  APT_ETC="$D/etc/apt"; TMPD="$D/tmp"; REPO_TABLE="$TMPD/repos.tsv"; STATE_FILE="$D/work/state"; APT_LISTS="$D/lists"
  UPD="$D/upd.log"; SIM="$D/sim.txt"; CALLS="$D/calls.txt"; UPD_RC=0; DL_RC=0; INST_RC=0; ANSWER_PHRASE=1; KEY_OK=1
  : >"$UPD"; : >"$SIM"; : >"$CALLS"
  printf '%s\n' 'deb http://ftp.debian.org/debian buster main contrib' 'deb http://ftp.debian.org/debian buster-updates main contrib' 'deb http://security.debian.org buster/updates main contrib' 'deb http://download.proxmox.com/debian/pve buster pve-no-subscription' >"$APT_ETC/sources.list"
  echo '# deb https://enterprise.proxmox.com/debian/pve buster pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
  echo buster-index >"$APT_LISTS/ftp.debian.org_debian_dists_buster_main_binary-amd64_Packages"
  cp -a "$APT_ETC" "$D/asli"; cp -a "$APT_LISTS" "$D/lists.asli"
  PKG=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1); CAND=([pve-manager]=7.4-19 [proxmox-ve]=7.4-1)
  WARNS=(); BLOCKS=(); WRITTEN_FILES=(); REPO_DIRTY=0; NOOUT_THIS_RUN=0; SNAP_THIS_RUN=""; DEBIAN_ARCHIVE=0
  PVE_MAJOR=6; TARGET=7; OS_CODENAME=buster; REPO_MODE=no-subscription; CEPH_HC=0; CEPH_REPO_REL=""
  STAGE=major; STAGE_ID=ke-pve7; STAGE_NAME="Upgrade Proxmox VE 6 -> 7 (Debian buster -> bullseye)"
  printf '%s\n' 'Inst pve-manager [6.4-15] (7.4-19 Proxmox:7.4/stable [amd64])' 'Inst proxmox-ve [6.4-1] (7.4-1 Proxmox [all])' 'Remv libold1 [1.0]' >"$SIM"
}
same_as_original() { diff -r "$APT_ETC" "$D/asli" >/dev/null; }
same_lists() { diff -r "$APT_LISTS" "$D/lists.asli" >/dev/null; }
run_stage() { ( stage_major ) >"$D/out.txt" 2>&1; echo $? >"$D/rc"; }

# M1: repo baru memberi kandidat versi 6 (repo salah) -> batal, repo dan indeks buster kembali persis
setup M1; CAND=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1)
run_stage
t "M1: dibatalkan karena kandidat bukan 7" 'grep -q "Kandidat proxmox-ve = .6.4-1., bukan versi 7" "$D/out.txt"'
t "M1: repo kembali persis seperti semula" 'same_as_original'
t "M1: indeks paket buster kembali persis" 'same_lists && grep -q "indeks paket buster kembali" "$D/out.txt"'
t "M1: tidak ada unduhan/pemasangan" '! grep -Eq "download-only|-y dist-upgrade" "$CALLS"'
t "M1: exit 1" '[ "$(cat "$D/rc")" = 1 ]'

# M2: mirror Debian menolak bullseye -> batal dengan saran --debian-arsip, repo kembali
setup M2; UPD_RC=100
printf '%s\n' 'Err:2 http://ftp.debian.org/debian bullseye Release' '  404  Not Found' "E: The repository 'http://ftp.debian.org/debian bullseye Release' does not have a Release file." >"$UPD"
run_stage
t "M2: dibatalkan dengan saran --debian-arsip" 'grep -q "jalankan lagi dengan --debian-arsip" "$D/out.txt"'
t "M2: repo dan indeks kembali" 'same_as_original && same_lists'

# M3: simulasi akan menghapus proxmox-ve -> batal
setup M3; printf '%s\n' 'Inst pve-manager [6.4-15] (7.4-19 Proxmox:7.4/stable [amd64])' 'Remv proxmox-ve [6.4-1]' >"$SIM"
run_stage
t "M3: dibatalkan karena paket inti dihapus" 'grep -q "MENGHAPUS paket inti: proxmox-ve" "$D/out.txt"'
t "M3: repo dan indeks kembali" 'same_as_original && same_lists'
t "M3: tidak ada unduhan" '! grep -q "download-only" "$CALLS"'

# M4: pengguna tidak mengetik frasa terakhir -> batal
setup M4; ANSWER_PHRASE=0
ask_phrase() { case "$2" in "SUDAH BACKUP") return 0 ;; *) [ "$ANSWER_PHRASE" = 1 ] ;; esac; }
run_stage
t "M4: dibatalkan pengguna" 'grep -q "Dibatalkan:.* dibatalkan" "$D/out.txt"'
t "M4: repo dan indeks kembali" 'same_as_original && same_lists'
ask_phrase() { [ "$ANSWER_PHRASE" = 1 ]; }

# M5: unduhan gagal -> batal, belum ada pemasangan
setup M5; DL_RC=100
run_stage
t "M5: dibatalkan karena unduhan gagal" 'grep -q "Unduhan paket gagal" "$D/out.txt"'
t "M5: repo dan indeks kembali" 'same_as_original && same_lists'
t "M5: pemasangan tidak dijalankan" '[ "$(grep -c "dist-upgrade" "$CALLS")" -eq 2 ]'

# M6: jalur sukses no-subscription
setup M6
run_stage
t "M6: unduh dulu, lalu pasang" '[ "$(grep -E "download-only|-y dist-upgrade" "$CALLS" | head -n 1 | grep -c download-only)" = 1 ] && grep -q "force-confold -y dist-upgrade" "$CALLS"'
t "M6: kunci bullseye dipastikan sebelum repo diganti" '[ "$(grep -nE "ensure_key|update" "$CALLS" | head -n 1 | grep -c ensure_key)" = 1 ]'
t "M6: Debian sekarang bullseye, security bullseye-security" 'grep -qx "deb http://ftp.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://ftp.debian.org/debian bullseye-updates main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://security.debian.org bullseye-security main contrib" "$APT_ETC/sources.list"'
t "M6: repo pve buster dikomentari, no-subscription bullseye ditulis" 'grep -q "^# \[dinonaktifkan upgrade-proxmox .*\] deb http://download.proxmox.com/debian/pve buster" "$APT_ETC/sources.list" && grep -qx "deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription" "$APT_ETC/sources.list.d/pve-no-subscription.list"'
t "M6: indeks buster disimpan di backup" '[ -f "$D/bk/apt-lists/ftp.debian.org_debian_dists_buster_main_binary-amd64_Packages" ]'
t "M6: selama paket dipasang state sudah GAGAL-ke-pve7 (aman bila terputus)" 'grep -qx "LAST_STAGE=GAGAL-ke-pve7" "$D/state-saat-pasang"'
t "M6: state mencatat tahap dan perlu reboot" 'grep -qx "LAST_STAGE=ke-pve7" "$STATE_FILE" && grep -qx "REBOOT_NEEDED=1" "$STATE_FILE"'
t "M6: pesan selesai, reboot, dan lanjut ke pve-7-ke-9" 'grep -q "Selesai terpasang: Proxmox VE 7" "$D/out.txt" && grep -q "Reboot sambil memantau" "$D/out.txt" && grep -q "pve-7-ke-9/upgrade-proxmox.sh" "$D/out.txt"'
t "M6: daftar paket yang dihapus ditampilkan" 'grep -q "Dihapus: libold1" "$D/out.txt"'
t "M6: exit 0" '[ "$(cat "$D/rc")" = 0 ]'

# M7: enterprise + Ceph hyper-converged
setup M7; REPO_MODE=enterprise; CEPH_HC=1
echo 'deb http://download.proxmox.com/debian/ceph-octopus buster main' >"$APT_ETC/sources.list.d/ceph.list"
run_stage
t "M7: enterprise bullseye ditulis" 'grep -qx "deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise" "$APT_ETC/sources.list.d/pve-enterprise.list"'
t "M7: Ceph Octopus bullseye dari download.proxmox.com" 'grep -qx "deb http://download.proxmox.com/debian/ceph-octopus bullseye main" "$APT_ETC/sources.list.d/ceph.list"'
t "M7: ceph.list buster lama disimpan di backup" 'grep -q "ceph-octopus buster" "$D/bk/dipindahkan/ceph.list"'
t "M7: selesai 7" 'grep -q "Selesai terpasang: Proxmox VE 7" "$D/out.txt"'

# M8: noout dipasang tahap ini lalu dibatalkan -> ditawari hapus noout, snapshot diingatkan
setup M8; CAND=([pve-manager]=6.4-15 [proxmox-ve]=6.4-1)
maybe_noout() { NOOUT_THIS_RUN=1; }
snapshot_root() { SNAP_THIS_RUN="pve/root-pra-upgrade-x"; SNAP_RM="lvremove pve/root-pra-upgrade-x"; }
ceph() { echo "ceph $*" >>"$CALLS"; return 0; }
run_stage
t "M8: noout dihapus setelah batal" 'grep -q "ceph osd unset noout" "$CALLS" && grep -q "noout dihapus" "$D/out.txt"'
t "M8: snapshot yang tertinggal disebutkan" 'grep -q "Snapshot root dari tahap ini masih ada: pve/root-pra-upgrade-x (hapus bila tidak perlu: lvremove pve/root-pra-upgrade-x)" "$D/out.txt"'
t "M8: repo tetap dipulihkan" 'same_as_original'
maybe_noout() { :; }; snapshot_root() { :; }; unset -f ceph

# M9: kunci bullseye tidak tersedia -> batal sebelum repo disentuh
setup M9; KEY_OK=0
run_stage
t "M9: dibatalkan karena kunci" 'grep -q "Kunci repo Proxmox untuk bullseye tidak tersedia" "$D/out.txt"'
t "M9: repo tidak pernah diubah, apt update tidak dijalankan" 'same_as_original && ! grep -q "update" "$CALLS"'

# M10: --debian-arsip
setup M10; DEBIAN_ARCHIVE=1
run_stage
t "M10: Debian bullseye ke archive.debian.org" 'grep -qx "deb http://archive.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://archive.debian.org/debian-security bullseye-security main contrib" "$APT_ETC/sources.list"'
t "M10: selesai 7" 'grep -q "Selesai terpasang: Proxmox VE 7" "$D/out.txt"'

# M11: pemasangan gagal di tengah -> state GAGAL, repo bullseye TIDAK dikembalikan ke buster
setup M11; INST_RC=100
run_stage
t "M11: state GAGAL-ke-pve7 dan langkah pemulihan ditampilkan" 'grep -qx "LAST_STAGE=GAGAL-ke-pve7" "$STATE_FILE" && grep -q "JANGAN reboot dulu" "$D/out.txt"'
t "M11: repo tetap bullseye (tidak dicampur kembali ke buster)" 'grep -qx "deb http://ftp.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && ! grep -q "Memulihkan repo" "$D/out.txt"'
t "M11: exit 1" '[ "$(cat "$D/rc")" = 1 ]'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || for m in M1 M2 M3 M4 M5 M6 M7 M8 M9 M10 M11; do echo "--- $m ---"; tail -n 25 "$ROOT/$m/out.txt" 2>/dev/null; done
if [ "${TAMPILKAN_CONTOH:-0}" = 1 ]; then echo; echo "########## contoh keluaran M6 ##########"; cat "$ROOT/M6/out.txt"; fi
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
