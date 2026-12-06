<?php

namespace App\Providers;

use App\Services\ProductionDatabaseGuard;
use Illuminate\Auth\Notifications\VerifyEmail;
use Illuminate\Notifications\Messages\MailMessage;
use Illuminate\Support\ServiceProvider;

class AppServiceProvider extends ServiceProvider
{
    /**
     * Register any application services.
     */
    public function register(): void
    {
        //
    }

    /**
     * Bootstrap any application services.
     */
    public function boot(): void
    {
        $this->guardAgainstSilentSqliteFallback();
        $this->registerVerifyEmailWhatsAppFooter();
    }

    /**
     * Fail-fast: hentikan production yang tidak sengaja jatuh ke SQLite.
     *
     * Logika keputusan ada di ProductionDatabaseGuard agar dapat diuji tanpa
     * memutasi environment aplikasi. Ringkasnya: proses tanpa `.env` terbaca
     * memakai fallback `config/database.php` (`sqlite`), file-nya tidak ada,
     * dan karena cache & session juga default `database`, setiap operasi
     * menghasilkan error baru — ~140.000 baris dan `laravel.log` 1.3 GB pada
     * insiden nyata. Guard ini membuatnya gagal sekali, dengan jelas.
     */
    private function guardAgainstSilentSqliteFallback(): void
    {
        (new ProductionDatabaseGuard)->assertConfigurationIsUsable(
            environment: $this->app->environment(),
            defaultConnection: config('database.default'),
            allowSqliteInProduction: (bool) config('database.allow_sqlite_in_production'),
            isRecoveryCommand: ProductionDatabaseGuard::isRecoveryCommand(
                runningInConsole: $this->app->runningInConsole(),
                arguments: array_values((array) ($_SERVER['argv'] ?? [])),
            ),
            envPath: $this->app->basePath('.env'),
        );
    }

    /**
     * Suntik baris bantuan WhatsApp ke email verifikasi bawaan Laravel.
     *
     * Pendekatan `toMailUsing()` dipilih agar tidak perlu mempublish vendor view
     * maupun membuat class notifikasi tambahan. Link verifikasi bertanda tangan
     * (`$url`) tetap dipakai sebagai tombol utama.
     */
    private function registerVerifyEmailWhatsAppFooter(): void
    {
        VerifyEmail::toMailUsing(function ($notifiable, string $url): MailMessage {
            $whatsAppUrl = 'https://wa.me/'.config('app.support_whatsapp');

            return (new MailMessage)
                ->subject(__('auth.verify_email_subject'))
                ->line(__('auth.verify_email_line'))
                ->action(__('auth.verify_email_action'), $url)
                ->line(__('auth.verify_email_no_action'))
                ->line(__('common.support_whatsapp_footer').' '.$whatsAppUrl);
        });
    }
}
