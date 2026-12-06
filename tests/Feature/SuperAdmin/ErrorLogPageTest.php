<?php

use App\Models\User;

/**
 * Direktori tempat Laravel menulis log (single & daily rotate).
 */
function superAdminLogDirectory(): string
{
    return storage_path('logs');
}

/**
 * Path file log yang dibaca ErrorLogController (`laravel.log` default).
 */
function superAdminLogFile(string $fileName = 'laravel.log'): string
{
    return superAdminLogDirectory().DIRECTORY_SEPARATOR.$fileName;
}

/**
 * Direktori sementara untuk mem-backup log development lokal selama test.
 */
function superAdminLogBackupDirectory(): string
{
    return superAdminLogDirectory().DIRECTORY_SEPARATOR.'error-log-test-backup';
}

/**
 * Pindahkan semua log yang ada (single + daily) ke backup lalu pulihkan
 * setelah setiap test agar test tidak merusak log development lokal.
 */
beforeEach(function () {
    $logDirectory = superAdminLogDirectory();
    $backupDirectory = superAdminLogBackupDirectory();

    if (! is_dir($logDirectory)) {
        @mkdir($logDirectory, 0777, true);
    }

    if (! is_dir($backupDirectory)) {
        @mkdir($backupDirectory, 0777, true);
    }

    foreach (glob($logDirectory.DIRECTORY_SEPARATOR.'laravel*.log') ?: [] as $file) {
        @rename($file, $backupDirectory.DIRECTORY_SEPARATOR.basename($file));
    }
});

afterEach(function () {
    $logDirectory = superAdminLogDirectory();
    $backupDirectory = superAdminLogBackupDirectory();

    // Hapus semua log yang dibuat oleh test (single maupun daily rotate).
    foreach (glob($logDirectory.DIRECTORY_SEPARATOR.'laravel*.log') ?: [] as $file) {
        @unlink($file);
    }

    // Pulihkan log development lokal.
    foreach (glob($backupDirectory.DIRECTORY_SEPARATOR.'laravel*.log') ?: [] as $file) {
        @rename($file, $logDirectory.DIRECTORY_SEPARATOR.basename($file));
    }

    if (is_dir($backupDirectory)) {
        @rmdir($backupDirectory);
    }
});

describe('Super Admin Error Log Page', function () {
    it('renders the error log page with an empty log file', function () {
        file_put_contents(superAdminLogFile(), '');

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk();
    });

    it('renders the page when log contains a literal Stack trace block (regression for 500)', function () {
        $entry = '[2026-12-06 10:00:00] local.ERROR: Something broke'
            ."\nStack trace:\n#0 /var/www/app/Foo.php(10): bar()\n#1 {main}";

        file_put_contents(superAdminLogFile(), $entry);

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSee('Something broke', false);
    });

    it('renders the page when log contains a Monolog 3 stacktrace block', function () {
        $entry = '[2026-12-06 10:05:00] local.ERROR: Monolog three failure'
            ."\n[stacktrace]\n#0 /var/www/app/Bar.php(20): baz()\n#1 {main}\n[/stacktrace]";

        file_put_contents(superAdminLogFile(), $entry);

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSee('Monolog three failure', false);
    });

    it('handles a large log file with many entries without error', function () {
        $chunks = [];

        for ($i = 0; $i < 6000; $i++) {
            $chunks[] = sprintf(
                '[2026-12-06 %02d:%02d:%02d] local.ERROR: Bulk failure #%d padding=%s'."\nStack trace:\n#0 /var/www/app/Bulk.php(%d): run()\n#1 {main}",
                intdiv($i, 3600) % 24,
                intdiv($i, 60) % 60,
                $i % 60,
                $i,
                str_repeat('x', 40),
                $i,
            );
        }

        file_put_contents(superAdminLogFile(), implode("\n", $chunks));

        expect(filesize(superAdminLogFile()))->toBeGreaterThan(500 * 1024);

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSee('Bulk failure', false);
    });

    it('reads daily rotated log files (laravel-YYYY-MM-DD.log)', function () {
        $dailyLog = superAdminLogFile('laravel-2099-01-01.log');

        file_put_contents(
            $dailyLog,
            '[2099-01-01 08:00:00] production.ERROR: Daily rotated failure entry',
        );

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSee('Daily rotated failure entry', false)
            // Nama file asli yang dibaca harus ditampilkan, bukan path hardcoded lama.
            ->assertSee('laravel-2099-01-01.log', false);
    });

    it('shows entries from the newest daily log file first', function () {
        $olderLog = superAdminLogFile('laravel-2099-01-01.log');
        $newerLog = superAdminLogFile('laravel-2099-01-02.log');

        file_put_contents($olderLog, '[2099-01-01 08:00:00] production.ERROR: Older daily entry');
        file_put_contents($newerLog, '[2099-01-02 08:00:00] production.ERROR: Newer daily entry');

        // Pastikan file kedua jelas lebih baru berdasarkan filemtime.
        @touch($olderLog, time() - 3600);
        @touch($newerLog, time());

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSeeInOrder(['Newer daily entry', 'Older daily entry'], false);
    });

    it('renders the empty state when no log file exists at all', function () {
        // beforeEach sudah memindahkan log development ke backup — direktori kosong.
        expect(glob(superAdminLogDirectory().DIRECTORY_SEPARATOR.'laravel*.log'))->toBeEmpty();

        $admin = User::factory()->superAdmin()->create();

        $this->actingAs($admin)
            ->get(route('super-admin.error-logs.index'))
            ->assertOk()
            ->assertSee(__('empty_states.no_error_logs_desc'));
    });

    it('forbids non super admin users from viewing error logs', function () {
        file_put_contents(superAdminLogFile(), '');

        $parent = User::factory()->create(['role' => 'parent']);

        $this->actingAs($parent)
            ->get(route('super-admin.error-logs.index'))
            ->assertForbidden();
    });
});
