#!/usr/bin/env bash
# Uji unit inventaris-proxmox.sh: pembacaan konfigurasi VM/CT, storage.cfg, letak data, dan daftar backup.
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/inventaris-proxmox.sh"
# shellcheck disable=SC1090
source "$SCRIPT"
set +e
# Di gawk, --posix mendekati mawk (awk bawaan Debian/Proxmox): tanpa ekstensi gawk.
if awk --version 2>/dev/null | grep -q 'GNU Awk'; then awk() { command awk --posix "$@"; }; fi
ROOT=$(mktemp -d)
PASS=0; FAIL=0
check() { if eval "$2"; then PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; else FAIL=$((FAIL + 1)); printf 'GAGAL %s\n' "$1"; fi; }

# ---------- A: konfigurasi VM ----------
cat >"$ROOT/100.conf" <<'EOF'
boot: order=scsi0
hostpci0: 0000:01:00.0,pcie=1
ide2: local:iso/debian.iso,media=cdrom,size=600M
ide0: none,media=cdrom
name: web
ostype: l26
scsi0: local-lvm:vm-100-disk-0,size=32G
scsi1: local-lvm:vm-100-disk-1,backup=0,size=500G
scsi2: /dev/disk/by-id/ata-WDC_WD40,size=3726G
efidisk0: local-lvm:vm-100-disk-2,size=4M
unused0: local-lvm:vm-100-disk-3
usb0: host=1234:5678
args: -cpu host,+invtsc
hookscript: local:snippets/hook.pl

[snap1]
scsi3: local-lvm:vm-100-snap-old,size=8G
name: tidak-boleh-terbaca
EOF
awk "$GUEST_AWK" "$ROOT/100.conf" >"$ROOT/100.tsv"
disk() { awk -F'\t' -v k="$1" '$1 == "DISK" && $2 == k' "$ROOT/$2.tsv"; }
check "A: disk utama tercatat dengan ukuran, tanpa tanda" '[ "$(disk scsi0 100)" = "$(printf "DISK\tscsi0\tlocal-lvm:vm-100-disk-0\t32G\t")" ]'
check "A: backup=0 ditandai tanpa-backup" 'disk scsi1 100 | grep -q "tanpa-backup"'
check "A: disk fisik /dev/disk/by-id ditandai" 'disk scsi2 100 | grep -q "disk-fisik"'
check "A: efidisk ikut dibaca" '[ -n "$(disk efidisk0 100)" ]'
check "A: disk unused ditandai" 'disk unused0 100 | grep -q unused'
check "A: CD-ROM tidak dihitung sebagai disk" '[ -z "$(disk ide2 100)" ] && [ -z "$(disk ide0 100)" ]'
check "A: bagian snapshot diabaikan" '[ -z "$(disk scsi3 100)" ] && ! grep -q tidak-boleh-terbaca "$ROOT/100.tsv"'
check "A: hostpci, usb, args, hookscript, name tercatat" '[ "$(awk -F"\t" "\$1 == \"OPT\" { print \$2 }" "$ROOT/100.tsv" | sort | tr "\n" " ")" = "args hookscript hostpci0 name ostype usb0 " ]'

# ---------- B: konfigurasi CT ----------
cat >"$ROOT/200.conf" <<'EOF'
arch: amd64
hostname: app
lxc.cgroup.devices.allow: c 10:200 rwm
mp0: local-lvm:vm-200-disk-1,mp=/data,size=100G
mp1: local-lvm:vm-200-disk-2,mp=/logs,backup=1,size=10G
mp2: /srv/bersama,mp=/bersama
ostype: ubuntu
rootfs: local-lvm:vm-200-disk-0,size=8G
unprivileged: 1
EOF
awk "$GUEST_AWK" "$ROOT/200.conf" >"$ROOT/200.tsv"
check "B: rootfs selalu ikut backup" '[ "$(disk rootfs 200)" = "$(printf "DISK\trootfs\tlocal-lvm:vm-200-disk-0\t8G\t")" ]'
check "B: mount point tanpa backup=1 ditandai tanpa-backup" 'disk mp0 200 | grep -q tanpa-backup'
check "B: mount point dengan backup=1 tidak ditandai" '[ -z "$(disk mp1 200 | cut -f5 | tr -d " ")" ]'
check "B: bind mount dari host ditandai" 'disk mp2 200 | grep -q bind-mount'
check "B: baris lxc.cgroup mentah tercatat" 'grep -q "^OPT	lxc.cgroup.devices.allow	c 10:200 rwm" "$ROOT/200.tsv"'

# ---------- C: storage.cfg ----------
PVE_ETC="$ROOT/pve"; mkdir -p "$PVE_ETC"
cat >"$PVE_ETC/storage.cfg" <<'EOF'
dir: local
	path /var/lib/vz
	content iso,vztmpl,backup

