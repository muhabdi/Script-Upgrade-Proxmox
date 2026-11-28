#!/usr/bin/env bash
# Uji unit fungsi repo/parsing upgrade-proxmox.sh di fixture tiruan (tanpa root, tanpa Proxmox).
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
  mkdir -p "$APT_ETC/sources.list.d" "$BK" "$TMPD"; WRITTEN_FILES=(); BLOCKS=(); WARNS=()
}
cls_of() { awk -F'\t' -v u="$1" '$5 == u { print $4; exit }' "$REPO_TABLE"; }

# ---------- A: PVE 7 no-subscription + ceph quincy + repo pihak ketiga ----------
setup A
printf '%s\n' \
  'deb http://ftp.debian.org/debian bullseye main contrib' \
  'deb http://ftp.debian.org/debian bullseye-updates main contrib' \
  '# security updates' \
  'deb http://security.debian.org bullseye-security main contrib' \
  'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo '# deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
echo 'deb http://download.proxmox.com/debian/ceph-quincy bullseye main' >"$APT_ETC/sources.list.d/ceph.list"
echo 'deb [arch=amd64 signed-by=/usr/share/keyrings/zabbix.gpg] https://repo.zabbix.com/zabbix/6.0/debian bullseye main' >"$APT_ETC/sources.list.d/zabbix.list"
printf '%s\n' 'Types: deb' 'URIs: https://download.docker.com/linux/debian' 'Suites: bullseye' 'Components: stable' 'Signed-By: /etc/apt/keyrings/docker.asc' >"$APT_ETC/sources.list.d/docker.sources"
echo 'deb http://deb.debian.org/debian bullseye-backports main' >"$APT_ETC/sources.list.d/backports.list"
scan_repos bullseye
check "A: 7 entri .list + 1 .sources terbaca" '[ "$(wc -l <"$REPO_TABLE")" -eq 8 ]'
check "A: ftp.debian.org = debian" '[ "$(cls_of http://ftp.debian.org/debian)" = debian ]'
check "A: security.debian.org tanpa path = debian" '[ "$(cls_of http://security.debian.org)" = debian ]'
check "A: pve no-sub = pve" '[ "$(cls_of http://download.proxmox.com/debian/pve)" = pve ]'
check "A: ceph-quincy = ceph" '[ "$(cls_of http://download.proxmox.com/debian/ceph-quincy)" = ceph ]'
check "A: zabbix (path .../debian, komponen main) = lain" '[ "$(cls_of https://repo.zabbix.com/zabbix/6.0/debian)" = lain ]'
check "A: docker deb822 = lain" '[ "$(cls_of https://download.docker.com/linux/debian)" = lain ]'
check "A: backports = debian-backports" '[ "$(cls_of http://deb.debian.org/debian)" = debian-backports ]'
OS_CODENAME=bullseye; STAGE=major; PVE_COMPS="pve-no-subscription"
repo_rules >"$TMPD/rules.out"
check "A: tahap major diblokir karena pihak ketiga/backports" '[ ${#BLOCKS[@]} -ge 1 ] && grep -q zabbix "$TMPD/rules.out" && grep -q docker "$TMPD/rules.out" && grep -q backports "$TMPD/rules.out"'
BLOCKS=(); STAGE=minor; repo_rules >/dev/null
check "A: tahap minor hanya PERHATIAN untuk pihak ketiga" '[ ${#BLOCKS[@]} -eq 0 ] && [ ${#WARNS[@]} -eq 1 ]'

# ---------- B: PVE 7 -> 8 (no-subscription), tanpa pihak ketiga ----------
setup B
printf '%s\n' \
  'deb http://ftp.debian.org/debian bullseye main contrib non-free' \
  'deb http://ftp.debian.org/debian bullseye-updates main contrib' \
  '# security updates' \
  'deb http://security.debian.org bullseye-security main contrib' \
  'deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription' >"$APT_ETC/sources.list"
