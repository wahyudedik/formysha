<?php

/**
 * Regresi untuk insiden `storage/logs/laravel.log` sebesar 1.3 GB di production.
 *
 * Penyebab: channel `single` menulis satu file tanpa rotasi. Konfigurasi
 * sekarang wajib memakai channel `daily` dengan retensi numerik.
 */
describe('Logging Configuration', function () {
    it('uses the daily channel by default via the stack channel', function () {
        expect(config('logging.default'))->toBe('stack')
            ->and(config('logging.channels.stack.driver'))->toBe('stack')
            ->and(config('logging.channels.stack.channels'))->toBe(['daily']);
    });

    it('defines the daily channel with a rotating driver', function () {
        $daily = config('logging.channels.daily');

        expect($daily)->toBeArray()
            ->and($daily['driver'])->toBe('daily')
            ->and($daily['path'])->toBe(storage_path('logs/laravel.log'));
    });

    it('casts the retention days to an integer', function () {
        // env() mengembalikan string; Monolog butuh int untuk menghitung file lama.
        expect(config('logging.channels.daily.days'))->toBeInt()
            ->and(config('logging.channels.daily.days'))->toBeGreaterThan(0);
    });

    it('keeps the single channel available but not used by the stack', function () {
        expect(config('logging.channels.single.driver'))->toBe('single')
            ->and(config('logging.channels.stack.channels'))->not->toContain('single');
    });

    it('mentions the daily channel and retention in the production env template', function () {
        $template = file_get_contents(base_path('.env.production'));

        expect($template)->toContain('LOG_STACK=daily')
            ->and($template)->toContain('LOG_DAILY_DAYS=')
            ->and($template)->toContain('LOG_LEVEL=warning');
    });

    it('mentions the daily channel and retention in the example env file', function () {
        $example = file_get_contents(base_path('.env.example'));

        expect($example)->toContain('LOG_STACK=daily')
            ->and($example)->toContain('LOG_DAILY_DAYS=14');
    });
});
