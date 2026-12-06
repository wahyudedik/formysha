#!/bin/bash
#===============================================================================
# ForMysha — Daily Update & Bug Fix Script
# Target: VPS aaPanel Ubuntu — Production Environment
#
# Hardening berdasarkan bukti server production:
#   - PHP CLI TIDAK lagi diasumsikan. Binary dipilih yang memuat ekstensi
#     `redis` (phpredis) + `fileinfo`. Tanpa itu `optimize:clear` (cache redis)
#     gagal dengan `Class "Redis" not found` dan `composer install` gagal karena
#     league/flysystem & league/mime-type-detection butuh ext-fileinfo.
#   - Path aplikasi di-auto-detect (/www/wwwroot/formysha.my.id).
#   - PHP-FPM direstart via systemd ATAU init.d (aaPanel tidak memakai systemd).
#   - Preflight ekstensi PHP berhenti SEBELUM maintenance mode diaktifkan.
#   - Preflight BINARY PHP (PHP_PREFLIGHT_EXTS, identik dengan deploy.sh) menolak
#     binary tanpa redis/pdo_mysql/mbstring dan otomatis memilih kandidat
#     /www/server/php/*/bin/php yang lengkap SEBELUM composer/artisan dijalankan.
#   - Langkah cache dijalankan SATU PER SATU (bukan rantai `&&`) sehingga satu
#     kegagalan tidak menelan langkah berikutnya; langkah yang menulis
#     bootstrap/cache & storage/* dijalankan sebagai user aplikasi (runuser) agar
#     tidak ada file ber-owner root yang menghalangi update berikutnya.
#
# Opsi:
#   --mode daily|bugfix|full  Mode update (default: daily)
#   --rollback                Rollback ke commit backup terakhir
#   --skip-tests              Lewati test
#   --force                   Lewati konfirmasi
#   --fallback-drivers        Bila ekstensi redis tidak ada, ubah driver .env
#                             (session/cache/queue) ke `database` + backup .env
#   --fix-env                 Terapkan perbaikan .env production yang aman
#                             (mis. APP_DEBUG=true -> false) setelah konfirmasi
#
# Environment:
#   APP_OWNER                 User pemilik file aplikasi (default: auto-detect
#                             dari file `artisan`, fallback `www`)
#   APP_GROUP                 Grup pemilik file aplikasi (default: auto-detect
#                             dari file `artisan`, fallback `www`)
#
#   -h, --help                Tampilkan bantuan
#===============================================================================

set -euo pipefail

#-------------------------------------------------------------------------------
# Warna untuk output
#-------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

#-------------------------------------------------------------------------------
# Helper Log
#-------------------------------------------------------------------------------
log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

timestamp() { date '+%Y-%m-%d %H:%M:%S'; }

#-------------------------------------------------------------------------------
# Configuration
#-------------------------------------------------------------------------------
DOMAIN="${DOMAIN:-formysha.my.id}"
APP_USER="${APP_USER:-www}"
# Owner/grup file aplikasi untuk fix_permissions(). Kosong = auto-detect dari
# file `artisan` (stat -c %U/%G), fallback www:www. Bisa di-override via env.
APP_OWNER="${APP_OWNER:-}"
APP_GROUP="${APP_GROUP:-}"
PHP_VERSION="${PHP_VERSION:-8.4}"
BRANCH="${BRANCH:-main}"
SCRIPT_NAME="$(basename "$0")"

#-------------------------------------------------------------------------------
# Usage / bantuan
#-------------------------------------------------------------------------------
usage() {
    echo "ForMysha Update Script"
    echo ""
    echo "Usage: bash ${SCRIPT_NAME} [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --mode daily       Update harian dari git (default)"
    echo "  --mode bugfix      Update dengan cherry-pick fix tertentu"
    echo "  --mode full        Full update: git + composer + npm + migrate + cache"
    echo "  --rollback         Rollback ke commit sebelumnya"
    echo "  --skip-tests       Skip test sebelum deploy"
    echo "  --force            Skip konfirmasi"
    echo "  --fallback-drivers Jika ekstensi redis tidak ada, ubah driver .env ke database"
    echo "  --fix-env          Terapkan perbaikan .env production (APP_DEBUG=false) setelah konfirmasi"
    echo "  --help             Tampilkan bantuan"
    echo ""
    echo "Environment:"
    echo "  APP_OWNER=user     User pemilik file aplikasi (default: auto-detect dari artisan, fallback www)"
    echo "  APP_GROUP=group    Grup pemilik file aplikasi (default: auto-detect, fallback www)"
    echo "Examples:"
    echo "  bash ${SCRIPT_NAME}                              # Update harian"
    echo "  bash ${SCRIPT_NAME} --mode full                  # Full update"
    echo "  bash ${SCRIPT_NAME} --mode bugfix                # Bug fix update"
    echo "  bash ${SCRIPT_NAME} --rollback                   # Rollback"
    echo "  bash ${SCRIPT_NAME} --mode daily --skip-tests    # Update tanpa test"
    echo "  bash ${SCRIPT_NAME} --fallback-drivers --fix-env # Fallback driver + perbaiki .env"
}

# `--help` harus bisa dicetak walau PHP/APP_DIR di server sedang bermasalah,
# jadi short-circuit sebelum resolver PHP dan deteksi direktori aplikasi.
for _arg in "$@"; do
    case "${_arg}" in
        --help|-h)
            usage
            exit 0
            ;;
    esac
done
unset _arg

