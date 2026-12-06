<?php

namespace App\Providers;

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
        $this->registerVerifyEmailWhatsAppFooter();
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