echo '# deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
echo 'deb http://download.proxmox.com/debian/ceph-quincy bullseye main' >"$APT_ETC/sources.list.d/ceph.list"
cp -a "$APT_ETC" "$BK/apt"
rewrite_repos bullseye bookworm major >/dev/null
write_proxmox_repos bookworm no-subscription quincy 1 >/dev/null
check "B: debian main jadi bookworm + non-free-firmware" 'grep -qx "deb http://ftp.debian.org/debian bookworm main contrib non-free non-free-firmware" "$APT_ETC/sources.list"'
check "B: updates jadi bookworm-updates" 'grep -qx "deb http://ftp.debian.org/debian bookworm-updates main contrib" "$APT_ETC/sources.list"'
check "B: security jadi bookworm-security" 'grep -qx "deb http://security.debian.org bookworm-security main contrib" "$APT_ETC/sources.list"'
check "B: baris pve lama dikomentari" 'grep -q "^# \[dinonaktifkan upgrade-proxmox .*\] deb http://download.proxmox.com/debian/pve bullseye" "$APT_ETC/sources.list"'
check "B: komentar di sources.list tetap" 'grep -qx "# security updates" "$APT_ETC/sources.list"'
check "B: ceph.list lama dipindah ke backup" '[ -f "$BK/dipindahkan/ceph.list" ] && grep -q bullseye "$BK/dipindahkan/ceph.list"'
check "B: pve-no-subscription.list bookworm ditulis" 'grep -qx "deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription" "$APT_ETC/sources.list.d/pve-no-subscription.list"'
check "B: ceph.list quincy bookworm no-subscription" 'grep -qx "deb http://download.proxmox.com/debian/ceph-quincy bookworm no-subscription" "$APT_ETC/sources.list.d/ceph.list"'
check "B: pve-enterprise.list (komentar) tidak disentuh" 'cmp -s "$APT_ETC/sources.list.d/pve-enterprise.list" "$BK/apt/sources.list.d/pve-enterprise.list"'
check "B: tidak ada lagi kata bullseye di entri aktif" '! grep -rh "^deb" "$APT_ETC" | grep -q bullseye'
scan_repos bookworm
check "B: hasil akhir hanya debian/pve/ceph" '[ -z "$(awk -F"\t" "\$4 != \"debian\" && \$4 != \"pve\" && \$4 != \"ceph\"" "$REPO_TABLE")" ] && [ "$(wc -l <"$REPO_TABLE")" -eq 5 ]'
check "B: WRITTEN_FILES tercatat (bukan subshell)" '[ ${#WRITTEN_FILES[@]} -eq 2 ]'
restore_repos "$BK" >/dev/null
check "B: restore mengembalikan sources.list persis" 'cmp -s "$APT_ETC/sources.list" "$BK/apt/sources.list"'
check "B: restore mengembalikan ceph.list lama" 'cmp -s "$APT_ETC/sources.list.d/ceph.list" "$BK/apt/sources.list.d/ceph.list"'
check "B: restore tidak menyisakan file baru" '[ ! -e "$APT_ETC/sources.list.d/pve-no-subscription.list" ]'

# ---------- C: enterprise, file pve-enterprise.list hanya komentar ----------
setup C
echo 'deb http://deb.debian.org/debian bullseye main' >"$APT_ETC/sources.list"
echo '# deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
rewrite_repos bullseye bookworm major >/dev/null
write_proxmox_repos bookworm enterprise "" 1 >/dev/null
check "C: enterprise bookworm ditulis walau file lama hanya komentar" 'grep -qx "deb https://enterprise.proxmox.com/debian/pve bookworm pve-enterprise" "$APT_ETC/sources.list.d/pve-enterprise.list"'
check "C: file komentar lama disimpan di backup" '[ -f "$BK/dipindahkan/pve-enterprise.list" ]'
echo 'deb http://example.org/x bookworm main' >"$APT_ETC/sources.list.d/ceph.list"
write_proxmox_repos bookworm enterprise quincy 0 >/dev/null 2>&1; rc=$?
check "C: menolak menimpa file berisi repo aktif" '[ $rc -ne 0 ] && grep -q example.org "$APT_ETC/sources.list.d/ceph.list"'

