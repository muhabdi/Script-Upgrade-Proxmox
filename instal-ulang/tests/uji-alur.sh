#!/usr/bin/env bash
# Uji alur penuh inventaris-proxmox.sh pada node tiruan: 6 storage (lokal, LVM, disk USB, NFS, PBS, NFS mati) dan
# 8 VM/CT dengan semua kemungkinan status (AMAN, PERHATIAN, BELUM AMAN).
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/inventaris-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
if awk --version 2>/dev/null | grep -q 'GNU Awk'; then awk() { command awk --posix "$@"; }; fi
ROOT=$(mktemp -d)
PASS=0; FAIL=0
check() { if grep -Eq "$2" "$OUT_TXT"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }
check_not() { if grep -Eq "$2" "$OUT_TXT"; then FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; else PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; fi; }
t() { if eval "$2"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }

NOW=$(date -d '2026-11-30 12:00:00' +%s)
PVE_ETC="$ROOT/pve"
mkdir -p "$PVE_ETC/qemu-server" "$PVE_ETC/lxc" "$PVE_ETC/local" "$ROOT/vz/snippets" "$ROOT/usb" "$ROOT/files"
echo 'hook' >"$ROOT/vz/snippets/hook.pl"
cat >"$PVE_ETC/storage.cfg" <<EOF
dir: local
	path $ROOT/vz
	content iso,vztmpl,backup,snippets

lvmthin: local-lvm
	thinpool data
	vgname pve
	content rootdir,images

dir: usb-backup
	path $ROOT/usb
	content backup

nfs: nfs-backup
	export /backup
	path /mnt/pve/nfs-backup
	server 10.0.0.5
	content backup

pbs: pbs1
	datastore main
	server 10.0.0.6
	content backup

nfs: nfs-mati
	export /x
	path /mnt/pve/nfs-mati
	server 10.0.0.7
	content backup
EOF
printf '%s\n' 'name: web' 'hostpci0: 0000:01:00.0,pcie=1' 'scsi0: local-lvm:vm-100-disk-0,size=32G' 'scsi1: local-lvm:vm-100-disk-1,backup=0,size=500G' '' '[snap1]' 'scsi3: local-lvm:vm-100-snap,size=8G' >"$PVE_ETC/qemu-server/100.conf"
printf '%s\n' 'name: db' 'scsi0: local-lvm:vm-101-disk-0,size=64G' >"$PVE_ETC/qemu-server/101.conf"
printf '%s\n' 'name: lama' 'scsi0: local-lvm:vm-102-disk-0,size=16G' >"$PVE_ETC/qemu-server/102.conf"
printf '%s\n' 'name: arsip' 'scsi0: local-lvm:vm-103-disk-0,size=16G' >"$PVE_ETC/qemu-server/103.conf"
printf '%s\n' 'name: kosong' 'scsi0: local-lvm:vm-104-disk-0,size=16G' >"$PVE_ETC/qemu-server/104.conf"
printf '%s\n' 'name: bersih' 'scsi0: local-lvm:vm-105-disk-0,size=16G' >"$PVE_ETC/qemu-server/105.conf"
printf '%s\n' 'hostname: app' 'lxc.cgroup.devices.allow: c 10:200 rwm' 'mp0: local-lvm:vm-200-disk-1,mp=/data,size=100G' 'ostype: ubuntu' 'rootfs: local-lvm:vm-200-disk-0,size=8G' >"$PVE_ETC/lxc/200.conf"
printf '%s\n' 'hostname: dns' 'ostype: debian' 'rootfs: local-lvm:vm-201-disk-0,size=4G' >"$PVE_ETC/lxc/201.conf"
for f in vzdump-qemu-100-2026_11_29-01_00_00.vma.zst vzdump-lxc-200-2026_11_29-02_00_00.tar.zst vzdump-lxc-201-2026_11_29-02_10_00.tar.zst vzdump-qemu-105-2026_11_29-03_00_00.vma.zst; do echo OK >"$ROOT/files/$f"; done
echo RUSAK >"$ROOT/files/vzdump-qemu-103-2026_11_29-04_00_00.vma.zst"
lst() { tar -tzf "$1" >"$ROOT/daftar.txt" 2>/dev/null; grep -q "$2" "$ROOT/daftar.txt"; }   # tanpa "tar | grep -q" (SIGPIPE)

