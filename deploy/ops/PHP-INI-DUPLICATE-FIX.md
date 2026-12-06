# Panduan Fix Peringatan PHP Duplikat (aaPanel / BT Panel)

## Gejala

Setiap pemanggilan PHP CLI maupun PHP-FPM mengeluarkan:

```
PHP Warning:  Module "mbstring" is already loaded in Unknown on line 0
PHP Warning:  Module "pdo_pgsql" is already loaded in Unknown on line 0
```

Contoh dari server produksi:

```
$ /www/server/php/84/bin/php artisan about --only=environment
PHP Warning:  Module "mbstring" is already loaded in Unknown on line 0
PHP Warning:  Module "pdo_pgsql" is already loaded in Unknown on line 0
```

## Penyebab

Peringatan ini **selalu** berarti extension yang sama dimuat dua kali. Ada
tiga sumber pemuatan di PHP:

1. Compile-time / `php.ini` utama (`extension=mbstring`)
2. File `*.ini` tambahan di `conf.d/` (dipindai via `PHP_INI_SCAN_DIR`)
3. `dl()` di runtime (jarang, berbahaya di FPM)

Di aaPanel, `php.ini` utama biasanya **sudah** memuat extension, sementara
panel juga menulis file tambahan di `conf.d/` untuk extension yang diaktifkan
lewat UI. Hasilnya: baris `extension=` muncul di dua tempat.

Ini **tidak fatal** — PHP tetap berjalan normal. Namun:

- Output CLI menjadi kotor (menyulitkan parsing JSON/output artisan).
- Logika `if (extension_loaded('...'))` di script deploy bisa salah baca bila
  outputnya di-parse secara tekstual.
- Menutupi warning lain yang sesungguhnya penting.

## Lokasi File di aaPanel

```bash
# PHP 8.4 — sesuaikan versi bila berbeda
ls -la /www/server/php/84/etc/
#   php.ini          <- config utama
#   php-cli.ini      <- dipakai binary CLI (jika ada, ini yang utama untuk artisan)
#   conf.d/          <- extension tambahan
```

Cek juga direktori scan yang sebenarnya aktif:

```bash
/www/server/php/84/bin/php --ini
```

Contoh output yang perlu diperhatikan:

```
Configuration File (php.ini) Path: /www/server/php/84/etc
Loaded Configuration File:         /www/server/php/84/etc/php.ini
Scan for additional .ini files in: /www/server/php/84/etc/conf.d
Additional .ini files parsed:      /www/server/php/84/etc/conf.d/00-*.ini,
                                   /www/server/php/84/etc/conf.d/mbstring.ini,
                                   /www/server/php/84/etc/conf.d/pdo_pgsql.ini
```

Bila `Loaded Configuration File` dan salah satu `Additional .ini files`
sama-sama memuat extension yang sama, itulah penyebabnya.

## Daftar Semua Extension yang Double-Load

```bash
PHP=/www/server/php/84/bin/php

# 1. Semua baris extension aktif di php.ini utama
grep -nE '^\s*extension\s*=' /www/server/php/84/etc/php.ini

# 2. Semua baris extension aktif di conf.d
grep -rnE '^\s*extension\s*=' /www/server/php/84/etc/conf.d/

# 3. Daftar warning duplikat yang benar-benar terjadi
$PHP -v 2>&1 | grep -i 'already loaded'
```

Bandingkan hasil (1) dan (2). Nama yang muncul di keduanya = duplikat.

## Perbaikan

### Opsi A — Hapus dari `conf.d/` (rekomendasi aaPanel)

Pertahankan `php.ini` utama sebagai satu-satunya sumber kebenaran. Cara ini
aman untuk panel karena aaPanel menulis ulang `conf.d/` setiap kali extension
di-toggle, jadi konfigurasi tetap konsisten.

```bash
# BACKUP dulu
cp -a /www/server/php/84/etc/conf.d /root/conf.d.backup.$(date +%F-%H%M)

# Nonaktifkan baris extension mbstring di conf.d (bukan menghapus file)
for f in /www/server/php/84/etc/conf.d/*.ini; do
    sed -i -E 's/^(\s*)extension\s*=\s*"?mbstring(\.so)?"?\s*$/\1; extension=mbstring/' "$f"
    sed -i -E 's/^(\s*)extension\s*=\s*"?pdo_pgsql(\.so)?"?\s*$/\1; extension=pdo_pgsql/' "$f"
done

# Verifikasi
/www/server/php/84/bin/php -v
```

