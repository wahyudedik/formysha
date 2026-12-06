#!/bin/bash
#===============================================================================
# ForMysha — First-Time Deployment Script
# Target: VPS aaPanel Ubuntu (22.04/24.04)
# Domain: formysha.my.id
#
# Fitur:
#   - Resume mechanism: jika script gagal di tengah, jalankan ulang untuk
#     melanjutkan dari step terakhir yang berhasil.
#   - Error handling: chown/touch pada file aaPanel yang dikunci di-skip.
#   - Step tracking: setiap step ditandai di /tmp/formysha_deploy_step
#   - Hardening aaPanel: resolver PHP CLI (redis + fileinfo), preflight ekstensi,
#     reload PHP-FPM via init.d, auto-detect APP_DIR, vhost Nginx idempoten.
#
# Opsi:
#   --update-nginx        Tulis/timpa vhost Nginx (default: jangan timpa vhost
#                         yang sudah ada, hanya tampilkan perintah manual)
#   --force-nginx-config  Timpa vhost meski dikelola aaPanel (backup otomatis
#                         dibuat; SSL manual/aaPanel bisa hilang)
#   --fallback-drivers    Bila ekstensi redis tidak ada, ubah driver .env ke
#                         `database` (+ backup .env)
#   --fix-env             Terapkan perbaikan .env production (APP_DEBUG=false)
#   -h, --help            Tampilkan bantuan
#
# Environment:
#   APP_OWNER             User pemilik file aplikasi (default: auto-detect dari
#                         file `artisan`, fallback `www`)
#   APP_GROUP             Grup pemilik file aplikasi (default: auto-detect dari
#                         file `artisan`, fallback `www`)
#===============================================================================

set -euo pipefail

#-------------------------------------------------------------------------------
# Configuration — Sesuaikan dengan VPS Anda
#-------------------------------------------------------------------------------
DOMAIN="${DOMAIN:-formysha.my.id}"
REPO_URL="${REPO_URL:-https://github.com/wahyudedik/formysha.git}"
BRANCH="${BRANCH:-main}"
APP_USER="${APP_USER:-www}"
# Owner/grup file aplikasi untuk fix_permissions(). Kosong = auto-detect dari
# file `artisan` (stat -c %U/%G), fallback www:www. Bisa di-override via env.
APP_OWNER="${APP_OWNER:-}"
APP_GROUP="${APP_GROUP:-}"
PHP_VERSION="${PHP_VERSION:-8.4}"
DB_NAME="${DB_NAME:-sql_formysha_my_id}"
DB_USER="${DB_USER:-sql_formysha_my_id}"
DB_PASS="${DB_PASS:-}"       # Set via env or edit here
REDIS_PASS="${REDIS_PASS:-}" # Set via env or edit here
SCRIPT_NAME="$(basename "$0")"

# Step tracking file untuk resume
STEP_FILE="/tmp/formysha_deploy_step"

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

check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "Script ini harus dijalankan sebagai root. Gunakan: sudo bash ${SCRIPT_NAME}"
    fi
}

check_ubuntu() {
    if ! grep -qi "ubuntu" /etc/os-release 2>/dev/null; then
        log_warn "Script ini dikhususkan untuk Ubuntu. Beberapa langkah mungkin berbeda."
    fi
}

confirm() {
    local msg="${1:-Lanjutkan?}"
    echo -en "${YELLOW}${msg} [y/N]: ${NC}"
    read -r reply
    [[ "$reply" =~ ^[Yy]$ ]] || exit 0
}

# Resume mechanism: tandai step selesai
mark_step() {
    local step_num=$1
    echo "${step_num}" > "${STEP_FILE}"
    log_success "Step ${step_num} selesai."
}

# Resume mechanism: cek apakah step sudah dilakukan
is_step_done() {
    local step_num=$1
    if [[ -f "${STEP_FILE}" ]]; then
        local last_step
        last_step=$(cat "${STEP_FILE}")
        if [[ "${last_step}" -ge "${step_num}" ]]; then
            return 0  # sudah selesai
        fi
    fi
    return 1  # belum selesai
}

#-------------------------------------------------------------------------------
# Kepemilikan & permission file (storage / bootstrap cache)
#-------------------------------------------------------------------------------
# APP_OWNER/APP_GROUP: dari env, else pemilik file `artisan`, else www:www.
# Root   : chown -R + chmod 775 (dir) / 664 (file), toleran file terkunci aaPanel.
# Non-root: verifikasi writability; gagal => log_error (abort sebelum cache).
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

# Safe chown: skip file yang dikunci aaPanel
safe_chown() {
    local target="$1"
    resolve_app_owner
    find "${target}" \
        -not -path "*/.user.ini" \
        -not -name ".user.ini" \
        -exec chown -R "${APP_OWNER}:${APP_GROUP}" {} + 2>/dev/null || true

    # Log warning untuk file yang di-skip
    local skipped
    skipped=$(find "${target}" -name ".user.ini" 2>/dev/null | wc -l)
    if [[ "${skipped}" -gt 0 ]]; then
        log_warn "Dilewati ${skipped} file .user.ini (dikunci oleh aaPanel)."
    fi
}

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
    # Fresh deploy: direktori belum ada, pakai path default berbasis domain.
    APP_DIR="/www/wwwroot/${DOMAIN}"
    log_warn "Aplikasi belum terpasang. APP_DIR default: ${APP_DIR}"
fi
APP_DIR="${APP_DIR%/}"
ENV_FILE="${APP_DIR}/.env"

