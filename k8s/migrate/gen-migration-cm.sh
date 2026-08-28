#!/usr/bin/env bash
# Sinh ConfigMap "flyway-migrations" từ social/src/main/resources/db/migration/*.sql
# (single-source-of-truth: chạy lại mỗi khi thêm V2, V3...).
#   ./k8s/migrate/gen-migration-cm.sh
set -euo pipefail
cd "$(dirname "$0")/../.."

SRC="social/src/main/resources/db/migration"
OUT="k8s/migrate/migration-cm.yaml"

{
  echo "# TỰ SINH bởi k8s/migrate/gen-migration-cm.sh — đừng sửa tay."
  echo "apiVersion: v1"
  echo "kind: ConfigMap"
  echo "metadata:"
  echo "  name: flyway-migrations"
  echo "  labels:"
  echo "    app.kubernetes.io/part-of: forum"
  echo "data:"
  for f in "$SRC"/V*.sql; do
    echo "  $(basename "$f"): |"
    sed 's/^/    /' "$f"
  done
} > "$OUT"

echo "Đã ghi $OUT ($(grep -c '\.sql: |$' "$OUT") file migration)."
