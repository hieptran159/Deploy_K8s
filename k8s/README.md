# Triển khai trên Kubernetes

Bộ manifest **kustomize** chạy toàn bộ diễn đàn (frontend + backend + MySQL) trên một
cụm Kubernetes bare-metal. Chuyển đổi 1-1 từ `docker-compose.yml` ở thư mục gốc; bản
Compose vẫn dùng được, không bị đụng tới ([`../DEPLOY.md`](../DEPLOY.md)).

- Chạy tuần tự có check từng bước: [`RUNBOOK.md`](RUNBOOK.md)
- Danh sách việc để lên mức production (đã làm / còn lại): [`PRODUCTION.md`](PRODUCTION.md)

Đã điền sẵn theo hạ tầng của bạn:

| Thông số | Giá trị |
|---|---|
| Cụm | 3 control-plane (8/16/80) + 3 worker (4/8/80) — pod app chạy trên worker |
| Domain | `forum.hipe.id.vn` (FE), `api.hipe.id.vn` (REST 8081), `ws.hipe.id.vn` (Socket.IO 8082) |
| IP LoadBalancer (MetalLB) | `198.18.1.240` (dải `198.18.1.240-198.18.1.250`) |
| Registry | `ghcr.io/hieptran159/forum-backend`, `…/forum-frontend` |
| Scheme | **HTTP** — dải `198.18.0.0/15` không định tuyến công khai nên Let's Encrypt HTTP-01 không dùng được (xem [Bật HTTPS](#bật-https)) |

## Kiến trúc

```
                         Người dùng (LAN)  →  198.18.1.240
                                    │
                     ┌──────────────▼──────────────┐
                     │  Service LoadBalancer         │  IP 198.18.1.240 (MetalLB L2)
                     │  ingress-nginx-controller     │
                     └──────────────┬──────────────┘
     forum.hipe.id.vn        api.hipe.id.vn        ws.hipe.id.vn
              │                     │                     │
       ┌──────▼──────┐   ┌──────────▼─────────────────────▼─────┐
       │ Service     │   │ Service backend                       │
       │ frontend:80 │   │  :8081 REST   :8082 Socket.IO         │
       └──────┬──────┘   └──────────────┬──────────────────────┘
       ┌──────▼───────────┐   ┌─────────▼──────────────┐
       │ Deployment       │   │ Deployment backend      │
       │ frontend         │   │  replicas 1, Recreate   │
       │ nginx tĩnh       │   │  init: chờ mysql:3306   │
       │ replicas 2       │   └─────────┬──────────────┘
       │ antiAffinity+PDB │             │ jdbc mysql:3306
       └──────────────────┘   ┌─────────▼──────────────┐
                              │ Service mysql (headless)│
                              └─────────┬──────────────┘
                              ┌─────────▼──────────────┐        ┌────────────────────┐
                              │ StatefulSet mysql (1)  │        │ CronJob mysql-backup│
                              └─────────┬──────────────┘        │ mysqldump hằng ngày │
                                        │                       └─────────┬──────────┘
                    PVC data 10Gi ──────┘  (Longhorn, 3 bản sao)          │
                                                          PVC mysql-backup 10Gi (Longhorn)
       PVC backend-uploads 5Gi (Longhorn, RWO) ── backend:/app/uploads

       ConfigMap backend-config  → env không bí mật
       Secret forum-secrets      → mật khẩu DB, JWT, MESSAGE_CRYPTO_KEY, SendGrid
       Secret ghcr               → kéo image từ ghcr.io (nếu package private)
```

