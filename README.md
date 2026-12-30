# Guacamole di Oracle Cloud — Remote Desktop Windows dari Browser

Paket deploy [Apache Guacamole](https://guacamole.apache.org/) 1.6.0 untuk
mengendalikan Windows Server yang berjalan di Oracle Cloud Infrastructure
(OCI) langsung dari browser, tanpa aplikasi RDP. Cukup buka URL, login,
klik koneksi, desktop Windows muncul di tab browser.

Prinsip keamanannya satu: **port RDP 3389 tidak pernah dibuka ke internet
publik.** Ada dua jalur deploy:

1. **VM Linux terpisah** di VCN yang sama (panduan utama di bawah), atau
2. **Tanpa instance baru**: Guacamole berjalan di WSL2 + Docker di dalam
   Windows Server itu sendiri, lalu RDP ke host-nya
   (lihat [Jalur tanpa instance baru](#jalur-tanpa-instance-baru-windows-yang-sama)).

Di kedua jalur, hanya Guacamole yang menghubungi Windows lewat RDP;
browser tidak pernah berbicara RDP langsung.

## Jalur tanpa instance baru (Windows yang sama)

Untuk yang tidak mau membuat VM Linux tambahan: gateway Guacamole
dipasang di **WSL2 Ubuntu + Docker di dalam Windows Server itu
sendiri**, lalu guacd RDP ke host Windows (`windows-host`, alias
`host.docker.internal`, diarahkan ke IP gateway WSL oleh
`docker-compose.windows.yml`). Tidak ada instance baru dan tidak ada
biaya tambahan; bebannya hanya WSL2 + 3 container kecil di Windows
yang sudah berjalan.

```text
Browser (di mana saja)
   |  HTTPS
   v
Cloudflare Tunnel (opsional, tanpa port publik)
   |
   v
Windows Server yang sama
   WSL2 Ubuntu -> Docker: guacamole -> guacd -> PostgreSQL
                              |  RDP 3389 ke host Windows (windows-host)
                              v
                        Desktop Windows ini
```

### Cara menjalankan (3 langkah)

1. Di Windows Server, buka **PowerShell sebagai Administrator**,
   unduh installer-nya:

   ```powershell
   Invoke-WebRequest https://raw.githubusercontent.com/ayamzbalie/guacamole-oracle/main/install-windows.ps1 -OutFile install-windows.ps1
   ```

2. Jalankan. Tanpa token, Guacamole hanya bisa dibuka dari Windows
   ini sendiri; dengan token Cloudflare Tunnel, bisa dari browser
   mana saja tanpa membuka port publik:

   ```powershell
   # lokal saja:
   powershell -ExecutionPolicy Bypass -File .\install-windows.ps1

   # dari mana saja lewat Cloudflare Tunnel
   # (public hostname tunnel diarahkan ke http://guacamole:8080):
   powershell -ExecutionPolicy Bypass -File .\install-windows.ps1 -TunnelToken <token>
   ```

   Installer ini idempotent dan melakukan: mengaktifkan fitur WSL2
   (berhenti dengan pesan jelas bila perlu restart — restart lalu
   jalankan lagi perintah yang sama), menginstall distro Ubuntu,
   mengaktifkan Remote Desktop + NLA, membuat rule firewall RDP
   **hanya dari IP WSL (/32)**, menginstall Docker di dalam WSL,
   clone/update repo ini, membuat `.env` password acak, menjalankan
   container, dan mendaftarkan Scheduled Task `GuacamoleWSL` agar
   Guacamole ikut menyala tiap Windows boot.

3. Buka `http://localhost:8080/guacamole/` di Windows ini (atau
   hostname tunnel + `/guacamole/`), login `guacadmin` / `guacadmin`,
   **segera ganti password**, lalu buat koneksi RDP dengan
   **hostname `windows-host`**, port `3389`, security mode **NLA**,
   username user Windows ini. Aktifkan TOTP seperti Langkah 7 di
   jalur VM terpisah.

### Catatan jalur Windows

- IP host Windows dilihat dari WSL bisa berubah setelah restart.
  `scripts/start-windows.sh` (dipanggil installer dan Scheduled
  Task) mendeteksinya ulang dan memperbarui `WINDOWS_HOST_IP` di
  `.env` setiap kali jalan, jadi hostname `windows-host` tetap benar.
- IP distro WSL juga bisa berubah; rule firewall `Guacamole-WSL-RDP-*`
  dibuat untuk IP WSL saat installer jalan. Bila setelah restart
  koneksi RDP dari Guacamole timeout, jalankan ulang
  `install-windows.ps1` untuk memperbarui rule-nya.
- Web Guacamole hanya terikat ke `127.0.0.1:8080`. Dari perangkat
  lain gunakan Cloudflare Tunnel (disarankan, tambahkan Cloudflare
  Access) atau Tailscale di Windows ini. **Jangan** publish port
  8080 ke publik tanpa HTTPS + TOTP.
- **Peringatan RDP publik:** setelah Guacamole + tunnel terbukti
  jalan, hapus aturan ingress 3389 dari `0.0.0.0/0` di security
  list/NSG Oracle. Selama aturan itu ada, Windows tetap bisa
  di-brute-force langsung dari internet dan manfaat Guacamole
  hilang. Aplikasi RDP langsung dari laptop juga tidak lagi
  diperlukan setelah jalur browser ini jalan.
- Syarat: Windows Server 2022 atau lebih baru, dan shape VM Oracle
  yang mengekspos virtualisasi bersarang (nested virtualization)
  untuk WSL2. Bila distro WSL gagal start karena virtualisasi,
  jalur ini tidak bisa dipakai di shape itu; gunakan jalur VM Linux
  terpisah di bawah.
- Docker di sini adalah Docker Engine di dalam WSL2 (gratis), bukan
  Docker Desktop. Data Guacamole ada di volume Docker di distro WSL;
  backup dengan `./scripts/backup.sh` dari dalam WSL dan salin
  hasilnya keluar Windows ini.


## Arsitektur (jalur VM Linux terpisah)

```text
Browser (di mana saja)
   |  HTTPS
   v
Cloudflare Tunnel / Tailscale / Caddy+domain      <- jalur akses web
   |
   v
VM Linux kecil (Oracle, VCN sama)                 <- repo ini jalan di sini
   guacamole (web) -> guacd -> PostgreSQL         (Docker Compose)
   |  RDP 3389, jaringan privat saja
   v
Windows Server (Oracle, VCN sama)
```

- `guacamole` — aplikasi web (login, daftar koneksi), port 8080 di container,
  di host hanya terikat ke `127.0.0.1` secara default.
- `guacd` — daemon yang benar-benar berbicara RDP ke Windows. Port 4822
  tidak dipublish sama sekali.
- `postgres` — menyimpan user, koneksi, dan izin. Port 5432 tidak dipublish.
- Akses web dari luar lewat salah satu jalur di bawah; tidak ada jalur yang
  mengharuskan membuka 3389, 4822, atau 5432 ke publik.

### Tiga jalur akses web (pilih satu)

| Jalur | Port publik dibuka | Butuh | Catatan |
|---|---|---|---|
| **Cloudflare Tunnel** (direkomendasikan) | tidak ada | akun Cloudflare + domain | URL publik tapi hanya lewat tunnel; bisa ditambah Cloudflare Access |
| **Tailscale** | tidak ada | akun Tailscale | URL hanya bisa dibuka dari device yang login Tailscale yang sama |
| **Caddy + domain sendiri** | 80, 443 | domain + DNS ke IP publik VM | HTTPS Let's Encrypt otomatis; halaman login terekspos ke internet, wajib TOTP |

## Yang dibutuhkan

1. Windows Server yang sudah berjalan di OCI, Remote Desktop aktif.
2. Satu VM Linux kecil di **VCN yang sama** (subnet sama paling simpel):
   Ubuntu 24.04, shape Always Free ARM (Ampere A1, 1–2 OCPU / 6–12 GB)
   atau x86 kecil juga cukup. Image Guacamole 1.6.0 tersedia untuk ARM
   dan x86.
3. Catat **IP privat** kedua VM (mis. `10.0.0.10` untuk Guacamole,
   `10.0.0.20` untuk Windows). IP privat terlihat di halaman detail
   instance di console OCI. Semua contoh di bawah memakai IP contoh ini;
   ganti dengan IP privat sebenarnya.

> Catatan akun kampus/institusi: periksa kebijakan pemakaian akunnya.
> Resource di akun belajar bisa direset atau dihapus mengikuti jadwal
> mata kuliah, jadi jangan jadikan satu-satunya tempat data penting dan
> selalu punya backup di luar VM.

## Langkah 1 — Buat VM Linux di Oracle

1. Console OCI → **Compute → Instances → Create instance**.
2. Image: **Canonical Ubuntu 24.04**. Shape: Always Free eligible bila
   tersedia (VM.Standard.A1.Flex 1 OCPU / 6 GB sudah cukup).
3. Networking: pilih **VCN dan subnet yang sama** dengan Windows Server.
   Public IPv4 boleh ada untuk SSH awal; untuk jalur Tunnel/Tailscale,
   IP publik tidak wajib setelah setup selesai.
4. SSH keys: upload public key sendiri (jangan pakai password SSH).
5. Create, tunggu status **Running**, catat IP privat dan IP publiknya.

## Langkah 2 — Atur security list / NSG (penting)

OCI menyaring trafik di level subnet (security list) dan/atau instance
(Network Security Group/NSG). Aturan di bawah ditulis sebagai NSG;
security list bentuknya sama. Aturan OCI bersifat *stateful*, jadi
balasan koneksi otomatis diizinkan.

### NSG untuk VM Guacamole (Linux)

Ingress:

| Source | Protokol/Port | Kapan |
|---|---|---|
| IP publik sendiri `/32` | TCP 22 (SSH) | selalu; jangan `0.0.0.0/0` |
| `0.0.0.0/0` | TCP 80, TCP 443, UDP 443 | **hanya** jalur Caddy |
| — | (tidak ada aturan web) | jalur Tunnel / Tailscale |

Egress: biarkan default (semua), atau batasi ke: TCP 3389 ke IP privat
Windows `/32`, TCP 443 ke internet (pull image, tunnel, update),
UDP 53/TCP 53 DNS, UDP 123 NTP.

### NSG untuk Windows Server

Ingress:

| Source | Protokol/Port | Kapan |
|---|---|---|
| **IP privat VM Guacamole `/32`** | TCP 3389 dan UDP 3389 | selalu — ini satu-satunya sumber RDP |
| IP publik sendiri `/32` | TCP 3389 | hanya sementara bila masih perlu RDP langsung untuk setup; hapus setelah Guacamole jalan |

**Hapus aturan ingress 3389 dari `0.0.0.0/0` bila ada.** Itu aturan yang
paling sering membuat Windows Server di cloud kena brute force.

Egress: biarkan default.

Di dalam Windows sendiri, pastikan juga:

- **Settings → System → Remote Desktop** aktif, dan opsi
  *Require devices to use Network Level Authentication* dicentang.
- Windows Firewall: rule *Remote Desktop* aktif, scope-nya boleh
  dipersempit ke IP privat VM Guacamole.

## Langkah 3 — Install Docker di VM Linux

SSH ke VM Linux (`ssh ubuntu@<IP-publik-vm>`), lalu:

```bash
sudo apt update
sudo apt install -y ca-certificates curl git
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
  https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io \
  docker-buildx-plugin docker-compose-plugin
sudo usermod -aG docker $USER
```

Logout lalu login lagi agar grup `docker` terbaca, kemudian cek:

```bash
docker --version
docker compose version
```

## Langkah 4 — Clone repo dan jalankan setup

```bash
git clone https://github.com/ayamzbalie/guacamole-oracle.git
cd guacamole-oracle
./setup.sh
```

`setup.sh` bersifat idempotent (aman dijalankan berulang) dan melakukan:

1. Mengecek Docker dan plugin Compose.
2. Membuat `.env` dengan password database acak bila belum ada
   (izin file `600`; `.env` tidak pernah masuk git).
3. Mengambil skema database dari image `guacamole/guacamole:1.6.0`
   ke `initdb/001-initdb.sql`. Langkah ini harus terjadi **sebelum**
   PostgreSQL pertama kali jalan, karena skema hanya dimuat saat
   volume database masih kosong.
4. Memvalidasi `docker-compose.yml`, menarik image, menjalankan container.

Untuk mengubah nilai sendiri, salin `.env.example` menjadi `.env` dan isi
manual; password kuat bisa dibuat dengan `./scripts/generate-password.sh`.

Cek status:

```bash
docker compose ps
docker compose logs -f guacamole   # Ctrl+C untuk keluar dari log
```

Tes lokal lewat SSH tunnel dari laptop:

```bash
ssh -L 8080:127.0.0.1:8080 ubuntu@<IP-publik-vm>
# lalu buka http://127.0.0.1:8080/guacamole/ di browser
```

## Langkah 5 — Pilih jalur akses web

### Jalur B (direkomendasikan): Cloudflare Tunnel

Tidak ada port publik yang dibuka; Guacamole hanya terikat ke loopback.

1. Dashboard Cloudflare → **Zero Trust → Networks → Tunnels →
   Create a tunnel** (tipe *Cloudflared*), beri nama, simpan.
2. Pada langkah install connector, salin **token**-nya saja
   (string panjang setelah `--token`), jangan jalankan perintahnya.
3. Di VM, isi token ke `.env`: `CLOUDFLARE_TUNNEL_TOKEN=<token>`.
4. Masih di dashboard tunnel → **Public Hostname → Add**:
   subdomain/domain pilihan, service **HTTP**, URL `guacamole:8080`
   (nama service di jaringan Docker Compose repo ini).
5. Jalankan: `./setup.sh --tunnel`
6. Buka `https://<hostname>/guacamole/`.
7. Sangat disarankan: tambah **Cloudflare Access** di hostname itu
   (Zero Trust → Access → Applications) agar halaman login Guacamole
   tidak bisa dibuka sembarang orang.

### Jalur Tailscale

1. Install Tailscale di VM Linux dan di device yang dipakai membuka
   browser, login ke tailnet yang sama:

   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   sudo tailscale up
   tailscale ip -4   # catat IP 100.x.x.x VM ini
   ```

2. Di `.env`, set `GUACAMOLE_BIND=<IP-Tailscale-VM>` agar web hanya
   terikat ke antarmuka Tailscale, lalu `./setup.sh`.
3. Buka `http://<IP-Tailscale-VM>:8080/guacamole/` dari device lain
   di tailnet yang sama. Untuk HTTPS, `tailscale serve` bisa dipakai
   sebagai reverse proxy lokal.

### Jalur A: Caddy + domain sendiri

1. Arahkan DNS `A` record domain (mis. `remote.contoh.com`) ke IP
   publik VM Linux.
2. Buka ingress TCP 80, TCP 443, UDP 443 di NSG VM Guacamole
   (lihat tabel Langkah 2).
3. Di `.env`, set `GUACAMOLE_DOMAIN=remote.contoh.com`.
4. Jalankan: `./setup.sh --caddy`
5. Buka `https://remote.contoh.com/guacamole/`. Sertifikat Let's
   Encrypt dibuat Caddy otomatis.

Karena halaman login terekspos ke internet pada jalur ini, TOTP
(Langkah 7) bukan opsional.

## Langkah 6 — Login pertama dan buat koneksi RDP

1. Login dengan user bawaan **`guacadmin` / `guacadmin`**.
2. **Segera ganti password**: menu user (kanan atas) →
   **Settings → Preferences → Change Password**.
3. Buat user admin kedua sebagai cadangan agar tidak terkunci di luar:
   **Settings → Users → New User**, beri semua izin sistem.
   User harian sebaiknya bukan admin; buat user biasa yang hanya
   diberi akses ke koneksi Windows.
4. Buat koneksi: **Settings → Connections → New Connection**.
   - Name: bebas, mis. `Windows Server`
   - Protocol: **RDP**
   - Hostname: **IP privat** Windows Server (mis. `10.0.0.20`)
   - Port: `3389`
   - Username: user Windows yang akan dipakai login
     (password boleh dikosongkan agar diminta saat koneksi dibuka,
     atau diisi agar langsung masuk — sadari risikonya)
   - Security mode: **NLA** (sesuai pengaturan Windows di Langkah 2);
     bila gagal, coba **Any**
   - *Ignore server certificate*: centang hanya bila sertifikat
     self-signed Windows memang belum diganti; lebih baik pasang
     sertifikat yang benar di Windows dan biarkan tidak dicentang
   - Display: biarkan default; aktifkan *Enable drive* / clipboard
     hanya bila memang perlu transfer file dan copy-paste
5. Simpan, kembali ke **Home**, klik koneksinya. Desktop Windows
   seharusnya muncul di browser. Menu Guacamole saat sesi berjalan:
   `Ctrl+Alt+Shift`.

## Langkah 7 — Aktifkan TOTP (2FA)

Setelah password admin diganti:

1. Di `.env`, set `TOTP_ENABLED=true`.
2. Jalankan ulang: `docker compose up -d`
   (tambahkan `--profile tunnel` atau `--profile caddy` sesuai jalur).
3. Login lagi; Guacamole meminta enroll: pindai QR dengan aplikasi
   authenticator (Google Authenticator, Aegis, 1Password, dll.),
   masukkan kode 6 digit untuk konfirmasi.
4. Simpan kode pemulihan/secret di password manager. Di Guacamole
   1.6.0, kewajiban TOTP bisa dimatikan per user/grup dari
   **Settings → Users** bila ada user yang memang tidak memakai 2FA.

## Backup dan restore

Data penting Guacamole (user, koneksi, izin) ada di volume Docker
`postgres_data`. Backup logisnya:

```bash
./scripts/backup.sh
# hasil: backups/guacamole-YYYYMMDD-HHMMSS.sql.gz
```

Jadwalkan mingguan misalnya dengan cron, dan **salin file backup ke
luar VM** (object storage, laptop, dsb.). Backup yang hanya ada di
mesin yang sama ikut hilang bila VM dihapus.

Restore ke instalasi baru (volume database masih kosong/baru):

```bash
docker compose up -d postgres
gunzip -c backups/guacamole-<tanggal>.sql.gz \
  | docker compose exec -T postgres \
      psql -U guacamole_user -d guacamole_db
docker compose up -d
```

Catatan: restore menimpa isi database tujuan. Lakukan hanya pada
instalasi yang memang mau diganti isinya, dan backup dulu keadaan
sekarang sebelum restore.

Volume lain: `guac_drive` (file drive bersama) dan `guac_record`
(rekaman sesi) hanya terisi bila fitur itu diaktifkan per koneksi;
`caddy_data` menyimpan sertifikat TLS jalur Caddy.

## Update

1. Baca release notes Guacamole; sebagian rilis butuh script upgrade
   database.
2. Backup dulu: `./scripts/backup.sh`
3. Naikkan tag `guacamole/guacd` dan `guacamole/guacamole` di
   `docker-compose.yml` ke versi yang sama, lalu:

   ```bash
   docker compose pull
   docker compose up -d
   ```

Jangan memakai tag `latest` untuk Guacamole; versi di-pin di repo ini
(1.6.0) agar upgrade terjadi saat memang direncanakan.

## Troubleshooting

- **Halaman Guacamole tidak terbuka** — `docker compose ps` dan
  `docker compose logs guacamole`. Pastikan jalur akses sesuai bind:
  default hanya `127.0.0.1:8080`, jadi dari luar harus lewat tunnel,
  Tailscale, Caddy, atau SSH tunnel.
- **Login guacadmin ditolak / tabel tidak ada** — skema belum termuat,
  biasanya karena PostgreSQL pertama kali jalan sebelum
  `initdb/001-initdb.sql` ada. Perbaiki: pastikan file skema ada,
  lalu hapus volume database dan mulai ulang
  (`docker compose down -v` menghapus **semua** data Guacamole;
  lakukan hanya pada instalasi baru yang masih kosong).
- **Koneksi RDP timeout** — cek berurutan: IP privat Windows benar,
  NSG Windows mengizinkan 3389 dari IP privat VM Guacamole, Remote
  Desktop + NLA aktif di Windows, lalu tes dari VM Linux:
  `nc -vz <IP-privat-windows> 3389`.
- **RDP gagal autentikasi/NLA** — username harus user yang memang
  boleh Remote Desktop di Windows; coba security mode **Any** untuk
  membedakan masalah sertifikat vs kredensial.
- **Caddy gagal dapat sertifikat** — DNS belum mengarah ke VM atau
  ingress 80/443 belum dibuka; cek `docker compose logs caddy`.

## Checklist keamanan

- [ ] Ingress 3389 di Windows hanya dari IP privat VM Guacamole `/32`
- [ ] SSH VM Linux hanya dari IP sendiri `/32`, login pakai key
- [ ] Password `guacadmin` sudah diganti, ada admin cadangan
- [ ] TOTP aktif untuk semua user
- [ ] `.env` izin `600`, tidak ter-commit, password DB acak panjang
- [ ] Jalur Tunnel/Tailscale dipilih, atau Caddy + TOTP + Access bila publik
- [ ] Backup database terjadwal dan tersalin ke luar VM
- [ ] Update OS VM Linux dan image Docker berkala

## Lisensi

MIT. Apache Guacamole adalah proyek Apache Software Foundation;
repo ini hanya paket konfigurasi deploy, bukan bagian dari proyek
Guacamole.