### Opsi B — Hapus dari `php.ini` utama

Gunakan bila `conf.d/` adalah mekanisme resmi panel di server tersebut.
**Hati-hati:** beberapa build aaPanel tidak memindai `conf.d/` untuk CLI,
sehingga menghapus dari `php.ini` bisa membuat extension hilang sama sekali
dari CLI. Selalu verifikasi dengan `php -m` setelah perubahan.

```bash
cp -a /www/server/php/84/etc/php.ini /root/php.ini.backup.$(date +%F-%H%M)
sed -i -E 's/^(\s*)extension\s*=\s*"?mbstring(\.so)?"?\s*$/\1; extension=mbstring/' /www/server/php/84/etc/php.ini
sed -i -E 's/^(\s*)extension\s*=\s*"?pdo_pgsql(\.so)?"?\s*$/\1; extension=pdo_pgsql/' /www/server/php/84/etc/php.ini
/www/server/php/84/bin/php -m | grep -E 'mbstring|pdo_pgsql'
```

## Restart PHP-FPM (aaPanel tidak memakai systemd)

```bash
# Cara 1 — init.d (dipakai aaPanel/BT Panel)
/etc/init.d/php-84-fpm reload

# Cara 2 — systemd unit bila ada
systemctl reload php8.4-fpm 2>/dev/null || true

# Cara 3 — cek nama service yang tersedia
ls /etc/init.d/ | grep -i php
```

Reload (bukan restart) sudah cukup untuk membaca ulang `php.ini`; restart total
akan memutus request yang sedang berjalan.

## Verifikasi

```bash
PHP=/www/server/php/84/bin/php

# 1. Tidak boleh ada baris "already loaded"
$PHP -v 2>&1 | grep -i 'already loaded' && echo "MASIH ADA DUPLIKAT" || echo "BERSIH"

# 2. Extension tetap tersedia
$PHP -m | grep -E '^(mbstring|pdo_pgsql)$'

# 3. Aplikasi tetap sehat
cd /www/wwwroot/formysha.my.id
$PHP artisan about --only=environment
$PHP artisan optimize:clear
$PHP artisan config:cache
$PHP artisan route:cache
$PHP artisan view:cache
```

Untuk PHP-FPM, cek juga lewat web: buka satu halaman aplikasi dan pastikan
tidak ada error di `storage/logs/laravel-YYYY-MM-DD.log`.

## Catatan Khusus `pdo_pgsql`

`pdo_pgsql` tidak dibutuhkan ForMysha — proyek ini memakai **MySQL**
(`DB_CONNECTION=mysql`). Memuatnya tidak berbahaya, tetapi menghapus extension
yang tidak dipakai mengurangi permukaan serangan dan mempercepat startup FPM.

Bila ragu, cara paling aman adalah **menonaktifkan sepenuhnya**:

```bash
# Nonaktifkan di SEMUA lokasi (php.ini + conf.d)
for f in /www/server/php/84/etc/php.ini /www/server/php/84/etc/conf.d/*.ini; do
    sed -i -E 's/^(\s*)extension\s*=\s*"?pdo_pgsql(\.so)?"?\s*$/\1; extension=pdo_pgsql/' "$f"
done
/etc/init.d/php-84-fpm reload
```

## Rollback

```bash
# Kembalikan conf.d
rm -rf /www/server/php/84/etc/conf.d
cp -a /root/conf.d.backup.* /www/server/php/84/etc/conf.d

# Atau kembalikan php.ini
cp -a /root/php.ini.backup.* /www/server/php/84/etc/php.ini

/etc/init.d/php-84-fpm reload
```

## Peringatan Penting

- **Jangan** menghapus baris extension tanpa backup; recovery di server
  produksi tanpa backup berarti downtime.
- **Jangan** mengandalkan `php -v` untuk memastikan FPM membaca config yang
  sama — CLI dan FPM bisa memakai `php.ini` berbeda (`php.ini` vs
  `php-cli.ini`). Verifikasi keduanya:
  `/www/server/php/84/bin/php --ini` (CLI) dan cek info FPM dari panel.
- Perubahan `php.ini` akan **hilang** bila aaPanel melakukan repair/upgrade
  extension. Periksa ulang `php -v` setelah ada perubahan konfigurasi panel.
