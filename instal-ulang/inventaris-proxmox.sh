#!/usr/bin/env bash
# Inventaris dan cek backup sebelum instal ulang node Proxmox VE (6.x sampai 9.x). Skrip ini hanya MEMBACA sistem;
# yang ditulis hanya folder hasil dan arsipnya. Untuk node yang terlalu lama untuk di-upgrade di tempat (mis. 6.2,
# 6.3, atau 6.4 tanpa pve6to7), di mana jalan yang aman adalah instal ulang lalu restore VM/CT dari backup.
#
#   bash inventaris-proxmox.sh                 # inventaris + cek backup semua VM/CT di node ini
#   bash inventaris-proxmox.sh --verifikasi    # ditambah uji keutuhan arsip backup terbaru tiap VM/CT (bisa lama)
#
# Hasil di /root/inventaris-pve/<node>-<waktu>/ dan arsip .tar.gz-nya:
#   RINGKASAN.txt        status tiap VM/CT dan hal yang perlu dibuat ulang di host baru
#   RENCANA-RESTORE.txt  urutan instal ulang dan perintah restore per VM/CT
#   tamu.tsv             tabel VM/CT dan backup terbarunya (untuk dibaca program lain)
#   konfigurasi/         arsip /etc, /etc/pve, config.db, /root/.ssh, snippets
#   sistem/              disk, ZFS/LVM, jaringan, storage, cluster, PCI, paket, dan lainnya
# SALIN KE LUAR SERVER sebelum instal ulang: isinya ikut terhapus bila tetap di disk ini.
#
# Opsi: --folder DIR          tempat hasil (bawaan /root/inventaris-pve)
#       --maks-umur HARI      backup yang lebih tua dari ini = PERHATIAN (bawaan 7)
#       --verifikasi          uji keutuhan arsip backup terbaru (zstd -t, gzip -t, lzop -t, vma verify, tar -t)
#       --tanpa-cek-ct        jangan membaca versi OS/systemd di dalam container yang berjalan (pct exec)
#       --tanpa-arsip         jangan membuat .tar.gz dari folder hasil
#
# Status tiap VM/CT: AMAN (ada backup yang cukup baru di luar disk sistem), PERHATIAN (baca catatannya), BELUM AMAN
# (tidak ada backup, backup hanya di disk sistem yang ikut terhapus, arsip kosong, atau arsip rusak). Kode keluar 2
# bila ada yang BELUM AMAN. Skrip tidak membuat backup sendiri; perintah vzdump yang disarankan ikut dicetak.
set -uo pipefail
export LC_ALL=C

VERSION=2026.11.30.1
OUTROOT=/root/inventaris-pve
MAX_AGE=7
VERIFY=0
CT_CHECK=1
MAKE_ARCHIVE=1
PVE_ETC=/etc/pve
NOW=$(date +%s)
STAMP=$(date +%Y%m%d-%H%M%S)
REMOTE_TYPES=" nfs cifs pbs glusterfs cephfs rbd iscsi iscsidirect zfs "
REPORT=""
N_SAFE=0; N_WARN=0; N_BAD=0; HOST_BAD=0
HOST_NOTES=()
declare -A STATUS SGROUP STYPE SPATH SACTIVE

