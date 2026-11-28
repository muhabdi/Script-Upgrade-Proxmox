# Upgrade Proxmox VE 6.4 → 7 dengan `upgrade-proxmox.sh`

Skrip ini menaikkan satu node Proxmox VE dari 6.4 ke 7.4 terbaru (Debian 10 buster → 11 bullseye), mengikuti
panduan resmi [Upgrade from 6.x to 7.0](https://pve.proxmox.com/wiki/Upgrade_from_6.x_to_7.0). Skrip tidak pernah
reboot sendiri. Setelah node hidup di Proxmox VE 7, lanjutkan dengan [`pve-7-ke-9/`](../pve-7-ke-9/) untuk naik ke
8 dan 9. Kedua skrip memakai folder catatan yang sama (`/root/pve-upgrade`).

| Tahap | Dari → ke | Debian | Setelahnya |
|---|---|---|---|
| 1 | 6.4-x → 7.4 terbaru | 10 buster → 11 bullseye | reboot |
| 2 | lanjut dengan `pve-7-ke-9` | 11 → 12 → 13 | reboot di setiap tahap |

## Repo buster sudah mati: apa artinya

Repo Proxmox VE 6 (`download.proxmox.com/debian/pve buster`) dan repo Ceph untuk buster sudah dihapus. Debian 10
hanya tersisa di `archive.debian.org`. Akibatnya:

- Langkah wiki "update dulu ke 6.4 terbaru" tidak bisa lagi dikerjakan. Skrip memakai versi yang terpasang apa
  adanya, dengan dua syarat: pve-manager minimal 6.4, dan pemeriksa resmi `pve6to7` sudah ada.
- `pve6to7` hanya ada di paket 6.4 yang pernah diperbarui. Node 6.4 dari ISO yang tidak pernah di-update, atau
  node 6.3 ke bawah, **diblokir**. Jalan yang aman untuk node seperti itu: instal ulang dengan ISO Proxmox VE
  terbaru, lalu restore VM/CT dari backup.
- Ceph Nautilus tidak bisa lagi dinaikkan ke Octopus di node Proxmox VE 6. Cluster Ceph yang masih Nautilus
  **diblokir**; yang sudah Octopus 15.2 boleh lanjut.
- Saat `--cek`, error `apt update` dari repo buster itu wajar dan tidak dihitung sebagai BLOKIR. Error dari repo
  lain tetap BLOKIR.
- Indeks paket buster tidak bisa diunduh ulang, jadi skrip menyimpannya sebelum mengganti repo dan
  mengembalikannya bila tahap dibatalkan.
- Karena itu `--cek` juga **menguji repo bullseye** dengan `apt update` di folder sementara (repo dan indeks asli
  tidak disentuh). Jaringan/DNS yang bermasalah, mirror yang sudah menolak bullseye, langganan enterprise, dan
  keyring Debian yang terlalu lama ketahuan sebelum ada yang diubah. Rilis bullseye ditandatangani kunci yang baru
  ada di `debian-archive-keyring` 2019.1+deb10u1; node yang masih memakai 2019.1 diblokir dengan cara memasang
  versi baru dari `archive.debian.org`.

## Sebelum mulai (wajib)

1. **Backup semua VM/CT** (vzdump/PBS) ke luar node ini, lalu **uji restore** minimal satu.
2. Siapkan **akses konsol cadangan** (IPMI/iKVM/monitor). Nama NIC bisa berubah dengan kernel baru, dan MAC
   bridge berubah bila jaringan memakai `ifupdown` lama (lihat di bawah).
3. Akun root harus punya password. Wiki: tanpa password root, `sudo` ikut terhapus saat upgrade.
4. Root di ZFS yang boot legacy BIOS lewat GRUB harus pindah dulu ke `proxmox-boot-tool`
   ([panduan](https://pve.proxmox.com/wiki/ZFS:_Switch_Legacy-Boot_to_Proxmox_Boot_Tool)).
5. Ceph hyper-converged: semua daemon harus Octopus 15.2. Skrip **tidak** meng-upgrade Ceph.
6. Cluster: semua node online dan quorate, semua minimal 6.4. Kerjakan **satu node sampai selesai**, baru node
   berikutnya.
7. Matikan/migrasikan VM/CT di node yang di-upgrade (atau sengaja pakai `--izinkan-guest-jalan`).

## Cara pakai

Salin skrip ke server. Lewat SSH, jalankan **di dalam tmux**. Karena repo buster sudah mati, tmux dipasang dari
arsip Debian 10 (error `apt-get update` dari repo buster lain wajar):

```bash
echo 'deb http://archive.debian.org/debian buster main' > /etc/apt/sources.list.d/arsip-tmux.list
apt-get update; apt-get install tmux
rm /etc/apt/sources.list.d/arsip-tmux.list
```

Atau jalankan langsung dari konsol lokal/IPMI. Jangan dari Shell web UI.

```bash
tmux new -s upgrade                  # bila koneksi putus: tmux attach -t upgrade
bash upgrade-proxmox.sh              # CEK saja: tidak mengubah apa pun
bash upgrade-proxmox.sh --jalankan   # upgrade 6 -> 7
```

Hasil cek berisi `[BLOKIR]` (harus diselesaikan dulu, `--jalankan` menolak jalan) dan `[PERHATIAN]` (dibaca,
lalu dikonfirmasi saat `--jalankan`).

## Yang dilakukan `--jalankan`

1. Minta konfirmasi tertulis: `SUDAH BACKUP`, ketersediaan konsol, lalu `UPGRADE KE 7`.
2. Backup ke `/root/pve-upgrade/<waktu>-ke-pve7/`: `/etc`, `/etc/pve`, `config.db`, daftar paket, peta NIC,
   MAC bridge, indeks paket buster, info sistem, `CARA-ROLLBACK.txt`. **Salin folder ini ke luar server.**
3. Snapshot root: otomatis bila root di ZFS; snapshot LVM ditawarkan bila VG punya ruang ≥ 6 GiB.
4. Pastikan kunci repo `proxmox-release-bullseye.gpg` ada (bila belum, diunduh dan dicocokkan checksum sha512).
5. Ganti repo seperti wiki: Debian `buster` → `bullseye` dan `buster/updates` → `bullseye-security`; repo
   Proxmox ke `bullseye` (enterprise atau no-subscription); Ceph ke `ceph-octopus bullseye main`.
6. `apt update`, pastikan kandidat `proxmox-ve`/`pve-manager` benar-benar versi 7.
7. Simulasi `dist-upgrade`; batal bila ada paket inti yang akan dihapus.
8. Unduh **semua** paket dulu, baru pasang.
9. Pemeriksaan setelah pasang: `dpkg --audit`, `sshd -t`, layanan PVE, versi `ifupdown2`, bootloader,
   `pve6to7` ulang, file `.dpkg-dist` baru.

Sampai langkah 8 dimulai, kegagalan apa pun atau Ctrl+C **mengembalikan repo dan indeks paket seperti semula**
(tidak ada paket yang berubah). Setelah pemasangan dimulai tidak ada rollback otomatis: ikuti petunjuk di layar
(`dpkg --configure -a`, `apt -f install`, `apt dist-upgrade`) dan **jangan reboot** sebelum bersih.

Awal pemasangan dicatat lebih dulu di `/root/pve-upgrade/state`. Bila pemasangan terputus (Ctrl+C, SSH putus di
luar tmux, listrik padam), `--cek` berikutnya mengenalinya, menolak tahap apa pun dan `--pulihkan-repo`, dan
memberi langkah pemulihan. Setelah Anda membereskannya, `--cek` menjalankan pemeriksaan setelah pemasangan yang
sempat terlewat (hanya membaca), lalu meminta reboot.

File konfigurasi saat upgrade: file yang pernah Anda ubah dipertahankan, versi baru disimpan sebagai
`.dpkg-dist` untuk dibandingkan. Mau menjawab sendiri tiap pertanyaan dpkg: `--apt-interaktif`.

## MAC bridge

Debian 11 memakai cara baru menghitung MAC bridge (`vmbr0` dan seterusnya). Dengan `ifupdown2` versi dari repo
Proxmox VE 7, MAC lama tetap dipakai. Dengan `ifupdown` lama, MAC bridge berubah setelah reboot, dan jaringan bisa
putus bila penyedia atau switch memfilter MAC. Skrip lalu menampilkan baris `hwaddress <MAC>` untuk setiap bridge;
tambahkan di stanza bridge pada `/etc/network/interfaces` sebelum reboot. Setelah reboot, `--cek` membandingkan
MAC bridge dengan yang tercatat sebelum upgrade.

## Opsi

| Opsi | Guna |
|---|---|
| `--repo no-subscription` / `--repo enterprise` | paksa jenis repo Proxmox (bawaan: otomatis) |
| `--izinkan-guest-jalan` | tetap jalan walau VM/CT di node ini menyala |
| `--debian-arsip` | tulis repo Debian 11 tujuan ke archive.debian.org (bila mirror sudah menolak bullseye) |
| `--apt-interaktif` | jawab sendiri pertanyaan file konfigurasi dpkg |
| `--pulihkan-repo DIR` | kembalikan daftar repo (dan indeks paket buster) dari folder backup, hanya sebelum paket berubah |
| `--folder DIR` | lokasi backup (bawaan `/root/pve-upgrade`) |

## Setelah reboot

- Bersihkan cache browser (Ctrl+Shift+R).
- Jalankan `--cek`: skrip membandingkan nama NIC dan MAC bridge dengan catatan sebelum upgrade, dan menandai
  antarmuka di `/etc/network/interfaces` yang hilang. Bila jaringan mati, perbaiki dari konsol lalu `ifreload -a`.
- Ceph: naikkan Octopus → Pacific → Quincy (wiki Ceph) sebelum tahap 7 → 8.
- Cluster: setelah **semua** node di 7, role kustom yang punya `Pool.Allocate` perlu
  `pveum role modify <role> --append --privs Pool.Audit`.
- Lanjut ke 8 dan 9 dengan [`pve-7-ke-9/upgrade-proxmox.sh`](../pve-7-ke-9/).

## Uji

Folder `tests/` berisi uji dengan perintah Proxmox/Debian tiruan (fungsi bash), jadi tidak perlu root
maupun Proxmox. Perlu bash 4 atau lebih baru. Jalankan dari folder ini:

```bash
bash tests/jalankan-semua.sh
```

| File | Yang diuji |
|---|---|
| `uji-unit.sh` | repo buster → bullseye (termasuk `buster/updates`, arsip, deb822, mirror Hetzner/apt-cacher-ng), error `apt update` yang wajar, kunci dan checksum, aturan 6 → 7 (termasuk grub-pc dan `/var` terpisah), MAC bridge dan bond, indeks paket buster, `dpkg --audit`, reboot tertunda, noout |
| `uji-cek.sh` | alur penuh mode cek dalam 19 skenario, dari 6.4 dengan repo mati sampai sudah di 7: uji repo bullseye sementara, keyring Debian lama, pemasangan terputus dan yang sudah dibereskan, `--pulihkan-repo` |
| `uji-jalankan.sh` | `--jalankan`: repo dan indeks kembali persis di setiap titik gagal, penanda pemasangan, pemasangan gagal, jalur sukses no-subscription, enterprise + Ceph, dan `--debian-arsip` |

`TAMPILKAN_CONTOH=1 bash tests/jalankan-semua.sh` ikut mencetak contoh keluaran skrip. Lulus di sini
**bukan** pengganti mencoba di node uji/VM: perintah tiruan tidak menjalankan apt, dpkg, atau Proxmox
sungguhan.