| docker-compose | Kubernetes |
|---|---|
| service `db` + volume `mysql-data` | `StatefulSet/mysql` + `Service/mysql` headless + PVC `data` (Longhorn) |
| *(không có)* | `CronJob/mysql-backup` + PVC `mysql-backup` — mysqldump hằng ngày, giữ 14 bản |
| service `backend` + volume `uploads` | `Deployment/backend` (1 replica, Recreate) + `Service` 8081/8082 + PVC `backend-uploads` |
| service `frontend` | `Deployment/frontend` (2 replica, antiAffinity) + `Service` + `PodDisruptionBudget` |
| block `environment` backend | `ConfigMap/backend-config` (thường) + `Secret/forum-secrets` (bí mật) |
| publish cổng ra host | `Ingress/forum` 3 hostname → LoadBalancer (MetalLB) → ingress-nginx |
| `db.sql` mount initdb | *bỏ* — backend `JPA_DDL_AUTO=update` tự dựng schema trên DB trống |
| healthcheck + `depends_on` | `initContainer` chờ TCP + `startup`/`readiness`/`liveness` probe → `:8090/actuator/health/*` (Actuator, cổng quản trị riêng) |

---

## Phần A — Bootstrap nền tảng (chạy 1 lần cho cả cụm)

Cụm hiện **chưa có** storage provisioner, LoadBalancer, ingress controller. Cài trước.
Yêu cầu: `kubectl` trỏ đúng cụm, `helm` >= 3.

### A1. Longhorn — storage động (StorageClass `longhorn`)

Trên **mọi node**: cài phụ thuộc
```bash
# Ubuntu/Debian
sudo apt-get update && sudo apt-get install -y open-iscsi nfs-common
sudo systemctl enable --now iscsid
```

Cài Longhorn:
```bash
kubectl apply -f https://raw.githubusercontent.com/longhorn/longhorn/v1.7.2/deploy/longhorn.yaml
kubectl -n longhorn-system rollout status deploy/longhorn-driver-deployer --timeout=5m
kubectl get storageclass          # phải thấy "longhorn" (mặc định)
```
3 worker → Longhorn để mặc định 3 bản sao mỗi volume, mỗi worker giữ 1 bản. Mất 1 worker,
volume vẫn đọc/ghi được và pod attach lại ở node khác.

> Cần **ReadWriteMany** sau này (scale backend > 1): Longhorn hỗ trợ RWX qua NFS —
> tạo StorageClass riêng hoặc đặt `accessModes: ReadWriteMany` trên PVC.

### A2. MetalLB — cấp IP cho Service `LoadBalancer`

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml
kubectl -n metallb-system rollout status deploy/controller --timeout=3m

# Dải IP đã điền sẵn: 198.18.1.240-198.18.1.250 (từ subnet host 198.18.1.0/24 của bạn).
kubectl apply -f k8s/platform/metallb-pool.yaml
```

> **Kiểm tra trước khi apply**: 11 IP `198.18.1.240-250` phải TRỐNG (không host/DHCP nào
> dùng) và các node phải có interface trong `198.18.1.0/24`. Nếu node của bạn nằm ở
> `198.18.2.0/24` hoặc `198.18.128.0/24` thì sửa dải trong `k8s/platform/metallb-pool.yaml`
> cho khớp subnet của node.

### A3. ingress-nginx (ghim IP `198.18.1.240`)

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
helm install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.service.type=LoadBalancer \
  --set controller.service.loadBalancerIP=198.18.1.240 \
  --set controller.ingressClassResource.default=true \
  --set controller.replicaCount=2

kubectl -n ingress-nginx get svc ingress-nginx-controller -w
# EXTERNAL-IP phải là 198.18.1.240
# (chart mặc định đã có topologySpreadConstraints rải 2 replica ra 2 node)
```

### A4. (tuỳ chọn) cert-manager — chỉ khả thi với DNS-01

Dải `198.18.0.0/15` không public → **HTTP-01 không hoạt động**. Chỉ bật HTTPS được nếu
`hipe.id.vn` có DNS provider hỗ trợ API (Cloudflare, Route53, ...) để cert-manager giải
DNS-01. Nếu không, bỏ qua phần này và chạy HTTP nội bộ (mặc định).

```bash
helm repo add jetstack https://charts.jetstack.io && helm repo update
helm install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace --set crds.enabled=true
# Rồi tạo ClusterIssuer với solver dns01 theo provider của bạn (xem "Bật HTTPS" bên dưới).
```

---

## Phần B — Build & đẩy image lên GHCR

3 hostname phải **khớp ở 3 chỗ** (đã điền sẵn cho `hipe.id.vn`, HTTP):