# ---- perintah tiruan ----
timeout() { shift; "$@"; }
id() { echo 0; }
uname() { case "$1" in -n) echo pve1.lan ;; *) command uname "$@" ;; esac; }
pveversion() { echo "pve-manager/6.2-4/9824574a (running kernel: 5.4.34-1-pve)"; }
findmnt() {
  case "${!#}" in
    /) echo "/dev/mapper/pve-root ext4" ;;
    "$ROOT/vz") echo "/dev/mapper/pve-root ext4" ;;
    "$ROOT/usb") echo "/dev/sdb1 ext4" ;;
  esac
}
lvs() { case "${!#}" in /dev/mapper/pve-root) echo "  pve" ;; esac; }
lsblk() { case "${!#}" in /dev/sdb1) echo sdb ;; esac; }
zpool() { [ "${1:-} ${2:-}" = "list -H" ] && echo tank; }
vzdump() { echo "  --compress <0 | 1 | gzip | lzo | zstd>"; }
qm() { [ "$1" = list ] && printf '%s\n' "      VMID NAME                 STATUS     MEM(MB)    BOOTDISK(GB) PID" \
  "       100 web                  running    2048              32.00 1234" "       101 db                   stopped    2048              64.00 0" \
  "       102 lama                 stopped    2048              16.00 0" "       103 arsip                stopped    2048              16.00 0" \
  "       104 kosong               stopped    2048              16.00 0" "       105 bersih               stopped    2048              16.00 0"; }
pct() {
  case "$1" in
    list) printf '%s\n' "VMID       Status     Lock         Name" "200        running                 app" "201        running                 dns" ;;
    exec) echo "pct exec $2" >>"$ROOT/pct-calls"
          case "$2" in 200) printf 'OS=Ubuntu 16.04.7 LTS\nSD=229\n' ;; 201) printf 'OS=Debian GNU/Linux 11 (bullseye)\nSD=247\n' ;; esac ;;
  esac
}
pvesm() { [ "$1" = path ] || return 1; case "$2" in pbs1:*) return 1 ;; *) echo "$ROOT/files/${2##*/}" ;; esac; }
zstd() { [ "$1" = -t ] && ! grep -q RUSAK "${!#}"; }
pvesh() {
  case "$2" in
    /nodes/pve1/storage) echo '[{"storage":"local","active":1},{"storage":"local-lvm","active":1},{"storage":"usb-backup","active":1},{"storage":"nfs-backup","active":1},{"storage":"pbs1","active":1},{"storage":"nfs-mati","active":0}]' ;;
    /nodes/pve1/storage/local/content) echo '[{"volid":"local:backup/vzdump-qemu-100-2026_11_25-01_00_00.vma.zst","size":900},{"volid":"local:backup/vzdump-qemu-101-2026_11_29-01_00_00.vma.zst","size":1000}]' ;;
    /nodes/pve1/storage/nfs-backup/content) echo '[{"volid":"nfs-backup:backup/vzdump-qemu-100-2026_11_29-01_00_00.vma.zst","size":1000},{"volid":"nfs-backup:backup/vzdump-lxc-200-2026_11_29-02_00_00.tar.zst","size":500},{"volid":"nfs-backup:backup/vzdump-lxc-201-2026_11_29-02_10_00.tar.zst","size":300},{"volid":"nfs-backup:backup/vzdump-qemu-105-2026_11_29-03_00_00.vma.zst","size":800}]' ;;
    /nodes/pve1/storage/pbs1/content) echo '[{"volid":"pbs1:backup/vm/102/2026-11-10T01:00:00Z","size":700,"vmid":102,"ctime":'"$(date -u -d '2026-11-10 01:00:00' +%s)"'}]' ;;
    /nodes/pve1/storage/usb-backup/content) echo '[{"volid":"usb-backup:backup/vzdump-qemu-103-2026_11_29-04_00_00.vma.zst","size":600}]' ;;
    /nodes/pve1/storage/nfs-mati/content) echo "TIDAK BOLEH DIPANGGIL" >>"$ROOT/salah" ;;
  esac
}
jalan() { OUT_TXT="$ROOT/keluaran-$1.txt"; shift; ( main --folder "$ROOT/hasil" "$@" ) >"$OUT_TXT" 2>&1; echo "exit=$?" >>"$OUT_TXT"; }