# ---------- D: PVE 8 -> 9 (deb822) ----------
setup D
printf '%s\n' 'deb http://ftp.debian.org/debian bookworm main contrib' 'deb http://ftp.debian.org/debian bookworm-updates main contrib' 'deb http://security.debian.org bookworm-security main contrib' >"$APT_ETC/sources.list"
echo 'deb http://download.proxmox.com/debian/pve bookworm pve-no-subscription' >"$APT_ETC/sources.list.d/pve-install-repo.list"
echo 'deb https://enterprise.proxmox.com/debian/ceph-squid bookworm enterprise' >"$APT_ETC/sources.list.d/ceph.list"
printf '%s\n' 'Types: deb' 'URIs: http://deb.debian.org/debian' 'Suites: bookworm-backports' 'Components: main' 'Enabled: no' >"$APT_ETC/sources.list.d/off.sources"
SIGNED_BY=/usr/share/keyrings/proxmox-archive-keyring.gpg
scan_repos bookworm
check "D: stanza Enabled: no diabaikan" '! grep -q off.sources "$REPO_TABLE"'
rewrite_repos bookworm trixie major >/dev/null
write_proxmox_repos trixie no-subscription squid 1 >/dev/null
check "D: Debian .list jadi trixie" 'grep -qx "deb http://ftp.debian.org/debian trixie main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://security.debian.org trixie-security main contrib" "$APT_ETC/sources.list"'
check "D: pve-install-repo.list dan ceph.list dipindah" '[ -f "$BK/dipindahkan/pve-install-repo.list" ] && [ -f "$BK/dipindahkan/ceph.list" ]'
check "D: proxmox.sources sesuai wiki" 'grep -qx "URIs: http://download.proxmox.com/debian/pve" "$APT_ETC/sources.list.d/proxmox.sources" && grep -qx "Suites: trixie" "$APT_ETC/sources.list.d/proxmox.sources" && grep -qx "Components: pve-no-subscription" "$APT_ETC/sources.list.d/proxmox.sources" && grep -qx "Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg" "$APT_ETC/sources.list.d/proxmox.sources"'
check "D: ceph.sources squid no-subscription" 'grep -qx "URIs: http://download.proxmox.com/debian/ceph-squid" "$APT_ETC/sources.list.d/ceph.sources" && grep -qx "Components: no-subscription" "$APT_ETC/sources.list.d/ceph.sources"'
scan_repos trixie
check "D: hasil scan trixie: 3 debian, 1 pve, 1 ceph" '[ "$(awk -F"\t" "{print \$4}" "$REPO_TABLE" | sort | tr "\n" " ")" = "ceph debian debian debian pve " ]'
set_signed_by /etc/apt/keyrings/x.gpg
check "D: set_signed_by mengganti di file yang ditulis" 'grep -qx "Signed-By: /etc/apt/keyrings/x.gpg" "$APT_ETC/sources.list.d/proxmox.sources" && grep -qx "Signed-By: /etc/apt/keyrings/x.gpg" "$APT_ETC/sources.list.d/ceph.sources"'