| Chỗ | Giá trị hiện tại |
|---|---|
| `k8s/ingress.yaml` — 3 `host:` | `forum.hipe.id.vn`, `api.hipe.id.vn`, `ws.hipe.id.vn` |
| `k8s/backend/configmap.yaml` — `APP_CORS_ALLOWED_ORIGINS` | `http://forum.hipe.id.vn` |
| build image FE — `--build-arg` | `VITE_API_URL=http://api.hipe.id.vn`, `VITE_SOCKET_URL=http://ws.hipe.id.vn` |

```bash
# từ thư mục gốc repo
export TAG=v1
echo "$GITHUB_PAT" | docker login ghcr.io -u hieptran159 --password-stdin

docker build -t ghcr.io/hieptran159/forum-backend:$TAG ./social
docker push  ghcr.io/hieptran159/forum-backend:$TAG

docker build -t ghcr.io/hieptran159/forum-frontend:$TAG ./forum_fe \
  --build-arg VITE_API_URL=http://api.hipe.id.vn \
  --build-arg VITE_SOCKET_URL=http://ws.hipe.id.vn
docker push  ghcr.io/hieptran159/forum-frontend:$TAG
```

`k8s/kustomization.yaml` đã trỏ sẵn `ghcr.io/hieptran159/forum-{backend,frontend}:v1`.
Tag khác: `cd k8s && kustomize edit set image forum-backend=ghcr.io/hieptran159/forum-backend:$TAG forum-frontend=ghcr.io/hieptran159/forum-frontend:$TAG`

**imagePullSecret** (bỏ qua nếu 2 package để Public trên GHCR):
```bash
kubectl create namespace forum
kubectl -n forum create secret docker-registry ghcr \
  --docker-server=ghcr.io --docker-username=hieptran159 \
  --docker-password="$GITHUB_PAT" --docker-email=hiepth159.social@gmail.com
```
*(Deployment tham chiếu `imagePullSecrets: [ghcr]`. Nếu để Public: xoá dòng đó trong
`backend/deployment.yaml` + `frontend/deployment.yaml`, hoặc cứ để — thiếu secret chỉ là cảnh báo.)*

---

## Phần C — Cấu hình & deploy

```bash
# 1. secrets
cp k8s/secrets.env.example k8s/secrets.env
#    mở k8s/secrets.env: đặt MYSQL_ROOT_PASSWORD, JWT_SECRET (openssl rand -base64 32),
#    tuỳ chọn MESSAGE_CRYPTO_KEY, SENDGRID_API_KEY.  (file này đã .gitignore)

# 2. hostname đã điền sẵn (forum/api/ws.hipe.id.vn). Chỉ sửa nếu đổi domain.

# 3. deploy
kubectl apply -k k8s/

# 4. theo dõi
kubectl -n forum get pods -w
kubectl -n forum rollout status statefulset/mysql
kubectl -n forum rollout status deploy/backend      # ~30-60s để ddl-auto dựng schema
kubectl -n forum rollout status deploy/frontend
kubectl -n forum get ingress,svc,pvc
```

---

## Phần D — DNS

Tạo 3 bản ghi A trỏ về IP LoadBalancer `198.18.1.240`:

```
forum.hipe.id.vn.   A   198.18.1.240
api.hipe.id.vn.     A   198.18.1.240
ws.hipe.id.vn.      A   198.18.1.240
```

- Trên DNS nội bộ của `hipe.id.vn` (split-horizon), hoặc tạm thời thêm vào `hosts` máy client:
  ```
  198.18.1.240  forum.hipe.id.vn api.hipe.id.vn ws.hipe.id.vn
  ```

Xong: mở `http://forum.hipe.id.vn`.

---

## Phần E — Dữ liệu

### Nạp dữ liệu mẫu / bản dump
Schema tự tạo nhưng DB mới **rỗng**. Nạp:
```bash
./k8s/seed-db.sh social/db1.sql            # dữ liệu mẫu kèm repo
# hoặc dump khi chuyển hạ tầng:  ./k8s/seed-db.sh backup/prod.sql
kubectl -n forum rollout restart deploy/backend
```