# ---------- Jalan 1: bawaan ----------
jalan 1
H=$(ls -d "$ROOT"/hasil/pve1-*/ | head -n 1); H=${H%/}
check "1: storage NFS mati ditandai, isinya tidak dibaca" 'nfs-mati \(nfs, isi: backup\): tidak aktif'
t "1: storage mati tidak dipanggil" '[ ! -e "$ROOT/salah" ]'
check "1: storage local di disk sistem" 'local \(dir, isi: iso,vztmpl,backup,snippets\): di disk sistem \(lvm:pve\)'
check "1: local-lvm (vgname pve) di disk sistem" 'local-lvm \(lvmthin.*di disk sistem'
check "1: storage disk USB bukan disk sistem" 'usb-backup .*di disk:sdb, bukan disk sistem'
check "1: NFS dan PBS di luar node" 'nfs-backup .*di luar node ini'
check "1: VM 100 = PERHATIAN (disk backup=0, PCI passthrough), backup NFS terbaru dipilih" 'PERHATIAN\] VM 100 \(web, running\)'
check "1: VM 100 memakai backup NFS, bukan backup lokal yang lebih lama" 'backup terbaru: nfs-backup:backup/vzdump-qemu-100-2026_11_29'
check "1: VM 100 disk backup=0 disebut" 'scsi1: local-lvm:vm-100-disk-1 \(500G\) dikecualikan dari backup'
check "1: VM 100 PCI passthrough disebut" 'hostpci0: PCI passthrough'
check_not "1: disk di bagian snapshot tidak dibaca" 'scsi3'
check "1: VM 101 = BELUM AMAN (backup hanya di disk sistem)" 'BELUM AMAN\] VM 101 \(db, stopped\)'
check "1: alasan VM 101" 'hanya ada backup di disk sistem \(local\)'
check "1: VM 102 = PERHATIAN (backup PBS 20 hari)" 'backup terbaru berumur 20 hari \(batas 7\)'
check "1: VM 103 = PERHATIAN (backup di disk USB)" 'backup ada di disk:sdb \(storage usb-backup\): pastikan disk itu tidak ikut diformat'
check "1: VM 104 = BELUM AMAN (tidak ada backup)" 'BELUM AMAN\] VM 104 \(kosong, stopped\)'
check "1: VM 105 = AMAN" '\[OK\] VM 105 \(bersih, stopped\)'
check "1: CT 200 systemd 229 diperingatkan" 'OS Ubuntu 16.04.7 LTS dengan systemd 229: tidak jalan di Proxmox VE 7'
check "1: CT 200 mount point tanpa backup disebut" 'mp0: local-lvm:vm-200-disk-1 \(100G\) dikecualikan dari backup'
check "1: CT 200 baris cgroup v1 disebut beserta penggantinya" 'lxc.cgroup.devices.allow: sintaks cgroup v1.*lxc.cgroup2.devices.allow'
check "1: CT 201 = AMAN dengan info OS" '\[OK\] CT 201 \(dns, running\)'
check "1: info OS CT 201" 'OS: Debian GNU/Linux 11 \(bullseye\), systemd 247'
check "1: ringkasan jumlah" 'VM/CT: 2 AMAN, 4 PERHATIAN, 2 BELUM AMAN'
check "1: saran vzdump untuk yang BELUM AMAN, kompresi zstd" 'vzdump 101 104 --storage <STORAGE-BACKUP-DI-LUAR-NODE> --mode snapshot --compress zstd'
check "1: pool ZFS data disebut" 'Pool ZFS data: tank'
check "1: kode keluar 2 karena ada yang BELUM AMAN" '^exit=2$'
t "1: RINGKASAN.txt ditulis tanpa kode warna" '[ -s "$H/RINGKASAN.txt" ] && grep -q "\[BELUM AMAN\] VM 101" "$H/RINGKASAN.txt" && ! grep -q $'"'"'\e\['"'"' "$H/RINGKASAN.txt"'
t "1: rencana restore berisi qmrestore dan pct restore dari backup NFS" 'grep -q "qmrestore nfs-backup:backup/vzdump-qemu-100-2026_11_29-01_00_00.vma.zst 100 --storage <STORAGE-TUJUAN>" "$H/RENCANA-RESTORE.txt" && grep -q "pct restore 201 nfs-backup:backup/vzdump-lxc-201-2026_11_29-02_10_00.tar.zst --storage <STORAGE-TUJUAN>" "$H/RENCANA-RESTORE.txt"'
t "1: rencana restore tidak memakai backup yang BELUM AMAN" 'grep -q "# VM 101 (db): BELUM AMAN" "$H/RENCANA-RESTORE.txt" && ! grep -q "vzdump-qemu-101" "$H/RENCANA-RESTORE.txt"'
t "1: tamu.tsv: header + 8 baris" '[ "$(wc -l <"$H/tamu.tsv")" -eq 9 ]'
t "1: arsip /etc/pve berisi storage.cfg dan konfigurasi VM" 'lst "$H/konfigurasi/etc-pve.tar.gz" "pve/storage.cfg" && lst "$H/konfigurasi/etc-pve.tar.gz" "pve/qemu-server/100.conf"'
t "1: snippets storage lokal ikut disalin" 'lst "$H/konfigurasi/snippets-local.tar.gz" "snippets/hook.pl"'
t "1: arsip .tar.gz dan checksum-nya dibuat" '[ -s "$H.tar.gz" ] && [ -s "$H.tar.gz.sha256" ] && lst "$H.tar.gz" "RINGKASAN.txt"'
check "1: ukuran kecil ditampilkan dalam MiB" 'vzdump-qemu-105-2026_11_29-03_00_00.vma.zst, 2026-11-29 03:00, 0 MiB'
t "1: SHA256SUMS mencakup file hasil" 'grep -q "RENCANA-RESTORE.txt" "$H/SHA256SUMS"'
t "1: konfigurasi tiap tamu disalin" '[ -f "$H/tamu/100-qemu.conf" ] && [ -f "$H/tamu/200-lxc.conf" ]'
t "1: konfigurasi asli tidak diubah" 'grep -qx "name: web" "$PVE_ETC/qemu-server/100.conf" && [ "$(ls "$PVE_ETC/qemu-server" | wc -l)" -eq 6 ]'

