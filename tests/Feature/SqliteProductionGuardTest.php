<?php

use App\Services\ProductionDatabaseGuard;
use RuntimeException;

/**
 * Regresi untuk insiden `storage/logs/laravel.log` 1.3 GB.
 *
 * Penyebab sesungguhnya bukan volume log normal, melainkan proses production
 * yang berjalan tanpa `.env` terbaca sehingga jatuh ke fallback
 * `config/database.php` (`sqlite`). File SQLite tidak pernah ada, dan karena
 * cache serta session juga default `database`, setiap operasi memicu query
 * baru. Hasilnya ~140.000 baris "database.sqlite does not exist" tanpa ada
 * sinyal kegagalan saat boot.
 *
 * Guard fail-fast harus mengubah kegagalan senyap itu menjadi satu exception
 * dengan pesan yang menunjuk langsung ke akar masalahnya.
 */
describe('SQLite Production Guard', function () {
    it('exposes the explicit opt-in flag as a boolean', function () {
        expect(config('database'))->toHaveKey('allow_sqlite_in_production')
            ->and(config('database.allow_sqlite_in_production'))->toBeBool()
            ->and(config('database.allow_sqlite_in_production'))->toBeFalse();
    });

    it('does not interfere outside production', function () {
        $guard = new ProductionDatabaseGuard;

        $guard->assertConfigurationIsUsable(
            environment: 'local',
            defaultConnection: 'sqlite',
            allowSqliteInProduction: false,
            isRecoveryCommand: false,
        );

        expect(true)->toBeTrue();
    });

    it('throws in production when the connection silently fell back to sqlite', function () {
        $guard = new ProductionDatabaseGuard;

        expect(fn () => $guard->assertConfigurationIsUsable(
            environment: 'production',
            defaultConnection: 'sqlite',
            allowSqliteInProduction: false,
            isRecoveryCommand: false,
        ))->toThrow(RuntimeException::class);
    });

    it('explains how to fix the configuration in the exception message', function () {
        $guard = new ProductionDatabaseGuard;

        try {
            $guard->assertConfigurationIsUsable(
                environment: 'production',
                defaultConnection: 'sqlite',
                allowSqliteInProduction: false,
                isRecoveryCommand: false,
                envPath: '/www/wwwroot/formysha.my.id/.env',
            );

            $this->fail('Guard seharusnya melempar RuntimeException.');
        } catch (RuntimeException $exception) {
            expect($exception->getMessage())
                ->toContain('ALLOW_SQLITE_IN_PRODUCTION')
                ->toContain('chmod 640 .env')
                ->toContain('config:cache')
                ->toContain('/www/wwwroot/formysha.my.id/.env');
        }
    });

    it('allows sqlite in production when explicitly opted in', function () {
        $guard = new ProductionDatabaseGuard;

        $guard->assertConfigurationIsUsable(
            environment: 'production',
            defaultConnection: 'sqlite',
            allowSqliteInProduction: true,
            isRecoveryCommand: false,
        );

        expect(true)->toBeTrue();
    });

    it('does not interfere with a real database connection in production', function () {
        $guard = new ProductionDatabaseGuard;

        $guard->assertConfigurationIsUsable(
            environment: 'production',
            defaultConnection: 'mysql',
            allowSqliteInProduction: false,
            isRecoveryCommand: false,
        );

        expect(true)->toBeTrue();
    });

    it('stays silent for recovery commands instead of blocking the fix', function () {
        $guard = new ProductionDatabaseGuard;

        $guard->assertConfigurationIsUsable(
            environment: 'production',
            defaultConnection: 'sqlite',
            allowSqliteInProduction: false,
            isRecoveryCommand: true,
        );

        expect(true)->toBeTrue();
    });

    it('treats configuration repair commands as recovery commands', function () {
        expect(ProductionDatabaseGuard::isRecoveryCommand(true, ['artisan', 'optimize:clear']))->toBeTrue()
            ->and(ProductionDatabaseGuard::isRecoveryCommand(true, ['artisan', 'config:cache']))->toBeTrue()
            ->and(ProductionDatabaseGuard::isRecoveryCommand(true, ['artisan', 'queue:work']))->toBeFalse()
            ->and(ProductionDatabaseGuard::isRecoveryCommand(true, ['artisan', 'schedule:run']))->toBeFalse()
            ->and(ProductionDatabaseGuard::isRecoveryCommand(false, ['artisan', 'optimize:clear']))->toBeFalse();
    });

    it('documents the opt-in flag in the example env file', function () {
        $example = file_get_contents(base_path('.env.example'));

        expect($example)->toContain('ALLOW_SQLITE_IN_PRODUCTION');
    });
});
