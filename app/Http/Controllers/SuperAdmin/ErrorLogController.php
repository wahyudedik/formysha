<?php

namespace App\Http\Controllers\SuperAdmin;

use Illuminate\Http\RedirectResponse;
use Illuminate\Http\Request;
use Illuminate\View\View;
use Throwable;

class ErrorLogController extends Controller
{
    /**
     * Jumlah maksimum entri log yang dibaca & ditampilkan (global, lintas file).
     */
    private const MAX_ENTRIES = 200;

    /**
     * Batas byte yang dipindai per file log (dibaca dari ekor file).
     *
     * Produksi memakai daily rotate sehingga bisa ada banyak file besar;
     * membaca ekor file menjaga halaman tetap cepat tanpa `file_get_contents()`.
     */
    private const MAX_READ_BYTES = 2 * 1024 * 1024;

    /**
     * Batas panjang teks per bagian agar view tetap ringan.
     */
    private const MAX_MESSAGE_LENGTH = 5000;

    private const MAX_STACK_LENGTH = 20000;

    private const MAX_CONTEXT_LENGTH = 5000;

    /**
     * Daftar level yang bisa difilter.
     *
     * @var array<int, string>
     */
    private const LEVELS = ['error', 'warning', 'info', 'debug'];

    /**
     * Tampilkan daftar error log dari file log Laravel.
     *
     * Mendukung single log (`laravel.log`) maupun daily rotate
     * (`laravel-YYYY-MM-DD.log`) sesuai konfigurasi produksi
     * (`LOG_CHANNEL=stack` + `LOG_STACK=daily`). Entri dari file terbaru
     * ditampilkan lebih dulu dan totalnya dibatasi `MAX_ENTRIES`.
     *
     * Selalu mengembalikan 200 — file log yang hilang, kosong, atau rusak
     * hanya menampilkan empty state / badge "log tidak dapat di-parse".
     */
    public function index(Request $request): View
    {
        $level = (string) $request->input('level', 'all');
        $search = (string) $request->input('search', '');

        $logFilePaths = $this->logFiles();

        $logs = [];
        $fileSize = 0;
        $hasIssue = false;

        foreach ($logFilePaths as $logFilePath) {
            $fileSize += (int) (@filesize($logFilePath) ?: 0);

            // Batas global tercapai — hentikan parsing, ukuran file tetap dijumlahkan.
            if (count($logs) >= self::MAX_ENTRIES) {
                continue;
            }

            $parsed = $this->parseLogFile($logFilePath, self::MAX_ENTRIES - count($logs));

            if ($parsed['entries'] !== []) {
                $logs = array_merge($logs, $parsed['entries']);
            }

            if ($parsed['status'] !== 'ok') {
                $hasIssue = true;
            }
        }

        if ($logFilePaths === []) {
            $parseStatus = 'missing';
        } elseif ($hasIssue) {
            $parseStatus = $logs === [] ? 'unreadable' : 'partial';
        } else {
            $parseStatus = 'ok';
        }

        $logFiles = array_map(static fn (string $path): string => basename($path), $logFilePaths);

        $totalErrors = 0;
        $totalWarnings = 0;
        $totalInfo = 0;

        foreach ($logs as $log) {
            match ($log['level']) {
                'ERROR' => $totalErrors++,
                'WARNING' => $totalWarnings++,
                'INFO' => $totalInfo++,
                default => null,
            };
        }

        if ($level !== 'all' && $level !== '') {
            $logs = array_values(array_filter(
                $logs,
                fn (array $log): bool => strtolower($log['level']) === strtolower($level),
            ));
        }

        if ($search !== '') {
            $needle = mb_strtolower($search);

            $logs = array_values(array_filter($logs, fn (array $log): bool => str_contains(mb_strtolower($log['message']), $needle)
                || str_contains(mb_strtolower($log['context']), $needle)
                || str_contains(mb_strtolower($log['stack']), $needle)));
        }

        $filters = [
            'level' => $level,
            'search' => $search,
        ];

        return view('super-admin.error-logs.index', compact(
            'logs',
            'totalErrors',
            'totalWarnings',
            'totalInfo',
            'fileSize',
            'level',
            'search',
            'parseStatus',
            'logFiles',
            'filters',
        ) + ['levels' => self::LEVELS]);
    }