# ---------- E: fix enterprise -> no-subscription (rilis sama) ----------
setup E
echo 'deb http://ftp.debian.org/debian bullseye main contrib' >"$APT_ETC/sources.list"
echo 'deb https://enterprise.proxmox.com/debian/pve bullseye pve-enterprise' >"$APT_ETC/sources.list.d/pve-enterprise.list"
rewrite_repos bullseye bullseye fix >/dev/null
scan_repos bullseye
check "E: enterprise dinonaktifkan dan file dipindah" '[ -f "$BK/dipindahkan/pve-enterprise.list" ] && ! grep -q enterprise "$REPO_TABLE"'
check "E: Debian tidak berubah" 'grep -qx "deb http://ftp.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list"'
write_proxmox_repos bullseye no-subscription "" 1 >/dev/null
check "E: no-subscription bullseye ditulis" 'grep -qx "deb http://download.proxmox.com/debian/pve bullseye pve-no-subscription" "$APT_ETC/sources.list.d/pve-no-subscription.list"'

# ---------- F: arsip Debian bullseye, lalu major kembali ke deb.debian.org ----------
setup F
printf '%s\n' 'deb http://ftp.debian.org/debian bullseye main contrib' 'deb http://ftp.debian.org/debian bullseye-updates main contrib' 'deb http://security.debian.org/debian-security bullseye-security main contrib' >"$APT_ETC/sources.list"
rewrite_repos bullseye bullseye archive >/dev/null
check "F: main ke archive.debian.org/debian" 'grep -qx "deb http://archive.debian.org/debian bullseye main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://archive.debian.org/debian bullseye-updates main contrib" "$APT_ETC/sources.list"'
check "F: security ke archive.debian.org/debian-security" 'grep -qx "deb http://archive.debian.org/debian-security bullseye-security main contrib" "$APT_ETC/sources.list"'
scan_repos bullseye
check "F: entri arsip tetap dikenali sebagai debian" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 3 ]'
rewrite_repos bullseye bookworm major >/dev/null
check "F: major dari arsip kembali ke deb.debian.org / security.debian.org" 'grep -qx "deb http://deb.debian.org/debian bookworm main contrib" "$APT_ETC/sources.list" && grep -qx "deb http://security.debian.org/debian-security bookworm-security main contrib" "$APT_ETC/sources.list"'

# ---------- G: Debian dalam format deb822 ----------
setup G
printf '%s\n' 'Types: deb deb-src' 'URIs: http://deb.debian.org/debian/' 'Suites: bookworm bookworm-updates' 'Components: main contrib non-free-firmware' 'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' '' 'Types: deb' 'URIs: http://security.debian.org/debian-security/' 'Suites: bookworm-security' 'Components: main contrib non-free-firmware' >"$APT_ETC/sources.list.d/debian.sources"
scan_repos bookworm
check "G: deb822 dua stanza = 3 entri debian" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 3 ]'
rewrite_repos bookworm trixie major >/dev/null
check "G: Suites deb822 jadi trixie" 'grep -qx "Suites: trixie trixie-updates" "$APT_ETC/sources.list.d/debian.sources" && grep -qx "Suites: trixie-security" "$APT_ETC/sources.list.d/debian.sources"'

# ---------- H: deb822 campuran Debian + Proxmox diblokir ----------
setup H
printf '%s\n' 'Types: deb' 'URIs: http://deb.debian.org/debian' 'Suites: bookworm' 'Components: main' '' 'Types: deb' 'URIs: http://download.proxmox.com/debian/pve' 'Suites: bookworm' 'Components: pve-no-subscription' >"$APT_ETC/sources.list.d/campur.sources"
echo 'deb http://deb.debian.org/debian bookworm main' >"$APT_ETC/sources.list"
scan_repos bookworm; OS_CODENAME=bookworm; STAGE=major; PVE_COMPS="pve-no-subscription"
repo_rules >"$TMPD/rules.out"
check "H: file .sources campuran diblokir" 'grep -q "mencampur" "$TMPD/rules.out"'