#-------------------------------------------------------------------------------
# Resolver PHP CLI (phpredis + fileinfo)
#-------------------------------------------------------------------------------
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
# Insiden produksi: `php` di PATH bisa saja PHP 8.5 TANPA ekstensi `redis`,
# sementara .env memakai CACHE_STORE/SESSION_DRIVER/QUEUE_CONNECTION=redis.
# Setiap `artisan` lalu fatal di PhpRedisConnector ("Class \"Redis\" not found"),
# dan karena dijalankan sebagai `optimize:clear && config:cache`, config:cache
# tidak pernah tereksekusi -> bootstrap/cache/config.php tidak terbentuk dan
# konfigurasi baru tidak aktif. Karena itu binary diverifikasi SEBELUM langkah
# apa pun yang menjalankan composer/artisan.
PHP_PREFLIGHT_EXTS=("redis" "pdo_mysql" "mbstring")

assert_php_binary_is_usable() {
    local ext candidate alternative=""
    local missing=()
    local mods ver

    if [[ ! -x "${PHP_BIN}" ]]; then
        log_error "PHP CLI tidak dapat dieksekusi: ${PHP_BIN}. Set env PHP_BIN ke binary yang benar, mis. PHP_BIN=/www/server/php/84/bin/php bash ${SCRIPT_NAME}"
    fi

    if php_has_extensions "${PHP_BIN}" "${PHP_PREFLIGHT_EXTS[@]}"; then
        log_success "Preflight PHP OK: ${PHP_BIN} punya ekstensi ${PHP_PREFLIGHT_EXTS[*]}."
        return 0
    fi

    mods="$("${PHP_BIN}" -m 2>/dev/null || true)"
    for ext in "${PHP_PREFLIGHT_EXTS[@]}"; do
        grep -qi "^${ext}$" <<< "${mods}" || missing+=("${ext}")
    done
    ver="$("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?')"

    log_warn "Preflight PHP GAGAL: ${PHP_BIN} (versi ${ver}) tidak punya ekstensi wajib: ${missing[*]}"

    # Auto-detect kandidat aaPanel: pakai binary PERTAMA yang lolos SEMUA
    # ekstensi wajib, agar deploy tidak berhenti hanya karena `php` di PATH salah.
    while IFS= read -r candidate; do
        [[ -n "${candidate}" ]] || continue
        [[ -x "${candidate}" ]] || continue
        if [[ "${candidate}" == "${PHP_BIN}" ]]; then
            continue
        fi
        if php_has_extensions "${candidate}" "${PHP_PREFLIGHT_EXTS[@]}"; then
            alternative="${candidate}"
            break
        fi
    done < <(ls -d /www/server/php/*/bin/php 2>/dev/null | sort -rV)

    if [[ -n "${alternative}" ]]; then
        log_warn "Binary PHP diganti: ${PHP_BIN} -> ${alternative} (kandidat pertama yang punya ${PHP_PREFLIGHT_EXTS[*]})."
        log_warn "Alasan: binary lama tidak punya ekstensi ${missing[*]}; melanjutkan akan fatal di PhpRedisConnector."
        PHP_BIN="${alternative}"
        return 0
    fi

    log_warn "Tidak ada kandidat /www/server/php/*/bin/php yang punya ekstensi ${PHP_PREFLIGHT_EXTS[*]}."
    log_warn "Saran: gunakan binary aaPanel PHP ${PHP_VERSION} yang lengkap, mis. /www/server/php/84/bin/php"
    log_warn "  Cek manual : /www/server/php/84/bin/php -m"
    log_warn "  Set env    : PHP_BIN=/www/server/php/84/bin/php bash ${SCRIPT_NAME}"
    log_warn "  Atau pasang ekstensi: aaPanel > App Store > PHP ${PHP_VERSION} > Settings > Install extension (${missing[*]})."
    log_error "Preflight PHP gagal — deploy dihentikan sebelum composer/artisan dijalankan."
}

PHP_BIN="$(resolve_php_bin || true)"
if [[ -z "${PHP_BIN}" ]]; then
    log_error "PHP CLI tidak ditemukan. Di aaPanel: App Store -> PHP 8.5/8.4 -> Install, atau set env PHP_BIN=/www/server/php/85/bin/php lalu jalankan ulang."
fi

# Wajib: verifikasi binary PHP sebelum composer/artisan menyentuh aplikasi.
assert_php_binary_is_usable

export PATH="$(dirname "${PHP_BIN}"):${PATH}"
export COMPOSER_ALLOW_SUPERUSER=1

log_info "PHP CLI: ${PHP_BIN} ($("${PHP_BIN}" -r 'echo PHP_VERSION;' 2>/dev/null || echo '?'))"
if ! php_version_ok "${PHP_BIN}"; then
    log_warn "PHP CLI ${PHP_BIN} lebih lama dari 8.4.1 — platform check Laravel 13 bisa gagal."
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
            log_error "Composer tidak ditemukan. Install dari https://getcomposer.org/download/."
        fi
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

#-------------------------------------------------------------------------------
# Deteksi vhost Nginx nyata
#-------------------------------------------------------------------------------
# Path default (dipakai Step 10) adalah /www/server/panel/vhost/nginx/${DOMAIN}.conf.
# Bila file itu tidak ada (mis. nama file beda), cari conf yang memuat
# server_name domain tersebut agar analisis & backup tidak salah path.
detect_vhost_file() {
    local default_conf="/www/server/panel/vhost/nginx/${DOMAIN}.conf"
    local vhost_dir="/www/server/panel/vhost/nginx"
    local found=""

    if [[ -f "${default_conf}" ]]; then
        printf '%s\n' "${default_conf}"
        return 0
    fi

    if [[ -d "${vhost_dir}" ]]; then
        # grep -rl bisa keluar non-zero bila tidak ada match; jangan sampai
        # memicu `set -e`/pipefail.
        found="$(grep -rl "server_name .*${DOMAIN}" "${vhost_dir}"/*.conf 2>/dev/null | head -n 1 || true)"
        if [[ -n "${found}" && -f "${found}" ]]; then
            printf '%s\n' "${found}"
            return 0
        fi
    fi

    # Tidak ditemukan vhost yang cocok — kembalikan path default untuk keperluan
    # pesan/log (file belum tentu ada).
    printf '%s\n' "${default_conf}"
    return 0
}

# Vhost dikelola aaPanel bila memakai include PHP/rewrite aaPanel atau path SSL
# aaPanel. Menulis ulang file semacam ini berisiko memutus situs/SSL.
vhost_is_managed() {
    local file="$1"
    [[ -f "${file}" ]] || return 1
    if grep -Eq 'include +[^;]*enable-php-' "${file}" 2>/dev/null \
        || grep -Eq 'include +[^;]*rewrite/' "${file}" 2>/dev/null \
        || grep -Eq 'ssl_certificate +/www/server/panel/vhost/cert/' "${file}" 2>/dev/null; then
        return 0
    fi
    return 1
}

# Cetak snippet patch manual untuk vhost yang dikelola aaPanel.
# Hanya berisi penambahan minimal (error_page + tuning fastcgi), bukan vhost penuh.
print_nginx_patch_snippet() {
    log_info "Snippet patch manual yang perlu ditambahkan:"
    cat <<'EOF'

# Tambahkan di dalam server { } vhost aaPanel:
error_page 502 503 504 /maintenance.html;
fastcgi_read_timeout 120s;
fastcgi_buffers 16 16k;
fastcgi_buffer_size 32k;

# Catatan aaPanel:
#   - Untuk aaPanel, fastcgi_read_timeout / fastcgi_buffers paling aman ditaruh
#     di lokasi `location ~ [^/]\.php(/|$)` atau di file `enable-php-84.conf`.
#   - Cara sisip: aaPanel -> Website -> formysha.my.id -> Config ->
#     sisipkan di blok PHP -> Save.
#   - Setelah menyimpan, jalankan: nginx -t && nginx -s reload

EOF
}

# aaPanel memakai init.d (/etc/init.d/php-fpm-XX), BUKAN systemd.
# Kegagalan reload TIDAK menghentikan deploy (cukup warning).
reload_php_fpm() {
    local sock ver ver_nodot initd
    sock="$(detect_php_sock)"
    ver="$(socket_to_version "${sock}")"
    [[ -n "${ver}" ]] || ver="${PHP_VERSION}"
    ver_nodot="$(printf '%s' "${ver}" | tr -d '.')"

    # Non-root tidak boleh menggagalkan deploy: reload hanya optimalisasi OPcache.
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
# Preflight ekstensi PHP
#-------------------------------------------------------------------------------
REQUIRED_EXTS=("fileinfo" "mbstring" "pdo" "pdo_mysql" "openssl" "tokenizer" "xml" "ctype" "json")
FALLBACK_DRIVERS=false
FIX_ENV=false
UPDATE_NGINX=false
# Paksa tulis penuh vhost walaupun terdeteksi dikelola aaPanel (berisiko).
FORCE_NGINX_CONFIG=false
# Status hasil Step 10 (dipakai di ringkasan akhir).
NGINX_STEP_STATUS="${NGINX_STEP_STATUS:-belum dijalankan}"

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
        log_error "Ekstensi wajib hilang: ${other_missing[*]}. Pasang dulu (lihat panduan di atas), lalu jalankan ulang ${SCRIPT_NAME}."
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
    log_info "Nginx vhost   : ${NGINX_STEP_STATUS:-belum dijalankan}"
    log_info "────────────────────────────────"
    echo ""
}

#-------------------------------------------------------------------------------
# Parse Arguments
#-------------------------------------------------------------------------------
while [[ $# -gt 0 ]]; do
    case $1 in
        --update-nginx)
            UPDATE_NGINX=true
            shift
            ;;
        --force-nginx-config)
            FORCE_NGINX_CONFIG=true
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
        --force)
            FORCE=true
            shift
            ;;
        --help|-h)
            echo "ForMysha Deployment Script"
            echo ""
            echo "Usage: bash ${SCRIPT_NAME} [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --update-nginx        Tulis/timpa vhost Nginx (default: jangan timpa vhost yang ada)"
            echo "  --force-nginx-config  Timpa vhost meski dikelola aaPanel (backup otomatis dibuat)"
            echo "  --fallback-drivers    Jika ekstensi redis tidak ada, ubah driver .env ke database"
            echo "  --fix-env             Terapkan perbaikan .env production (APP_DEBUG=false)"
            echo "  --force               Skip konfirmasi"
            echo "  --help                Tampilkan bantuan"
            echo ""
            echo "Environment:"
            echo "  APP_OWNER=user        User pemilik file aplikasi (default: auto-detect dari artisan, fallback www)"
            echo "  APP_GROUP=group       Grup pemilik file aplikasi (default: auto-detect, fallback www)"
            exit 0
            ;;
        *)
            log_error "Unknown option: $1. Gunakan --help untuk bantuan."
            ;;
    esac
