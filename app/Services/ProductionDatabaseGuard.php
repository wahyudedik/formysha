<?php

namespace App\Services;

use RuntimeException;

/**
 * Guard fail-fast: menolak production yang diam-diam jatuh ke SQLite.
 *
 * Insiden 1.3 GB `storage/logs/laravel.log` di production bukan disebabkan
 * volume log normal, melainkan ~140.000 baris error
 * "Database file at path [.../database/database.sqlite] does not exist".
 *
 * Rantainya: proses berjalan tanpa `.env` yang terbaca -> Laravel memakai
 * fallback `config/database.php` (`env('DB_CONNECTION', 'sqlite')`) -> SQLite
 * yang tidak pernah ada -> karena cache dan session juga default `database`,
 * SETIAP operasi memicu query baru.
 *
 * Bahaya sesungguhnya adalah sifatnya yang SENYAP: aplikasi tidak error saat
 * boot, sehingga cron `schedule:run` dan Supervisor queue worker terus restart
 * tanpa ada yang menyadari konfigurasinya rusak.
 *
 * Class ini sengaja bebas dari state global (tidak memanggil `config()`,
 * `app()`), sehingga dapat diuji tanpa memutasi environment aplikasi.
 */
class ProductionDatabaseGuard
{
    /**
     * Perintah artisan yang tetap diizinkan berjalan walau `database.default`
     * tidak valid di production.
     *
     * Tanpa pengecualian ini, guard fail-fast membuat aplikasi mustahil
     * dipulihkan: `php artisan config:cache` ikut gagal sebelum operator sempat
     * memperbaiki `.env`. Semua perintah di sini bersifat perbaikan
     * konfigurasi/cache, bukan pemrosesan data pengguna.
     *
     * @var list<string>
     */
    public const RECOVERY_COMMANDS = [
        'about',
        'cache:clear',
        'clear-compiled',
        'config:cache',
        'config:clear',
        'key:generate',
        'optimize',
        'optimize:clear',
        'package:discover',
        'route:cache',
        'route:clear',
        'storage:link',
        'storage:migrate-private',
        'view:cache',
        'view:clear',
    ];

    /**
     * Lempar exception bila production memakai SQLite tanpa opt-in eksplisit.
     *
     * Pada perintah pemulihan (lihat RECOVERY_COMMANDS), exception tidak
     * dilempar agar operator tetap bisa memperbaiki `.env`; sebagai gantinya
     * peringatan ditulis ke STDERR supaya akar masalah tidak hilang.
     *
     * @throws RuntimeException
     */
    public function assertConfigurationIsUsable(
        string $environment,
        ?string $defaultConnection,
        bool $allowSqliteInProduction,
        bool $isRecoveryCommand,
        string $envPath = '.env',
    ): void {
        if ($environment !== 'production') {
            return;
        }

        if ($defaultConnection !== 'sqlite') {
            return;
        }

        if ($allowSqliteInProduction) {
            return;
        }

        $message = sprintf(
            'DB_CONNECTION tidak terbaca di production: aplikasi jatuh ke default "sqlite". '
            .'Periksa apakah %s ada, dimiliki user web, dan dapat dibaca '
            .'(contoh: chown www:www .env && chmod 640 .env), lalu jalankan '
            .'`php artisan optimize:clear && php artisan config:cache`. '
            .'Bila SQLite memang disengaja, set ALLOW_SQLITE_IN_PRODUCTION=true.',
            $envPath,
        );

        if ($isRecoveryCommand) {
            $this->warnRecoveryCommand($message);

            return;
        }

        throw new RuntimeException($message);
    }

    /**
     * True bila argumen proses saat ini adalah perintah pemulihan konfigurasi.
     *
     * @param  list<string>  $arguments  Biasanya `$_SERVER['argv']`.
     */
    public static function isRecoveryCommand(bool $runningInConsole, array $arguments): bool
    {
        if (! $runningInConsole) {
            return false;
        }

        foreach ($arguments as $argument) {
            if (! is_string($argument) || str_starts_with($argument, '-')) {
                continue;
            }

            if (in_array($argument, self::RECOVERY_COMMANDS, true)) {
                return true;
            }
        }

        return false;
    }

    /**
     * Tulis peringatan ke STDERR tanpa menggagalkan perintah pemulihan.
     */
    private function warnRecoveryCommand(string $message): void
    {
        if (defined('STDERR')) {
            fwrite(STDERR, PHP_EOL.'[PERINGATAN] '.$message.PHP_EOL.PHP_EOL);
        }
    }
}