# ---------------------------------------------------------------------------------------------------------------
# Tampilan: semua baris laporan juga ditulis (tanpa warna) ke RINGKASAN.txt
# ---------------------------------------------------------------------------------------------------------------
if [ -t 1 ]; then R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1m'; N=$'\e[0m'; else R=""; G=""; Y=""; B=""; N=""; fi
out() { printf '%s\n' "$1"; [ -n "$REPORT" ] && printf '%s\n' "$2" >>"$REPORT"; return 0; }
say() { out "$*" "$*"; }
title() { out "" ""; out "$B== $* ==$N" "== $* =="; }
ok() { out "  $G[OK]$N $*" "  [OK] $*"; }
note() { out "       $*" "       $*"; }
warn() { out "  $Y[PERHATIAN]$N $*" "  [PERHATIAN] $*"; }
bad() { out "  $R[BELUM AMAN]$N $*" "  [BELUM AMAN] $*"; }
indent() { local l; while IFS= read -r l; do out "         $l" "         $l"; done; }
host_note() { HOST_NOTES+=("$*"); warn "$*"; }
die() { printf '\n%sGAGAL:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
info_cmd() { printf '$ %s\n' "$*"; timeout 60 "$@" 2>&1; printf '\n'; }
gib() { awk -v b="${1:-0}" 'BEGIN { if (b == "" || b == 0) { print "?"; exit } if (b < 1073741824) printf "%.0f MiB", b / 1048576; else printf "%.1f GiB", b / 1073741824 }'; }

pvesh_json() { timeout 60 pvesh get "$@" --output-format json 2>/dev/null </dev/null; }
# JSON (array atau objek) dari stdin -> baris TSV berisi field yang diminta. Perl JSON::PP selalu ada di Proxmox VE.
json_rows() {
  perl -MJSON::PP -e 'my @f = @ARGV; my $d = eval { decode_json(join("", <STDIN>)) }; exit 0 unless defined $d;
    $d = [$d] if ref $d eq "HASH"; for my $r (@$d) { next unless ref $r eq "HASH";
    print join("\t", map { my $v = $r->{$_}; $v = "" unless defined $v; $v =~ s/[\t\n]/ /g; $v } @f), "\n" }' "$@"
}

# ---------------------------------------------------------------------------------------------------------------
# Letak data: disk sistem (ikut terhapus saat instal ulang) atau bukan
# ---------------------------------------------------------------------------------------------------------------
# Kelompok tempat sebuah path berada: jaringan, zfs:<pool>, lvm:<vg>, atau disk:<disk>.
src_group() {
  local line src fs vg disk
  line=$(findmnt -no SOURCE,FSTYPE -T "$1" 2>/dev/null)
  read -r src fs <<<"$line"
  src=${src%%\[*}
  case "$fs" in
    nfs* | cifs | smb3 | glusterfs | fuse.glusterfs | ceph | fuse.ceph*) echo jaringan; return ;;
    zfs) echo "zfs:${src%%/*}"; return ;;
  esac
  case "$src" in
    /dev/mapper/* | /dev/dm-*)
      vg=$(lvs --noheadings -o vg_name "$src" 2>/dev/null)
      vg=${vg//[[:space:]]/}
      if [ -n "$vg" ]; then echo "lvm:$vg"; return; fi ;;
  esac
  disk=$(lsblk -no PKNAME "$src" 2>/dev/null)
  disk=${disk%%$'\n'*}
  echo "disk:${disk:-${src:-?}}"
}

# storage.cfg -> id tipe path content shared disable pool vgname
parse_storage_cfg() {
  awk '
    function flush() { if (id != "") print id "\t" t "\t" path "\t" content "\t" shared "\t" dis "\t" pool "\t" vg }
    /^[a-z0-9]+: / { flush(); t = $1; sub(/:$/, "", t); id = $2; path = ""; content = ""; shared = 0; dis = 0; pool = ""; vg = ""; next }
    /^[ \t]+path[ \t]/ { path = $2; next }
    /^[ \t]+pool[ \t]/ { pool = $2; next }
    /^[ \t]+vgname[ \t]/ { vg = $2; next }
    /^[ \t]+content[ \t]/ { content = $2; next }
    /^[ \t]+shared[ \t]/ { shared = $2; next }
    /^[ \t]+disable/ { dis = 1; next }
    END { flush() }' "$PVE_ETC/storage.cfg" 2>/dev/null
}

# Baris konfigurasi tamu (bagian utama, sebelum snapshot) -> DISK/OPT. Disk yang tidak ikut vzdump ditandai.
GUEST_AWK='
/^\[/ { exit }
{
  k = $0; sub(/:.*/, "", k); v = $0; sub(/^[^:]*:[ \t]*/, "", v)
  if (k ~ /^(ide|sata|scsi|virtio|efidisk|tpmstate|unused)[0-9]+$/ || k == "rootfs" || k ~ /^mp[0-9]+$/) {
    if (v ~ /media=cdrom/ || v ~ /^none(,|$)/) next
    vol = v; sub(/,.*/, "", vol)
    size = ""; if (match(v, /size=[^,]+/)) size = substr(v, RSTART + 5, RLENGTH - 5)
    fl = ""
    if (k ~ /^mp[0-9]+$/ && v !~ /(^|,)backup=1(,|$)/) fl = fl "tanpa-backup "
    if (k !~ /^(mp[0-9]+|rootfs)$/ && v ~ /(^|,)backup=0(,|$)/) fl = fl "tanpa-backup "
    if (k ~ /^unused/) fl = fl "unused "
    if (vol ~ /^\//) fl = fl (k ~ /^mp/ ? "bind-mount " : "disk-fisik ")
    print "DISK\t" k "\t" vol "\t" size "\t" fl
    next
  }
  if (k ~ /^(name|hostname|ostype|machine|template|hookscript|args|unprivileged)$/ || k ~ /^(hostpci|usb)[0-9]+$/ || k ~ /^lxc\./) print "OPT\t" k "\t" v
}
'

# ---------------------------------------------------------------------------------------------------------------
# Pengumpulan
# ---------------------------------------------------------------------------------------------------------------
collect_system() {
  local d="$OUT/sistem"
  mkdir -p "$d"
  { info_cmd pveversion -v; info_cmd uname -a; info_cmd hostnamectl; info_cmd cat /proc/cmdline; info_cmd cat /etc/default/grub
    info_cmd cat /etc/kernel/cmdline; info_cmd cat /etc/modules; info_cmd ls -la /etc/modprobe.d; info_cmd proxmox-boot-tool status
    info_cmd efibootmgr -v; info_cmd pvesubscription get; } >"$d/umum.txt" 2>&1
  { info_cmd lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,SERIAL; info_cmd ls -l /dev/disk/by-id; info_cmd df -hT
    info_cmd findmnt; info_cmd cat /proc/mdstat; info_cmd zpool status; info_cmd zpool list; info_cmd zfs list -o name,used,avail,mountpoint,compression
    info_cmd pvs; info_cmd vgs; info_cmd lvs -a; info_cmd cat /etc/fstab; } >"$d/disk.txt" 2>&1
  { info_cmd cat /etc/network/interfaces; info_cmd ls -la /etc/network/interfaces.d; info_cmd ip -d addr; info_cmd ip route
    info_cmd ip -6 route; info_cmd cat /etc/hosts; info_cmd cat /etc/resolv.conf; info_cmd ls -la /etc/systemd/network
    info_cmd cat /etc/udev/rules.d/70-persistent-net.rules; } >"$d/jaringan.txt" 2>&1
  { info_cmd pvesm status; info_cmd cat "$PVE_ETC/storage.cfg"; info_cmd cat /etc/exports; } >"$d/storage.txt" 2>&1
  { info_cmd pvecm status; info_cmd pvecm nodes; info_cmd cat "$PVE_ETC/corosync.conf"; info_cmd ha-manager status
    info_cmd cat "$PVE_ETC/ha/resources.cfg"; info_cmd cat "$PVE_ETC/ha/groups.cfg"; info_cmd cat "$PVE_ETC/replication.cfg"
    info_cmd cat "$PVE_ETC/ceph.conf"; } >"$d/cluster.txt" 2>&1
  { info_cmd cat "$PVE_ETC/user.cfg"; info_cmd cat "$PVE_ETC/domains.cfg"; info_cmd cat "$PVE_ETC/datacenter.cfg"
    info_cmd cat "$PVE_ETC/vzdump.cron"; info_cmd cat "$PVE_ETC/jobs.cfg"; info_cmd cat /etc/vzdump.conf
    info_cmd cat "$PVE_ETC/firewall/cluster.fw"; info_cmd ls -la "$PVE_ETC/firewall"; info_cmd ls -la "$PVE_ETC/local"
    info_cmd crontab -l; info_cmd ls -la /etc/cron.d; } >"$d/datacenter.txt" 2>&1
  { info_cmd lspci -nnk; info_cmd lsusb; info_cmd sh -c 'for g in /sys/kernel/iommu_groups/*; do echo "grup ${g##*/}: $(ls "$g/devices" | tr "\n" " ")"; done'
    } >"$d/perangkat.txt" 2>&1
  { info_cmd apt-mark showmanual; info_cmd apt-mark showhold; info_cmd dpkg -l; info_cmd sh -c 'cat /etc/apt/sources.list /etc/apt/sources.list.d/* 2>/dev/null'
    } >"$d/paket.txt" 2>&1
  { info_cmd qm list; info_cmd pct list; } >"$d/tamu.txt" 2>&1
  ok "Informasi sistem dicatat di sistem/ (disk, jaringan, storage, cluster, perangkat, paket)"
}

archive_config() {
  local d="$OUT/konfigurasi" rc sn
  mkdir -p "$d"
  tar --one-file-system -czf "$d/etc.tar.gz" -C / etc 2>"$d/tar-etc.log"; rc=$?
  if [ $rc -le 1 ] && tar -tzf "$d/etc.tar.gz" >/dev/null 2>&1; then ok "Arsip /etc"; else bad "Arsip /etc gagal (lihat konfigurasi/tar-etc.log)"; HOST_BAD=$((HOST_BAD + 1)); fi
  tar -czf "$d/etc-pve.tar.gz" -C "${PVE_ETC%/*}" "${PVE_ETC##*/}" 2>"$d/tar-pve.log"; rc=$?
  if [ $rc -le 1 ] && tar -tzf "$d/etc-pve.tar.gz" >/dev/null 2>&1; then ok "Arsip /etc/pve (konfigurasi VM/CT, storage, user, firewall, sertifikat)"
  else bad "Arsip /etc/pve gagal (lihat konfigurasi/tar-pve.log)"; HOST_BAD=$((HOST_BAD + 1)); fi
  if [ -f /var/lib/pve-cluster/config.db ]; then
    if has sqlite3; then sqlite3 /var/lib/pve-cluster/config.db ".backup '$d/config.db'" 2>/dev/null || cp -a /var/lib/pve-cluster/config.db "$d/"
    else cp -a /var/lib/pve-cluster/config.db "$d/"; fi
    ok "Database cluster config.db"
  fi
  if [ -d /root/.ssh ]; then tar -czf "$d/root-ssh.tar.gz" -C /root .ssh 2>/dev/null && ok "Kunci SSH root (/root/.ssh)"; fi
  # Snippets (hookscript, cloud-init kustom) di storage lokal ikut terhapus: kecil, jadi ikut disalin.
  for sn in "${!STYPE[@]}"; do
    [ -n "${SPATH[$sn]}" ] && [ -d "${SPATH[$sn]}/snippets" ] && [ -n "$(ls -A "${SPATH[$sn]}/snippets" 2>/dev/null)" ] || continue
    tar -czf "$d/snippets-$sn.tar.gz" -C "${SPATH[$sn]}" snippets 2>/dev/null && ok "Snippets di storage $sn"
  done
  note "Arsip ini berisi kunci privat (/etc/pve/priv) dan hash password: simpan di tempat yang aman."
}

# Tabel internal dibaca dengan pemisah \037: "IFS=tab read" menggabungkan tab berurutan sehingga kolom kosong
# (storage tanpa path, disk tanpa ukuran) membuat kolom berikutnya bergeser.
as_us() { tr '\t' '\037'; }

load_storages() {
  local id t path content shared dis pool vg act line
  title "Storage"
  while IFS=$'\037' read -r id t path content shared dis pool vg; do
    [ -n "$id" ] || continue
    STYPE[$id]="$t"; SPATH[$id]="$path"; SACTIVE[$id]=1
    if [ "$dis" = 1 ]; then SACTIVE[$id]=0; fi
    if [[ "$REMOTE_TYPES" == *" $t "* ]]; then SGROUP[$id]=jaringan
    elif [ "$t" = zfspool ] && [ -n "$pool" ]; then SGROUP[$id]="zfs:${pool%%/*}"
    elif [ -n "$vg" ]; then SGROUP[$id]="lvm:$vg"
    elif [ -n "$path" ] && [ -e "$path" ]; then SGROUP[$id]=$(src_group "$path")
    else SGROUP[$id]="tidak-diketahui"; fi
    CONTENT[$id]="$content"
  done < <(parse_storage_cfg | as_us)
  # Status aktif dari Proxmox (storage jaringan yang putus = tidak aktif).
  while IFS=$'\t' read -r id act; do [ -n "$id" ] && [ -n "${STYPE[$id]:-}" ] && [ "$act" = 0 ] && SACTIVE[$id]=0; done \
    < <(pvesh_json "/nodes/$NODE/storage" | json_rows storage active)
  for id in $(printf '%s\n' "${!STYPE[@]}" | sort); do
    line="$id (${STYPE[$id]}, isi: ${CONTENT[$id]:-?})"
    if [ "${SACTIVE[$id]}" = 0 ]; then warn "$line: tidak aktif, isinya tidak bisa diperiksa"; continue; fi
    case "${SGROUP[$id]}" in
      jaringan) ok "$line: di luar node ini (aman dari instal ulang)" ;;
      "$ROOT_GROUP") warn "$line: di disk sistem ($ROOT_GROUP), isinya ikut terhapus saat instal ulang" ;;
      tidak-diketahui) note "$line: letaknya tidak bisa dipastikan" ;;
      *) note "$line: di ${SGROUP[$id]}, bukan disk sistem. Jangan pilih disk ini saat instal ulang bila isinya ingin dipertahankan" ;;
    esac
  done
}
declare -A CONTENT