lvmthin: local-lvm
	thinpool data
	vgname pve
	content rootdir,images

zfspool: local-zfs
	pool rpool/data
	content images,rootdir
	sparse 1

nfs: nas
	export /backup
	path /mnt/pve/nas
	server 10.0.0.5
	content backup
	disable
EOF
parse_storage_cfg >"$ROOT/st.tsv"
check "C: 4 storage terbaca" '[ "$(wc -l <"$ROOT/st.tsv")" -eq 4 ]'
check "C: dir local dengan path dan content" 'grep -qx "$(printf "local\tdir\t/var/lib/vz\tiso,vztmpl,backup\t0\t0\t\t")" "$ROOT/st.tsv"'
check "C: lvmthin membawa vgname" 'grep -q "$(printf "^local-lvm\tlvmthin\t.*\tpve$")" "$ROOT/st.tsv"'
check "C: zfspool membawa pool" 'grep -q "$(printf "^local-zfs\tzfspool\t.*\trpool/data\t$")" "$ROOT/st.tsv"'
check "C: storage disable ditandai" 'grep -q "$(printf "^nas\tnfs\t/mnt/pve/nas\tbackup\t0\t1")" "$ROOT/st.tsv"'

# ---------- D: letak data ----------
findmnt() { case "${!#}" in /) echo "/dev/mapper/pve-root ext4" ;; /mnt/pve/nas) echo "10.0.0.5:/backup nfs4" ;; /rpool) echo "rpool/ROOT/pve-1 zfs" ;; /mnt/usb) echo "/dev/sdb1 ext4" ;; /bind) echo "/dev/sdc1[/sub] ext4" ;; esac; }
lvs() { case "${!#}" in /dev/mapper/pve-root) echo "  pve  " ;; esac; }
lsblk() { case "${!#}" in /dev/sdb1) echo sdb ;; /dev/sdc1) echo sdc ;; esac; }
check "D: root LVM = lvm:pve" '[ "$(src_group /)" = lvm:pve ]'
check "D: NFS = jaringan" '[ "$(src_group /mnt/pve/nas)" = jaringan ]'
check "D: ZFS = zfs:<pool>" '[ "$(src_group /rpool)" = zfs:rpool ]'
check "D: partisi biasa = disk:<disk induk>" '[ "$(src_group /mnt/usb)" = disk:sdb ]'
check "D: sumber bind mount [..] dibuang" '[ "$(src_group /bind)" = disk:sdc ]'
unset -f findmnt lvs lsblk

# ---------- E: daftar backup dari JSON ----------
NODE=pve1; OUT="$ROOT/out"; mkdir -p "$OUT"
declare -A STYPE CONTENT SACTIVE
STYPE=([local]=dir [pbs1]=pbs); CONTENT=([local]=iso,backup [pbs1]=backup); SACTIVE=([local]=1 [pbs1]=1)
timeout() { shift; "$@"; }
pvesh() {
  case "$2" in
    /nodes/pve1/storage/local/content) echo '[{"volid":"local:backup/vzdump-qemu-101-2026_11_20-01_00_00.vma.zst","size":1000,"format":"vma.zst"},{"volid":"local:backup/vzdump-lxc-200-2026_11_21-02_30_00.tar.zst","size":5,"vmid":200,"ctime":1763692200},{"volid":"local:iso/x.iso","size":1}]' ;;
    /nodes/pve1/storage/pbs1/content) echo '[{"volid":"pbs1:backup/vm/102/2026-11-10T01:00:00Z","size":77}]' ;;
  esac
}
load_backups
row() { awk -F'\t' -v v="$1" '$2 == v' "$OUT/backup.tsv"; }
check "E: vmid dan waktu dari nama file vzdump bila JSON tidak memuatnya" '[ "$(row local:backup/vzdump-qemu-101-2026_11_20-01_00_00.vma.zst | cut -f3,4)" = "$(printf "101\t%s" "$(date -d "2026-11-20 01:00:00" +%s)")" ]'
check "E: vmid dan ctime dari JSON dipakai bila ada" '[ "$(row local:backup/vzdump-lxc-200-2026_11_21-02_30_00.tar.zst | cut -f3,4)" = "$(printf "200\t1763692200")" ]'
check "E: snapshot PBS: vmid dan waktu UTC dari volid" '[ "$(row pbs1:backup/vm/102/2026-11-10T01:00:00Z | cut -f3,4)" = "$(printf "102\t%s" "$(date -u -d "2026-11-10 01:00:00" +%s)")" ]'
check "E: volid tanpa vmid (ISO) tidak masuk" '[ "$(wc -l <"$OUT/backup.tsv")" -eq 3 ]'
unset -f pvesh

printf '\n%d lulus, %d gagal\n' "$PASS" "$FAIL"
rm -rf "$ROOT"
[ "$FAIL" -eq 0 ]