    /**
     * Daftar file log kandidat yang dibaca, terbaru lebih dulu.
     *
     * Urutan:
     *  1. Semua `storage/logs/laravel-*.log` (daily rotate) diurutkan
     *     berdasarkan `filemtime` DESC, tie-break nama file DESC.
     *  2. Fallback `storage/logs/laravel.log` (single log) bila ada.
     *
     * @return array<int, string>
     */
    protected function logFiles(): array
    {
        $logsDirectory = storage_path('logs');

        $paths = glob($logsDirectory.'/laravel-*.log') ?: [];

        $paths = array_values(array_filter(
            $paths,
            static fn (string $path): bool => is_file($path),
        ));

        usort($paths, static function (string $a, string $b): int {
            $modifiedA = (int) (@filemtime($a) ?: 0);
            $modifiedB = (int) (@filemtime($b) ?: 0);

            if ($modifiedA !== $modifiedB) {
                return $modifiedB <=> $modifiedA;
            }

            // Nama daily log mengandung tanggal — urutan nama DESC = lebih baru dulu.
            return strcmp(basename($b), basename($a));
        });

        $singleLogPath = $logsDirectory.'/laravel.log';

        if (is_file($singleLogPath)) {
            $paths[] = $singleLogPath;
        }

        return $paths;
    }

    /**
     * Baca log secara streaming (state machine per baris).
     *
     * File dibaca dari ekor (`MAX_READ_BYTES` terakhir) agar aman untuk
     * file besar hasil daily rotate. Format entri Monolog yang didukung:
     *   [YYYY-MM-DD HH:MM:SS] channel.LEVEL: message
     * Lanjutan baris tanpa awalan `[` dianggap bagian pesan/stacktrace.
     * Blok `[stacktrace]...[/stacktrace]` (Monolog 3) dikumpulkan sebagai stack.
     *
     * @return array{entries: array<int, array{timestamp: string, environment: string, level: string, message: string, context: string, stack: string, raw: string}>, status: string}
     */
    private function parseLogFile(string $path, int $maxEntries): array
    {
        $handle = @fopen($path, 'rb');

        if ($handle === false) {
            return ['entries' => [], 'status' => 'unreadable'];
        }

        $entries = [];
        $status = 'ok';

        $currentHeader = null;
        $currentBody = [];
        $currentRaw = [];

        set_error_handler(static function (int $severity, string $message, string $file, int $line): bool {
            throw new \ErrorException($message, 0, $severity, $file, $line);
        });

        try {
            $this->seekToTail($handle, $path);

            while (($line = fgets($handle)) !== false) {
                $line = rtrim($line, "\r\n");

                if (preg_match('/^\[([^\]]{10,60})\]\s+([\w.\-]+)\.([A-Za-z]+):\s?(.*)$/', $line, $matches) === 1) {
                    if ($currentHeader !== null) {
                        $entries = $this->pushEntry($entries, $currentHeader, $currentBody, $currentRaw, $maxEntries);
                    }

                    $currentHeader = [
                        'timestamp' => $matches[1],
                        'environment' => $matches[2],
                        'level' => strtoupper($matches[3]),
                    ];
                    $currentBody = [$matches[4]];
                    $currentRaw = [$line];

                    continue;
                }

                if ($currentHeader === null) {
                    // Baris sampah sebelum header pertama — abaikan.
                    continue;
                }

                $currentBody[] = $line;
                $currentRaw[] = $line;
            }

            if ($currentHeader !== null) {
                $entries = $this->pushEntry($entries, $currentHeader, $currentBody, $currentRaw, $maxEntries);
            }
        } catch (Throwable) {
            // Log rusak / tidak terbaca: jangan pernah menjatuhkan halaman.
            $status = $entries === [] ? 'unreadable' : 'partial';
        } finally {
            if (is_resource($handle)) {
                fclose($handle);
            }

            restore_error_handler();
        }

        // Entri terbaru dulu (file log append-only).
        $entries = array_reverse($entries);

        return ['entries' => $entries, 'status' => $status];
    }

    /**
     * Posisikan pointer baca di awal jendela terakhir file (`MAX_READ_BYTES`).
     *
     * Jika file lebih besar dari jendela, buang baris pertama yang mungkin
     * terpotong di tengah agar tidak menghasilkan entri rusak.
     *
     * @param  resource  $handle
     */
    private function seekToTail($handle, string $path): void
    {
        $fileSize = (int) (@filesize($path) ?: 0);
        $offset = max(0, $fileSize - self::MAX_READ_BYTES);

        if ($offset <= 0) {
            return;
        }

        fseek($handle, $offset);

        // Buang potongan baris pertama (tidak lengkap).
        fgets($handle);
    }

