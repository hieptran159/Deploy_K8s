#!/usr/bin/env bash
# Chuyển k8s/secrets.env -> SealedSecret mã hoá (an toàn để COMMIT), thay cho
# secretGenerator đọc file plaintext.
#
# Chuẩn bị 1 lần:
#   # cài controller trong cụm:
#   helm repo add sealed-secrets https://bitnami-labs.github.io/sealed-secrets
#   helm install sealed-secrets sealed-secrets/sealed-secrets -n kube-system
#   # cài CLI kubeseal (https://github.com/bitnami-labs/sealed-secrets/releases)
#
# Dùng:
#   ./k8s/seal-secrets.sh
#   # -> tạo k8s/sealed/forum-secrets.sealed.yaml
#   # rồi sửa k8s/kustomization.yaml:
#   #   - COMMENT khối secretGenerator (forum-secrets)
#   #   - thêm "  - sealed/forum-secrets.sealed.yaml" vào resources
#   git add k8s/sealed/forum-secrets.sealed.yaml k8s/kustomization.yaml && git commit ...
set -euo pipefail
cd "$(dirname "$0")/.."

ENV_FILE="k8s/secrets.env"
OUT_DIR="k8s/sealed"
OUT="$OUT_DIR/forum-secrets.sealed.yaml"
NS="forum"

[ -f "$ENV_FILE" ] || { echo "Không thấy $ENV_FILE (copy từ k8s/secrets.env.example)" >&2; exit 1; }
command -v kubeseal >/dev/null || { echo "Thiếu kubeseal CLI" >&2; exit 1; }
mkdir -p "$OUT_DIR"

# Secret thường (chỉ nằm trong stdin, KHÔNG ghi ra đĩa) -> kubeseal
kubectl create secret generic forum-secrets \
  --namespace "$NS" \
  --from-env-file="$ENV_FILE" \
  --dry-run=client -o yaml \
| kubeseal --format yaml --scope strict > "$OUT"

echo "Đã tạo $OUT (an toàn để commit)."
echo "Nhớ: comment secretGenerator trong k8s/kustomization.yaml + thêm '  - sealed/forum-secrets.sealed.yaml' vào resources."
