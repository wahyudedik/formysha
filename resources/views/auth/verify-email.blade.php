<x-guest-layout>
    {{-- Header --}}
    <div class="mb-6 text-center lg:text-left">
        <h2 class="text-2xl font-bold text-gray-800 dark:text-gray-100">{{ __('auth.verify_email_page_title') }}</h2>
        <p class="mt-1 text-sm text-gray-500 dark:text-gray-400">{{ __('auth.verify_email_page_desc') }}</p>
    </div>

    @if (session('status') == 'verification-link-sent')
        <div class="mb-4 p-3 bg-mintGreen-50 dark:bg-mintGreen-950/30 border border-mintGreen-200 dark:border-mintGreen-800 rounded-xl text-sm text-mintGreen-600 dark:text-mintGreen-400">
            {{ __('auth.verify_email_link_sent') }}
        </div>
    @endif

    {{-- Bantuan Verifikasi Manual via WhatsApp --}}
    <div class="mb-6 rounded-xl border border-skyBlue-200 dark:border-skyBlue-800 bg-skyBlue-50 dark:bg-skyBlue-950/20 p-4 sm:p-5">
        <div class="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3">
            <div class="min-w-0">
                <h3 class="text-sm font-semibold text-gray-800 dark:text-gray-100">
                    {{ __('common.support_whatsapp_title') }}
                </h3>
                <p class="mt-1 text-sm text-gray-600 dark:text-gray-300">
                    {{ __('common.support_whatsapp_body') }}
                </p>
            </div>
            <a href="https://wa.me/{{ config('app.support_whatsapp') }}?text={{ urlencode(__('common.support_whatsapp_body')) }}"
               target="_blank" rel="noopener noreferrer"
               class="inline-flex items-center justify-center gap-2 rounded-xl bg-mintGreen-300 hover:bg-mintGreen-400 px-4 py-3 min-h-[44px] w-full sm:w-auto shrink-0 font-medium text-gray-800 transition">
                <svg class="w-5 h-5 shrink-0" fill="currentColor" viewBox="0 0 24 24" aria-hidden="true">
                    <path d="M17.472 14.382c-.297-.149-1.758-.867-2.03-.967-.273-.099-.471-.148-.67.15-.197.297-.767.966-.94 1.164-.173.199-.347.223-.644.075-.297-.15-1.255-.463-2.39-1.475-.883-.788-1.48-1.761-1.653-2.059-.173-.297-.018-.458.13-.606.134-.133.298-.347.446-.52.149-.174.198-.298.298-.497.099-.198.05-.371-.05-.52-.099-.148-.669-1.611-.916-2.206-.242-.579-.487-.5-.669-.51l-.57-.01c-.198 0-.52.074-.792.372-.272.297-1.04 1.016-1.04 2.479 0 1.462 1.065 2.875 1.213 3.074.149.198 2.096 3.2 5.077 4.487.709.306 1.262.489 1.694.625.712.227 1.36.195 1.872.118.571-.085 1.758-.719 2.006-1.413.247-.694.247-1.289.173-1.413-.074-.124-.272-.198-.57-.347M12.05 21.785h-.004a8.9 8.9 0 01-4.532-1.24l-.325-.193-3.37.884.9-3.287-.212-.338a8.87 8.87 0 01-1.36-4.735c.002-4.906 3.996-8.898 8.906-8.898a8.85 8.85 0 016.294 2.607 8.84 8.84 0 012.603 6.298c-.002 4.906-3.996 8.902-8.9 8.902M20.52 3.449A11.78 11.78 0 0012.05.001C5.495.001.16 5.336.157 11.89c0 2.096.548 4.142 1.588 5.945L.057 24l6.305-1.654a11.86 11.86 0 005.686 1.448h.005c6.554 0 11.89-5.335 11.893-11.89a11.82 11.82 0 00-3.426-8.455z"/>
                </svg>
                {{ __('common.support_whatsapp_cta') }}
            </a>
        </div>
    </div>

    <div class="flex flex-col sm:flex-row items-center justify-between gap-4">
        <form method="POST" action="{{ route('verification.send') }}" x-data="{ loading: false }" @submit="loading = true">
            @csrf

            <div>
                <button type="submit" x-bind:disabled="loading" class="inline-flex items-center justify-center gap-2 px-4 py-2 min-h-[44px] bg-softPink-400 dark:bg-softPink-500 border border-transparent rounded-xl font-semibold text-sm text-white tracking-wide hover:bg-softPink-500 dark:hover:bg-softPink-400 focus:bg-softPink-500 dark:focus:bg-softPink-400 active:bg-softPink-600 dark:active:bg-softPink-300 focus:outline-none focus:ring-2 focus:ring-softPink-300 focus:ring-offset-2 dark:focus:ring-offset-gray-800 shadow-soft transition ease-in-out duration-150 disabled:opacity-50 disabled:cursor-not-allowed">
                    <svg x-show="loading" class="w-4 h-4 shrink-0 animate-spin" fill="none" viewBox="0 0 24 24"><circle class="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" stroke-width="4"></circle><path class="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"></path></svg>
                    <span x-text="loading ? @js(__('auth.sending')) : @js(__('auth.resend_verification_email'))"></span>
                </button>
            </div>
        </form>

        <form method="POST" action="{{ route('logout') }}">
            @csrf

            <button type="submit" class="text-sm text-gray-500 dark:text-gray-400 hover:text-gray-700 dark:hover:text-gray-300 transition-colors">
                {{ __('auth.logout') }}
            </button>
        </form>
    </div>
</x-guest-layout>
