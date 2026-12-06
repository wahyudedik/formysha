<x-app-layout>
    <x-slot name="header">
        <h2 class="font-semibold text-xl text-gray-800 dark:text-gray-100 leading-tight">
            👥 {{ __('super_admin.users_title') }}
        </h2>
    </x-slot>

    <div class="py-8 max-w-7xl mx-auto px-4 sm:px-6 lg:px-8">
        <div class="flex flex-col lg:flex-row gap-6">
            {{-- Sidebar --}}
            @include('super-admin.partials.sidebar')

            {{-- Main Content --}}
            <div class="flex-1 min-w-0">
                <x-breadcrumb :items="[
                    ['label' => __('navigation.dashboard'), 'url' => route('super-admin.dashboard')],
                    ['label' => __('super_admin.users_title')],
                ]" />

                {{-- Success Message --}}
                @if (session('status'))
                    <div class="mb-4 p-4 bg-mintGreen-50 dark:bg-mintGreen-950/30 border border-mintGreen-200 dark:border-mintGreen-800 rounded-xl text-sm text-mintGreen-700 dark:text-mintGreen-300">
                        {{ session('status') }}
                    </div>
                @endif

                {{-- Header --}}
                <div class="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-3 mb-6">
                    <div>
                        <h3 class="text-lg font-bold text-gray-800 dark:text-gray-100">{{ __('super_admin.users_title') }}</h3>
                        <p class="text-sm text-gray-500 dark:text-gray-400 mt-1">{{ __('super_admin.users_subtitle') }}</p>
                    </div>
                    <span class="inline-flex items-center justify-center rounded-xl bg-skyBlue-50 dark:bg-skyBlue-950/30 px-3 py-2 text-sm font-medium text-skyBlue-600 dark:text-skyBlue-400">
                        {{ $users->total() }} {{ __('super_admin.users_count') }}
                    </span>
                </div>

                {{-- Filter Form --}}
                <form method="GET" action="{{ route('super-admin.users.index') }}"
                      class="bg-white dark:bg-gray-800 rounded-2xl shadow-soft p-4 sm:p-6 mb-6">
                    <div class="flex flex-col md:flex-row gap-3">
                        <div class="flex-1 min-w-0">
                            <label for="q" class="sr-only">{{ __('super_admin.search_user_placeholder') }}</label>
                            <input type="text" id="q" name="q" value="{{ $search }}"
                                   placeholder="{{ __('super_admin.search_user_placeholder') }}"
                                   class="text-input w-full rounded-xl border-gray-200 dark:border-gray-700 dark:bg-gray-900 dark:text-gray-100 min-h-[44px]">
                        </div>

                        <div class="md:w-52">
                            <label for="status" class="sr-only">{{ __('super_admin.filter_status') }}</label>
                            <select id="status" name="status"
                                    class="text-input w-full rounded-xl border-gray-200 dark:border-gray-700 dark:bg-gray-900 dark:text-gray-100 min-h-[44px]">
                                <option value="all" @selected($status === 'all' || $status === '')>{{ __('super_admin.all_status') }}</option>
                                <option value="verified" @selected($status === 'verified')>{{ __('super_admin.verified') }}</option>
                                <option value="unverified" @selected($status === 'unverified')>{{ __('super_admin.unverified') }}</option>
                                <option value="pending" @selected($status === 'pending')>{{ __('super_admin.unverified') }}</option>
                            </select>
                        </div>

                        <div class="md:w-56">
                            <label for="tenant_id" class="sr-only">{{ __('super_admin.tenant') }}</label>
                            <select id="tenant_id" name="tenant_id"
                                    class="text-input w-full rounded-xl border-gray-200 dark:border-gray-700 dark:bg-gray-900 dark:text-gray-100 min-h-[44px]">
                                <option value="">{{ __('super_admin.all_tenants') }}</option>
                                @foreach ($tenants as $tenant)
                                    <option value="{{ $tenant->id }}" @selected($tenantId === $tenant->id)>{{ $tenant->name }}</option>
                                @endforeach
                            </select>
                        </div>

                        <div class="flex flex-col sm:flex-row items-stretch sm:items-center gap-2">
                            <button type="submit" class="btn-primary text-sm min-h-[44px] inline-flex items-center justify-center">
                                🔍 {{ __('actions.search') }}
                            </button>
                            @if ($search !== '' || ($status !== '' && $status !== 'all') || $tenantId !== '')
                                <a href="{{ route('super-admin.users.index') }}"
                                   class="btn-secondary text-sm min-h-[44px] inline-flex items-center justify-center">
                                    {{ __('actions.reset') }}
                                </a>
                            @endif
                        </div>
                    </div>
                </form>

                {{-- Users Table --}}
                <div class="bg-white dark:bg-gray-800 rounded-2xl shadow-soft overflow-hidden">
                    @if ($users->isEmpty())
                        <x-empty-state
                            icon="👥"
                            :title="__('super_admin.no_users_title')"
                            :description="__('super_admin.no_users_desc')" />
                    @else
                        <div class="overflow-x-auto -mx-4 sm:mx-0 px-4 sm:px-0">
                            <table class="w-full text-sm">
                                <thead>
                                    <tr class="text-left text-gray-500 dark:text-gray-400 border-b border-gray-100 dark:border-gray-700">
                                        <th class="py-3 px-4 font-medium">{{ __('super_admin.user') }}</th>
                                        <th class="py-3 px-4 font-medium">{{ __('super_admin.email') }}</th>
                                        <th class="py-3 px-4 font-medium">{{ __('super_admin.tenant') }}</th>
                                        <th class="py-3 px-4 font-medium">{{ __('super_admin.email_status') }}</th>
                                        <th class="py-3 px-4 font-medium">{{ __('super_admin.registered_at') }}</th>
                                        <th class="py-3 px-4 font-medium text-right">{{ __('actions.action') }}</th>
                                    </tr>
                                </thead>
                                <tbody class="divide-y divide-gray-50 dark:divide-gray-700/50">
                                    @foreach ($users as $user)
                                        <tr class="hover:bg-gray-50/70 dark:hover:bg-gray-700/30 transition-colors">
                                            <td class="py-3 px-4">
                                                <div class="flex items-center gap-3">
                                                    <div class="w-9 h-9 shrink-0 rounded-xl bg-gradient-to-br from-skyBlue-300 to-lavender-300 flex items-center justify-center text-white text-sm font-bold">
                                                        {{ mb_strtoupper(mb_substr($user->name, 0, 1)) }}
                                                    </div>
                                                    <div class="min-w-0">
                                                        <p class="font-medium text-gray-800 dark:text-gray-100 truncate">{{ $user->name }}</p>
                                                        <p class="text-xs text-gray-400 dark:text-gray-500">{{ $user->role }}</p>
                                                    </div>
                                                </div>
                                            </td>
                                            <td class="py-3 px-4 text-gray-600 dark:text-gray-300 break-all">{{ $user->email }}</td>
                                            <td class="py-3 px-4 text-gray-600 dark:text-gray-300">{{ $user->tenant?->name ?? '-' }}</td>
                                            <td class="py-3 px-4">
                                                @if ($user->hasVerifiedEmail())
                                                    <span class="inline-flex items-center px-2 py-1 rounded-lg text-xs font-medium bg-mintGreen-100 text-mintGreen-600 dark:bg-mintGreen-950/30 dark:text-mintGreen-400">
                                                        ✓ {{ __('super_admin.verified') }}
                                                    </span>
                                                @else
                                                    <span class="inline-flex items-center px-2 py-1 rounded-lg text-xs font-medium bg-gray-100 text-gray-600 dark:bg-gray-700 dark:text-gray-300">
                                                        {{ __('super_admin.unverified') }}
                                                    </span>
                                                @endif
                                            </td>
                                            <td class="py-3 px-4 text-gray-600 dark:text-gray-300 whitespace-nowrap">
                                                {{ $user->created_at?->locale('id')->isoFormat('D MMM YYYY') ?? '-' }}
                                            </td>
                                            <td class="py-3 px-4">
                                                <div class="flex justify-end">
                                                    @if ($user->hasVerifiedEmail())
                                                        <form method="POST" action="{{ route('super-admin.users.unverify-email', $user) }}"
                                                              class="inline-flex"
                                                              x-data="{ loading: false }" @submit="loading = true">
                                                            @csrf
                                                            <button type="submit" :disabled="loading"
                                                                    class="inline-flex items-center justify-center gap-1.5 rounded-xl bg-gray-100 hover:bg-gray-200 dark:bg-gray-700 dark:hover:bg-gray-600 px-3 py-2 min-h-[44px] text-xs font-medium text-gray-700 dark:text-gray-200 transition disabled:opacity-60">
                                                                <svg x-show="loading" class="w-4 h-4 animate-spin" fill="none" viewBox="0 0 24 24" style="display: none;">
                                                                    <circle class="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" stroke-width="4"></circle>
                                                                    <path class="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z"></path>
                                                                </svg>
                                                                <span x-show="!loading">✖ {{ __('super_admin.unverify') }}</span>
                                                            </button>
                                                        </form>
                                                    @else
                                                        <form method="POST" action="{{ route('super-admin.users.verify-email', $user) }}"
                                                              class="inline-flex"
                                                              x-data="{ loading: false }" @submit="loading = true">
                                                            @csrf
                                                            <button type="submit" :disabled="loading"
                                                                    class="inline-flex items-center justify-center gap-1.5 rounded-xl bg-mintGreen-300 hover:bg-mintGreen-400 px-3 py-2 min-h-[44px] text-xs font-semibold text-gray-800 transition disabled:opacity-60">
                                                                <svg x-show="loading" class="w-4 h-4 animate-spin" fill="none" viewBox="0 0 24 24" style="display: none;">
                                                                    <circle class="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" stroke-width="4"></circle>
                                                                    <path class="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z"></path>
                                                                </svg>
                                                                <span x-show="!loading">✓ {{ __('super_admin.verify_manually') }}</span>
                                                            </button>
                                                        </form>
                                                    @endif
                                                </div>
                                            </td>
                                        </tr>
                                    @endforeach
                                </tbody>
                            </table>
                        </div>

                        @if ($users->hasPages())
                            <div class="p-4 sm:p-6 border-t border-gray-100 dark:border-gray-700">
                                {{ $users->links() }}
                            </div>
                        @endif
                    @endif
                </div>
            </div>
        </div>
    </div>
</x-app-layout>