done
FORCE="${FORCE:-false}"

#-------------------------------------------------------------------------------
# Header
#-------------------------------------------------------------------------------
echo ""
echo -e "${BLUE}╔══════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║     ForMysha First-Time Deployment               ║${NC}"
echo -e "${BLUE}╚══════════════════════════════════════════════════╝${NC}"
echo ""

# Resume check
if [[ -f "${STEP_FILE}" ]]; then
    # Catatan: `local` tidak valid di luar fungsi (dengan set -e akan abort),
    # jadi gunakan variabel biasa di sini.
    last_step_done="$(cat "${STEP_FILE}")"
    log_info "Resume terdeteksi! Step terakhir yang selesai: ${last_step_done}"
    log_info "Script akan melanjutkan dari step berikutnya."
    echo ""
else
    log_info "Fresh deployment dimulai."
fi

log_info "Domain: ${DOMAIN}"
log_info "App Directory: ${APP_DIR}"
echo ""

check_root
check_ubuntu

#-------------------------------------------------------------------------------
# Step 0: Validasi Prerequisites
#-------------------------------------------------------------------------------
if ! is_step_done 0; then
    log_info "Step 0: Validasi prerequisites..."

    # Cek aaPanel
    if ! command -v bt &>/dev/null && [[ ! -d "/www/server/panel" ]]; then
        log_warn "aaPanel tidak terdeteksi di VPS ini."
    fi

    # Resolver PHP_BIN di atas sudah menjadi sumber kebenaran (wajib >= 8.4).
    log_info "PHP CLI dipakai: $("${PHP_BIN}" --version | head -n1) (${PHP_BIN})"

    # Cek Composer
    if ! command -v composer &>/dev/null; then
        log_info "Composer tidak ditemukan. Menginstall..."
        cd /tmp
        curl -sS https://getcomposer.org/installer -o composer-setup.php
        "${PHP_BIN}" composer-setup.php --install-dir=/usr/local/bin --filename=composer
        rm -f composer-setup.php
        chmod +x /usr/local/bin/composer
        log_success "Composer terinstall."
        COMPOSER_RUNNER=()
    fi

    # Cek Node.js
    if ! command -v node &>/dev/null; then
        log_error "Node.js tidak ditemukan. Install via aaPanel > App Store > Node.js"
    fi

    # Cek Git
    if ! command -v git &>/dev/null; then
        log_info "Git tidak ditemukan. Menginstall..."
        apt-get update -qq && apt-get install -y -qq git
    fi

    mark_step 0