# Semua backup di storage yang aktif dan berisi 'backup' -> storage volid vmid waktu ukuran
load_backups() {
  local id
  : >"$OUT/backup.tsv"
  for id in "${!STYPE[@]}"; do
    [[ ",${CONTENT[$id]}," == *",backup,"* ]] && [ "${SACTIVE[$id]}" = 1 ] || continue
    pvesh_json "/nodes/$NODE/storage/$id/content" --content backup | perl -MJSON::PP -MTime::Local -e '
      my $s = shift; my $d = eval { decode_json(join("", <STDIN>)) } || []; $d = [] unless ref $d eq "ARRAY";
      for my $r (@$d) {
        my $v = $r->{volid} // next; my $id = $r->{vmid}; my $t = $r->{ctime};
        if (!$id) { if ($v =~ m{vzdump-(?:qemu|lxc|openvz)-(\d+)-}) { $id = $1 } elsif ($v =~ m{backup/(?:vm|ct)/(\d+)/}) { $id = $1 } }
        if (!$t) {
          if ($v =~ /(\d{4})_(\d\d)_(\d\d)-(\d\d)_(\d\d)_(\d\d)/) { $t = timelocal($6, $5, $4, $3, $2 - 1, $1) }
          elsif ($v =~ m{/(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)Z}) { $t = timegm($6, $5, $4, $3, $2 - 1, $1) }
        }
        next unless $id;
        printf "%s\t%s\t%s\t%s\t%s\n", $s, $v, $id, $t // 0, $r->{size} // 0;
      }' "$id" >>"$OUT/backup.tsv"
  done
}

