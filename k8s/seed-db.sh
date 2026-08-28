#!/usr/bin/env bash
# Nạp 1 file .sql vào MySQL đang chạy trong K8s (schema đầy đủ hoặc dữ liệu mẫu).
#   ./k8s/seed-db.sh social/db1.sql              # dữ liệu mẫu
#   ./k8s/seed-db.sh backup/prod.sql             # bản dump khi chuyển hạ tầng
#
# Đọc mật khẩu root từ Secret forum-secrets. Cần: kubectl trỏ đúng cluster/namespace.
set -euo pipefail

NS="${NS:-forum}"
POD="${POD:-mysql-0}"
IN="${1:?Cách dùng: ./k8s/seed-db.sh <file.sql>}"
[ -f "$IN" ] || { echo "Không thấy file: $IN" >&2; exit 1; }

PW="$(kubectl -n "$NS" get secret forum-secrets -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d)"

echo "Nạp $IN -> $NS/$POD (db socialapp)..."
kubectl -n "$NS" exec -i "$POD" -- sh -c "exec mysql -uroot -p'$PW' socialapp" < "$IN"
echo "Xong. Khởi động lại backend nếu cần:  kubectl -n $NS rollout restart deploy/backend"