fi

#-------------------------------------------------------------------------------
# Step 1: Setup Directory & Clone Repository
#-------------------------------------------------------------------------------
if ! is_step_done 1; then
    log_info "Step 1: Setup directory dan clone repository..."

    if [[ -d "${APP_DIR}/.git" ]]; then
        log_info "Repository sudah ada. Melakukan git pull..."
        cd "${APP_DIR}"
        git pull origin "${BRANCH}" || log_warn "Git pull gagal. Mencoba fetch + reset..."
        git fetch origin "${BRANCH}" 2>/dev/null || true
    else
        mkdir -p "$(dirname "${APP_DIR}")"
        git clone -b "${BRANCH}" "${REPO_URL}" "${APP_DIR}"
        cd "${APP_DIR}"
    fi

    mark_step 1
fi

#-------------------------------------------------------------------------------
# Step 2: Setup Environment File
#-------------------------------------------------------------------------------
if ! is_step_done 2; then
    log_info "Step 2: Setup .env file..."

    cd "${APP_DIR}"

    if [[ ! -f "${APP_DIR}/.env" ]]; then
        if [[ -f "${APP_DIR}/.env.production" ]]; then
            cp "${APP_DIR}/.env.production" "${APP_DIR}/.env"
            log_success ".env production template disalin."
        else
            cp "${APP_DIR}/.env.example" "${APP_DIR}/.env"
            log_warn ".env.example disalin. Harap edit manual!"
        fi

        # key:generate butuh ekstensi openssl — bila gagal, tampilkan panduan
        # perbaikan alih-alih abort senyap karena `set -e`.
        if ! "${PHP_BIN}" artisan key:generate --force; then
            preflight_extension_help
            log_error "key:generate gagal. Kemungkinan ekstensi PHP (openssl/fileinfo) tidak terpasang di ${PHP_BIN}."
        fi
        log_success "APP_KEY di-generate."
    else
        log_info ".env sudah ada. Melewati."
    fi

    # Normalisasi ownership/mode .env.
    #
    # `.env` dibuat via `cp` saat skrip berjalan sebagai ROOT. Bila umask root
    # ketat (077), file menjadi root:root 600 dan proses `www` TIDAK bisa
    # membacanya. Yang membuat ini berbahaya: Laravel memakai `safeLoad()`
    # sehingga .env yang tidak terbaca TIDAK memunculkan error — aplikasi diam
    # diam jatuh ke default `config/database.php` = sqlite yang tidak ada, plus
    # APP_KEY kosong. Itulah sumber ribuan error berulang di production.
    if [[ -f "${ENV_FILE}" ]]; then
        # Owner .env harus SAMA dengan owner file aplikasi (APP_OWNER/APP_GROUP),
        # bukan selalu `www`. Pada aaPanel, owner aplikasi sering berupa nama
        # domain (misalnya `www` vs user lain), dan memaksa `www:www` justru
        # membuat proses PHP-FPM pemilik asli kehilangan akses baca.
        resolve_app_owner

        chown "${APP_OWNER}:${APP_GROUP}" "${ENV_FILE}" 2>/dev/null \
            || log_warn "chown .env gagal — periksa manual: ${ENV_FILE}"
        chmod 640 "${ENV_FILE}" 2>/dev/null \
            || log_warn "chmod .env gagal — periksa manual: ${ENV_FILE}"

        if runuser -u "${APP_USER}" -- test -r "${ENV_FILE}" 2>/dev/null; then
            log_info ".env terbaca oleh ${APP_USER} (mode 640)."
        else
            log_warn ".env TIDAK terbaca oleh ${APP_USER} — cek ownership/mode: ${ENV_FILE}"
        fi
    fi

    # Hapus config cache agar tidak ada proses (cron/worker) yang sempat membaca
    # cache hasil .env lama. Cache dibangun ulang di Step 7.
    rm -f "${APP_DIR}/bootstrap/cache/config.php" 2>/dev/null || true

    mark_step 2