# ---------- I: parsing simulasi apt dan ringkasan checker ----------
setup I
printf '%s\n' 'Inst pve-manager [7.4-17] (8.4.14 Proxmox:8.4/stable [amd64])' 'Inst proxmox-ve [7.2-1] (8.4.0 Proxmox [all])' 'Remv libfoo1:amd64 [1.0]' 'Remv corosync [3.1.7-pve1]' 'Conf pve-manager (8.4.14)' >"$TMPD/sim.txt"
SIM_INST=$(grep -c '^Inst ' "$TMPD/sim.txt"); SIM_REMOVED=$(awk '/^Remv / { sub(/:.*/, "", $2); print $2 }' "$TMPD/sim.txt" | tr '\n' ' ')
CEPH_HC=0
check "I: paket inti yang dihapus terdeteksi (corosync), libfoo1 tidak" '[ "$(critical_removed)" = "corosync " ]'
TARGET=8
check "I: pola 'pve-manager naik ke 8' cocok" 'grep -q "^Inst pve-manager .*(${TARGET}\." "$TMPD/sim.txt"'
TARGET=9
check "I: pola tidak salah cocok untuk 9" '! grep -q "^Inst pve-manager .*(${TARGET}\." "$TMPD/sim.txt"'
printf '%s\n' '= SUMMARY =' '' 'TOTAL:    41' 'PASSED:   35' 'SKIPPED:  4' 'WARNINGS: 2' 'FAILURES: 0' >"$TMPD/chk.txt"
check "I: ringkasan checker terbaca" '[ "$(awk "/^FAILURES:/ { v = \$2 } END { print v }" "$TMPD/chk.txt")" = 0 ] && [ "$(awk "/^WARNINGS:/ { v = \$2 } END { print v }" "$TMPD/chk.txt")" = 2 ]'

# ---------- J: deteksi error apt update ----------
setup J
printf '%s\n' 'Hit:1 http://ftp.debian.org/debian bullseye InRelease' 'Err:4 https://enterprise.proxmox.com/debian/pve bullseye InRelease' '  401  Unauthorized [IP: 1.2.3.4 443]' 'E: Failed to fetch https://enterprise.proxmox.com/debian/pve/dists/bullseye/InRelease  401  Unauthorized [IP: 1.2.3.4 443]' "E: The repository 'https://enterprise.proxmox.com/debian/pve bullseye InRelease' is not signed." 'N: Updating from such a repository cannot be done securely.' >"$TMPD/u1.log"
other=$(apt_errors "$TMPD/u1.log" | grep -v 'enterprise\.proxmox\.com' | grep -Ev 'debian\.org.*bullseye' | grep -v 'Some index files failed to download')
check "J: error enterprise terdeteksi, tanpa error lain" 'apt_errors "$TMPD/u1.log" | grep -q enterprise && [ -z "$other" ]'
printf '%s\n' 'Err:2 http://deb.debian.org/debian bullseye Release' '  404  Not Found [IP: 1.2.3.4 80]' "E: The repository 'http://deb.debian.org/debian bullseye Release' does not have a Release file." >"$TMPD/u2.log"
check "J: bullseye diarsipkan terdeteksi" 'apt_errors "$TMPD/u2.log" | grep -Eq "debian\.org.*bullseye.*(404|Not Found|does not have a Release file)"'
printf '%s\n' 'Hit:1 http://ftp.debian.org/debian bookworm InRelease' 'Reading package lists...' 'N: Repository changed its non-free component value' >"$TMPD/u3.log"
check "J: log bersih tidak dianggap error" '[ -z "$(apt_errors "$TMPD/u3.log")" ]'
printf '%s\n' 'W: GPG error: http://download.proxmox.com/debian/pve trixie InRelease: The following signatures could not be verified because the public key is not available: NO_PUBKEY 1140AF8F639E0C39' >"$TMPD/u4.log"
check "J: NO_PUBKEY proxmox dikenali untuk percobaan kunci cadangan" 'apt_errors "$TMPD/u4.log" | grep "proxmox\.com" | grep -Eq "NO_PUBKEY|GPG error|not signed"'