    /**
     * Simpan entri ke buffer, jaga ukuran buffer tetap <= maxEntries.
     *
     * @param  array<int, array<string, string>>  $entries
     * @param  array{timestamp: string, environment: string, level: string}  $header
     * @param  array<int, string>  $body
     * @param  array<int, string>  $rawLines
     * @return array<int, array<string, string>>
     */
    private function pushEntry(array $entries, array $header, array $body, array $rawLines, int $maxEntries): array
    {
        try {
            $parsed = $this->extractMessageStackContext(implode("\n", $body));

            $entries[] = [
                'timestamp' => $header['timestamp'],
                'environment' => $header['environment'],
                'level' => $header['level'],
                'message' => $parsed['message'],
                'stack' => $parsed['stack'],
                'context' => $parsed['context'],
                'raw' => $this->limit(implode("\n", $rawLines), self::MAX_STACK_LENGTH),
            ];
        } catch (Throwable) {
            // Satu entri rusak tidak boleh menjatuhkan halaman.
        }

        while (count($entries) > $maxEntries) {
            array_shift($entries);
        }

        return $entries;
    }

    /**
     * Pisahkan message, stack trace, dan context dari body log.
     *
     * Catatan: memakai `strpos()` (bukan `preg_match` + offset capture) agar
     * tidak pernah mengembalikan `null`/array dan tidak boros backtracking.
     *
     * @return array{message: string, stack: string, context: string}
     */
    private function extractMessageStackContext(string $body): array
    {
        $message = trim($body);
        $stack = '';
        $context = '';

        $trimmed = ltrim($body);

        // Blok stacktrace Monolog 3: [stacktrace] ... [/stacktrace]
        $stackStart = strpos($trimmed, '[stacktrace]');

        if ($stackStart !== false) {
            $rest = substr($trimmed, $stackStart + strlen('[stacktrace]'));
            $stackEnd = strpos($rest, '[/stacktrace]');

            if ($stackEnd !== false) {
                $stack = trim(substr($rest, 0, $stackEnd));
            } else {
                $stack = trim($rest);
            }

            $beforeStack = rtrim(substr($trimmed, 0, $stackStart));

            // Kadang context JSON ikut sebelum blok stacktrace.
            [$beforeStack, $context] = $this->extractContextOnly($beforeStack);

            $message = $beforeStack;
        } else {
            // Format lama: "message\nStack trace:\n#0 ..."
            $stackMarker = strpos($trimmed, "\nStack trace:");

            if ($stackMarker !== false) {
                $stack = trim(substr($trimmed, $stackMarker + strlen("\nStack trace:")));
                $message = trim(substr($trimmed, 0, $stackMarker));
            } else {
                // Stack trace tanpa label (diawali baris "#0 ...").
                $firstFrame = strpos($trimmed, "\n#0 ");

                if ($firstFrame !== false) {
                    $stack = trim(substr($trimmed, $firstFrame + 1));
                    $message = trim(substr($trimmed, 0, $firstFrame));
                }
            }

            [$message, $context] = $this->extractContextOnly($message);
        }

        return [
            'message' => $this->limit($message, self::MAX_MESSAGE_LENGTH),
            'stack' => $this->limit($stack, self::MAX_STACK_LENGTH),
            'context' => $this->limit($context, self::MAX_CONTEXT_LENGTH),
        ];
    }

    /**
     * Ekstrak bagian context (literal `Context:` atau blok JSON) dari message.
     *
     * @return array{0: string, 1: string}
     */
    private function extractContextOnly(string $message): array
    {
        $message = trim($message);

        if ($message === '') {
            return ['', ''];
        }

        $contextMarker = strpos($message, "\nContext:");

        if ($contextMarker !== false) {
            $context = trim(substr($message, $contextMarker + strlen("\nContext:")));

            return [trim(substr($message, 0, $contextMarker)), $context];
        }

        // Entri JSON murni: {"context":...} / {"exception":...}
        if (str_starts_with($message, '{') && str_ends_with($message, '}')) {
            if (json_decode($message) !== null) {
                return ['(structured JSON log)', $message];
            }
        }

        return [$message, ''];
    }

    /**
     * Potong teks panjang agar view tidak meledak.
     */
    private function limit(string $value, int $maxLength): string
    {
        if ($value === '') {
            return '';
        }

        if (mb_strlen($value) <= $maxLength) {
            return $value;
        }

        return mb_substr($value, 0, $maxLength).'…';
    }

    /**
     * Hapus semua file log.
     */
    public function clear(): RedirectResponse
    {
        $logsDir = storage_path('logs');

        try {
            // Hapus semua file log (single: laravel.log, daily: laravel-YYYY-MM-DD.log)
            $logFiles = glob($logsDir.'/laravel*.log');
            if ($logFiles) {
                foreach ($logFiles as $file) {
                    @unlink($file);
                }
            }
        } catch (Throwable $e) {
            // Graceful — jangan crash meskipun permission bermasalah
        }

        return redirect()->route('super-admin.error-logs.index')
            ->with('status', __('status.logs_cleared'));
    }
}