fi

#-------------------------------------------------------------------------------
# Preflight — ekstensi PHP wajib (fail fast sebelum composer/artisan dimulai)
#-------------------------------------------------------------------------------
if [[ -f "${ENV_FILE}" ]]; then
    check_php_extensions
    audit_production_env
else
    log_warn "File .env belum ada di ${ENV_FILE}. Preflight driver redis ditunda."
    check_php_extensions
fi

#-------------------------------------------------------------------------------
# Step 3: Install PHP Dependencies
#-------------------------------------------------------------------------------
if ! is_step_done 3; then
    log_info "Step 3: Install PHP dependencies (Composer)..."

    cd "${APP_DIR}"

    export COMPOSER_ALLOW_SUPERUSER=1
    run_composer install \
        --no-dev \
        --optimize-autoloader \
        --no-interaction

    mark_step 3
fi

#-------------------------------------------------------------------------------
# Step 4: Install Node Dependencies & Build Frontend
#-------------------------------------------------------------------------------
if ! is_step_done 4; then
    log_info "Step 4: Install Node.js dependencies dan build frontend..."

    cd "${APP_DIR}"
    npm ci --ignore-scripts
    npm run build

    mark_step 4
fi

#-------------------------------------------------------------------------------
# Step 5: Setup Database
#-------------------------------------------------------------------------------
if ! is_step_done 5; then
    log_info "Step 5: Setup database..."

    cd "${APP_DIR}"

    # Jalankan migrations
    log_info "Menjalankan migrations..."
    "${PHP_BIN}" artisan migrate --force
    log_success "Migrations berhasil."

    # Seed (opsional)
    echo -en "${YELLOW}Jalankan seeder? (super admin, plans, dll) [y/N]: ${NC}"
    read -r seed_reply
    if [[ "$seed_reply" =~ ^[Yy]$ ]]; then
        "${PHP_BIN}" artisan db:seed --force
        log_success "Seeder berhasil."
    fi

    mark_step 5
fi

#-------------------------------------------------------------------------------
# Step 6: Setup Permissions & Storage Link
#-------------------------------------------------------------------------------
if ! is_step_done 6; then
    log_info "Step 6: Setup file permissions..."

    cd "${APP_DIR}"

    # Set ownership (safe_chown skip file .user.ini yang dikunci aaPanel)
    safe_chown "${APP_DIR}"

    # Ownership + permission storage/bootstrap-cache (775 dir / 664 file).
    # Root => chown+chmod; non-root => verifikasi writability (abort bila gagal).
    fix_permissions || exit 1

    # Set direktori permissions
    chmod -R 755 "${APP_DIR}/public" 2>/dev/null || true

    # Storage link
    "${PHP_BIN}" artisan storage:link --force 2>/dev/null || log_warn "Storage link mungkin sudah ada."
    safe_chown "${APP_DIR}/public/storage"

    mark_step 6
fi

#-------------------------------------------------------------------------------
# Step 7: Optimize Laravel
#-------------------------------------------------------------------------------
if ! is_step_done 7; then
    log_info "Step 7: Optimize Laravel..."

    cd "${APP_DIR}"

    # Pastikan permission cache benar sebelum menulis cache (abort bila non-root
    # tanpa izin tulis — jangan sampai cache ditulis gagal setengah jalan).
    fix_permissions || exit 1

    if [[ ! -w "${APP_DIR}/bootstrap/cache" ]]; then
        log_warn "bootstrap/cache tidak writable oleh $(id -un); langkah cache akan gagal. Konfigurasi ulang permission dulu."
    fi

    # Jangan pernah abort deploy hanya karena cache gagal — route dinamis tetap
    # berfungsi tanpa route/config cache. `route:cache` gagal bila masih ada
    # Closure route (regresi) sehingga cukup ditandai warning.
    "${PHP_BIN}" artisan config:cache || log_warn "config:cache dilewati."
    "${PHP_BIN}" artisan route:cache  || log_warn "route:cache dilewati (closure route?)."
    "${PHP_BIN}" artisan view:cache   || log_warn "view:cache dilewati."
    "${PHP_BIN}" artisan event:cache  || log_warn "event:cache dilewati."

    # File cache yang baru dibuat bisa ber-owner root (bila via sudo); kembalikan
    # ownership ke APP_OWNER agar deploy berikutnya oleh user lain tidak gagal.
    fix_permissions --cache-only

    # Reload PHP-FPM (aaPanel: init.d, bukan systemd) — gagal tidak menghentikan deploy.
    reload_php_fpm || true

    mark_step 7
fi

#-------------------------------------------------------------------------------
# Step 8: Setup Queue Worker (Supervisor)
#-------------------------------------------------------------------------------
if ! is_step_done 8; then
    log_info "Step 8: Setup Queue Worker dengan Supervisor..."

    SUPERVISOR_CONF="/etc/supervisor/conf.d/formysha.conf"
    QUEUE_CONN="$(env_value QUEUE_CONNECTION)"
    QUEUE_CONN="${QUEUE_CONN:-redis}"

    # Catatan: gunakan path PHP absolut hasil resolver (bukan `php` polos) karena
    # supervisor tidak mewarisi PATH yang kita export — mencegah queue worker
    # crash kena platform check PHP 8.3 / ekstensi hilang.
    cat > "${SUPERVISOR_CONF}" << EOF
[program:formysha]
process_name=%(program_name)s_%(process_num)02d
command=${PHP_BIN} ${APP_DIR}/artisan queue:work ${QUEUE_CONN} --sleep=3 --tries=3 --max-time=3600
autostart=true
autorestart=true
stopasgroup=true
killasgroup=true
user=${APP_USER}
numprocs=2
redirect_stderr=true
stdout_logfile=${APP_DIR}/storage/logs/worker.log
stopwaitsecs=3600
EOF

    supervisorctl reread 2>/dev/null || true
    supervisorctl update 2>/dev/null || true
    supervisorctl start "formysha:*" 2>/dev/null || true

    mark_step 8
