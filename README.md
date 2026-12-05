# MotoLink Intercom (Flutter — iOS & Android)

Proyek Flutter lengkap untuk intercom helm lintas **iOS & Android** dengan fitur:
1. **Auto-Failover** otomatis (`connectivity_plus`): saat ada Internet memakai **LiveKit Voice Room**, begitu Internet putus otomatis pindah ke **Local Hotspot UDP Audio**.
2. **Hands-Free (VOX)** & **Push-to-Talk** (`record` + `permission_handler`).
3. **Audio Lokal Lintas OS** (`RawDatagramSocket` UDP Port `45454` + `flutter_pcm_sound`).

---

## Panduan Build Otomatis di Codemagic (Tanpa Instal Flutter/Xcode)

### Langkah 1: Upload ke GitHub
1. Buat akun gratis di **https://github.com** lalu buat repositori baru (misal: `motolink-intercom`).
2. Ekstrak file `.zip` ini, lalu unggah seluruh isi folder `motolink_intercom` (termasuk `codemagic.yaml`) ke repositori tersebut.

### Langkah 2: Build File `.apk` (Android)
1. Buka **https://codemagic.io** dan login memakai akun **GitHub**.
2. Klik **Add application** $\rightarrow$ pilih repositori `motolink-intercom`.
3. Pilih workflow **MotoLink Android APK** (otomatis terbaca dari `codemagic.yaml`), lalu klik **Start new build**.
4. Setelah selesai (~5 menit), unduh file **`app-release.apk`** dan kirim ke HP Android teman-temanmu untuk langsung diinstal.

### Langkah 3: Build File `.ipa` (iPhone / iOS)
1. Di Codemagic, buka menu **Teams / Personal Account $\rightarrow$ Integrations $\rightarrow$ Apple Developer Portal** dan hubungkan akun Apple Developer milikmu (diperlukan oleh Apple untuk *code signing* iPhone).
2. Pilih workflow **MotoLink iOS IPA**, lalu klik **Start new build**.
3. Setelah selesai, unduh `.ipa` atau distribusikan langsung ke iPhone-mu lewat **TestFlight**.

---

## Cara Mengaktifkan Voice Room Internet (Gratis via LiveKit Cloud)
1. Daftar gratis di **https://cloud.livekit.io** dan buat 1 Project.
2. Di menu **Settings $\rightarrow$ Keys**, buat **Room Token** untuk nama room (misal `touring-squad`).
3. Buka aplikasi MotoLink di HP, ketuk ikon **⚙️ (Settings)** di kanan atas, masukkan **Server URL (`wss://...`)** dan **Room Token**, lalu ketuk **Save & Connect Room**.
4. Jika belum sempat membuat akun LiveKit, biarkan kosong saja—aplikasi tetap bisa langsung dipakai dalam mode **Local Hotspot UDP**!