# ---------- K: state ----------
setup K
STATE_FILE="$ROOT/K/state"
state_set A 1; state_set B "x=y z"; state_set A 2
check "K: state_set menimpa kunci, nilai boleh berisi =" '[ "$(state_get A)" = 2 ] && [ "$(state_get B)" = "x=y z" ] && [ "$(grep -c "^A=" "$STATE_FILE")" -eq 1 ]'
check "K: kunci yang tidak ada = kosong" '[ -z "$(state_get ZZ)" ]'

# ---------- M: temuan review ----------
setup M
printf '%s\n' 'Types: deb' 'URIs: http://download.proxmox.com/debian/pve' 'Suites: trixie' 'Components: pve-no-subscription' 'Enabled: false' >"$APT_ETC/sources.list.d/proxmox.sources"
echo 'deb http://deb.debian.org/debian bookworm main' >"$APT_ETC/sources.list"
scan_repos bookworm
check "M: stanza Enabled: false diabaikan" '! grep -q proxmox.sources "$REPO_TABLE"'
check "M: file Enabled: false dianggap tanpa entri aktif" '! file_has_entries "$APT_ETC/sources.list.d/proxmox.sources"'
apt-get() { printf '%s\n' 'Inst pve-manager [8.4.14] (8.4.16 Proxmox [amd64])' 'Purg proxmox-ve [8.4.0]' 'Purg libx1:amd64 [1]'; }
simulate "$TMPD/sim.txt"; CEPH_HC=0
check "M: baris Purg dihitung sebagai penghapusan" '[ "$SIM_REMV" -eq 2 ]'
check "M: Purg proxmox-ve terdeteksi sebagai paket inti" '[ "$(critical_removed)" = "proxmox-ve " ]'
unset -f apt-get
printf '%s\n' 'deb http://deb.debian.org/debian bookworm main' 'deb http://download.proxmox.com/debian/pve trixie pve-no-subscription' 'deb http://deb.debian.org/debian stable main' >"$APT_ETC/sources.list"
rm -f "$APT_ETC/sources.list.d/proxmox.sources"
scan_repos bookworm; OS_CODENAME=bookworm; STAGE=minor; PVE_COMPS=pve-no-subscription; BLOCKS=()
repo_rules >"$TMPD/rules.out"
check "M: tahap minor diblokir bila repo pve untuk rilis lain" 'grep -q "bukan untuk rilis yang terpasang" "$TMPD/rules.out" && grep -q "pve: http://download.proxmox.com/debian/pve trixie" "$TMPD/rules.out"'
check "M: suite Debian 'stable' ikut diblokir" 'grep -q "debian-lain: http://deb.debian.org/debian stable" "$TMPD/rules.out" && [ ${#BLOCKS[@]} -ge 1 ]'
printf '%s\n' 'Error: The repository '"'"'http://download.proxmox.com/debian/pve trixie InRelease'"'"' is no longer signed.' 'Warning: GPG error: http://x trixie InRelease: EXPKEYSIG' 'Notice: Some notice' >"$TMPD/u5.log"
check "M: awalan apt 3.0 (Error:/Warning:) dikenali, Notice: tidak" '[ "$(apt_errors "$TMPD/u5.log" | wc -l)" -eq 2 ]'

# ---------- L: versi ----------
check "L: major_of 7.4-3 = 7" '[ "$(major_of 7.4-3)" = 7 ]'
check "L: major_of 8.4.14 = 8" '[ "$(major_of 8.4.14)" = 8 ]'