fi

#-------------------------------------------------------------------------------
# Step 9: Setup Cron Job
#-------------------------------------------------------------------------------
if ! is_step_done 9; then
    log_info "Step 9: Setup Cron Job..."

    SCHEDULER_LOG="${APP_DIR}/storage/logs/scheduler.log"

    # PHP absolut: cron tidak mewarisi PATH script — hindari PHP 8.3 / ekstensi hilang.
    #
    # Output TIDAK dibuang ke /dev/null. Kegagalan scheduler yang tidak terlihat
    # adalah penyebab insiden "laravel.log 1.3 GB" butuh berbulan-bulan terdeteksi.
    CRON_LINE="* * * * * cd ${APP_DIR} && ${PHP_BIN} artisan schedule:run >> ${SCHEDULER_LOG} 2>&1"

    # PENTING — jangan cocokkan string "formysha".
    #
    # `grep -qF "formysha"` (implementasi lama) juga cocok dengan path legacy
    # /www/wwwroot/formysha (lihat deteksi APP_DIR), sehingga bila crontab sudah
    # berisi baris lama yang menunjuk salinan aplikasi lain, skrip MELAPORKAN
    # "Cron job sudah ada" dan TIDAK PERNAH memasang baris yang benar. Gejalanya:
    # cron terus menjalankan salinan tanpa .env -> Laravel jatuh ke default
    # sqlite -> ribuan error "database.sqlite does not exist" tiap menit.
    #
    # Solusi: cocokkan baris LENGKAP, dan bila tidak sama persis, buang SEMUA
    # baris `artisan schedule:run` (legacy/duplikat/format lama) lalu tulis ulang
    # satu baris yang benar. Baris cron non-scheduler tidak disentuh.
    EXISTING_CRON="$(crontab -u "${APP_USER}" -l 2>/dev/null || true)"

    if [[ -n "${EXISTING_CRON}" ]] && printf '%s\n' "${EXISTING_CRON}" | grep -qxF -- "${CRON_LINE}"; then
        log_info "Cron job sudah benar (path ${APP_DIR}). Melewati."
    else
        NEW_CRON_FILE="$(mktemp)"

        if [[ -n "${EXISTING_CRON}" ]]; then
            # Pertahankan baris lain; buang hanya scheduler lama agar tidak duplikat.
            printf '%s\n' "${EXISTING_CRON}" \
                | grep -vF -- 'artisan schedule:run' \
                | grep -vE '^[[:space:]]*$' > "${NEW_CRON_FILE}" || true

            if printf '%s\n' "${EXISTING_CRON}" | grep -qF -- 'artisan schedule:run'; then
                log_warn "Baris schedule:run lama ditemukan dan diganti (kemungkinan menunjuk path aplikasi yang salah)."
            fi
        fi

        printf '%s\n' "${CRON_LINE}" >> "${NEW_CRON_FILE}"
        crontab -u "${APP_USER}" "${NEW_CRON_FILE}"
        rm -f "${NEW_CRON_FILE}"

        log_success "Cron job dipasang: ${APP_DIR}"
        log_info "Output scheduler -> ${SCHEDULER_LOG}"
    fi

    mark_step 9
fi

