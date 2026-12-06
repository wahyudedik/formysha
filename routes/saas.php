<?php

use App\Http\Controllers\SuperAdmin\AnalyticsController;
use App\Http\Controllers\SuperAdmin\AuditLogController;
use App\Http\Controllers\SuperAdmin\DashboardController;
use App\Http\Controllers\SuperAdmin\ErrorLogController;
use App\Http\Controllers\SuperAdmin\MonitoringController;
use App\Http\Controllers\SuperAdmin\PaymentController;
use App\Http\Controllers\SuperAdmin\PlanController;
use App\Http\Controllers\SuperAdmin\PluginController;
use App\Http\Controllers\SuperAdmin\TenantController;
use App\Http\Controllers\SuperAdmin\UserController;
use Illuminate\Support\Facades\Route;

/*
|--------------------------------------------------------------------------
| Super Admin Routes
|--------------------------------------------------------------------------
|
| Semua route di sini memerlukan autentikasi, email verified,
| dan role super_admin.
|
*/

Route::middleware(['auth', 'verified', 'role:super_admin'])
    ->prefix('super-admin')
    ->name('super-admin.')->group(function () {

        // Dashboard
        Route::get('/dashboard', DashboardController::class)
            ->name('dashboard');

        // Tenant Management
        Route::resource('tenants', TenantController::class);
        Route::post('/tenants/{tenant}/toggle-status', [TenantController::class, 'toggleStatus'])
            ->name('tenants.toggle-status');

        // Payment Verification
        Route::get('/payments', [PaymentController::class, 'index'])
            ->name('payments.index');
        Route::get('/payments/{payment}', [PaymentController::class, 'show'])
            ->name('payments.show');
        Route::post('/payments/{payment}/approve', [PaymentController::class, 'approve'])
            ->name('payments.approve');
        Route::post('/payments/{payment}/reject', [PaymentController::class, 'reject'])
            ->name('payments.reject');

        // Plan Management
        Route::resource('plans', PlanController::class)->except(['show']);

        // Audit Logs
        Route::get('/audit-logs', [AuditLogController::class, 'index'])
            ->name('audit-logs.index');

        // Analytics
        Route::get('/analytics', [AnalyticsController::class, 'index'])
            ->name('analytics.index');

        // Monitoring
        Route::get('/monitoring', [MonitoringController::class, 'index'])
            ->name('monitoring.index');

        // Plugin Management
        Route::resource('plugins', PluginController::class)->except(['create', 'edit']);

        // User Management (manual email verification)
        Route::get('/users', [UserController::class, 'index'])
            ->name('users.index');
        Route::post('/users/{user}/verify-email', [UserController::class, 'verifyEmail'])
            ->name('users.verify-email');
        Route::post('/users/{user}/unverify-email', [UserController::class, 'unverifyEmail'])
            ->name('users.unverify-email');

        // Error Logs
        Route::get('/error-logs', [ErrorLogController::class, 'index'])
            ->name('error-logs.index');
        Route::post('/error-logs/clear', [ErrorLogController::class, 'clear'])
            ->name('error-logs.clear');
    });
