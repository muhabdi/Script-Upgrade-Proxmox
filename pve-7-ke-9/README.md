# Upgrade Proxmox VE 7.4 → 9 dengan `upgrade-proxmox.sh`

Skrip ini menaikkan satu node Proxmox VE dari 7.4.x ke 9.x terbaru, **satu tahap per jalan**, mengikuti
panduan resmi ([7 ke 8](https://pve.proxmox.com/wiki/Upgrade_from_7_to_8),
[8 ke 9](https://pve.proxmox.com/wiki/Upgrade_from_8_to_9)). Skrip tidak pernah reboot sendiri.

Tidak ada lompatan langsung 7 → 9. Jalurnya:

| Tahap | Dari → ke | Debian | Setelahnya |
|---|---|---|---|
| 1 | 7.4-x → 7.4 terbaru | 11 bullseye | reboot |
| 2 | 7.4 → 8.4 terbaru | 11 → 12 bookworm | reboot |
| 3 | 8.4 → 9.x terbaru | 12 → 13 trixie | reboot |
| 4 | update 9.x (bila ada) | 13 | reboot bila kernel baru |

## Sebelum mulai (wajib)

1. **Backup semua VM/CT** (vzdump/PBS) ke luar node ini, lalu **uji restore** minimal satu.
2. Siapkan **akses konsol cadangan** (IPMI/iKVM/monitor). Nama NIC bisa berubah setelah kernel baru.
3. Ceph hyper-converged: skrip **tidak** meng-upgrade Ceph. Sebelum tahap 2 semua daemon harus Quincy 17.2;
   sebelum tahap 3 harus Squid 19.2 (ikuti wiki Ceph Proxmox).
4. Cluster: semua node harus online dan quorate. Kerjakan **satu node sampai selesai**, baru node berikutnya.
5. Matikan/migrasikan VM/CT di node yang di-upgrade (atau sengaja pakai `--izinkan-guest-jalan`).

## Cara pakai

Salin skrip ke server, lalu **selalu di dalam tmux** (bukan Shell web UI, bukan SSH langsung):

```bash
apt install tmux          # bila belum ada
tmux new -s upgrade       # bila koneksi putus: tmux attach -t upgrade
bash upgrade-proxmox.sh             # CEK saja: tidak mengubah apa pun
bash upgrade-proxmox.sh --jalankan  # kerjakan satu tahap berikutnya
```

Ulangi siklus **cek → jalankan → reboot** sampai cek menyatakan "sudah Proxmox VE 9 terbaru".

Hasil cek berisi `[BLOKIR]` (harus diselesaikan dulu, `--jalankan` menolak jalan) dan `[PERHATIAN]` (dibaca,
lalu dikonfirmasi saat `--jalankan`).

## Yang dilakukan `--jalankan` pada tahap major (7→8, 8→9)

1. Minta konfirmasi tertulis: `SUDAH BACKUP`, ketersediaan konsol, lalu `UPGRADE KE 8`/`UPGRADE KE 9`.
2. Backup ke `/root/pve-upgrade/<waktu>-<tahap>/`: `/etc`, `/etc/pve`, `config.db`, daftar paket, peta NIC,
   info sistem, `CARA-ROLLBACK.txt`. **Salin folder ini ke luar server.**
3. Snapshot root: otomatis bila root di ZFS; snapshot LVM ditawarkan bila VG punya ruang ≥ 6 GiB.
4. Ganti repo ke rilis baru (Debian + Proxmox, format sesuai wiki), `apt update`, pastikan kandidat
   `proxmox-ve`/`pve-manager` benar-benar versi baru.
5. Simulasi `dist-upgrade`; batal bila ada paket inti yang akan dihapus.
6. Unduh **semua** paket dulu, baru pasang.
7. Pemeriksaan setelah pasang: `dpkg --audit`, `sshd -t`, layanan PVE, bootloader (menawarkan
   `grub-efi-amd64` pada UEFI+GRUB), `/etc/sysctl.conf` (8→9), `pve7to8`/`pve8to9` ulang, file
   `.dpkg-dist` baru.

Sampai langkah 6 dimulai, kegagalan apa pun atau Ctrl+C **mengembalikan repo seperti semula** (tidak ada paket
yang berubah). Setelah pemasangan dimulai tidak ada rollback otomatis: ikuti petunjuk di layar
(`dpkg --configure -a`, `apt -f install`, `apt dist-upgrade`) dan **jangan reboot** sebelum bersih.

Awal pemasangan dicatat lebih dulu di `/root/pve-upgrade/state`. Bila pemasangan terputus (Ctrl+C, SSH putus di
luar tmux, listrik padam), `--cek` berikutnya mengenalinya, menolak tahap apa pun dan `--pulihkan-repo`, dan
memberi langkah pemulihan. Setelah Anda membereskannya, `--cek` menjalankan pemeriksaan setelah pemasangan yang
sempat terlewat (hanya membaca, tanpa menawarkan perubahan), lalu meminta reboot.

File konfigurasi saat upgrade: file yang pernah Anda ubah dipertahankan, versi baru disimpan sebagai
`.dpkg-dist` untuk dibandingkan. Mau menjawab sendiri tiap pertanyaan dpkg: `--apt-interaktif`.

## Opsi

| Opsi | Guna |
|---|---|
| `--repo no-subscription` / `--repo enterprise` | paksa jenis repo Proxmox (bawaan: otomatis) |
| `--izinkan-guest-jalan` | tahap major tetap jalan walau VM/CT di node ini menyala |
| `--debian-arsip` | bila mirror Debian sudah menolak bullseye, ambil dari archive.debian.org |
| `--apt-interaktif` | jawab sendiri pertanyaan file konfigurasi dpkg |
| `--pulihkan-repo DIR` | kembalikan daftar repo dari folder backup (hanya sebelum paket berubah) |
| `--folder DIR` | lokasi backup (bawaan `/root/pve-upgrade`) |

## Setelah reboot

- Bersihkan cache browser (Ctrl+Shift+R).
- Jalankan `--cek`: skrip membandingkan nama NIC dengan peta sebelum upgrade dan menandai antarmuka di
  `/etc/network/interfaces` yang hilang. Bila jaringan mati, perbaiki dari konsol lalu `ifreload -a`.
- Setelah semua tahap selesai: hapus snapshot root bila sudah yakin, `ceph osd unset noout` (bila dipasang)
  setelah semua node selesai, dan opsional `apt modernize-sources`.

## Uji

Folder `tests/` berisi uji dengan perintah Proxmox/Debian tiruan (fungsi bash), jadi tidak perlu root
maupun Proxmox. Perlu bash 4 atau lebih baru. Jalankan dari folder ini:

```bash
bash tests/jalankan-semua.sh
```

| File | Yang diuji |
|---|---|
| `uji-unit.sh` | pembaca dan penulis repo (`.list`, deb822, mirror Hetzner/apt-cacher-ng), aturan blokir repo, simulasi apt, error `apt update`, `dpkg --audit`, reboot tertunda, noout, MAC bond, state, versi |
| `uji-cek.sh` | alur penuh mode cek dalam 16 skenario, dari 7.4-3 baru dipasang sampai 9 terbaru, termasuk pemasangan terputus, yang sudah dibereskan, dan `--pulihkan-repo` |
| `uji-jalankan.sh` | `--jalankan` tahap major: repo kembali persis di setiap titik gagal, penanda pemasangan, pemasangan gagal, jalur sukses 7→8 dan 8→9 |

`TAMPILKAN_CONTOH=1 bash tests/jalankan-semua.sh` ikut mencetak contoh keluaran skrip. Lulus di sini
**bukan** pengganti mencoba di node uji/VM: perintah tiruan tidak menjalankan apt, dpkg, atau Proxmox
sungguhan.
