# Instal ulang node Proxmox VE: inventaris dan cek backup

Untuk node yang terlalu lama untuk di-upgrade di tempat, misalnya Proxmox VE 6.2/6.3, atau 6.4 tanpa `pve6to7`.
Repo buster sudah mati, jadi node seperti itu tidak bisa lagi dinaikkan ke 6.4 terbaru (lihat
[`pve-6-ke-7`](../pve-6-ke-7/)). Jalan yang aman: backup semua VM/CT ke luar node, instal Proxmox VE terbaru dari
ISO, lalu restore.

`inventaris-proxmox.sh` dijalankan **sebelum** instal ulang. Skrip ini hanya membaca sistem dan menulis satu
folder hasil, tidak membuat backup sendiri, dan tidak mengubah konfigurasi apa pun. Bisa dipakai di Proxmox VE 6.x
sampai 9.x.

## Cara pakai

```bash
bash inventaris-proxmox.sh                # inventaris + cek backup semua VM/CT di node ini
bash inventaris-proxmox.sh --verifikasi   # ditambah uji keutuhan arsip backup terbaru (bisa lama)
```

Ulangi sampai semua VM/CT berstatus **AMAN**, lalu salin hasilnya ke luar server (perintah `scp` dicetak di akhir).

## Status tiap VM/CT

| Status | Artinya |
|---|---|
| AMAN | ada backup yang cukup baru di luar disk sistem (NFS, CIFS, PBS, atau disk lain) |
| PERHATIAN | ada backup, tetapi ada yang perlu dibaca: umurnya lewat batas, letaknya di disk lain di node ini, ada disk yang tidak ikut backup, PCI passthrough, container dengan systemd lama, dan sejenisnya |
| BELUM AMAN | tidak ada backup, backup hanya ada di disk sistem (ikut terhapus saat instal ulang), arsipnya kosong, filenya hilang, atau rusak (`--verifikasi`) |

Kode keluar 2 bila ada yang BELUM AMAN. Untuk VM/CT itu skrip mencetak perintah `vzdump` yang disarankan.

Yang diperiksa per VM/CT:

- **Backup terbaru di tempat yang aman.** Yang dicari adalah backup di luar disk sistem. Letak setiap storage
  dicek: jaringan, disk sistem (pool ZFS atau VG LVM yang sama dengan `/`), atau disk lain.
- **Disk yang tidak ikut vzdump:** `backup=0`, disk `unused`, disk fisik langsung (`/dev/disk/by-id/...`), mount
  point container tanpa `backup=1`, dan bind mount dari host.
- **Yang perlu disiapkan lagi di host baru:** PCI/USB passthrough, hookscript, baris `args`, dan baris
  `lxc.cgroup.*` (di Proxmox VE 7 ke atas jadi `lxc.cgroup2.*`).
- **Versi OS dan systemd di container yang berjalan** (`pct exec`, hanya membaca). Container dengan systemd di
  bawah 231 tidak jalan di Proxmox VE 7 ke atas.

Yang diperiksa di host: keanggotaan cluster, Ceph, pool ZFS data, parameter kernel kustom, modul, sertifikat web
UI, firewall, PBS terpasang, langganan, dan MAC bridge.

## Isi folder hasil

`/root/inventaris-pve/<node>-<waktu>/`, juga sebagai `.tar.gz` beserta checksum-nya:

| File | Isi |
|---|---|
| `RINGKASAN.txt` | semua yang tampil di layar, tanpa warna |
| `RENCANA-RESTORE.txt` | urutan instal ulang, catatan jaringan, dan perintah `qmrestore` / `pct restore` per VM/CT |
| `tamu.tsv` | tabel VM/CT dan backup terbaru (untuk dibaca program lain) |
| `konfigurasi/` | arsip `/etc`, `/etc/pve`, `config.db`, `/root/.ssh`, dan snippets dari storage lokal |
| `sistem/` | disk, ZFS/LVM, jaringan, storage, cluster, perangkat PCI/USB, paket |
| `tamu/` | salinan konfigurasi tiap VM/CT |

Arsip konfigurasi berisi kunci privat (`/etc/pve/priv`) dan hash password. Folder hasil dibuat hanya bisa dibaca
root; simpan salinannya di tempat yang aman.

## Opsi

| Opsi | Guna |
|---|---|
| `--folder DIR` | tempat hasil (bawaan `/root/inventaris-pve`) |
| `--maks-umur HARI` | backup yang lebih tua dari ini = PERHATIAN (bawaan 7) |
| `--verifikasi` | uji keutuhan arsip backup terbaru: `zstd -t`, `gzip -t`, `lzop -t`, `vma verify`, `tar -t`. Backup PBS diuji di PBS (verify job) |
| `--tanpa-cek-ct` | jangan membaca OS/systemd di dalam container yang berjalan |
| `--tanpa-arsip` | jangan membuat `.tar.gz` dari folder hasil |

## Setelah instal ulang

Ikuti `RENCANA-RESTORE.txt`:

1. Atur jaringan dan storage seperti dulu. Storage backup diberi **nama yang sama**, supaya perintah restore bisa
   dipakai apa adanya.
2. Restore setiap VM/CT.
3. Cek jaringan, passthrough, hookscript, dan firewall sebelum menyalakan semuanya.

Pada cluster, node 9.x tidak bisa bergabung dengan cluster 6.x: bangun cluster baru, lalu pindahkan VM/CT lewat
backup dan restore.

## Uji

```bash
bash tests/jalankan-semua.sh
```

| File | Yang diuji |
|---|---|
| `uji-unit.sh` | pembacaan konfigurasi VM/CT (disk yang tidak ikut backup, bagian snapshot), `storage.cfg`, letak data (LVM, ZFS, NFS, disk), daftar backup dari JSON (nama file vzdump, snapshot PBS) |
| `uji-alur.sh` | alur penuh pada node tiruan: 6 storage dan 8 VM/CT dengan semua status, `--verifikasi` (arsip rusak, file hilang, PBS), `--tanpa-cek-ct`, semua aman, dan pve-cluster mati |

Perintah Proxmox di uji ini tiruan. Coba dulu di node uji sebelum dipakai di produksi.