verify_archive() { # $1 volid -> 0 utuh, 1 rusak, 2 tidak bisa diuji (PBS, format/alat tidak ada), 3 file hilang
  local p
  p=$(pvesm path "$1" 2>/dev/null) || return 2
  [ -n "$p" ] || return 2
  [ -f "$p" ] || return 3
  case "$p" in
    *.zst) has zstd || return 2; zstd -t -q "$p" >/dev/null 2>&1 ;;
    *.gz) gzip -t "$p" >/dev/null 2>&1 ;;
    *.lzo) has lzop || return 2; lzop -t "$p" >/dev/null 2>&1 ;;
    *.vma) has vma || return 2; vma verify "$p" >/dev/null 2>&1 ;;
    *.tar) tar -tf "$p" >/dev/null 2>&1 ;;
    *) return 2 ;;
  esac
}

# Versi OS dan systemd di dalam container yang berjalan (systemd < 231 tidak jalan di cgroup v2, Proxmox VE 7+).
ct_os_check() { # $1 vmid
  local info pretty sd
  info=$(timeout 20 pct exec "$1" -- sh -c '. /etc/os-release 2>/dev/null; echo "OS=${PRETTY_NAME:-?}"; (systemctl --version 2>/dev/null || /lib/systemd/systemd --version 2>/dev/null) | sed -n "1s/^systemd \([0-9]*\).*/SD=\1/p"' 2>/dev/null)
  pretty=$(sed -n 's/^OS=//p' <<<"$info"); sd=$(sed -n 's/^SD=//p' <<<"$info")
  [ -n "$pretty" ] || { G_INFO+=("OS di dalam container tidak terbaca (pct exec)"); return; }
  if [ -n "$sd" ] && [ "$sd" -lt 231 ]; then
    G_WARN+=("OS $pretty dengan systemd $sd: tidak jalan di Proxmox VE 7 ke atas (cgroup v2). Upgrade OS container ini atau pindahkan ke VM sebelum restore")
  else G_INFO+=("OS: $pretty${sd:+, systemd $sd}"); fi
}