#-------------------------------------------------------------------------------
# Step 10: Setup Nginx Configuration (idempoten)
#-------------------------------------------------------------------------------
# Step 10 juga dijalankan ulang bila --update-nginx atau --force-nginx-config
# diberikan, meskipun resume file menandai step 10 sudah selesai — supaya
# perbaikan vhost bisa diterapkan.
if ! is_step_done 10 || [[ "${UPDATE_NGINX}" == "true" ]] || [[ "${FORCE_NGINX_CONFIG}" == "true" ]]; then
    log_info "Step 10: Setup Nginx configuration..."

    # Cari vhost nyata (bisa beda nama file dari ${DOMAIN}.conf).
    NGINX_CONF="$(detect_vhost_file)"
    NGINX_CHANGED=false

    # Deteksi socket PHP-FPM yang benar-benar ada. aaPanel versi lama memakai
    # /tmp/php-cgi-8.4.sock, sedangkan aaPanel Ubuntu umum memakai
    # /tmp/php-cgi-84.sock (tanpa titik) -> hardcode lama menyebabkan 502.
    PHP_SOCK="$(detect_php_sock)"
    if [[ -S "${PHP_SOCK}" ]]; then
        log_info "Socket PHP-FPM terdeteksi: ${PHP_SOCK}"
        SOCK_VER="$(socket_to_version "${PHP_SOCK}")"
        if [[ -n "${SOCK_VER}" && "${SOCK_VER}" != "${PHP_VERSION}" ]]; then
            log_warn "Socket memakai PHP ${SOCK_VER}, bukan ${PHP_VERSION}. Pastikan ekstensi redis/fileinfo terpasang di PHP ${SOCK_VER}."
        fi
    else
        log_warn "Socket PHP-FPM tidak ditemukan, memakai asumsi: ${PHP_SOCK}"
    fi

    # Deteksi format vhost SEBELUM menulis: vhost aaPanel memakai include
    # enable-php-*/rewrite atau cert aaPanel — menimpanya bisa mematikan situs.
    VHOST_EXISTS=0
    VHOST_MANAGED=0
    if [[ -f "${NGINX_CONF}" ]]; then
        VHOST_EXISTS=1
    fi
    if [[ "${VHOST_EXISTS}" -eq 1 ]] && vhost_is_managed "${NGINX_CONF}"; then
        VHOST_MANAGED=1
    fi
    if [[ "${VHOST_MANAGED}" -eq 1 ]]; then
        log_info "Vhost: ${NGINX_CONF} (managed=yes)"
    else
        log_info "Vhost: ${NGINX_CONF} (managed=no)"
    fi

    if [[ "${VHOST_MANAGED}" -eq 1 && "${FORCE_NGINX_CONFIG}" != "true" ]]; then
        # Vhost aaPanel TIDAK ditimpa. Cukup tampilkan patch manual.
        NGINX_STEP_STATUS="SKIPPED (vhost managed)"
        log_warn "Vhost dikelola aaPanel (include enable-php-*). Tidak ditimpa."
        print_nginx_patch_snippet
    elif [[ "${VHOST_EXISTS}" -eq 1 && "${UPDATE_NGINX}" != "true" && "${FORCE_NGINX_CONFIG}" != "true" ]]; then
        NGINX_STEP_STATUS="tidak ditimpa (default)"
        log_warn "Vhost Nginx sudah ada: ${NGINX_CONF} — TIDAK ditimpa (default aman)."
        log_warn "Konfigurasi dari skrip ini (socket dinamis, error_page, fastcgi_read_timeout) BELUM tentu terpasang."
        log_warn "Terapkan manual: bash ${SCRIPT_NAME} --update-nginx"
        log_warn "Atau edit manual: ${NGINX_CONF} -> fastcgi_pass unix:${PHP_SOCK};"
    else
        NGINX_STEP_STATUS="ditulis ulang"
        # Backup dulu bila akan menimpa vhost yang sudah ada.
        if [[ "${VHOST_EXISTS}" -eq 1 ]]; then
            NGINX_BACKUP="${NGINX_CONF}.bak.$(date +%Y%m%d%H%M%S)"
            if cp "${NGINX_CONF}" "${NGINX_BACKUP}" 2>/dev/null; then
                log_info "Backup vhost lama: ${NGINX_BACKUP}"
            else
                log_warn "Gagal membuat backup vhost: ${NGINX_BACKUP}"
            fi
            if [[ "${VHOST_MANAGED}" -eq 1 ]]; then
                log_warn "Vhost sebelumnya dikelola aaPanel — penulisan penuh dapat menghapus setting SSL (Cloudflare manual/aaPanel) dan rewrite aaPanel."
            fi
        fi
        mkdir -p "$(dirname "${NGINX_CONF}")"

        cat > "${NGINX_CONF}" << NGINXEOF
server {
    listen 80;
    server_name ${DOMAIN};

    root ${APP_DIR}/public;
    index index.php index.html;

    # Security Headers
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    # Max Upload Size
    client_max_body_size 100M;

    # Gzip Compression
    gzip on;
    gzip_vary on;
    gzip_min_length 1024;
    gzip_types
        text/plain
        text/css
        text/javascript
        application/json
        application/javascript
        application/xml
        application/xml+rss
        image/svg+xml;

    # Static Assets Cache
    location ~* \.(jpg|jpeg|png|gif|ico|css|js|svg|woff|woff2|ttf|eot)$ {
        expires 30d;
        add_header Cache-Control "public, immutable";
        access_log off;
    }

    # Laravel Routes
    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    # Fallback statis bila PHP-FPM/upstream gagal (502/503/504) — tidak bergantung
    # pada Laravel/Blade sehingga tetap tampil walau app error total.
    error_page 502 503 504 /maintenance.html;

    # PHP-FPM
    location ~ \.php\$ {
        fastcgi_split_path_info ^(.+\.php)(/.+)$;
        # Socket dideteksi dinamis (PHP_SOCK) — lihat Step 10 di atas.
        fastcgi_pass unix:${PHP_SOCK};
        fastcgi_index index.php;
        include fastcgi.conf;
        fastcgi_param PATH_INFO \$fastcgi_path_info;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        # Beri waktu cukup untuk export/backup besar (hindari 504 prematur).
        fastcgi_read_timeout 120s;
        fastcgi_buffers 16 16k;
        fastcgi_buffer_size 32k;
    }

    # Deny .htaccess
    location ~ /\.ht {
        deny all;
    }

    # Deny sensitive files
    location ~ /\.(env|git) {
        deny all;
    }

    access_log /www/wwwlogs/${DOMAIN}-access.log;
    error_log /www/wwwlogs/${DOMAIN}-error.log;
}
NGINXEOF

        log_success "Vhost Nginx ditulis: ${NGINX_CONF}"
        NGINX_CHANGED=true
    fi

    # Halaman maintenance statis dipakai oleh error_page 502/503/504.
    if [[ ! -f "${APP_DIR}/public/maintenance.html" ]]; then
        log_warn "public/maintenance.html TIDAK ADA — error_page 502/503/504 akan gagal tampil."
        log_warn "Pastikan file tersebut ada di repo (public/maintenance.html) sebelum reload Nginx."
    fi

    # Validasi konfigurasi; reload hanya bila vhost benar-benar berubah.
    if command -v nginx >/dev/null 2>&1 && ! nginx -t >/dev/null 2>&1; then
        log_warn "nginx -t GAGAL. Reload dibatalkan. Periksa: nginx -t"
    elif [[ "${NGINX_CHANGED}" != "true" ]]; then
        log_info "Tidak ada perubahan vhost — reload Nginx dilewati."
    elif command -v bt &>/dev/null; then
        bt restart nginx 2>/dev/null || nginx -s reload 2>/dev/null || true
        log_success "Nginx direstart/direload."
    else
        nginx -s reload 2>/dev/null || systemctl reload nginx 2>/dev/null || true
        log_success "Nginx direload."
    fi

    mark_step 10
fi

