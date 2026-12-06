<?php

use App\Models\User;
use Illuminate\Auth\Notifications\VerifyEmail;
use Illuminate\Support\Facades\Notification;

test('verification email contains the support whatsapp link', function () {
    Notification::fake();

    $user = User::factory()->unverified()->create();

    $user->sendEmailVerificationNotification();

    Notification::assertSentTo($user, VerifyEmail::class, function (VerifyEmail $notification) use ($user) {
        $mail = $notification->toMail($user);

        $rendered = implode("\n", array_merge(
            [$mail->subject ?? ''],
            $mail->introLines,
            [$mail->actionText ?? '', $mail->actionUrl ?? ''],
            $mail->outroLines,
        ));

        return str_contains($rendered, 'wa.me/'.config('app.support_whatsapp'))
            && str_contains($rendered, $mail->actionUrl);
    });
});

test('support whatsapp number is available from config', function () {
    expect(config('app.support_whatsapp'))->toBe('6281529211963');
});
