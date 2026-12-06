#!/bin/bash
#===============================================================================
# ForMysha — Log Cleanup & Diagnosis
#
# Membersihkan `storage/logs` yang membengkak DAN mendiagnosis penyebabnya
# SEBELUM menghapus (top pesan error berulang diambil dari ekor file).
#
# Kenapa `truncate` (`: > file`), bukan `rm`?
#   - Inode & permission (www:www) dipertahankan, jadi tidak ada file baru
#     ber-owner root yang membuat PHP-FPM gagal menulis log (HTTP 500).
#   - File descriptor yang masih terbuka di PHP-FPM tetap valid.
#   - `rm` pada laravel.log akan membuat file baru saat request berikutnya,
#     ber-owner `www` juga, TAPI bila script dijalankan root dan ada proses
#     yang menahan fd lama, disk TIDAK terbebas.
#
# Pemakaian:
#   bash cleanup-logs.sh                  # diagnosa + bersihkan
#   bash cleanup-logs.sh --dry-run        # diagnosa saja, tidak mengubah apa pun
#   bash cleanup-logs.sh --keep-days 7    # pertahankan log harian 7 hari terakhir
#   bash cleanup-logs.sh --archive        # pindahkan+kompres ke logs/archive
#
# Environment:
#   APP_DIR   Path aplikasi (default: auto-detect, fallback
#             /www/wwwroot/formysha.my.id)
#   APP_USER  Owner file log (default: www)
#   APP_GROUP Grup file log (default: www)
#===============================================================================

set -euo pipefail

DRY_RUN=false
DO_ARCHIVE=false
KEEP_DAYS=7

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)     DRY_RUN=true; shift ;;
        --archive)     DO_ARCHIVE=true; shift ;;
        --keep-days)   KEEP_DAYS="${2:-7}"; shift 2 ;;
        -h|--help)
            grep -E '^#( |$)' "$0" | sed -e 's/^# \?//'
            exit 0
            ;;
        *) log_error "Opsi tidak dikenal: $1 (gunakan --help)" ;;
    esac
done

APP_USER="${APP_USER:-www}"
APP_GROUP="${APP_GROUP:-www}"

#-------------------------------------------------------------------------------
# Auto-detect APP_DIR
#-------------------------------------------------------------------------------
if [[ -z "${APP_DIR:-}" ]]; then
    if [[ -f /www/wwwroot/formysha.my.id/artisan ]]; then
        APP_DIR="/www/wwwroot/formysha.my.id"
    else
        APP_DIR=""
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        for candidate in "$script_dir/../.." "$script_dir/.."; do
            if [[ -f "$candidate/artisan" ]]; then
                APP_DIR="$(cd "$candidate" && pwd)"
                break
            fi
        done
        [[ -n "$APP_DIR" ]] || log_error "APP_DIR tidak terdeteksi. Set lewat env: APP_DIR=/path/ke/app"
    fi
fi

APP_DIR="${APP_DIR%/}"
LOG_DIR="${APP_DIR}/storage/logs"
ARCHIVE_DIR="${LOG_DIR}/archive"

[[ -d "$LOG_DIR" ]] || log_error "Direktori log tidak ditemukan: $LOG_DIR"

log_info "App dir : $APP_DIR"
log_info "Log dir : $LOG_DIR"
$DRY_RUN && log_warn "MODE DRY-RUN — tidak ada file yang diubah"

#-------------------------------------------------------------------------------
# 1. Laporan ukuran sebelum cleanup
#-------------------------------------------------------------------------------
echo
echo "=== SEBELUM: 10 file log terbesar ==="
du -ah "$LOG_DIR" 2>/dev/null | sort -rh | head -n 10
echo
log_info "Total storage/logs : $(du -sh "$LOG_DIR" 2>/dev/null | cut -f1)"

#-------------------------------------------------------------------------------
# 2. Diagnosa: kenapa laravel.log bisa sampai gigabytes?
#
# Sampling 64 MB terakhir saja supaya cepat di file 1.3 GB. Format entri
# Monolog Laravel: `[YYYY-MM-DD HH:MM:SS] <env>.ERROR: <pesan>`.
#-------------------------------------------------------------------------------
BIG_LOG="${LOG_DIR}/laravel.log"
if [[ -f "$BIG_LOG" ]]; then
    big_size="$(du -h "$BIG_LOG" | cut -f1)"
    echo
    echo "=== DIAGNOSA: top pesan error di ekor ${BIG_LOG##*/} (${big_size}) ==="
    tail -c 67108864 "$BIG_LOG" 2>/dev/null \
        | grep -aoE '\.(ERROR|CRITICAL|ALERT|EMERGENCY): .{0,140}' \
        | sed -E 's/^(\.(ERROR|CRITICAL|ALERT|EMERGENCY)): //' \
        | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9:]{8}//g' \
        | sed -E 's/"[^"]{40,}"/"…"/g' \
        | sort | uniq -c | sort -rn | head -n 15 \
        || log_warn "Tidak ada entri ERROR/CRITICAL di sampel ekor (mungkin hanya INFO/DEBUG)."

    echo
    echo "=== DIAGNOSA: distribusi level di sampel ==="
    tail -c 67108864 "$BIG_LOG" 2>/dev/null \
        | grep -aoE '\.[A-Z]{4,9}: ' \
        | tr -d '. :' \
        | sort | uniq -c | sort -rn | head -n 10 \
        || true

    # Petunjuk penyebab paling umum: .env server memakai LOG_STACK=single
    # (atau LOG_CHANNEL=single) sehingga laravel.log tidak pernah dirotasi.
    echo
    echo "=== DIAGNOSA: konfigurasi LOG_* di .env server ==="
    if [[ -f "${APP_DIR}/.env" ]]; then
        grep -E '^LOG_(CHANNEL|STACK|LEVEL|DAILY_DAYS)=' "${APP_DIR}/.env" 2>/dev/null \
            || log_warn "Tidak ada variabel LOG_* di .env (memakai default config/logging.php)"
    else
        log_warn "${APP_DIR}/.env tidak ditemukan"
    fi