#-------------------------------------------------------------------------------
# Deteksi direktori aplikasi
#-------------------------------------------------------------------------------
# $PWD dipakai bila berisi artisan; jika tidak, coba path production yang
# terbukti benar (/www/wwwroot/formysha.my.id) lalu varian lama tanpa domain.
detect_app_dir() {
    if [[ -f "${PWD}/artisan" ]]; then
        printf '%s\n' "${PWD}"
        return 0
    fi

    local candidate
    for candidate in "/www/wwwroot/formysha.my.id" "/www/wwwroot/formysha"; do
        if [[ -f "${candidate}/artisan" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done

    return 1
}

if [[ -n "${APP_DIR:-}" && -f "${APP_DIR}/artisan" ]]; then
    log_info "APP_DIR dari environment: ${APP_DIR}"
elif APP_DIR="$(detect_app_dir)"; then
    log_info "APP_DIR terdeteksi otomatis: ${APP_DIR}"
else
    log_error "Direktori aplikasi tidak ditemukan (tidak ada file 'artisan'). Sudah dicoba: \$PWD, /www/wwwroot/formysha.my.id, /www/wwwroot/formysha. Set APP_DIR=/path/ke/app lalu jalankan ulang."
fi

APP_DIR="${APP_DIR%/}"
LOG_DIR="${APP_DIR}/storage/logs"
ENV_FILE="${APP_DIR}/.env"

#-------------------------------------------------------------------------------
# Resolver PHP CLI (phpredis + fileinfo)
#-------------------------------------------------------------------------------
# Prioritas:
#   1. env PHP_BIN (bila executable)
#   2. /www/server/php/*/bin/php yang memuat ekstensi redis + fileinfo
#      (versi tertinggi menang)
#   3. kandidat aaPanel yang setidaknya memuat fileinfo (warn redis nanti)
#   4. kandidat aaPanel lain yang memenuhi versi minimum
#   5. `command -v php` (fallback terakhir)
php_version_ok() {
    "$1" -r 'exit(version_compare(PHP_VERSION, "8.4.1", ">=") ? 0 : 1);' >/dev/null 2>&1
}

php_has_extensions() {
    local bin="$1"
    shift
    local mods ext
    mods="$("${bin}" -m 2>/dev/null || true)"
    [[ -n "${mods}" ]] || return 1
    for ext in "$@"; do
        # Here-string (bukan pipe) agar aman terhadap `set -o pipefail`/SIGPIPE
        # saat grep -q keluar lebih awal.
        grep -qi "^${ext}$" <<< "${mods}" || return 1
    done
    return 0
}

resolve_php_bin() {
    if [[ -n "${PHP_BIN:-}" ]] && [[ -x "${PHP_BIN}" ]]; then
        printf '%s\n' "${PHP_BIN}"
        return 0
    fi

    local candidates=()
    local candidate
    while IFS= read -r candidate; do
        [[ -n "${candidate}" ]] || continue
        [[ -x "${candidate}" ]] || continue
        php_version_ok "${candidate}" || continue
        candidates+=("${candidate}")
    done < <(ls -d /www/server/php/*/bin/php 2>/dev/null | sort -rV)

    if [[ ${#candidates[@]} -gt 0 ]]; then
        for candidate in "${candidates[@]}"; do
            if php_has_extensions "${candidate}" redis fileinfo; then
                printf '%s\n' "${candidate}"
                return 0
            fi
        done
        for candidate in "${candidates[@]}"; do
            if php_has_extensions "${candidate}" fileinfo; then
                printf '%s\n' "${candidate}"
                return 0
            fi
        done
        printf '%s\n' "${candidates[0]}"
        return 0
    fi

    candidate="$(command -v php 2>/dev/null || true)"
    if [[ -n "${candidate}" ]]; then
        printf '%s\n' "${candidate}"
        return 0
    fi

    return 1
}

#-------------------------------------------------------------------------------
# Preflight binary PHP — FAIL FAST sebelum composer/artisan dijalankan
#-------------------------------------------------------------------------------
# Insiden produksi: `php` di PATH = PHP 8.5 TANPA ekstensi `redis`, sementara
# .env memakai CACHE_STORE/SESSION_DRIVER/QUEUE_CONNECTION=redis. Setiap artisan
# lalu fatal di PhpRedisConnector ("Class \"Redis\" not found"). Bila kegagalan
# terjadi di tengah rantai `... && config:cache`, langkah setelahnya ikut
# terlewat tanpa peringatan (config.php tidak pernah terbentuk, konfigurasi baru
# tidak aktif). Karena itu binary diverifikasi SEBELUM composer/artisan menyentuh
# aplikasi. Nama fungsi & konstanta disamakan dengan deploy.sh agar konsisten.
PHP_PREFLIGHT_EXTS=("redis" "pdo_mysql" "mbstring")

# FALLBACK_DRIVERS dideklarasikan lebih awal karena preflight berjalan SEBELUM
# parsing argumen (lihat bagian Parse Arguments) dan `set -u` aktif.
FALLBACK_DRIVERS=false

assert_php_binary_is_usable() {
    local ext candidate alternative=""
    local missing=()
    local mods ver
    # Daftar ekstensi wajib bisa diberikan pemanggil sebagai argumen. Bila tidak
    # ada, dipakai PHP_PREFLIGHT_EXTS. Saat `--fallback-drivers` aktif, pemanggil
    # hanya mewajibkan pdo_mysql+mbstring (redis akan dialihkan ke database).
    local required=("${@}")

    if [[ ${#required[@]} -eq 0 ]]; then
        required=("${PHP_PREFLIGHT_EXTS[@]}")
    fi

    if [[ ! -x "${PHP_BIN}" ]]; then
        log_error "PHP CLI tidak dapat dieksekusi: ${PHP_BIN}. Set env PHP_BIN ke binary yang benar, mis. PHP_BIN=/www/server/php/84/bin/php bash ${SCRIPT_NAME}"
    fi

    if php_has_extensions "${PHP_BIN}" "${required[@]}"; then
        log_success "Preflight PHP OK: ${PHP_BIN} punya ekstensi ${required[*]}."
        if [[ "${FALLBACK_DRIVERS}" == "true" ]] && ! php_has_extensions "${PHP_BIN}" redis; then
            log_warn "Ekstensi 'redis' tidak ada — --fallback-drivers akan mengalihkan driver .env ke database."
        fi
        return 0
    fi

    mods="$("${PHP_BIN}" -m 2>/dev/null || true)"
    for ext in "${required[@]}"; do
        grep -qi "^${ext}$" <<< "${mods}" || missing+=("${ext}")
    done
    ver="$("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?')"

    log_warn "Preflight PHP GAGAL: ${PHP_BIN} (versi ${ver}) tidak punya ekstensi wajib: ${missing[*]}"

    # Auto-detect kandidat aaPanel: pakai binary PERTAMA yang lolos SEMUA
    # ekstensi wajib, agar update rutin tidak berhenti hanya karena `php` di PATH
    # salah (mis. PHP 8.5 tanpa phpredis).
    while IFS= read -r candidate; do
        [[ -n "${candidate}" ]] || continue
        [[ -x "${candidate}" ]] || continue
        if [[ "${candidate}" == "${PHP_BIN}" ]]; then
            continue
        fi
        if php_has_extensions "${candidate}" "${required[@]}"; then
            alternative="${candidate}"
            break
        fi
    done < <(ls -d /www/server/php/*/bin/php 2>/dev/null | sort -rV)

    if [[ -n "${alternative}" ]]; then
        log_warn "Binary PHP diganti: ${PHP_BIN} -> ${alternative} (kandidat pertama yang punya ${required[*]})."
        log_warn "Alasan: binary lama tidak punya ekstensi ${missing[*]}; melanjutkan akan fatal di PhpRedisConnector."
        PHP_BIN="${alternative}"
        return 0
    fi

    log_warn "Tidak ada kandidat /www/server/php/*/bin/php yang punya ekstensi ${required[*]}."
    log_warn "Saran: gunakan binary aaPanel PHP ${PHP_VERSION} yang lengkap, mis. /www/server/php/84/bin/php"
    log_warn "  Cek manual : /www/server/php/84/bin/php -m"
    log_warn "  Set env    : PHP_BIN=/www/server/php/84/bin/php bash ${SCRIPT_NAME}"
    log_warn "  Atau pasang ekstensi: aaPanel > App Store > PHP ${PHP_VERSION} > Settings > Install extension (${missing[*]})."
    log_error "Preflight PHP gagal — update dihentikan sebelum composer/artisan dijalankan."
}

PHP_BIN="$(resolve_php_bin || true)"
if [[ -z "${PHP_BIN}" ]]; then
    log_error "PHP CLI tidak ditemukan. Di aaPanel: App Store -> PHP 8.5/8.4 -> Install, atau set env PHP_BIN=/www/server/php/85/bin/php lalu jalankan ulang."
fi

# Pre-scan argumen: `--fallback-drivers` memengaruhi preflight, sementara preflight
# sendiri berjalan SEBELUM parsing argumen. (`--help` sudah short-circuit di awal.)
for _pre_arg in "$@"; do
    case "${_pre_arg}" in
        --fallback-drivers) FALLBACK_DRIVERS=true ;;
    esac
done
unset _pre_arg

if [[ "${FALLBACK_DRIVERS}" == "true" ]]; then
    # Tanpa redis tetap sah: driver .env akan dialihkan ke database oleh
    # check_php_extensions (yang berjalan setelah fungsi .env tersedia).
    log_warn "--fallback-drivers aktif: ekstensi 'redis' tidak diwajibkan pada preflight binary."
    assert_php_binary_is_usable "pdo_mysql" "mbstring"
else
    assert_php_binary_is_usable
fi

# PATH di-prepend SETELAH preflight karena PHP_BIN bisa diganti binary lain.
# Shebang `#!/usr/bin/env php` (composer, npm script, dsb.) ikut binary tersebut.
export PATH="$(dirname "${PHP_BIN}"):${PATH}"
export COMPOSER_ALLOW_SUPERUSER=1

log_info "PHP CLI: ${PHP_BIN} ($("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?'))"
if ! php_version_ok "${PHP_BIN}"; then
    log_warn "PHP CLI ${PHP_BIN} lebih lama dari 8.4.1 — platform check Laravel 13 bisa gagal. Disarankan memakai PHP 8.4/8.5 dengan ekstensi redis + fileinfo."
fi

#-------------------------------------------------------------------------------
# Composer Runner (selalu lewat PHP_BIN)
#-------------------------------------------------------------------------------
COMPOSER_RUNNER=()
run_composer() {
    if [[ ${#COMPOSER_RUNNER[@]} -eq 0 ]]; then
        local composer_bin
        composer_bin="$(command -v composer 2>/dev/null || true)"
        if [[ -z "${composer_bin}" ]]; then
            log_error "Composer tidak ditemukan. Install dari https://getcomposer.org/download/ atau aaPanel > App Store."
        fi
        # Composer bisa berupa phar (dieksekusi via PHP) atau wrapper script.
        if "${PHP_BIN}" "${composer_bin}" --version >/dev/null 2>&1; then
            COMPOSER_RUNNER=("${PHP_BIN}" "${composer_bin}")
        else
            COMPOSER_RUNNER=("${composer_bin}")
        fi
    fi
    "${COMPOSER_RUNNER[@]}" "$@"
}

#-------------------------------------------------------------------------------
# PHP-FPM (socket detection & reload kompatibel aaPanel)
#-------------------------------------------------------------------------------
socket_to_version() {
    local base="${1##*/}"
    local ver="${base#php-cgi-}"
    ver="${ver%.sock}"
    if [[ "${ver}" =~ ^([0-9])[.]?([0-9])$ ]]; then
        printf '%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
        printf '%s\n' ""
    fi
}

detect_php_sock() {
    local available=()
    local candidate
    local best=""
    local fallback="/tmp/php-cgi-$(printf '%s' "${PHP_VERSION}" | tr -d '.').sock"

    shopt -s nullglob
    available=(/tmp/php-cgi-*.sock)
    shopt -u nullglob

    if [[ ${#available[@]} -eq 0 ]]; then
        printf '%s\n' "${fallback}"
        return 0
    fi

    for candidate in "${available[@]}"; do
        if [[ "$(socket_to_version "${candidate}")" == "${PHP_VERSION}" ]]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
        [[ -z "${best}" ]] && best="${candidate}"
    done

    printf '%s\n' "${best}"
}

# aaPanel memakai init.d (/etc/init.d/php-fpm-XX), BUKAN systemd.
# Kegagalan reload TIDAK boleh menghentikan skrip (cukup warning).
reload_php_fpm() {
    local sock ver ver_nodot initd
    sock="$(detect_php_sock)"
    ver="$(socket_to_version "${sock}")"
    [[ -n "${ver}" ]] || ver="${PHP_VERSION}"
    ver_nodot="$(printf '%s' "${ver}" | tr -d '.')"

    # Non-root tidak boleh menggagalkan skrip: reload hanya optimalisasi OPcache.
    if [ "$(id -u)" -ne 0 ]; then
        log_warn "Bukan root: reload PHP-FPM dilewati. Jalankan manual: sudo /etc/init.d/php-fpm-${ver_nodot} restart"
        return 0
    fi

    log_info "Reload PHP-FPM ${ver} (socket: ${sock})..."

    if command -v systemctl >/dev/null 2>&1 && systemctl reload "php${ver}-fpm" >/dev/null 2>&1; then
        log_success "PHP-FPM direload via systemctl (php${ver}-fpm)."
        return 0
    fi

    for initd in "/etc/init.d/php-fpm-${ver}" "/etc/init.d/php-fpm-${ver_nodot}"; do
        [[ -x "${initd}" ]] || continue
        if "${initd}" reload >/dev/null 2>&1; then
            log_success "PHP-FPM direload via ${initd}."
            return 0
        fi
        if "${initd}" restart >/dev/null 2>&1; then
            log_success "PHP-FPM direstart via ${initd}."
            return 0
        fi
    done

    log_warn "Tidak dapat mereload PHP-FPM otomatis (systemd tidak ada & init.d tidak ditemukan)."
    log_warn "Restart manual: aaPanel > App Store > PHP ${ver} > Reload, atau /etc/init.d/php-fpm-${ver_nodot} restart"
    return 1
}

#-------------------------------------------------------------------------------
# .env helpers
#-------------------------------------------------------------------------------
# Baca nilai key dari .env tanpa mengeksekusi isinya.
env_value() {
    local key="$1"
    local line
    if [[ ! -f "${ENV_FILE}" ]]; then
        printf '%s\n' ""
        return 0
    fi
    line="$(grep -E "^[[:space:]]*${key}=" "${ENV_FILE}" 2>/dev/null | tail -n 1 || true)"
    line="${line#*=}"
    line="$(printf '%s' "${line}" | tr -d '\r')"
    line="${line%\"}"
    line="${line#\"}"
    line="${line%\'}"
    line="${line#\'}"
    printf '%s\n' "${line}"
}

# Fallback driver: hanya dipakai bila pengguna memberi --fallback-drivers.
apply_database_fallback() {
    local backup
    backup="${ENV_FILE}.bak.$(date +%Y%m%d_%H%M%S)"
    cp "${ENV_FILE}" "${backup}"
    sed -i -E \
        's#^[[:space:]]*SESSION_DRIVER=.*#SESSION_DRIVER=database#; s#^[[:space:]]*CACHE_STORE=.*#CACHE_STORE=database#; s#^[[:space:]]*CACHE_DRIVER=.*#CACHE_DRIVER=database#; s#^[[:space:]]*QUEUE_CONNECTION=.*#QUEUE_CONNECTION=database#' \
        "${ENV_FILE}"
    log_warn "Driver redis tidak tersedia — .env dialihkan ke driver 'database' (fallback)."
    log_warn "Backup .env: ${backup}"
    log_warn "Pastikan tabel sessions/cache/jobs ada (php artisan migrate). Setelah ekstensi redis dipasang, kembalikan driver redis."
}

apply_env_fix() {
    local backup
    backup="${ENV_FILE}.bak.$(date +%Y%m%d_%H%M%S)"
    cp "${ENV_FILE}" "${backup}"
    sed -i 's/^APP_DEBUG=true/APP_DEBUG=false/' "${ENV_FILE}"
    log_success "APP_DEBUG=false diterapkan. Backup: ${backup}"
}

#-------------------------------------------------------------------------------
# Kepemilikan & permission file (storage / bootstrap cache)
#-------------------------------------------------------------------------------
# APP_OWNER/APP_GROUP: dari env, else pemilik file `artisan`, else www:www.
# Root   : chown -R + chmod 775 (dir) / 664 (file), toleran file terkunci aaPanel.
# Non-root: verifikasi writability; gagal => log_error (abort sebelum maintenance).
# Argumen `--cache-only` membatasi target ke bootstrap/cache + storage/framework
# + storage/logs (dipakai SETELAH config:cache/route:cache/view:cache).
resolve_app_owner() {
    if [[ -z "${APP_OWNER}" && -f "${APP_DIR}/artisan" ]]; then
        APP_OWNER="$(stat -c %U "${APP_DIR}/artisan" 2>/dev/null || true)"
    fi
    [[ -n "${APP_OWNER}" ]] || APP_OWNER="www"

    if [[ -z "${APP_GROUP}" && -f "${APP_DIR}/artisan" ]]; then
        APP_GROUP="$(stat -c %G "${APP_DIR}/artisan" 2>/dev/null || true)"
    fi
    [[ -n "${APP_GROUP}" ]] || APP_GROUP="www"
}

fix_permissions() {
    local cache_only=false
    local is_root=false
    local rel
    local paths=("storage" "bootstrap/cache")
    local targets=()

    if [[ "${1:-}" == "--cache-only" ]]; then
        cache_only=true
    fi
    if [[ "$(id -u)" -eq 0 ]]; then
        is_root=true
    fi

    resolve_app_owner

    if [[ "${cache_only}" == "true" ]]; then
        paths=("bootstrap/cache" "storage/framework" "storage/logs")
    fi

    for rel in "${paths[@]}"; do
        if [[ -d "${APP_DIR}/${rel}" ]]; then
            targets+=("${APP_DIR}/${rel}")
        fi
    done

    if [[ "${is_root}" != "true" ]]; then
        if [[ "${cache_only}" == "true" ]]; then
            if [[ -w "${APP_DIR}/bootstrap/cache" && -w "${APP_DIR}/storage/framework" && -w "${APP_DIR}/storage/logs" ]]; then
                log_info "Cache writable (user: $(id -un))."
            else
                log_warn "Cache tidak writable oleh $(id -un); sebagian langkah cache mungkin gagal."
            fi
            return 0
        fi

        if [[ -w "${APP_DIR}/bootstrap/cache" && -w "${APP_DIR}/storage/logs" ]]; then
            log_info "Permission OK (user: $(id -un))"
            return 0
        fi

        log_error "Tidak punya izin tulis ke bootstrap/cache atau storage. Jalankan dengan sudo atau pastikan ownership benar: chown -R ${APP_OWNER}:${APP_GROUP} storage bootstrap/cache"
    fi

    if [[ ${#targets[@]} -eq 0 ]]; then
        log_warn "Direktori target permission tidak ditemukan di ${APP_DIR} (storage/bootstrap/cache)."
        return 0
    fi

    if ! chown -R "${APP_OWNER}:${APP_GROUP}" "${targets[@]}" 2>/dev/null; then
        log_warn "chown ${APP_OWNER}:${APP_GROUP} gagal sebagian (file .user.ini aaPanel?)."
    fi
    find "${targets[@]}" -type d -exec chmod 775 {} \; 2>/dev/null || log_warn "chmod 775 direktori gagal sebagian."
    find "${targets[@]}" -type f -exec chmod 664 {} \; 2>/dev/null || log_warn "chmod 664 file gagal sebagian."

    log_success "Permission disiapkan: owner ${APP_OWNER}:${APP_GROUP}, dir 775, file 664 (${targets[*]})."
    return 0
}

#-------------------------------------------------------------------------------
# Preflight ekstensi PHP — FAIL FAST sebelum maintenance mode
#-------------------------------------------------------------------------------
REQUIRED_EXTS=("fileinfo" "mbstring" "pdo" "pdo_mysql" "openssl" "tokenizer" "xml" "ctype" "json")
# FALLBACK_DRIVERS sudah dideklarasikan lebih awal (preflight binary berjalan
# sebelum parsing argumen) — jangan deklarasikan ulang di sini.
FIX_ENV=false

preflight_extension_help() {
    local ver
    ver="$("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?')"
    log_warn "PHP yang dipakai: ${PHP_BIN} (versi ${ver})"
    log_warn "Cara memperbaiki:"
    log_warn "  1) ${PHP_BIN} -m                    # cek modul yang tersedia"
    log_warn "  2) aaPanel > App Store > PHP ${ver} > Settings > Install extension (redis / fileinfo)"
    log_warn "  3) Pastikan versi PHP-FPM yang dipakai vhost Nginx (socket /tmp/php-cgi-<ver>.sock) juga punya ekstensi tsb."
    log_warn "  4) Jalankan ulang skrip ini."
}

check_php_extensions() {
    local mods ext m
    local missing=()
    local other_missing=()
    local redis_missing=false
    local need_redis=false
    local sess cache queue

    mods="$("${PHP_BIN}" -m 2>/dev/null || true)"

    for ext in "${REQUIRED_EXTS[@]}"; do
        grep -qi "^${ext}$" <<< "${mods}" || missing+=("${ext}")
    done

    sess="$(env_value SESSION_DRIVER)"
    cache="$(env_value CACHE_STORE)"
    queue="$(env_value QUEUE_CONNECTION)"
    log_info "Driver .env -> session=${sess:-?} cache=${cache:-?} queue=${queue:-?}"

    if [[ "${sess}" == "redis" || "${cache}" == "redis" || "${queue}" == "redis" ]]; then
        need_redis=true
        if ! grep -qi '^redis$' <<< "${mods}"; then
            missing+=("redis")
        fi
    fi

    if [[ ${#missing[@]} -eq 0 ]]; then
        log_success "Preflight ekstensi PHP OK."
        return 0
    fi

    for m in "${missing[@]}"; do
        if [[ "${m}" == "redis" ]]; then
            redis_missing=true
        else
            other_missing+=("${m}")
        fi
    done

    log_warn "Ekstensi wajib hilang di ${PHP_BIN}: ${missing[*]}"

    if [[ ${#other_missing[@]} -gt 0 ]]; then
        preflight_extension_help
        log_error "Ekstensi wajib hilang: ${other_missing[*]}. Pasang dulu (lihat panduan di atas), lalu jalankan ulang skrip. Skrip berhenti SEBELUM maintenance mode diaktifkan."
    fi

    if [[ "${redis_missing}" == "true" && "${need_redis}" == "true" ]]; then
        if [[ "${FALLBACK_DRIVERS}" == "true" ]]; then
            apply_database_fallback
            log_warn "Preflight lanjut memakai driver database (fallback)."
            return 0
        fi
        preflight_extension_help
        log_error "Ekstensi 'redis' tidak ada di ${PHP_BIN}, tetapi SESSION_DRIVER/CACHE_STORE/QUEUE_CONNECTION memakai redis. Opsi: (a) pasang ekstensi redis via aaPanel, atau (b) jalankan: bash ${SCRIPT_NAME} --fallback-drivers"
    fi

    return 0
}

#-------------------------------------------------------------------------------
# Audit .env production (READ-ONLY kecuali --fix-env)
#-------------------------------------------------------------------------------
audit_production_env() {
    local app_env app_debug app_key dev_key

    app_env="$(env_value APP_ENV)"
    app_debug="$(env_value APP_DEBUG)"
    app_key="$(env_value APP_KEY)"

    if [[ "${app_env}" == "production" && "${app_debug}" == "true" ]]; then
        log_warn "APP_ENV=production tetapi APP_DEBUG=true — stack trace bisa bocor ke publik!"
        log_warn "Perbaiki manual: sed -i 's/^APP_DEBUG=true/APP_DEBUG=false/' ${ENV_FILE}"
        if [[ "${FIX_ENV}" == "true" ]]; then
            log_info "Flag --fix-env aktif."
            if [[ "${FORCE:-false}" == "true" ]]; then
                apply_env_fix
            else
                echo -en "${YELLOW}Terapkan APP_DEBUG=false sekarang? [y/N]: ${NC}"
                read -r fix_reply
                if [[ "${fix_reply}" =~ ^[Yy]$ ]]; then
                    apply_env_fix
                else
                    log_warn "Perbaikan .env dilewati."
                fi
            fi
        else
            log_warn "Perubahan TIDAK dijalankan otomatis. Gunakan --fix-env untuk menerapkannya."
        fi
    fi

    if [[ -z "${app_key}" ]]; then
        log_warn "APP_KEY kosong! Jalankan: ${PHP_BIN} artisan key:generate --force"
    fi

    dev_key="${DEV_APP_KEY:-}"
    if [[ -n "${dev_key}" && "${app_key}" == "${dev_key}" ]]; then
        log_warn "APP_KEY masih sama dengan DEV_APP_KEY — jangan pakai key development di production."
    fi

    if [[ -z "$(env_value SAAS_ENFORCE_WRITE_ACCESS)" ]]; then
        log_warn "SAAS_ENFORCE_WRITE_ACCESS tidak ada di .env (disarankan true di production)."
    fi

    if [[ -z "$(env_value SAAS_DEFAULT_TENANT_ID)" ]]; then
        log_warn "SAAS_DEFAULT_TENANT_ID tidak ada di .env."
    fi
}

#-------------------------------------------------------------------------------
# Ringkasan akhir
#-------------------------------------------------------------------------------
summary() {
    local sess cache queue vite maintenance config_cache route_cache root_state cache_writable
    sess="$(env_value SESSION_DRIVER)"
    cache="$(env_value CACHE_STORE)"
    queue="$(env_value QUEUE_CONNECTION)"

    if [[ -f "${APP_DIR}/public/build/manifest.json" ]]; then
        vite="ada"
    else
        vite="TIDAK ADA"
    fi

    if [[ -f "${APP_DIR}/storage/framework/down" ]]; then
        maintenance="AKTIF"
    else
        maintenance="nonaktif"
    fi

    if [[ -f "${APP_DIR}/bootstrap/cache/config.php" ]]; then
        config_cache="ada"
    else
        config_cache="tidak ada"
    fi

    if [[ -f "${APP_DIR}/bootstrap/cache/routes-v7.php" ]]; then
        route_cache="ada"
    else
        route_cache="tidak ada"
    fi

    resolve_app_owner
    if [[ "$(id -u)" -eq 0 ]]; then
        root_state="yes"
    else
        root_state="no"
    fi
    if [[ -w "${APP_DIR}/bootstrap/cache" ]]; then
        cache_writable="yes"
    else
        cache_writable="no"
    fi

    echo ""
    log_info "──────── RINGKASAN AKHIR ────────"
    log_info "PHP CLI       : ${PHP_BIN} ($("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?'))"
    log_info "App dir       : ${APP_DIR}"
    log_info "Owner aplikasi : ${APP_OWNER}:${APP_GROUP}"
    log_info "Running as     : $(id -un) (root: ${root_state})"
    log_info "Writable cache : ${cache_writable}"
    log_info "Driver        : session=${sess:-?} cache=${cache:-?} queue=${queue:-?}"
    log_info "Vite manifest : ${vite}"
    log_info "Maintenance   : ${maintenance}"
    log_info "Cache config  : ${config_cache} | route cache: ${route_cache}"
    log_info "────────────────────────────────"
    echo ""
}

#-------------------------------------------------------------------------------
# Safety net — jangan pernah tinggalkan site dalam maintenance mode
#-------------------------------------------------------------------------------
# Trap dipasang SETELAH PHP_BIN & APP_DIR diketahui agar `artisan up` memakai
# binary PHP yang benar. Hanya memanggil `artisan up` bila file
# storage/framework/down benar-benar ada.
# `run_artisan_as_app_user` baru terdefinisi beberapa baris setelah trap ini,
# tetapi isi trap dievaluasi saat EXIT (setelah semua fungsi terdefinisi).
trap 'if [ -f "${APP_DIR}/storage/framework/down" ]; then cd "${APP_DIR}" && { run_artisan_as_app_user up >/dev/null 2>&1 || "${PHP_BIN}" artisan up >/dev/null 2>&1 || true; }; fi' EXIT

#-------------------------------------------------------------------------------
# Update Helper Functions
#-------------------------------------------------------------------------------
backup_before_update() {
    local backup_dir="/www/backup/formysha/pre-update"
    mkdir -p "${backup_dir}"
    local date=$(date +%Y%m%d_%H%M%S)

    log_info "Backup .env sebelum update..."
    cp "${APP_DIR}/.env" "${backup_dir}/env_${date}.bak"

    log_info "Snapshot git commit saat ini..."
    cd "${APP_DIR}"
    git rev-parse HEAD > "${backup_dir}/commit_${date}.txt"

    log_success "Backup tersimpan di ${backup_dir}"
}

enable_maintenance() {
    cd "${APP_DIR}"
    # `--render="errors::503"` valid karena resources/views/errors/503.blade.php
    # sudah ada di repo. Jika view hilang, Laravel fallback ke halaman default.
    # Dijalankan sebagai user aplikasi: `artisan down` menulis
    # storage/framework/down — bila dibuat root, file itu bisa menghalangi
    # proses `www` pada update berikutnya.
    run_artisan_as_app_user down --render="errors::503" --retry=60 --secret="formysha_update_$(date +%s)"
    log_info "Maintenance mode AKTIF."
}

disable_maintenance() {
    cd "${APP_DIR}"
    run_artisan_as_app_user up
    log_info "Maintenance mode NONAKTIF."
}

#-------------------------------------------------------------------------------
# Eksekusi artisan sebagai user aplikasi (kepemilikan file konsisten)
#-------------------------------------------------------------------------------
# Bila skrip dijalankan sebagai root (umum di aaPanel), artisan yang MENULIS
# bootstrap/cache/* atau storage/* menghasilkan file milik root. Update/deploy
# berikutnya oleh user `www` lalu gagal menimpanya — insiden nyata:
# bootstrap/cache/config.php ber-owner root. runuser dipakai sesuai konvensi
# yang sudah ada di deploy.sh (Step 2).
run_artisan_as_app_user() {
    if [[ "$(id -u)" -ne 0 ]]; then
        "${PHP_BIN}" artisan "$@"
        return 0
    fi

    resolve_app_owner

    if ! command -v runuser >/dev/null 2>&1; then
        log_warn "runuser tidak tersedia — artisan dijalankan sebagai root (kepemilikan cache bisa menjadi root)."
        "${PHP_BIN}" artisan "$@"
        return 0
    fi

    if ! id -u "${APP_OWNER}" >/dev/null 2>&1; then
        log_warn "User aplikasi '${APP_OWNER}' tidak ditemukan — artisan dijalankan sebagai root."
        "${PHP_BIN}" artisan "$@"
        return 0
    fi

    # runuser mempertahankan cwd, jadi pemanggil wajib sudah `cd "${APP_DIR}"`.
    runuser -u "${APP_OWNER}" -- "${PHP_BIN}" artisan "$@"
}

# Satu langkah `artisan *:clear`. Kegagalan DILAPORKAN dengan nama langkahnya,
# tetapi tidak menelan langkah berikutnya (selalu return 0).
artisan_cache_step() {
    if ! run_artisan_as_app_user "$1"; then
        log_warn "artisan $1 gagal — langkah pembersihan berikutnya tetap dijalankan."
    fi
    return 0
}

clear_all_caches() {
    cd "${APP_DIR}"

    log_info "Membersihkan semua cache..."
    # Setiap langkah dijalankan TERPISAH dan diperiksa sendiri. Rantai `a && b`
    # atau sederet perintah di bawah `set -e` membuat satu kegagalan menelan
    # langkah setelahnya tanpa peringatan — insiden nyata:
    # `optimize:clear && config:cache` gagal di optimize:clear sehingga
    # config:cache tidak pernah berjalan dan konfigurasi baru tidak aktif.
    artisan_cache_step "config:clear"
    artisan_cache_step "route:clear"
    artisan_cache_step "view:clear"
    artisan_cache_step "event:clear"
    artisan_cache_step "cache:clear"

    log_info "Rebuilding cache..."
    if [[ ! -w "${APP_DIR}/bootstrap/cache" ]]; then
        log_warn "bootstrap/cache tidak writable oleh $(id -un); langkah cache akan gagal. Konfigurasi ulang permission dulu."
    fi
    # config:cache WAJIB berhasil — tanpa file ini perubahan .env/config tidak
    # pernah aktif. Kegagalan dilaporkan sebagai ERROR (bukan warning yang mudah
    # terlewat); trap EXIT tetap mengembalikan site dari maintenance mode.
    if ! run_artisan_as_app_user config:cache; then
        log_error "config:cache GAGAL — konfigurasi baru TIDAK aktif. Periksa ${APP_DIR}/storage/logs/laravel.log lalu jalankan manual: ${PHP_BIN} artisan config:cache"
    fi

    # Catatan: `route:cache` TIDAK boleh mematikan script. Bila ada Closure route
    # (regresi), Laravel keluar non-zero — dengan `set -e` itu akan abort update
    # dan meninggalkan site di maintenance mode. Route dinamis tetap berfungsi
    # tanpa route cache, jadi cukup ditandai warning.
    run_artisan_as_app_user route:cache || log_warn "route:cache dilewati (closure route?)."
    run_artisan_as_app_user view:cache  || log_warn "view:cache dilewati."
    run_artisan_as_app_user event:cache || log_warn "event:cache dilewati."

    # Safety net: file cache yang mungkin masih ber-owner root (sisa versi skrip
    # lama atau `artisan down`) dikembalikan ke APP_OWNER.
    fix_permissions --cache-only

    # Reload PHP-FPM agar OPcache memuat kode baru (aaPanel: init.d, bukan systemd).
    reload_php_fpm || true

    log_success "Cache berhasil dibersihkan dan di-rebuild."
}

restart_queue_workers() {
    supervisorctl stop "formysha:*" 2>/dev/null || true
    sleep 2
    supervisorctl start "formysha:*" 2>/dev/null || true
    log_success "Queue worker direstart."
}

migrate_private_storage() {
    # Phase 26 (UU PDP): pindahkan media lama dari disk public ke disk private.
    # Dijalankan SETIAP update (daily/bugfix/full) karena IDEMPOTEN (hanya menyalin
    # file yang belum ada di disk private) — lebih tangguh daripada deteksi diff,
    # yang bisa melewatkan kasus file lama menumpuk tanpa commit code baru.
    # Tanpa --delete-original agar AMAN: file asli tetap dipertahankan; admin
    # menghapusnya manual dengan --delete-original setelah verifikasi.
    cd "${APP_DIR}"
    if "${PHP_BIN}" artisan storage:migrate-private --help &>/dev/null; then
        log_info "Menjalankan storage:migrate-private (media lama -> disk private)..."
        # Dijalankan sebagai user aplikasi: perintah ini MENULIS storage/app/private.
        if run_artisan_as_app_user storage:migrate-private; then
            log_success "storage:migrate-private selesai. File asli MASIH dipertahankan di public disk — hapus manual dengan --delete-original setelah verifikasi."
        else
            log_warn "storage:migrate-private gagal. Cek log; jalankan manual setelah update."
        fi
    else
        log_warn "Command storage:migrate-private belum tersedia (kode Phase 26 belum ke-pull). Melewati."
    fi
}

#-------------------------------------------------------------------------------
# Parse Arguments
#-------------------------------------------------------------------------------
MODE="daily"   # daily | bugfix | full | rollback
SKIP_TESTS=false
FORCE=false

while [[ $# -gt 0 ]]; do
    case $1 in
        --mode)
            MODE="$2"
            shift 2
            ;;
        --skip-tests)
            SKIP_TESTS=true
            shift
            ;;
        --force)
            FORCE=true
            shift
            ;;
        --rollback)
            MODE="rollback"
            shift
            ;;
        --fallback-drivers)
            FALLBACK_DRIVERS=true
            shift
            ;;
        --fix-env)
            FIX_ENV=true
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            log_error "Unknown option: $1. Gunakan --help untuk bantuan."
            ;;
    esac
done

#-------------------------------------------------------------------------------
# Header
#-------------------------------------------------------------------------------
echo ""
echo -e "${BLUE}╔══════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║       ForMysha Update Script — Production        ║${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════╝${NC}"
echo ""

log_info "Mode: ${MODE}"
log_info "Timestamp: $(timestamp)"
log_info "App Directory: ${APP_DIR}"
echo ""

# Cek root — TIDAK wajib. Bila bukan root, fix_permissions akan memverifikasi
# izin tulis bootstrap/cache & storage sebelum maintenance mode.
if [[ $EUID -eq 0 ]]; then
    log_info "Berjalan sebagai root ($(id -un))."
else
    log_warn "Berjalan sebagai non-root ($(id -un)). Reload PHP-FPM akan dilewati; pastikan ownership file benar."
fi

# Cek app directory
if [[ ! -d "${APP_DIR}/.git" ]]; then
    log_error "Repository tidak ditemukan di ${APP_DIR}. Jalankan deploy.sh terlebih dahulu."
fi

cd "${APP_DIR}"

#-------------------------------------------------------------------------------
# Preflight — WAJIB sebelum maintenance mode & sebelum composer/artisan
#-------------------------------------------------------------------------------
check_php_extensions
audit_production_env

# Kepemilikan/permission: WAJIB valid SEBELUM maintenance mode & sebelum cache
# ditulis. Non-root tanpa izin tulis akan abort di sini (tidak stuck maintenance).
fix_permissions || exit 1

#-------------------------------------------------------------------------------
# MODE: ROLLBACK
#-------------------------------------------------------------------------------
if [[ "${MODE}" == "rollback" ]]; then
    log_info "=== ROLLBACK MODE ==="
    echo ""

    # Cari backup terakhir
    BACKUP_DIR="/www/backup/formysha/pre-update"
    if [[ ! -d "${BACKUP_DIR}" ]]; then
        log_error "Backup directory tidak ditemukan: ${BACKUP_DIR}"
    fi

    LATEST_COMMIT=$(ls -t "${BACKUP_DIR}"/commit_*.txt 2>/dev/null | head -1)
    if [[ -z "${LATEST_COMMIT}" ]]; then
        log_error "Tidak ada commit backup yang ditemukan."
    fi

    PREV_COMMIT=$(cat "${LATEST_COMMIT}")
    log_info "Commit sebelumnya: ${PREV_COMMIT}"

    echo -en "${YELLOW}Rollback ke commit ${PREV_COMMIT}? [y/N]: ${NC}"
    if [[ "${FORCE}" != "true" ]]; then
        read -r reply
        [[ "$reply" =~ ^[Yy]$ ]] || exit 0
    fi

    enable_maintenance

    # Restore .env
    LATEST_ENV=$(ls -t "${BACKUP_DIR}"/env_*.bak 2>/dev/null | head -1)
    if [[ -n "${LATEST_ENV}" ]]; then
        cp "${LATEST_ENV}" "${APP_DIR}/.env"
        log_success ".env restored dari backup."
    fi

    # Git rollback
    git checkout "${PREV_COMMIT}"
    git checkout "${BRANCH}" -- .
    git reset --hard "${PREV_COMMIT}"

    # Restore dependencies
    run_composer install --no-dev --optimize-autoloader --no-interaction
    npm ci --ignore-scripts 2>/dev/null || true
    npm run build 2>/dev/null || true

    # Restore caches
    clear_all_caches

    # Restart services
    restart_queue_workers

    disable_maintenance

    summary
    log_success "Rollback selesai ke commit: ${PREV_COMMIT}"
    exit 0
fi

#-------------------------------------------------------------------------------
# MODE: DAILY UPDATE
#-------------------------------------------------------------------------------
if [[ "${MODE}" == "daily" ]]; then
    log_info "=== DAILY UPDATE MODE ==="
    echo ""

    # Backup sebelum update
    backup_before_update

    # Fetch latest
    log_info "Fetching latest changes..."
    git fetch origin "${BRANCH}"

    # Cek apakah ada update
    LOCAL=$(git rev-parse HEAD)
    REMOTE=$(git rev-parse "origin/${BRANCH}")

    if [[ "${LOCAL}" == "${REMOTE}" ]]; then
        log_success "Sudah versi terbaru. Tidak ada yang perlu di-update."
        summary
        exit 0
    fi

    log_info "Local:  ${LOCAL}"
    log_info "Remote: ${REMOTE}"
    echo ""

    # Tampilkan commit yang akan di-pull
    log_info "Commits yang akan di-pull:"
    git log --oneline "${LOCAL}..${REMOTE}" | head -10
    echo ""

    if [[ "${FORCE}" != "true" ]]; then
        echo -en "${YELLOW}Lanjutkan update? [y/N]: ${NC}"
        read -r reply
        [[ "$reply" =~ ^[Yy]$ ]] || exit 0
    fi

    # Enable maintenance mode
    enable_maintenance

    # Pull changes
    log_info "Pulling changes..."
    git stash 2>/dev/null || true
    git pull origin "${BRANCH}" --ff-only

    # Hitung daftar file yang berubah SEKALI (hindari pipe berulang + pipefail).
    CHANGED_FILES="$(git diff "${LOCAL}" "${REMOTE}" --name-only 2>/dev/null || true)"
    has_changed() { grep -qF "$1" <<< "${CHANGED_FILES}"; }

    # Install dependencies jika ada perubahan
    if has_changed "composer.json"; then
        log_info "composer.json berubah. Menjalankan composer install..."
        run_composer install --no-dev --optimize-autoloader --no-interaction
    fi

    if has_changed "package.json"; then
        log_info "package.json berubah. Menjalankan npm install..."
        npm ci --ignore-scripts
        npm run build
    fi

    # Selalu rebuild frontend (untuk memastikan asset terbaru)
    log_info "Building frontend assets..."
    npm run build 2>/dev/null || log_warn "Frontend build gagal. Cek log."

    # Jalankan migrations + PlanSeeder jika ada perubahan database/migrations.
    if has_changed "database/migrations"; then
        log_info "Migration baru terdeteksi. Menjalankan migrate..."
        "${PHP_BIN}" artisan migrate --force

        # PlanSeeder (idempoten): sync plan pricing + backfill is_free/audience
        # sebagai langkah AKHIR setelah migrate (sumber kebenaran pricing).
        log_info "Menjalankan PlanSeeder (sync plan pricing, sumber kebenaran)..."
        "${PHP_BIN}" artisan db:seed --class=PlanSeeder --force
        log_success "PlanSeeder selesai."
    fi

    # Clear dan rebuild cache
    clear_all_caches

    # Media lama -> disk private (idempoten, aman; lihat fungsi migrate_private_storage)
    migrate_private_storage

    # Restart queue workers
    restart_queue_workers

    # Disable maintenance mode
    disable_maintenance

    summary
    log_success "Daily update selesai."
    exit 0
fi

#-------------------------------------------------------------------------------
# MODE: BUGFIX UPDATE
#-------------------------------------------------------------------------------
if [[ "${MODE}" == "bugfix" ]]; then
    log_info "=== BUGFIX MODE ==="
    echo ""

    backup_before_update

    echo -en "${YELLOW}Masukkan commit hash untuk cherry-pick (atau 'pull' untuk pull terbaru): ${NC}"
    read -r fix_ref

    enable_maintenance

    if [[ "${fix_ref}" == "pull" ]]; then
        # Sama seperti daily update
        git stash 2>/dev/null || true
        git pull origin "${BRANCH}" --ff-only
    else
        # Cherry-pick commit tertentu
        log_info "Cherry-pick commit: ${fix_ref}"
        git fetch origin
        git cherry-pick "${fix_ref}" --no-edit || {
            log_warn "Cherry-pick conflict. Menampilkan status..."
            git status
            echo ""
            echo -en "${YELLOW}Resolve conflict lalu tekan Enter, atau ketik 'abort' untuk membatalkan: ${NC}"
            read -r conflict_reply
            if [[ "${conflict_reply}" == "abort" ]]; then
                git cherry-pick --abort
                disable_maintenance
                log_error "Bugfix dibatalkan."
            fi
            git add .
            git cherry-pick --continue --no-edit
        }
    fi

    # Build & optimize
    npm run build 2>/dev/null || true
    clear_all_caches

    # Media lama -> disk private (idempoten, aman; lihat fungsi migrate_private_storage)
    migrate_private_storage

    restart_queue_workers

    disable_maintenance

    summary
    log_success "Bugfix berhasil di-deploy."
    exit 0
fi

#-------------------------------------------------------------------------------
# MODE: FULL UPDATE
#-------------------------------------------------------------------------------
if [[ "${MODE}" == "full" ]]; then
    log_info "=== FULL UPDATE MODE ==="
    echo ""

    backup_before_update

    echo -en "${YELLOW}Full update akan menjalankan: git pull + composer + npm + migrate + cache. Lanjutkan? [y/N]: ${NC}"
    if [[ "${FORCE}" != "true" ]]; then
        read -r reply
        [[ "$reply" =~ ^[Yy]$ ]] || exit 0
    fi

    enable_maintenance

    # Git pull
    log_info "Pulling latest changes..."
    git stash 2>/dev/null || true
    git pull origin "${BRANCH}" --ff-only || {
        log_warn "Fast-forward gagal. Mencoba merge..."
        git merge "origin/${BRANCH}" --no-edit || {
            git merge --abort
            disable_maintenance
            log_error "Merge conflict! Resolve manual atau gunakan --mode bugfix."
        }
    }

    # Composer install
    log_info "Installing PHP dependencies..."
    run_composer install --no-dev --optimize-autoloader --no-interaction

    # NPM install & build
    log_info "Installing Node dependencies..."
    npm ci --ignore-scripts
    npm run build

    # Migrations
    log_info "Running migrations..."
    "${PHP_BIN}" artisan migrate --force

    # Seed (opsional)
    echo -en "${YELLOW}Jalankan seeder? [y/N]: ${NC}"
    read -r seed_reply
    if [[ "$seed_reply" =~ ^[Yy]$ ]]; then
        "${PHP_BIN}" artisan db:seed --force
    fi

    # PlanSeeder SELALU dijalankan di full update (idempoten): sync plan pricing
    # + backfill is_free/audience sebagai langkah AKHIR seeding (sumber kebenaran).
    log_info "Menjalankan PlanSeeder (sync plan pricing, sumber kebenaran)..."
    "${PHP_BIN}" artisan db:seed --class=PlanSeeder --force
    log_success "PlanSeeder selesai."

    # Permissions (fix_permissions: 775 dir / 664 file, toleran .user.ini aaPanel)
    fix_permissions

    # Cache
    clear_all_caches

    # Media lama -> disk private (idempoten, aman; lihat fungsi migrate_private_storage)
    migrate_private_storage

    # Restart queue
    restart_queue_workers

    # Storage link
    "${PHP_BIN}" artisan storage:link --force 2>/dev/null || true
    find "${APP_DIR}/public/storage" -not -name ".user.ini" -exec chown -R "${APP_USER}:${APP_USER}" {} + 2>/dev/null || true

    # Disable maintenance
    disable_maintenance

    summary
    log_success "Full update selesai."
    exit 0
fi

#-------------------------------------------------------------------------------
# Default: Tidak ada mode yang cocok
#-------------------------------------------------------------------------------
log_error "Mode tidak dikenali: ${MODE}. Gunakan --help untuk bantuan."
