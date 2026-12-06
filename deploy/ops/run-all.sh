#!/bin/bash
#===============================================================================
# ForMysha — One-Shot Production Log Hygiene
#
# Menggabungkan seluruh perbaikan dalam satu perintah:
#   1. Diagnosa + truncate `laravel.log` yang membengkak (default 1.3 GB)
#   2. Bersihkan log harian lama
#   3. Pastikan `.env` memakai LOG_STACK=daily (bukan single) + LOG_DAILY_DAYS
#   4. Bangun ulang cache config/route/view
#   5. Pasang logrotate untuk storage/logs
#   6. Laporkan warning extension PHP duplikat (tanpa mengubah php.ini)
#
# Pemakaian di server:
#   cd /www/wwwroot/formysha.my.id
#   sudo bash deploy/ops/run-all.sh
#
#   sudo bash deploy/ops/run-all.sh --dry-run     # lihat rencana, tidak mengubah
#   sudo bash deploy/ops/run-all.sh --skip-logrotate
#   sudo bash deploy/ops/run-all.sh --keep-days 3
#
# Script ini IDEMPOTEN — aman dijalankan berulang.
#===============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }
log_step()    { echo; echo -e "${BLUE}===== $1 =====${NC}"; }

DRY_RUN=false
SKIP_LOGROTATE=false
KEEP_DAYS=7

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)         DRY_RUN=true; shift ;;
        --skip-logrotate)  SKIP_LOGROTATE=true; shift ;;
        --keep-days)       KEEP_DAYS="${2:-7}"; shift 2 ;;
        -h|--help)
            grep -E '^#( |$)' "$0" | sed -e 's/^# \?//'
            exit 0
            ;;
        *) log_error "Opsi tidak dikenal: $1 (gunakan --help)" ;;
    esac
done

APP_USER="${APP_USER:-www}"
APP_GROUP="${APP_GROUP:-www}"
DOMAIN="${DOMAIN:-formysha.my.id}"

#-------------------------------------------------------------------------------
# Deteksi APP_DIR
#-------------------------------------------------------------------------------
if [[ -z "${APP_DIR:-}" ]]; then
    if [[ -f "/www/wwwroot/${DOMAIN}/artisan" ]]; then
        APP_DIR="/www/wwwroot/${DOMAIN}"
    elif [[ -f "${SCRIPT_DIR}/../../artisan" ]]; then
        APP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
    else
        log_error "APP_DIR tidak terdeteksi. Set lewat env: APP_DIR=/path/ke/app"
    fi
fi
APP_DIR="${APP_DIR%/}"

[[ -f "${APP_DIR}/artisan" ]] || log_error "Bukan direktori Laravel: ${APP_DIR} (artisan tidak ada)"

PHP_BIN="${PHP_BIN:-/www/server/php/84/bin/php}"
[[ -x "$PHP_BIN" ]] || PHP_BIN="$(command -v php || true)"
[[ -n "$PHP_BIN" ]] || log_error "Binary PHP tidak ditemukan. Set lewat env: PHP_BIN=/path/ke/php"

log_info "APP_DIR : $APP_DIR"
log_info "PHP     : $PHP_BIN ($("$PHP_BIN" -r 'echo PHP_VERSION;' 2>/dev/null))"
log_info "Owner   : ${APP_USER}:${APP_GROUP}"
$DRY_RUN && log_warn "MODE DRY-RUN — tidak ada perubahan permanen"

#-------------------------------------------------------------------------------
# STEP 1 — Diagnosa & bersihkan log
#-------------------------------------------------------------------------------
log_step "STEP 1/5 — Diagnosa & cleanup storage/logs"

cleanup_args=("--keep-days" "$KEEP_DAYS")
$DRY_RUN && cleanup_args+=("--dry-run")

APP_DIR="$APP_DIR" APP_USER="$APP_USER" APP_GROUP="$APP_GROUP" \
    bash "${SCRIPT_DIR}/cleanup-logs.sh" "${cleanup_args[@]}"

#-------------------------------------------------------------------------------
# STEP 2 — Pastikan .env memakai channel `daily`
#
# `single` menulis SATU file laravel.log tanpa rotasi -> penyebab utama file
# 1.3 GB. Nilai dinormalkan hanya bila berbeda; backup .env dibuat sekali.
#-------------------------------------------------------------------------------
log_step "STEP 2/5 — Verifikasi LOG_* di .env"

ENV_FILE="${APP_DIR}/.env"
if [[ ! -f "$ENV_FILE" ]]; then
    log_warn ".env tidak ditemukan — lewati normalisasi LOG_*."
