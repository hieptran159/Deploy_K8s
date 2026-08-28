#!/usr/bin/env bash
# Sinh lại social/src/main/resources/db/migration/V1__baseline_schema.sql từ một DB
# ĐANG CHẠY đã qua ddl-auto — bản chính xác 100% để sau này bật
# spring.jpa.hibernate.ddl-auto=validate.
#
#   ./scripts/flyway-baseline.sh
#
# Dùng `docker compose exec db mysqldump` (không cần mysql client trên host).
set -euo pipefail
cd "$(dirname "$0")/.."

[ -f .env ] && { set -a; . ./.env; set +a; }
PW="${MYSQL_ROOT_PASSWORD:-tranhiep12345}"
DB="${MYSQL_DATABASE:-socialapp}"
OUT="social/src/main/resources/db/migration/V1__baseline_schema.sql"

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

docker compose exec -T db sh -c \
  "exec mysqldump -uroot -p'${PW}' --no-data --skip-comments --skip-add-drop-table \
     --no-tablespaces --set-gtid-purged=OFF --column-statistics=0 '${DB}'" \
  | grep -vE '^/\*!.*\*/;$' \
  | grep -vE '^(SET |--)' \
  > "$TMP"

{
  echo "-- V1 — Baseline schema"
  echo "-- Sinh bởi scripts/flyway-baseline.sh từ DB '${DB}' đang chạy ($(date +%F))."
  echo "-- Flyway chỉ chạy file này trên DB TRỐNG; DB đã có bảng sẽ được baseline (bỏ qua)."
  echo
  echo "SET NAMES utf8mb4;"
  echo "SET FOREIGN_KEY_CHECKS = 0;"
  echo
  cat "$TMP"
  echo
  echo "SET FOREIGN_KEY_CHECKS = 1;"
} > "$OUT"

echo "Đã ghi $OUT"
echo "Kiểm tra lại rồi commit. Sau đó thử khởi động với JPA_DDL_AUTO=validate."