#-------------------------------------------------------------------------------
# Step 11: Setup SSL (Let's Encrypt)
#-------------------------------------------------------------------------------
if ! is_step_done 11; then
    log_info "Step 11: Setup SSL Certificate..."

    echo -en "${YELLOW}Install SSL Certificate (Let's Encrypt)? [y/N]: ${NC}"
    read -r ssl_reply
    if [[ "$ssl_reply" =~ ^[Yy]$ ]]; then
        if command -v bt &>/dev/null; then
            log_info "Menggunakan aaPanel SSL Manager..."
            log_info "Buka: aaPanel > Website > ${DOMAIN} > SSL > Let's Encrypt"
        else
            if command -v certbot &>/dev/null; then
                certbot --nginx -d "${DOMAIN}" -d "www.${DOMAIN}" \
                    --non-interactive --agree-tos --email "admin@${DOMAIN}" || true
            else
                log_warn "certbot tidak ditemukan. Install manual atau gunakan aaPanel."
            fi
        fi
    else
        log_info "SSL di-skip."
    fi

    mark_step 11
fi

#-------------------------------------------------------------------------------
# Step 12: Setup Backup Cron
#-------------------------------------------------------------------------------
if ! is_step_done 12; then
    log_info "Step 12: Setup backup harian..."

    BACKUP_DIR="/www/backup/formysha"
    mkdir -p "${BACKUP_DIR}"

    BACKUP_SCRIPT="${BACKUP_DIR}/backup.sh"
    cat > "${BACKUP_SCRIPT}" << BACKUPEOF
#!/bin/bash
# ForMysha Daily Backup Script
set -euo pipefail

APP_DIR="${APP_DIR}"
BACKUP_DIR="${BACKUP_DIR}"
DATE=\$(date +%Y%m%d_%H%M%S)
DB_NAME="${DB_NAME}"
DB_USER="${DB_USER}"
DB_PASS="${DB_PASS}"

# Backup Database
mysqldump -u"\${DB_USER}" -p"\${DB_PASS}" "\${DB_NAME}" \
    | gzip > "\${BACKUP_DIR}/db_\${DATE}.sql.gz"

# Backup Storage
tar -czf "\${BACKUP_DIR}/storage_\${DATE}.tar.gz" \
    -C "\${APP_DIR}" storage/app

# Backup .env
cp "\${APP_DIR}/.env" "\${BACKUP_DIR}/env_\${DATE}.bak"

# Cleanup backup lebih dari 30 hari
find "\${BACKUP_DIR}" -name "*.sql.gz" -mtime +30 -delete
find "\${BACKUP_DIR}" -name "*.tar.gz" -mtime +30 -delete
find "\${BACKUP_DIR}" -name "*.bak" -mtime +30 -delete

echo "[\$(date)] Backup selesai: \${DATE}" >> "\${BACKUP_DIR}/backup.log"
BACKUPEOF

    chmod +x "${BACKUP_SCRIPT}"
    safe_chown "${BACKUP_DIR}"

    # Tambahkan backup cron (jam 3 pagi)
    BACKUP_CRON="0 3 * * * ${BACKUP_SCRIPT} >> ${BACKUP_DIR}/backup.log 2>&1"
    if ! crontab -u "${APP_USER}" -l 2>/dev/null | grep -qF "backup.sh"; then
        (crontab -u "${APP_USER}" -l 2>/dev/null; echo "${BACKUP_CRON}") | crontab -u "${APP_USER}" -
    fi

    mark_step 12
fi

#-------------------------------------------------------------------------------
# Step 13: Verify Deployment
#-------------------------------------------------------------------------------
if ! is_step_done 13; then
    log_info "Step 13: Verifikasi deployment..."

    cd "${APP_DIR}"

    # Log versi PHP CLI yang dipakai (hasil resolver) — memudahkan debugging
    log_info "PHP CLI: $("${PHP_BIN}" --version | head -n1) (${PHP_BIN})"

    if "${PHP_BIN}" artisan --version &>/dev/null; then
        log_success "Laravel $("${PHP_BIN}" artisan --version) OK"
    else
        log_warn "Artisan tidak berjalan. Cek PHP-FPM / ekstensi."
    fi

    # Reload PHP-FPM sekali lagi agar OPcache memuat config/route cache baru.
    reload_php_fpm || true

    if supervisorctl status formysha:* 2>/dev/null | grep -q "RUNNING"; then
        log_success "Queue worker OK"
    else
        log_warn "Queue worker belum running. Cek: supervisorctl status"
    fi

    if [[ -L "${APP_DIR}/public/storage" ]]; then
        log_success "Storage link OK"
    fi

    mark_step 13
fi

#-------------------------------------------------------------------------------
# Cleanup & Summary
#-------------------------------------------------------------------------------
# Hapus step file setelah berhasil
rm -f "${STEP_FILE}"

summary

echo ""
log_success "============================================"
log_success "  DEPLOYMENT FORMYSHA SELESAI!"
log_success "============================================"
log_success ""
log_success "  URL:      https://${DOMAIN}"
log_success "  App Dir:  ${APP_DIR}"
log_success "  Backup:   /www/backup/formysha"
log_success ""
log_success "  Selanjutnya:"
log_success "  1. Akses website untuk memastikan berjalan"
log_success "  2. Setup SSL melalui aaPanel jika belum"
log_success "  3. Test login dengan akun super admin"
log_success ""
log_success "  Useful Commands:"
log_success "  - Logs:      tail -f ${APP_DIR}/storage/logs/laravel.log"
log_success "  - Queue:     supervisorctl status"
log_success "  - Restart:   supervisorctl restart formysha:*"
log_success "  - Cache:     cd ${APP_DIR} && ${PHP_BIN} artisan cache:clear"
log_success ""
