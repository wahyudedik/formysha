<?php

use App\Models\Tenant;
use App\Models\User;

describe('Super Admin Manual Email Verification', function () {
    it('allows super admin to manually verify an unverified user email', function () {
        $admin = User::factory()->superAdmin()->create();
        $user = User::factory()->unverified()->create();

        expect($user->hasVerifiedEmail())->toBeFalse();

        $this->actingAs($admin)
            ->post(route('super-admin.users.verify-email', $user))
            ->assertRedirect();

        expect($user->fresh()->hasVerifiedEmail())->toBeTrue();

        $this->assertDatabaseHas('audit_logs', [
            'event' => 'user.email_verified_manually',
            'auditable_id' => $user->id,
        ]);
    });

    it('lets manually verified user access the dashboard without clicking a link', function () {
        $admin = User::factory()->superAdmin()->create();
        $user = User::factory()->unverified()->create();

        $this->actingAs($admin)
            ->post(route('super-admin.users.verify-email', $user))
            ->assertRedirect();

        $this->actingAs($user->fresh())
            ->get('/dashboard')
            ->assertOk();
    });

    it('forbids non super admin from verifying email manually', function (string $role) {
        $actor = User::factory()->create(['role' => $role]);
        $user = User::factory()->unverified()->create();

        $this->actingAs($actor)
            ->post(route('super-admin.users.verify-email', $user))
            ->assertForbidden();

        expect($user->fresh()->hasVerifiedEmail())->toBeFalse();
    })->with(['parent', 'tenant_admin']);

    it('allows super admin to revoke email verification', function () {
        $admin = User::factory()->superAdmin()->create();
        $user = User::factory()->create();

        expect($user->hasVerifiedEmail())->toBeTrue();

        $this->actingAs($admin)
            ->post(route('super-admin.users.unverify-email', $user))
            ->assertRedirect();

        expect($user->fresh()->hasVerifiedEmail())->toBeFalse();

        $this->assertDatabaseHas('audit_logs', [
            'event' => 'user.email_unverified_manually',
            'auditable_id' => $user->id,
        ]);
    });

    it('rejects verifying an already verified user', function () {
        $admin = User::factory()->superAdmin()->create();
        $user = User::factory()->create();

        $this->actingAs($admin)
            ->post(route('super-admin.users.verify-email', $user))
            ->assertStatus(422);
    });

    it('filters users list by unverified status', function () {
        $admin = User::factory()->superAdmin()->create();
        $unverified = User::factory()->unverified()->create(['name' => 'Belum Verif']);
        $verified = User::factory()->create(['name' => 'Sudah Verif']);

        $this->actingAs($admin)
            ->get(route('super-admin.users.index', ['status' => 'unverified']))
            ->assertOk()
            ->assertSee($unverified->email)
            ->assertDontSee($verified->email);
    });

    it('shows the users index page for super admin', function () {
        $admin = User::factory()->superAdmin()->create();
        $tenant = Tenant::create([
            'name' => 'Klinik Sehat',
            'slug' => 'klinik-sehat',
            'type' => 'clinic',
            'is_active' => true,
        ]);

        User::factory()->unverified()->create([
            'name' => 'Ibu Ani',
            'tenant_id' => $tenant->id,
        ]);

        $this->actingAs($admin)
            ->get(route('super-admin.users.index'))
            ->assertOk()
            ->assertSee('Ibu Ani')
            ->assertSee('Klinik Sehat');
    });
});