### Backup (tự động)
`CronJob/mysql-backup` chạy 18:30 UTC (01:30 giờ VN) hằng ngày → `mysqldump | gzip` vào PVC
`mysql-backup`, giữ 14 bản mới nhất. Chạy ngay 1 lần:
```bash
kubectl -n forum create job --from=cronjob/mysql-backup backup-now
kubectl -n forum logs job/backup-now -f
```

### Lấy file backup ra ngoài / restore
```bash
kubectl -n forum apply -f k8s/backup-shell.yaml       # pod "backup-shell" mount /backup (ro)
kubectl -n forum exec -it backup-shell -- ls -lh /backup
kubectl -n forum cp backup-shell:/backup/socialapp-YYYYmmdd-HHMMSS.sql.gz ./restore.sql.gz
kubectl -n forum delete -f k8s/backup-shell.yaml

gunzip -c restore.sql.gz > /tmp/restore.sql
./k8s/seed-db.sh /tmp/restore.sql
kubectl -n forum rollout restart deploy/backend
```

### Sao lưu ảnh upload
```bash
POD=$(kubectl -n forum get pod -l app.kubernetes.io/component=backend -o name)
kubectl -n forum cp "${POD#pod/}":/app/uploads ./backup/uploads
```

---

## Phần F — Vận hành

| Việc | Lệnh |
|---|---|
| Log backend | `kubectl -n forum logs deploy/backend -f` |
| Đổi biến thường | sửa `backend/configmap.yaml` → `kubectl apply -k k8s/` → `kubectl -n forum rollout restart deploy/backend` |
| Đổi secret (JWT, SendGrid…) | sửa `k8s/secrets.env` → `kubectl apply -k k8s/` → `rollout restart deploy/backend` |
| Lên phiên bản | build+push tag mới → `kustomize edit set image ...` → `kubectl apply -k k8s/` |
| Rollback backend | `kubectl -n forum rollout undo deploy/backend` |
| Scale frontend | `kubectl -n forum scale deploy/frontend --replicas=3` |
| Bảo trì 1 worker | `kubectl drain <node> --ignore-daemonsets --delete-emptydir-data` (PDB giữ FE ≥1; MySQL/backend chuyển node, gián đoạn ngắn) |
| Vào MySQL | `kubectl -n forum exec -it mysql-0 -- mysql -uroot -p socialapp` |
| Gỡ app (giữ PVC) | `kubectl delete -k k8s/` |
| Gỡ sạch | `kubectl delete ns forum` (xoá luôn PVC → **mất dữ liệu**) |

---

## Phần G — Chịu lỗi: mất 1 worker thì sao?

| Thành phần | Kết quả |
|---|---|
| **frontend** | replica còn lại phục vụ tiếp; scheduler tạo pod bù. Không gián đoạn (antiAffinity rải 2 pod ra 2 node). |
| **ingress-nginx** | 2 replica rải 2 node; MetalLB chuyển IP `198.18.1.240` sang node còn sống (L2 failover ~10s). |
| **backend** | pod chết theo node. Sau ~1 phút scheduler tạo lại ở node khác; Longhorn detach `backend-uploads` khỏi node chết, attach node mới. Gián đoạn ~1-3 phút. **Chưa HA** (1 replica). |
| **MySQL** | StatefulSet tạo lại `mysql-0` ở node khác; Longhorn còn 2/3 bản sao nên volume nguyên vẹn, attach lại. Gián đoạn ~1-3 phút. |
| **dữ liệu** | an toàn: mỗi PVC 3 bản sao trên 3 worker + backup mysqldump hằng ngày. |

→ Mất node = **gián đoạn ngắn, không mất dữ liệu**. Muốn *không gián đoạn* backend/DB thì xem Phần H.

---

## Phần H — HA đầy đủ

