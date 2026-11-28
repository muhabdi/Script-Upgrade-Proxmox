# Script Upgrade Proxmox

Kumpulan skrip untuk menaikkan versi Proxmox VE secara bertahap dan hati-hati. Setiap jalur upgrade ada di foldernya sendiri. Semua skrip memakai aturan yang sama: bawaannya hanya mengecek, satu tahap per jalan, tidak pernah reboot sendiri, dan membuat backup sebelum mengubah apa pun.

## Jalur yang tersedia

| Jalur | Folder | Debian | Status |
|---|---|---|---|
| 7.4 → 8.4 → 9.x terbaru | [`pve-7-ke-9/`](pve-7-ke-9/) | 11 bullseye → 12 bookworm → 13 trixie | Belum pernah dijalankan di host sungguhan; baru diuji dengan perintah tiruan. Coba dulu di node uji atau VM. |

Jalur lain, misalnya 6.4 → 7.4 atau 9 → 10 setelah rilis, ditambahkan sebagai folder baru dengan susunan yang sama (lihat *Menambah jalur versi* di bawah).

## Cara pakai singkat

1. Backup semua VM/CT ke luar node (vzdump/PBS) dan uji restore minimal satu.
2. Siapkan akses konsol cadangan (IPMI/iKVM/monitor), karena nama NIC bisa berubah setelah kernel baru.
3. Salin folder jalur yang sesuai ke node, lalu jalankan **di dalam tmux** (bukan Shell web UI, bukan SSH langsung):

   ```bash
   apt install tmux
   tmux new -s upgrade
   bash upgrade-proxmox.sh             # cek saja, tidak mengubah apa pun
   bash upgrade-proxmox.sh --jalankan  # kerjakan satu tahap berikutnya
   ```

4. Ulangi siklus **cek → jalankan → reboot** sampai cek menyatakan versi tujuan sudah terpasang.
5. Pada cluster: kerjakan satu node sampai selesai, baru node berikutnya.

Rincian setiap jalur (tahap, opsi, pemulihan) ada di README foldernya.

## Aturan bersama semua skrip

- **Cek dulu.** Tanpa opsi, skrip hanya memeriksa dan melaporkan `[BLOKIR]` (harus diselesaikan) atau `[PERHATIAN]` (dibaca, lalu dikonfirmasi).
- **Satu tahap per jalan** dengan `--jalankan`, termasuk konfirmasi tertulis sebelum upgrade major.
- **Tidak pernah reboot sendiri**, dan menolak berjalan lewat SSH di luar tmux/screen.
- **Backup sebelum mengubah apa pun:** `/etc`, `/etc/pve`, `config.db`, daftar paket, peta NIC, dan snapshot root bila memungkinkan.
- **Gagal sebelum paket dipasang** (atau Ctrl+C): repo APT dikembalikan persis seperti semula. Setelah pemasangan dimulai tidak ada rollback otomatis; ikuti petunjuk di layar.
- Mengikuti wiki resmi Proxmox untuk jalur tersebut. Ceph tidak di-upgrade oleh skrip.

## Menambah jalur versi

1. Buat folder `pve-<dari>-ke-<ke>/`, misalnya `pve-6-ke-7/`, berisi `upgrade-proxmox.sh` dan `README.md`.
2. Ikuti aturan bersama di atas dan rujuk wiki resmi Proxmox untuk jalur itu (`Upgrade_from_X_to_Y`).
3. Uji dengan perintah tiruan di `tests/` folder itu (contoh: [`pve-7-ke-9/tests/`](pve-7-ke-9/tests/)), lalu di node uji/VM, sebelum dipakai di produksi.
4. Tambahkan baris di tabel *Jalur yang tersedia*, lengkap dengan statusnya.

## Riwayat

Skrip 7.4 → 9 awalnya dibuat di repo JagaServer AI (`tools/upgrade-proxmox.sh`, 28 November 2026), lalu dipindah ke repo ini supaya bisa dikembangkan untuk jalur versi lain.