# ---------- Jalan 2: --verifikasi ----------
sleep 1
jalan 2 --verifikasi --tanpa-arsip
check "2: arsip rusak = BELUM AMAN" 'arsip backup terbaru RUSAK \(uji keutuhan gagal\): usb-backup:backup/vzdump-qemu-103'
check "2: arsip yang utuh ditandai" 'vzdump-qemu-100-2026_11_29-01_00_00.vma.zst, 2026-11-29 01:00, .*, arsip utuh'
check "2: PBS tidak bisa diuji dari node ini" 'tidak bisa diuji dari node ini \(backup PBS'
check "2: ringkasan berubah: 3 BELUM AMAN" 'VM/CT: 2 AMAN, 3 PERHATIAN, 3 BELUM AMAN'
check_not "2: --tanpa-arsip tidak membuat .tar.gz" 'Arsip: '
check "2: saran scp memakai folder bila tanpa arsip" 'scp root@<IP-NODE>:.*pve1-[0-9-]+ -r \.'

# ---------- Jalan 2b: file backup tercantum tetapi hilang ----------
rm -f "$ROOT/files/vzdump-qemu-105-2026_11_29-03_00_00.vma.zst"; sleep 1
jalan 2b --verifikasi --tanpa-arsip
check "2b: file backup yang hilang = BELUM AMAN" 'BELUM AMAN\] VM 105 \(bersih, stopped\)'
check "2b: alasan file hilang disebut" 'file backup terbaru tidak ditemukan padahal tercantum di storage: nfs-backup:backup/vzdump-qemu-105'
echo OK >"$ROOT/files/vzdump-qemu-105-2026_11_29-03_00_00.vma.zst"

# ---------- Jalan 3: --tanpa-cek-ct ----------
rm -f "$ROOT/pct-calls"; sleep 1
jalan 3 --tanpa-cek-ct --tanpa-arsip
t "3: pct exec tidak dipanggil" '[ ! -e "$ROOT/pct-calls" ]'
check_not "3: versi OS container tidak dibahas" 'systemd 229'

# ---------- Jalan 4: semua aman ----------
rm -f "$PVE_ETC"/qemu-server/10[0-4].conf "$PVE_ETC"/lxc/200.conf; sleep 1
jalan 4 --tanpa-arsip
check "4: semua AMAN" 'VM/CT: 2 AMAN, 0 PERHATIAN, 0 BELUM AMAN'
check_not "4: tanpa saran vzdump" 'vzdump [0-9]'
check "4: kode keluar 0" '^exit=0$'

# ---------- Jalan 5: pve-cluster mati ----------
mv "$PVE_ETC/storage.cfg" "$PVE_ETC/storage.cfg.x"
jalan 5
check "5: tanpa storage.cfg berhenti dengan pesan jelas" 'storage.cfg tidak ada: layanan pve-cluster tidak jalan'
check "5: kode keluar 1" '^exit=1$'

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || { echo "--- keluaran jalan 1 ---"; cat "$ROOT/keluaran-1.txt"; }
if [ "${TAMPILKAN_CONTOH:-0}" = 1 ]; then echo; echo "########## contoh keluaran ##########"; cat "$ROOT/keluaran-1.txt"; echo "########## RENCANA-RESTORE.txt ##########"; cat "$H/RENCANA-RESTORE.txt"; fi
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