else
    current_stack="$(grep -E '^LOG_STACK=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)"
    current_channel="$(grep -E '^LOG_CHANNEL=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)"
    current_days="$(grep -E '^LOG_DAILY_DAYS=' "$ENV_FILE" | tail -n1 | cut -d= -f2- || true)"

    log_info "LOG_CHANNEL    = ${current_channel:-<tidak diset, default: stack>}"
    log_info "LOG_STACK      = ${current_stack:-<tidak diset, default: single>}"
    log_info "LOG_DAILY_DAYS = ${current_days:-<tidak diset, default: 14>}"

    needs_fix=false
    [[ "${current_stack:-single}" == "single" || "${current_stack:-}" == "" ]] && needs_fix=true
    [[ "${current_channel:-stack}" == "single" ]] && needs_fix=true
    [[ "${current_days:-}" == "" ]] && needs_fix=true

    if ! $needs_fix; then
        log_success "Konfigurasi LOG_* sudah benar (daily rotation aktif)."
    elif $DRY_RUN; then
        log_warn "[dry-run] akan menormalkan LOG_CHANNEL/LOG_STACK/LOG_DAILY_DAYS di ${ENV_FILE}"
    else
        backup="${ENV_FILE}.backup.$(date +%Y%m%d-%H%M%S)"
        cp -a "$ENV_FILE" "$backup"
        log_info "Backup .env -> ${backup}"

        if grep -qE '^LOG_CHANNEL=' "$ENV_FILE"; then
            sed -i -E 's/^LOG_CHANNEL=.*/LOG_CHANNEL=stack/' "$ENV_FILE"
        else
            echo 'LOG_CHANNEL=stack' >> "$ENV_FILE"
        fi

        if grep -qE '^LOG_STACK=' "$ENV_FILE"; then
            sed -i -E 's/^LOG_STACK=.*/LOG_STACK=daily/' "$ENV_FILE"
        else
            echo 'LOG_STACK=daily' >> "$ENV_FILE"
        fi

        if grep -qE '^LOG_DAILY_DAYS=' "$ENV_FILE"; then
            sed -i -E 's/^LOG_DAILY_DAYS=.*/LOG_DAILY_DAYS=14/' "$ENV_FILE"
        else
            echo 'LOG_DAILY_DAYS=14' >> "$ENV_FILE"
        fi

        log_success "LOG_* dinormalkan ke stack+daily, retensi 14 hari."
    fi
fi

#-------------------------------------------------------------------------------
# STEP 3 — Rebuild cache (wajib setelah .env / config/logging.php berubah)
#-------------------------------------------------------------------------------
log_step "STEP 3/5 — Rebuild config / route / view cache"

if $DRY_RUN; then
    log_warn "[dry-run] akan menjalankan optimize:clear + config:cache + route:cache + view:cache"
else
    cd "$APP_DIR"
    "$PHP_BIN" artisan optimize:clear   || log_warn "optimize:clear mengembalikan non-zero"
    "$PHP_BIN" artisan config:cache     || log_error "config:cache gagal — periksa .env"
    "$PHP_BIN" artisan route:cache      || log_error "route:cache gagal — ada route bentrok/closure"
    "$PHP_BIN" artisan view:cache       || log_warn "view:cache gagal (tidak fatal)"

    # Cache dibangun sebagai root -> www harus tetap bisa menulis log.
    chown -R "${APP_USER}:${APP_GROUP}" "${APP_DIR}/storage/logs" 2>/dev/null || true
    chmod -R ug+rwX "${APP_DIR}/storage/logs" 2>/dev/null || true

    log_success "Cache dibangun ulang."
fi

#-------------------------------------------------------------------------------
# STEP 4 — Pasang logrotate
#-------------------------------------------------------------------------------
log_step "STEP 4/5 — Logrotate /etc/logrotate.d/formysha"

if $SKIP_LOGROTATE; then
    log_warn "Dilewati (--skip-logrotate)."
elif ! command -v logrotate >/dev/null 2>&1; then
    log_warn "logrotate tidak terpasang. Install: apt-get install -y logrotate"
elif $DRY_RUN; then
    log_warn "[dry-run] akan memasang ${SCRIPT_DIR}/logrotate-laravel -> /etc/logrotate.d/formysha"
else
    src="${SCRIPT_DIR}/logrotate-laravel"
    dst="/etc/logrotate.d/formysha"

    [[ -f "$src" ]] || log_error "File sumber tidak ada: $src"

    # Path aplikasi bisa berbeda dari default template -> substitusi.
    tmp="$(mktemp)"
    sed -e "s#/www/wwwroot/formysha.my.id#${APP_DIR}#g" \
        -e "s/su www www/su ${APP_USER} ${APP_GROUP}/g" \
        -e "s/rotate 14/rotate 14/" \
        "$src" > "$tmp"

    install -m 0644 -o root -g root "$tmp" "$dst"
    rm -f "$tmp"

    # `logrotate -d` = debug/dry-run. Exit non-zero berarti ada error konfigurasi.
    if logrotate -d "$dst" >/dev/null 2>&1; then
        log_success "logrotate terpasang & valid: $dst"
    else
        log_warn "Konfigurasi logrotate terpasang tetapi gagal validasi. Cek: logrotate -d $dst"
    fi
fi

#-------------------------------------------------------------------------------
# STEP 5 — Laporkan warning extension PHP duplikat (tidak mengubah apa pun)
#-------------------------------------------------------------------------------
log_step "STEP 5/5 — Cek warning extension PHP duplikat"

dup_warnings="$("$PHP_BIN" -v 2>&1 | grep -i 'already loaded' || true)"
if [[ -z "$dup_warnings" ]]; then
    log_success "Tidak ada warning 'already loaded'."
else
    log_warn "Ditemukan extension PHP yang dimuat dua kali:"
    echo "$dup_warnings" | sed 's/^/    /'
    echo
    log_info "Perbaikan TIDAK dilakukan otomatis (berisiko menghentikan FPM)."
    log_info "Ikuti panduan: ${SCRIPT_DIR}/PHP-INI-DUPLICATE-FIX.md"
fi

#-------------------------------------------------------------------------------
# Ringkasan
#-------------------------------------------------------------------------------
echo
log_step "RINGKASAN"
ls -lh "${APP_DIR}/storage/logs" 2>/dev/null | head -n 20 || true
echo
log_info "Ukuran storage/logs : $(du -sh "${APP_DIR}/storage/logs" 2>/dev/null | cut -f1)"
log_info "Disk root tersisa   : $(df -h / 2>/dev/null | awk 'NR==2 {print $4" ("$5" terpakai)"}')"
echo
if $DRY_RUN; then
    log_warn "DRY-RUN selesai — tidak ada perubahan. Jalankan tanpa --dry-run untuk menerapkan."
else
    log_success "Selesai."
fi