# ---------- N: perbaikan dari review (sama dengan pve-6-ke-7) ----------
setup N
declare -A PKG
dpkg-query() { local p="${!#}"; [ -n "${PKG[$p]:-}" ] && printf 'ii  %s\n' "${PKG[$p]}"; }
dpkg() { case "$1" in --audit) printf '%s' "${STUB_AUDIT:-}" ;; esac; }
timeout() { shift; "$@"; }
STUB_AUDIT=$'The following packages are missing the md5sums control file in their\ndatabase, they need to be reinstalled:\n vendor-tool          Vendor tool\n\n'
check "N: dpkg --audit hanya md5sums yang hilang = bukan masalah" '[ -z "$(dpkg_audit_problems)" ]'
STUB_AUDIT="$STUB_AUDIT"$'The following packages are only half configured, probably due to problems\nconfiguring them the first time.\n pve-manager          The Proxmox Virtual Environment\n'
check "N: paket setengah terkonfigurasi tetap dilaporkan" 'dpkg_audit_problems | grep -q "half configured" && ! dpkg_audit_problems | grep -q md5sums'
STUB_AUDIT=""
printf '%s\n' 'deb http://mirror.hetzner.com/debian/packages bookworm main contrib' 'deb http://mirror.hetzner.com/debian/security bookworm-security main' 'deb http://10.0.0.5:3142/deb.debian.org/debian bookworm main' 'deb https://repo.zabbix.com/zabbix/6.0/debian bookworm main' >"$APT_ETC/sources.list"
scan_repos bookworm
check "N: mirror Hetzner dan proxy apt-cacher-ng = debian, zabbix tetap lain" '[ "$(awk -F"\t" "\$4 == \"debian\"" "$REPO_TABLE" | wc -l)" -eq 3 ] && [ "$(cls_of https://repo.zabbix.com/zabbix/6.0/debian)" = lain ]'
STATE_FILE="$ROOT/N/state"; PROC_STAT="$ROOT/N/stat"; echo 'btime 2000' >"$PROC_STAT"
nk_def=$(declare -f newest_kernel)
KV=6.8.12-4-pve; RUN=6.8.12-1-pve; CT=3000; STUB_PBT=""
newest_kernel() { echo "$KV"; }
uname() { case "$1" in -r) echo "$RUN" ;; *) command uname "$@" ;; esac; }
proxmox-boot-tool() { echo "$STUB_PBT"; }
stat() { echo "$CT"; }
rp() { WARNS=(); reboot_pending >/dev/null; RC=$?; }
rp; check "N: kernel baru dipasang setelah boot terakhir = perlu reboot" '[ $RC -eq 0 ]'
CT=1000; rp; check "N: kernel baru sudah ada sebelum boot (disengaja) = PERHATIAN saja" '[ $RC -ne 0 ] && [ ${#WARNS[@]} -eq 1 ]'
CT=3000; STUB_PBT=$'Manually selected kernels:\nNone.\n\nPinned kernel:\n6.8.12-1-pve'; rp
check "N: kernel di-pin = PERHATIAN saja" '[ $RC -ne 0 ] && [ ${#WARNS[@]} -eq 1 ]'
unset -f uname proxmox-boot-tool stat; eval "$nk_def"
CEPH_HC=1
ls() { echo ceph-0; }
ceph() { case "$1 $2" in "osd dump") echo "epoch 1"; echo "flags noout,sortbitwise"; for i in $(seq 1 3000); do echo "osd.$i up in weight 1"; done ;; esac; }
ask_def=$(declare -f ask_yn); ask_yn() { echo tanya >>"$TMPD/ask"; return 1; }
maybe_noout >"$TMPD/q.out"
check "N: noout aktif terdeteksi walau keluaran ceph panjang" 'grep -q "sudah aktif" "$TMPD/q.out" && [ ! -e "$TMPD/ask" ]'
unset -f ls ceph; eval "$ask_def"; CEPH_HC=0
SYS_NET="$ROOT/N/net"; mkdir -p "$SYS_NET/eno2/bonding_slave"; echo 'aa:aa:aa:aa:aa:01' >"$SYS_NET/eno2/address"; echo 'aa:aa:aa:aa:aa:02' >"$SYS_NET/eno2/bonding_slave/perm_hwaddr"
ip() { return 1; }
check "N: anggota bond memakai MAC aslinya" '[ "$(nic_mac eno2)" = aa:aa:aa:aa:aa:02 ]'
unset -f ip
PKG=(); SIM_REMOVED="ifupdown zfs-initramfs libfoo1"
check "N: ifupdown (yang dipakai) dan zfs-initramfs = paket inti" '[ "$(critical_removed)" = "ifupdown zfs-initramfs " ]'
PKG=([ifupdown2]=3.2.0-1+pmx9)
check "N: dengan ifupdown2, ifupdown lama boleh terhapus" '[ "$(critical_removed)" = "zfs-initramfs " ]'
STUB_UPD="$TMPD/u.log"; apt-get() { cat "$STUB_UPD"; return 100; }
echo "W: GPG error: http://deb.debian.org/debian bullseye InRelease: The following signatures couldn't be verified because the public key is not available: NO_PUBKEY 0E98404D386FA1D9" >"$STUB_UPD"
OS_CODENAME=bullseye; SUB_ACTIVE=0; DEBIAN_ARCHIVE=0; BLOCKS=(); WARNS=()
check_apt >"$TMPD/apt.out"
check "N: ID kunci berisi 404 bukan tanda mirror mengarsipkan bullseye; GPG error = BLOKIR" '[ "$APT_ERR_BULLSEYE" = 0 ] && [ ${#BLOCKS[@]} -eq 1 ] && grep -q "apt update error" "$TMPD/apt.out"'
printf '%s\n' 'Err:2 http://deb.debian.org/debian bullseye Release' '  404  Not Found [IP: 1.2.3.4 80]' "E: The repository 'http://deb.debian.org/debian bullseye Release' does not have a Release file." >"$STUB_UPD"
BLOCKS=(); WARNS=(); check_apt >"$TMPD/apt.out"
check "N: bullseye benar-benar diarsipkan = saran --debian-arsip, tanpa BLOKIR lain" '[ "$APT_ERR_BULLSEYE" = 1 ] && [ ${#BLOCKS[@]} -eq 1 ] && grep -q "Jalankan lagi dengan --debian-arsip" "$TMPD/apt.out"'
unset -f apt-get
mkdir -p "$BK/apt/sources.list.d"; echo 'deb http://deb.debian.org/debian bookworm main' >"$BK/apt/sources.list"
restore_repos "$BK" >/dev/null && restore_repos "$BK" >/dev/null
check "N: dua kali pulih dalam detik yang sama tidak bentrok (folder simpan unik)" '[ "$(ls -d "$BK"/apt-sebelum-pulih-* | wc -l)" -eq 2 ] && cmp -s "$APT_ETC/sources.list" "$BK/apt/sources.list"'
lsmod() { echo "Module Size Used by"; for i in $(seq 1 300); do echo "mod$i 16384 0"; done; echo "nvidia 100 0"; }
STAGE=major; TARGET=8; PVE_VER=7.4-20; ROOT_FREE_GB=20; HOLDS=""; NODE_VERS=(); NODE=pve1; PKG=([proxmox-ve]=7.4-1)
dpkg() { case "$1" in --compare-versions) return 1 ;; esac; }
mountpoint() { [ "$2" = /var ]; }
df() { echo "Filesystem 1024-blocks Used Available Capacity Mounted on"; echo "/dev/sdb1 10000000 9000000 1048576 90% /var"; }
BLOCKS=(); WARNS=(); stage_rules >"$TMPD/sr.out" 2>&1
check "N: modul nvidia terdeteksi walau keluaran lsmod panjang" 'grep -q "PERHATIAN.*Driver NVIDIA" "$TMPD/sr.out"'
check "N: /var terpisah dengan 1 GB kosong = BLOKIR di tahap major" 'grep -q "BLOKIR.*Ruang kosong /var" "$TMPD/sr.out"'
unset -f lsmod mountpoint df

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