check_guest() { # $1 qemu|lxc $2 vmid $3 file konfigurasi
  local type="$1" id="$2" conf="$3" name="" kind label k vol size fl v best="" bage bloc bsize bt bsto="" bvol="" line="" st x gst
  G_WARN=(); G_BAD=(); G_INFO=()
  cp -a "$conf" "$OUT/tamu/$id-$type.conf" 2>/dev/null
  awk "$GUEST_AWK" "$conf" >"$OUT/tamu/$id-ringkas.tsv"
  name=$(awk -F'\t' '$1 == "OPT" && ($2 == "name" || $2 == "hostname") { print $3; exit }' "$OUT/tamu/$id-ringkas.tsv")
  if [ "$type" = qemu ]; then kind=VM; else kind=CT; fi
  st=${STATUS[$id]:-?}
  label="$kind $id (${name:-tanpa nama}, $st)"
  [ -n "$(awk -F'\t' '$1 == "OPT" && $2 == "template" && $3 == 1' "$OUT/tamu/$id-ringkas.tsv")" ] && label="$label, template"
  # Disk yang tidak ikut backup vzdump
  while IFS=$'\037' read -r x k vol size fl; do
    [ "$x" = DISK ] || continue
    case " $fl " in
      *" bind-mount "*) G_WARN+=("$k: bind mount dari host ($vol), datanya tidak ikut backup") ;;
      *" disk-fisik "*) G_WARN+=("$k: disk fisik langsung ($vol), tidak ikut backup; jangan pilih disk ini saat instal ulang") ;;
      *" unused "*) G_WARN+=("$k: disk tidak terpakai ($vol${size:+, $size}), tidak ikut backup") ;;
      *" tanpa-backup "*) G_WARN+=("$k: $vol${size:+ ($size)} dikecualikan dari backup (backup=0 / mount point tanpa backup=1)") ;;
    esac
  done < <(as_us <"$OUT/tamu/$id-ringkas.tsv")
  while IFS=$'\037' read -r x k v; do
    [ "$x" = OPT ] || continue
    case "$k" in
      hostpci*) G_WARN+=("$k: PCI passthrough ($v). Siapkan IOMMU dan vfio di host baru; alamat PCI bisa berubah") ;;
      usb*) [[ "$v" == host=* ]] && G_WARN+=("$k: USB passthrough ($v), cek lagi setelah restore") ;;
      hookscript) G_WARN+=("hookscript $v: file-nya ikut disalin bila ada di snippets storage lokal; pasang lagi sebelum menyalakan tamu") ;;
      args) G_WARN+=("baris args kustom: $v") ;;
      lxc.cgroup.*) G_WARN+=("$k: sintaks cgroup v1; di Proxmox VE 7 ke atas ganti jadi ${k/lxc.cgroup./lxc.cgroup2.}") ;;
    esac
  done < <(as_us <"$OUT/tamu/$id-ringkas.tsv")
  # Backup terbaru di tempat yang aman dari instal ulang (di luar disk sistem).
  best=$(awk -F'\t' -v id="$id" '$3 == id' "$OUT/backup.tsv" | while IFS=$'\t' read -r sto volid vm t sz; do
           printf '%s\t%s\t%s\t%s\t%s\n' "$t" "$sto" "$volid" "$sz" "$( [ "${SGROUP[$sto]}" = "$ROOT_GROUP" ] && echo sistem || echo aman )"
         done | sort -t$'\t' -k5,5 -k1,1nr | head -n 1)   # "aman" sebelum "sistem", lalu yang terbaru
  if [ -z "$best" ]; then
    G_BAD+=("tidak ada backup di storage mana pun yang terlihat dari node ini")
  else
    IFS=$'\t' read -r bt bsto bvol bsize bloc <<<"$best"
    bage=$(( (NOW - ${bt:-0}) / 86400 ))
    line="backup terbaru: $bvol, $( [ "${bt:-0}" -gt 0 ] && date -d "@$bt" '+%Y-%m-%d %H:%M' || echo 'waktu tidak diketahui'), $(gib "$bsize")"
    if [ "$bloc" = sistem ]; then G_BAD+=("hanya ada backup di disk sistem ($bsto), ikut terhapus saat instal ulang. Salin ke luar node atau backup ulang ke storage lain")
    elif [ "${bsize:-0}" = 0 ]; then G_BAD+=("arsip backup terbaru berukuran 0: $bvol")
    else
      [ "${SGROUP[$bsto]}" = jaringan ] || G_WARN+=("backup ada di ${SGROUP[$bsto]} (storage $bsto): pastikan disk itu tidak ikut diformat saat instal ulang")
      if [ "${bt:-0}" -le 0 ]; then G_WARN+=("umur backup tidak diketahui")
      elif [ "$bage" -gt "$MAX_AGE" ]; then G_WARN+=("backup terbaru berumur $bage hari (batas $MAX_AGE): backup ulang sebelum instal ulang")
      fi
      if [ "$VERIFY" = 1 ]; then
        verify_archive "$bvol"
        case $? in
          0) line="$line, arsip utuh" ;;
          1) G_BAD+=("arsip backup terbaru RUSAK (uji keutuhan gagal): $bvol") ;;
          3) G_BAD+=("file backup terbaru tidak ditemukan padahal tercantum di storage: $bvol") ;;
          *) G_WARN+=("arsip tidak bisa diuji dari node ini (backup PBS: periksa lewat verify job di PBS; selain itu: alat uji untuk formatnya tidak ada)") ;;
        esac
      fi
    fi
  fi
  [ "$type" = lxc ] && [ "$st" = running ] && [ "$CT_CHECK" = 1 ] && ct_os_check "$id"
  [ "$type" = lxc ] && [ "$st" != running ] && [ "$CT_CHECK" = 1 ] && G_WARN+=("container mati: versi OS/systemd di dalamnya tidak dicek (container dengan systemd < 231 tidak jalan di Proxmox VE 7+)")
  # Laporan tamu
  if [ ${#G_BAD[@]} -gt 0 ]; then bad "$label"; N_BAD=$((N_BAD + 1)); gst="BELUM AMAN"
  elif [ ${#G_WARN[@]} -gt 0 ]; then warn "$label"; N_WARN=$((N_WARN + 1)); gst=PERHATIAN
  else ok "$label"; N_SAFE=$((N_SAFE + 1)); gst=AMAN; fi
  [ -n "$line" ] && note "$line"
  for x in "${G_INFO[@]}"; do note "$x"; done
  for x in "${G_BAD[@]}"; do note "- $x"; done
  for x in "${G_WARN[@]}"; do note "- $x"; done
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$kind" "${name:-}" "$st" "$gst" "${bvol:-}" "$( [ -n "$best" ] && echo "$bage" )" >>"$OUT/tamu.tsv"
  # Backup yang BELUM AMAN (hanya di disk sistem, rusak, kosong) tidak dipakai di rencana restore.
  if [ "$gst" = "BELUM AMAN" ]; then printf '# %s %s (%s): BELUM AMAN, backup dulu ke storage di luar node ini\n' "$kind" "$id" "${name:-}" >>"$RESTORE_CMDS"
  elif [ "$type" = qemu ]; then printf 'qmrestore %s %s --storage <STORAGE-TUJUAN>    # VM %s (%s)\n' "$bvol" "$id" "$id" "${name:-}" >>"$RESTORE_CMDS"
  else printf 'pct restore %s %s --storage <STORAGE-TUJUAN>  # CT %s (%s)\n' "$id" "$bvol" "$id" "${name:-}" >>"$RESTORE_CMDS"; fi
  [ "$gst" = "BELUM AMAN" ] && UNSAFE_IDS="$UNSAFE_IDS $id"
  return 0
}

check_guests() {
  local f id
  title "VM dan container di node ini"
  printf 'vmid\tjenis\tnama\tstatus\tkeadaan\tbackup_terbaru\tumur_hari\n' >"$OUT/tamu.tsv"
  mkdir -p "$OUT/tamu"
  while read -r id st; do [ -n "$id" ] && STATUS[$id]=$st; done < <(qm list 2>/dev/null | awk 'NR > 1 { print $1, $3 }'; pct list 2>/dev/null | awk 'NR > 1 { print $1, $2 }')
  for f in "$PVE_ETC"/qemu-server/*.conf "$PVE_ETC"/lxc/*.conf; do
    [ -f "$f" ] || continue
    id=${f##*/}; id=${id%.conf}
    case "$f" in */qemu-server/*) check_guest qemu "$id" "$f" ;; *) check_guest lxc "$id" "$f" ;; esac
  done
  [ $((N_SAFE + N_WARN + N_BAD)) -gt 0 ] || note "Tidak ada VM/CT di node ini"
}

host_checks() {
  local x pools
  title "Hal di host yang perlu dibuat ulang"
  if [ -f "$PVE_ETC/corosync.conf" ]; then
    host_note "Node ini anggota cluster. Sebelum instal ulang: pindahkan/backup tamunya, matikan node, lalu dari node lain: pvecm delnode $NODE. Node baru bisa bergabung lagi dengan nama lain atau setelah delnode"
  fi
  [ -f "$PVE_ETC/ceph.conf" ] && host_note "Ceph hyper-converged terpasang: OSD/monitor di node ini harus dikeluarkan dulu dengan prosedur Ceph (out, tunggu HEALTH_OK, destroy), skrip ini tidak menanganinya"
  pools=$(zpool list -H -o name 2>/dev/null | grep -v "^${ROOT_GROUP#zfs:}\$" | tr '\n' ' ')
  pools=${pools% }
  [ -n "${pools// /}" ] && host_note "Pool ZFS data: $pools. Jangan pilih disknya saat instal ulang; setelah itu: zpool import <nama> lalu tambahkan lagi sebagai storage"
  x=$(sed -n 's/^GRUB_CMDLINE_LINUX_DEFAULT=//p' /etc/default/grub 2>/dev/null | tr -d '"')
  if [ -n "$x" ] && [ "$x" != quiet ]; then host_note "Parameter kernel kustom (GRUB): $x. Pasang lagi di host baru (mis. intel_iommu=on untuk passthrough)"; fi
  [ -s /etc/kernel/cmdline ] && host_note "Parameter kernel di /etc/kernel/cmdline: $(cat /etc/kernel/cmdline). Pasang lagi di host baru"
  x=$(grep -Ev '^[[:space:]]*(#|$)' /etc/modules 2>/dev/null | tr '\n' ' ')
  [ -n "${x// /}" ] && host_note "Modul kernel di /etc/modules: $x"
  x=$(ls /etc/modprobe.d 2>/dev/null | grep -Ev '^(pve-blacklist\.conf|zfs\.conf)$' | tr '\n' ' ')
  [ -n "${x// /}" ] && host_note "File /etc/modprobe.d kustom: $x (ada di arsip /etc)"
  [ -n "$(ls "$PVE_ETC/local/pveproxy-ssl.pem" 2>/dev/null)" ] && host_note "Sertifikat web UI kustom (pveproxy-ssl.pem) ada di arsip /etc/pve; pasang lagi atau minta ulang lewat ACME"
  [ -f "$PVE_ETC/firewall/cluster.fw" ] && grep -q '^enable: *1' "$PVE_ETC/firewall/cluster.fw" && host_note "Firewall Proxmox aktif: aturannya ada di arsip /etc/pve/firewall"
  has proxmox-backup-manager && host_note "Proxmox Backup Server terpasang di node ini: datastore dan konfigurasinya (/etc/proxmox-backup) perlu ditangani terpisah"
  x=$(pvesubscription get 2>/dev/null)
  grep -qiE '^status: *active' <<<"$x" && host_note "Langganan aktif: kunci bisa dipasang lagi di host baru (pvesubscription set <kunci>); bila menolak, minta reissue di portal Proxmox"
  x=$(for d in /sys/class/net/*; do [ -d "$d/bridge" ] && printf '%s=%s ' "${d##*/}" "$(cat "$d/address" 2>/dev/null)"; done)
  [ -n "$x" ] && note "MAC bridge sekarang: $x(bila penyedia/switch memfilter MAC, pakai hwaddress yang sama di host baru)"
  [ ${#HOST_NOTES[@]} -gt 0 ] || ok "Tidak ada pengaturan host khusus yang terdeteksi"
}

write_restore_plan() {
  local f="$OUT/RENCANA-RESTORE.txt" ips
  ips=$(ip -o -4 addr show 2>/dev/null | awk '$2 != "lo" { print "  " $2 ": " $4 }')
  {
    echo "Rencana instal ulang node $NODE (dibuat $(date '+%Y-%m-%d %H:%M'), $(pveversion 2>/dev/null))"
    echo
    echo "1. Pastikan semua VM/CT berstatus AMAN di RINGKASAN.txt (atau Anda paham semua PERHATIAN-nya)."
    echo "2. Salin folder ini ke luar server dan pastikan bisa dibuka di sana."
    echo "3. Catat jaringan sekarang (lengkapnya di sistem/jaringan.txt dan konfigurasi/etc.tar.gz:/etc/network/interfaces):"
    echo "${ips:-  (tidak terbaca)}"
    echo "   Gateway: $(ip route 2>/dev/null | awk '$1 == "default" { print $3; exit }')   Hostname: $(hostname -f 2>/dev/null || hostname)"
    echo "4. Instal Proxmox VE terbaru dari ISO. Pilih HANYA disk sistem ($ROOT_GROUP, lihat sistem/disk.txt)."
    echo "   Jangan pilih disk yang memuat pool/storage data atau disk fisik yang dipakai VM langsung."
    echo "5. Setelah instal: atur jaringan dan storage seperti dulu (sistem/storage.txt). Storage backup harus"
    echo "   diberi NAMA YANG SAMA supaya perintah restore di bawah bisa dipakai apa adanya."
    echo "6. Restore (ganti <STORAGE-TUJUAN> dengan storage untuk disk VM/CT di host baru):"
    if [ -s "$RESTORE_CMDS" ]; then sed 's/^/   /' "$RESTORE_CMDS"; else echo "   (tidak ada backup yang ditemukan)"; fi
    echo "7. Setelah restore: cek jaringan tiap tamu, passthrough, hookscript, dan aturan firewall."
    echo "   Container dengan OS lama (systemd < 231) tidak jalan di Proxmox VE 7 ke atas."
  } >"$f"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --folder) [ $# -ge 2 ] || die "--folder butuh nilai"; OUTROOT="$2"; shift 2 ;;
      --maks-umur) [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]+$ ]] || die "--maks-umur butuh jumlah hari"; MAX_AGE="$2"; shift 2 ;;
      --verifikasi) VERIFY=1; shift ;;
      --tanpa-cek-ct) CT_CHECK=0; shift ;;
      --tanpa-arsip) MAKE_ARCHIVE=0; shift ;;
      -h | --help) usage; exit 0 ;;
      *) printf 'Opsi tidak dikenal: %s\n\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
  done
  case "$OUTROOT" in /*) ;; *) die "--folder harus path absolut" ;; esac
  [ "$(id -u)" = 0 ] || die "Jalankan sebagai root"
  has pveversion || die "Ini bukan host Proxmox VE (pveversion tidak ada)"
  [ -f "$PVE_ETC/storage.cfg" ] || die "$PVE_ETC/storage.cfg tidak ada: layanan pve-cluster tidak jalan? (systemctl status pve-cluster)"
  NODE=$(uname -n); NODE=${NODE%%.*}
  umask 077   # hasil berisi kunci privat dan hash password: hanya root
  OUT="$OUTROOT/$NODE-$STAMP"
  mkdir -p "$OUT" || die "Tidak bisa membuat $OUT"
  REPORT="$OUT/RINGKASAN.txt"; RESTORE_CMDS="$OUT/.restore-cmds"; : >"$RESTORE_CMDS"; UNSAFE_IDS=""
  out "${B}inventaris-proxmox.sh $VERSION${N}: node $NODE, $(pveversion 2>/dev/null)" "inventaris-proxmox.sh $VERSION: node $NODE, $(pveversion 2>/dev/null), $(date '+%Y-%m-%d %H:%M')"
  say "Hasil: $OUT"
  ROOT_GROUP=$(src_group /)
  title "Disk sistem"
  ok "Root ada di $ROOT_GROUP: semua yang ada di sana ikut terhapus saat instal ulang"
  load_storages
  title "Arsip konfigurasi"
  collect_system
  archive_config
  load_backups
  check_guests
  host_checks
  write_restore_plan
  rm -f "$RESTORE_CMDS"
  title "Ringkasan"
  say "  VM/CT: $N_SAFE AMAN, $N_WARN PERHATIAN, $N_BAD BELUM AMAN"
  [ "$HOST_BAD" -gt 0 ] && say "  ${R}Arsip konfigurasi tidak lengkap${N}: lihat [BELUM AMAN] di bagian Arsip konfigurasi"
  if [ -n "${UNSAFE_IDS// /}" ]; then
    local vh comp=lzo
    vh=$(vzdump help 2>&1)
    grep -q zstd <<<"$vh" && comp=zstd
    say "  Backup dulu yang BELUM AMAN ke storage di luar node ini, misalnya:"
    say "    vzdump$UNSAFE_IDS --storage <STORAGE-BACKUP-DI-LUAR-NODE> --mode snapshot --compress $comp"
    say "  lalu jalankan skrip ini lagi."
  fi
  say "  Rencana instal ulang dan perintah restore: $OUT/RENCANA-RESTORE.txt"
  (cd "$OUT" && find . -type f ! -name SHA256SUMS -exec sha256sum {} + >SHA256SUMS 2>/dev/null)
  if [ "$MAKE_ARCHIVE" = 1 ]; then
    REPORT=""
    if tar -czf "$OUT.tar.gz" -C "$OUTROOT" "${OUT##*/}" 2>/dev/null; then
      (cd "$OUTROOT" && sha256sum "${OUT##*/}.tar.gz" >"${OUT##*/}.tar.gz.sha256")
      say "  Arsip: $OUT.tar.gz ($(du -h "$OUT.tar.gz" | awk '{ print $1 }'))"
    else say "  ${R}Arsip .tar.gz gagal dibuat${N} (ruang kosong?); folder hasil tetap ada."; fi
  fi
  local ip
  ip=$(hostname -I 2>/dev/null | awk '{ print $1 }')
  say "  SALIN KE LUAR SERVER sekarang, mis. dari laptop: scp root@${ip:-<IP-NODE>}:$OUT$( [ "$MAKE_ARCHIVE" = 1 ] && echo .tar.gz || echo ' -r' ) ."
  [ "$N_BAD" -eq 0 ] && [ "$HOST_BAD" -eq 0 ] || exit 2
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