fi

#-------------------------------------------------------------------------------
# 3. Cek kemungkinan log ditulis oleh versi config lama / config cache basi
#-------------------------------------------------------------------------------
if [[ -f "${APP_DIR}/bootstrap/cache/config.php" ]]; then
    if grep -q "storage/logs/laravel.log" "${APP_DIR}/bootstrap/cache/config.php" 2>/dev/null; then
        log_info "config cache ada (wajar: semua channel memakai path laravel.log)."
    fi
fi

#-------------------------------------------------------------------------------
# 4. Bersihkan
#-------------------------------------------------------------------------------
echo
echo "=== CLEANUP ==="

if [[ -f "$BIG_LOG" ]]; then
    before="$(stat -c %s "$BIG_LOG" 2>/dev/null || echo 0)"
    if $DRY_RUN; then
        log_warn "[dry-run] akan truncate ${BIG_LOG} ($(du -h "$BIG_LOG" | cut -f1))"
    else
        : > "$BIG_LOG"
        log_success "Truncate ${BIG_LOG} (${before} byte -> $(stat -c %s "$BIG_LOG") byte)"
    fi
fi

# Log harian lama: kompres/arsip atau hapus sesuai --keep-days.
# `find -mtime +N` = file yang terakhir dimodifikasi lebih dari N hari lalu.
if $DO_ARCHIVE; then
    if $DRY_RUN; then
        log_warn "[dry-run] akan mengarsipkan log harian > ${KEEP_DAYS} hari ke ${ARCHIVE_DIR}"
    else
        mkdir -p "$ARCHIVE_DIR"
        count=0
        while IFS= read -r -d '' f; do
            gzip -c "$f" > "${ARCHIVE_DIR}/$(basename "$f").gz" && rm -f "$f"
            count=$((count + 1))
        done < <(find "$LOG_DIR" -maxdepth 1 -type f -name 'laravel-*.log' -mtime "+${KEEP_DAYS}" -print0 2>/dev/null)
        log_success "Diarsipkan & dikompres: ${count} file ke ${ARCHIVE_DIR}"
    fi
else
    if $DRY_RUN; then
        stale="$(find "$LOG_DIR" -maxdepth 1 -type f -name 'laravel-*.log' -mtime "+${KEEP_DAYS}" 2>/dev/null | wc -l)"
        log_warn "[dry-run] akan menghapus ${stale} file log harian > ${KEEP_DAYS} hari"
    else
        stale_before="$(du -sh "$LOG_DIR" 2>/dev/null | cut -f1)"
        find "$LOG_DIR" -maxdepth 1 -type f -name 'laravel-*.log' -mtime "+${KEEP_DAYS}" -delete 2>/dev/null || true
        log_success "Log harian > ${KEEP_DAYS} hari dihapus (sebelum: ${stale_before})"
    fi
fi

#-------------------------------------------------------------------------------
# 5. Pastikan ownership & permission benar setelah cleanup
#-------------------------------------------------------------------------------
if ! $DRY_RUN; then
    if [[ $EUID -eq 0 ]]; then
        chown -R "${APP_USER}:${APP_GROUP}" "$LOG_DIR" 2>/dev/null || log_warn "chown gagal di $LOG_DIR"
        chmod -R ug+rwX "$LOG_DIR" 2>/dev/null || log_warn "chmod gagal di $LOG_DIR"
        log_success "Ownership ${APP_USER}:${APP_GROUP} diterapkan ke ${LOG_DIR}"
    else
        log_warn "Bukan root — ownership tidak diubah. Jalankan dengan sudo bila perlu."
    fi
fi

#-------------------------------------------------------------------------------
# 6. Laporan akhir
#-------------------------------------------------------------------------------
echo
echo "=== SESUDAH ==="
ls -lh "$LOG_DIR" 2>/dev/null || true
echo
log_success "Total storage/logs sekarang : $(du -sh "$LOG_DIR" 2>/dev/null | cut -f1)"
echo
log_info "Langkah berikutnya:"
log_info "  1) Pastikan .env server: LOG_STACK=daily (BUKAN single) + LOG_DAILY_DAYS=14"
log_info "  2) php artisan optimize:clear && php artisan config:cache"
log_info "  3) Pasang logrotate: lihat logrotate-laravel + run-all.sh"
