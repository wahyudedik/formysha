<!DOCTYPE html>
<html lang="id">
<head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex, nofollow">
    @if (isset($retryAfter))
        <meta http-equiv="refresh" content="{{ (int) $retryAfter }}">
    @endif

    <title>Sedang Dalam Pemeliharaan — {{ config('app.name', 'ForMysha') }}</title>

    <link rel="icon" type="image/png" href="{{ asset('favicon.png') }}">
    <link rel="preconnect" href="https://fonts.bunny.net">
    <link href="https://fonts.bunny.net/css?family=nunito:400,600,700,800&display=swap" rel="stylesheet" />

    {{-- Halaman error dirender tanpa Vite (build bisa hilang saat deploy) --}}
    <style>
        *, *::before, *::after { box-sizing: border-box; }
        body {
            margin: 0;
            min-height: 100vh;
            display: flex;
            align-items: center;
            justify-content: center;
            padding: 1.5rem;
            font-family: 'Nunito', system-ui, -apple-system, 'Segoe UI', sans-serif;
            color: #374151;
            background: linear-gradient(135deg, #fdf2f8 0%, #FFFDF7 45%, #e0f2fe 100%);
        }
        .card {
            width: 100%;
            max-width: 30rem;
            text-align: center;
            background: #ffffff;
            border-radius: 1.5rem;
            padding: 2.5rem 1.75rem;
            box-shadow: 0 18px 45px rgba(15, 23, 42, 0.08);
            border: 1px solid #f1f5f9;
        }
        .logo { width: 5rem; height: auto; margin: 0 auto 1.25rem; display: block; }
        .emoji { font-size: 2.75rem; line-height: 1; margin-bottom: .75rem; }
        .code {
            display: inline-block;
            font-size: .75rem;
            font-weight: 800;
            letter-spacing: .12em;
            text-transform: uppercase;
            color: #0284c7;
            background: #e0f2fe;
            padding: .3rem .8rem;
            border-radius: 9999px;
            margin-bottom: 1rem;
        }
        h1 { margin: 0 0 .75rem; font-size: 1.5rem; font-weight: 800; color: #111827; }
        p { margin: 0 0 1.75rem; font-size: .95rem; line-height: 1.65; color: #6b7280; }
        .btn {
            display: inline-flex;
            align-items: center;
            justify-content: center;
            gap: .5rem;
            width: 100%;
            min-height: 44px;
            padding: .85rem 1.5rem;
            font-size: .95rem;
            font-weight: 700;
            color: #ffffff;
            background: #f9a8d4;
            border: none;
            border-radius: .875rem;
            text-decoration: none;
            transition: background .2s ease;
        }
        .btn:hover { background: #f472b6; }
        .meta { margin: 1.25rem 0 0; font-size: .8rem; color: #9ca3af; }
    </style>
</head>
<body>
    <main class="card">
        @if (file_exists(public_path('logo.png')))
            <img src="{{ asset('logo.png') }}" alt="{{ config('app.name', 'ForMysha') }}" class="logo">
        @else
            <div class="emoji" aria-hidden="true">💕</div>
        @endif

        <span class="code">503</span>
        <h1>Sedang Dalam Pemeliharaan</h1>
        <p>
            ForMysha sedang diperbarui agar semua kenangan keluarga tetap aman.
            Silakan kembali beberapa saat lagi — terima kasih atas kesabaran Anda.
        </p>

        <a href="{{ url('/') }}" class="btn">Kembali ke Beranda</a>

        @if (isset($retryAfter))
            <p class="meta">Halaman ini akan memuat ulang otomatis dalam {{ (int) $retryAfter }} detik.</p>
        @endif
    </main>
</body>
</html>
