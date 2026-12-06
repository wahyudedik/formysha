<?php

namespace App\Http\Controllers\SuperAdmin;

use App\Models\Tenant;
use App\Models\User;
use App\Services\AuditService;
use Illuminate\Http\RedirectResponse;
use Illuminate\Http\Request;
use Illuminate\View\View;

class UserController extends Controller
{
    public function __construct(
        private AuditService $auditService,
    ) {}

    /**
     * Daftar semua pengguna dengan filter pencarian, status verifikasi, dan tenant.
     */
    public function index(Request $request): View
    {
        $search = (string) $request->input('q', '');
        $status = (string) $request->input('status', 'all');
        $tenantId = (string) $request->input('tenant_id', '');

        $users = User::query()
            ->with('tenant')
            ->when($search !== '', function ($query) use ($search) {
                $query->where(function ($q) use ($search) {
                    $q->where('name', 'like', '%'.$search.'%')
                        ->orWhere('email', 'like', '%'.$search.'%');
                });
            })
            ->when($status === 'verified', fn ($query) => $query->whereNotNull('email_verified_at'))
            ->when($status === 'unverified', fn ($query) => $query->whereNull('email_verified_at'))
            ->when($status === 'pending', fn ($query) => $query->whereNull('email_verified_at'))
            ->when($tenantId !== '', fn ($query) => $query->where('tenant_id', $tenantId))
            ->latest()
            ->paginate(25)
            ->withQueryString();

        $tenants = Tenant::orderBy('name')->get(['id', 'name']);

        return view('super-admin.users.index', compact(
            'users',
            'tenants',
            'search',
            'status',
            'tenantId',
        ));
    }

    /**
     * Verifikasi email pengguna secara manual oleh Super Admin.
     */
    public function verifyEmail(User $user): RedirectResponse
    {
        abort_if($user->hasVerifiedEmail(), 422, 'Email pengguna sudah terverifikasi.');

        $user->markEmailAsVerified();

        $this->auditService->userEmailVerifiedManually($user);

        return back()->with('status', __('super_admin.user_verified'));
    }

    /**
     * Batalkan verifikasi email pengguna (koreksi).
     */
    public function unverifyEmail(User $user): RedirectResponse
    {
        $user->forceFill(['email_verified_at' => null])->save();

        $this->auditService->userEmailUnverifiedManually($user);

        return back()->with('status', __('super_admin.user_unverified'));
    }
}