1. **Backend nhiều replica** — code `social/` ĐÃ hỗ trợ (opt-in):
   - `RateLimitStore` redis (`RATELIMIT_BACKEND=redis`) — bộ đếm dùng chung, fail-open khi Redis lỗi.
   - netty-socketio `RedissonStoreFactory` + `PresenceRegistry` redis (`SOCKET_STORE=redisson`).
   - `uploads`: PVC **ReadWriteMany** (Longhorn share-manager).
   → Overlay **`k8s/overlays/ha/`**: Redis + backend 3 replica + RollingUpdate + PDB + HPA +
   topologySpread. **Load-test staging trước** (đường Redis/redisson mới ở mức compile + unit test).
   ```bash
   kubectl apply -k k8s/overlays/ha/
   ```
2. **MySQL HA**: Bitnami chart (primary + replica) hoặc **MySQL Operator** (InnoDB Cluster, tự failover). Đổi `MYSQL_HOST`.
3. **Migration schema bằng Job** `pre-upgrade` + `spring.flyway.enabled=false` ở pod app
   (xem `../social/src/main/resources/db/migration/README.md`).
4. **Observability**: `kube-prometheus-stack` + `k8s/platform/monitoring/{prometheusrule,servicemonitor}.yaml`.

Xem checklist đầy đủ + thứ tự: [`PRODUCTION.md`](PRODUCTION.md).

---

## Bật HTTPS

Dải `198.18.0.0/15` không public → HTTP-01 (`http01` solver) **không** chứng thực được.
Hai đường:

**a) cert-manager + DNS-01** (nếu `hipe.id.vn` dùng Cloudflare/Route53/…):
1. Cài cert-manager (Phần A4).
2. Tạo `ClusterIssuer` với `solvers: [dns01: {<provider>: …}]` + secret API token của provider.
3. `k8s/ingress.yaml`: bỏ comment annotation `cert-manager.io/cluster-issuer` và block `spec.tls`.
4. Đổi `APP_CORS_ALLOWED_ORIGINS` → `https://forum.hipe.id.vn`, **build lại image FE** với
   `VITE_API_URL=https://api.hipe.id.vn` / `VITE_SOCKET_URL=https://ws.hipe.id.vn`, apply lại.

**b) CA nội bộ**: tạo cert wildcard `*.hipe.id.vn` từ CA nội bộ, nạp thành Secret TLS
`forum-tls` trong ns `forum`, bỏ comment block `spec.tls` trong `ingress.yaml` (không cần
annotation cert-manager). Vẫn phải build lại FE với `https://` + đổi CORS như trên.

---

## Lưu ý

- **`RATELIMIT_TRUST_FORWARDED: "true"`** trong configmap: đúng vì backend chỉ vào được qua
  ingress-nginx (Service ClusterIP). Mở NodePort thẳng vào backend thì phải để `"false"`.
- **Đổi `MYSQL_ROOT_PASSWORD` sau khi PVC đã tạo**: MySQL chỉ đặt mật khẩu lần khởi tạo
  volume đầu. Về sau phải `ALTER USER` trong DB (hoặc xoá PVC `data-mysql-0` → mất dữ liệu).
- **Secret** chỉ base64 trong etcd. Production nên SealedSecrets (`k8s/seal-secrets.sh`) /
  External Secrets / SOPS + bật etcd encryption-at-rest.
- **NetworkPolicy** (`k8s/networkpolicy.yaml`): chỉ có tác dụng nếu CNI của cụm thực thi
  NetworkPolicy (**Calico / Cilium / Antrea / Weave**). Flannel thuần bỏ qua — kiểm tra
  `kubectl get pods -n kube-system` xem CNI nào đang chạy.
- **Pod chạy non-root**: frontend nghe cổng **8080** trong container (nginx rootless qua
  `k8s/frontend/nginx-config.yaml`); Service vẫn expose 80 (`targetPort: http` → 8080) nên
  Ingress không đổi. backend/mysql chạy uid 1000/999.
- **Longhorn + control-plane**: pod app không lên control-plane (taint mặc định); Longhorn
  chỉ cần chạy trên 3 worker có đĩa dữ liệu.
- Toàn bộ việc còn lại để "chuẩn prod": [`PRODUCTION.md`](PRODUCTION.md).
