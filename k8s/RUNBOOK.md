# RUNBOOK — Triển khai lên Kubernetes (chạy tuần tự, check từng bước)

Tài liệu này là **kịch bản chạy tay theo thứ tự**. Mỗi bước có: `Lệnh` → `Kỳ vọng`
(cách xác nhận đã xong) → `Nếu lỗi`. Tham chiếu kiến trúc: [`README.md`](README.md).

Chạy mọi lệnh `kubectl` / `helm` từ **máy quản trị** đã có kubeconfig trỏ tới cụm.
Lệnh `docker build` chạy ở nơi có Docker + mã nguồn (repo này).

---

## 0. Điều kiện cần & biến dùng chung

**Trước khi bắt đầu, phải có:**

- [ ] Cụm K8s: 3 control-plane + 3 worker, tất cả `Ready` (CNI đã cài).
- [ ] `kubectl` (>=1.25) trỏ đúng cụm; `helm` >=3; `docker` (để build image).
- [ ] Tài khoản GitHub `hieptran159` + **PAT** (classic) scope `write:packages`, `read:packages`.
- [ ] Quyền tạo/sửa bản ghi DNS cho `hipe.id.vn` (hoặc quyền sửa `hosts` trên máy client để test).
- [ ] Dải IP `198.18.1.240-198.18.1.250` **trống** và cùng L2 với interface các node.
      (Nếu node ở subnet `198.18.2.0/24` hoặc `198.18.128.0/24` → sửa
      `k8s/platform/metallb-pool.yaml` cho khớp trước khi chạy P3.)

**Biến (đặt trong shell, dùng lại ở nhiều bước):**

```bash
export REPO_ROOT="D:/Projects/Web_Forum/Deploy_K8s"   # đường dẫn repo (đổi nếu khác)
export GHCR_USER="hieptran159"
export GHCR_PAT="ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxx"      # PAT của bạn
export TAG="v1"
export LB_IP="198.18.1.240"
cd "$REPO_ROOT"
```

**Kiểm tra kubeconfig đúng cụm:**
```bash
kubectl config current-context
kubectl get nodes -o wide
```
`Kỳ vọng`: đúng tên cụm; 6 node `STATUS=Ready`.

---

## Bảng tiến độ (tick khi xong)

- [ ] **P1** — Cụm sẵn sàng (nodes Ready, kube-proxy mode)
- [ ] **P2** — Longhorn (StorageClass `longhorn`)
- [ ] **P3** — MetalLB + IP pool
- [ ] **P4** — ingress-nginx (EXTERNAL-IP = `198.18.1.240`)
- [ ] **P5** — Build & push 2 image lên GHCR
- [ ] **P6** — namespace `forum` + secret `ghcr` + `secrets.env`
- [ ] **P7** — Deploy app (`kubectl apply -k k8s/`)
- [ ] **P8** — DNS / hosts cho 3 hostname
- [ ] **P9** — Smoke test (REST + FE + Socket.IO + trình duyệt)
- [ ] **P10** — Nạp dữ liệu mẫu (tuỳ chọn)
- [ ] **P11** — Kiểm tra CronJob backup
- [ ] **P12** — Diễn tập mất node (tuỳ chọn)

---

## P1 — Kiểm tra cụm sẵn sàng

### P1.1 Node & thành phần hệ thống
```bash
kubectl get nodes
kubectl get pods -n kube-system
```
`Kỳ vọng`: mọi node `Ready`; pod CNI (calico/flannel/…) và `coredns` đều `Running`.
Ghi lại CNI đang dùng: **Calico / Cilium / Antrea / Weave** → `k8s/networkpolicy.yaml`
có hiệu lực. **Flannel thuần** → NetworkPolicy bị bỏ qua (cân nhắc chuyển Calico, hoặc
chấp nhận và ghi vào rủi ro tồn dư).

### P1.2 kube-proxy mode (ảnh hưởng MetalLB L2)
```bash
kubectl -n kube-system get configmap kube-proxy -o yaml | grep -E "mode:|strictARP:"
```
- `mode: ""` hoặc `mode: iptables` → **không cần làm gì**.
- `mode: ipvs` → phải bật `strictARP` cho MetalLB L2:
  ```bash
  kubectl -n kube-system get configmap kube-proxy -o yaml \
    | sed 's/strictARP: false/strictARP: true/' \
    | kubectl apply -f - -n kube-system
  kubectl -n kube-system rollout restart daemonset kube-proxy
  ```

### P1.3 Phụ thuộc Longhorn trên từng WORKER
SSH vào **mỗi worker** (3 máy) chạy:
```bash
# Ubuntu/Debian
sudo apt-get update && sudo apt-get install -y open-iscsi nfs-common
sudo systemctl enable --now iscsid
# RHEL/Rocky:  sudo dnf install -y iscsi-initiator-utils nfs-utils && sudo systemctl enable --now iscsid
lsmod | grep -q iscsi_tcp || sudo modprobe iscsi_tcp
df -h /var/lib        # còn trống >= ~30GB cho dữ liệu Longhorn
```
`Kỳ vọng`: `iscsid` `active (running)` trên cả 3 worker.

✅ **Check P1**: `kubectl get nodes` toàn `Ready`, `iscsid` chạy trên 3 worker.

---

## P2 — Longhorn (storage động)

### P2.1 (khuyến nghị) Chạy script kiểm tra môi trường
```bash
curl -sSfL https://raw.githubusercontent.com/longhorn/longhorn/v1.7.2/scripts/environment_check.sh | bash
```
`Kỳ vọng`: kết thúc bằng `all nodes ... are ready` (không có dòng `[ERROR]`).

### P2.2 Cài Longhorn
```bash
kubectl apply -f https://raw.githubusercontent.com/longhorn/longhorn/v1.7.2/deploy/longhorn.yaml
kubectl -n longhorn-system get pods -w
```
`Kỳ vọng` (sau ~3-5 phút): mọi pod `Running` hoặc `Completed`, gồm
`longhorn-manager-*` (3, mỗi worker 1), `longhorn-driver-deployer-*` `Completed`,
`instance-manager-*`, `csi-*`.
Nhấn `Ctrl-C` khi ổn.

### P2.3 Xác nhận StorageClass
```bash
kubectl get storageclass
```
`Kỳ vọng`: có dòng `longhorn ... (default)`.
`Nếu` không có `(default)`:
```bash
kubectl patch storageclass longhorn -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

### P2.4 (tuỳ chọn) Thử cấp 1 volume
```bash
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: test-lh, namespace: default}
spec: {accessModes: [ReadWriteOnce], storageClassName: longhorn, resources: {requests: {storage: 1Gi}}}
EOF
kubectl get pvc test-lh -w      # -> Bound
kubectl delete pvc test-lh
```

✅ **Check P2**: `kubectl get sc` thấy `longhorn (default)`; pod `longhorn-system` Running.

---

## P3 — MetalLB (cấp IP LoadBalancer)

### P3.1 Cài MetalLB
```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml
kubectl -n metallb-system rollout status deploy/controller --timeout=3m
kubectl -n metallb-system get pods
```
`Kỳ vọng`: `controller-*` Running; `speaker-*` Running trên **mỗi** node.

### P3.2 Khai báo dải IP
```bash
kubectl apply -f k8s/platform/metallb-pool.yaml
kubectl -n metallb-system get ipaddresspool,l2advertisement
```
`Kỳ vọng`: `IPAddressPool/lan-pool` với `198.18.1.240-198.18.1.250`; `L2Advertisement/lan-l2`.

✅ **Check P3**: `kubectl -n metallb-system get pods` toàn Running; IPAddressPool tồn tại.

---

## P4 — ingress-nginx

### P4.1 Cài qua Helm (ghim IP `198.18.1.240`, 2 replica)
```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
helm install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.service.type=LoadBalancer \
  --set controller.service.loadBalancerIP=$LB_IP \
  --set controller.ingressClassResource.default=true \
  --set controller.replicaCount=2
```

### P4.2 Chờ cấp IP
```bash
kubectl -n ingress-nginx get svc ingress-nginx-controller -w
```
`Kỳ vọng`: cột `EXTERNAL-IP` chuyển từ `<pending>` thành `198.18.1.240` (trong ~30s).
Nhấn `Ctrl-C`.
`Nếu` mãi `<pending>`: xem [Phụ lục B](#phụ-lục-b--sự-cố-thường-gặp) mục *EXTERNAL-IP pending*.

### P4.3 Kiểm tra đường đi L2 + ingress
```bash
kubectl -n ingress-nginx get pods -o wide      # 2 controller, khác node
curl -i -H "Host: chua-co-gi.local" http://$LB_IP
```
`Kỳ vọng`: `curl` trả `HTTP/1.1 404 Not Found` + header `Server: nginx`.
→ chứng minh MetalLB quảng bá IP và ingress-nginx nhận request. (404 là đúng vì chưa có Ingress.)

✅ **Check P4**: `EXTERNAL-IP = 198.18.1.240`; `curl http://198.18.1.240` ra `404 nginx`.

---

## P5 — Build & push image lên GHCR

> Chạy ở máy có Docker + repo. FE **nướng URL vào lúc build** → phải truyền đúng `--build-arg`.

### P5.1 Đăng nhập GHCR
```bash
echo "$GHCR_PAT" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
```
`Kỳ vọng`: `Login Succeeded`.

### P5.2 Build & push backend
```bash
docker build -t ghcr.io/$GHCR_USER/forum-backend:$TAG ./social
docker push  ghcr.io/$GHCR_USER/forum-backend:$TAG
```
`Kỳ vọng`: build xong không lỗi (Maven tải deps + `install`), `push` báo `digest: sha256:...`.
`Lưu ý`: lần đầu build backend lâu (~3-8 phút tuỳ mạng Maven).

### P5.3 Build & push frontend (URL = HTTP nội bộ)
```bash
docker build -t ghcr.io/$GHCR_USER/forum-frontend:$TAG ./forum_fe \
  --build-arg VITE_API_URL=http://api.hipe.id.vn \
  --build-arg VITE_SOCKET_URL=http://ws.hipe.id.vn
docker push  ghcr.io/$GHCR_USER/forum-frontend:$TAG
```

### P5.4 Xác nhận trên GHCR
Mở `https://github.com/users/hieptran159/packages` → thấy `forum-backend`, `forum-frontend` tag `v1`.

✅ **Check P5**: 2 package `v1` hiện trên GHCR.

---

## P6 — Namespace, pull secret, secrets.env

### P6.1 Tạo namespace
```bash
kubectl create namespace forum
```
(`apply -k` ở P7 cũng tạo, nhưng cần namespace trước để đặt secret `ghcr`.)

### P6.2 Pull secret cho GHCR
**Cách A — giữ package Private (mặc định):**
```bash
kubectl -n forum create secret docker-registry ghcr \
  --docker-server=ghcr.io \
  --docker-username=$GHCR_USER \
  --docker-password=$GHCR_PAT \
  --docker-email=hiepth159.social@gmail.com
```
**Cách B — để package Public:** GitHub → Packages → từng package → *Package settings* →
*Change visibility* → Public. Khi đó **không cần** secret; có thể xoá `imagePullSecrets`
trong `k8s/backend/deployment.yaml` + `k8s/frontend/deployment.yaml` (để nguyên cũng chỉ là cảnh báo vô hại).

### P6.3 Kiểm tra `secrets.env`
File `k8s/secrets.env` đã có sẵn (bạn tạo trước đó). Mở lại kiểm tra:
```bash
cat k8s/secrets.env
```
`Kỳ vọng`: có `MYSQL_ROOT_PASSWORD=` (mạnh), `JWT_SECRET=` (base64 32 byte —
`openssl rand -base64 32`), `MESSAGE_CRYPTO_KEY=` (base64 32 byte hoặc để trống),
`SENDGRID_API_KEY=` (hoặc để trống).
`Lưu ý`: file này **không** được commit (đã `.gitignore`).

✅ **Check P6**: `kubectl -n forum get secret ghcr` tồn tại; `secrets.env` giá trị đúng.

---

## P7 — Deploy ứng dụng

### P7.1 (khuyến nghị) Xem trước manifest sẽ tạo
```bash
kubectl kustomize k8s/ | less        # hoặc: kubectl apply -k k8s/ --dry-run=client
```
`Kỳ vọng`: build ra ~14 resource, tất cả `namespace: forum`, image =
`ghcr.io/hieptran159/forum-*:v1`, Secret `forum-secrets`.

### P7.2 Áp dụng
```bash
kubectl apply -k k8s/
```
`Kỳ vọng`: danh sách `created` cho namespace, configmap, secret, services, pvc,
statefulset, deployments, cronjob, pdb, ingress.

### P7.3 Theo dõi khởi động (theo thứ tự phụ thuộc)
```bash
kubectl -n forum get pods -w
```
Thứ tự bình thường:
1. `mysql-0` → `Running` `1/1` (readiness sau ~20-40s).
2. `backend-*` initContainer `wait-for-mysql` chạy → container `backend` khởi động.
3. `backend-*` → `Running` `1/1` — `startupProbe` rồi `readinessProbe` gọi
   `:8090/actuator/health/readiness` (readinessState + DB). ~40-90s: Flyway + `ddl-auto` dựng bảng.
4. `frontend-*` ×2 → `Running` `1/1`, trên 2 node khác nhau.

```bash
kubectl -n forum get pvc
```
`Kỳ vọng`: `data-mysql-0`, `mysql-backup`, `backend-uploads` đều `Bound`.

### P7.4 Log backend
```bash
kubectl -n forum logs deploy/backend -f
```
`Kỳ vọng`: thấy `Flyway ... Successfully baselined schema` (hoặc migrate), rồi
`Started SocialApplication in ... seconds`, và log netty-socketio bind cổng 8082.
Nhấn `Ctrl-C`.

### P7.5 Trạng thái tổng
```bash
kubectl -n forum get deploy,statefulset,svc,ingress,cronjob
kubectl -n forum rollout status deploy/backend
kubectl -n forum rollout status deploy/frontend
kubectl -n forum rollout status statefulset/mysql
```
`Kỳ vọng`: tất cả `successfully rolled out` / `READY` đủ số.

✅ **Check P7**: mọi pod `forum` Running; 3 PVC Bound; `get ingress` thấy `forum` với 3 host.

---

## P8 — DNS / hosts

3 hostname cùng trỏ về `198.18.1.240`.

### Cách 1 — DNS thật (khuyến nghị)
Tại vùng DNS `hipe.id.vn`, tạo:
```
forum   A   198.18.1.240
api     A   198.18.1.240
ws      A   198.18.1.240
```
Kiểm tra:
```bash
nslookup forum.hipe.id.vn
nslookup api.hipe.id.vn
nslookup ws.hipe.id.vn
```
`Kỳ vọng`: cả 3 trả `198.18.1.240`.

### Cách 2 — hosts tạm trên máy client (để test nhanh)
- Linux/macOS: `/etc/hosts` — Windows: `C:\Windows\System32\drivers\etc\hosts` (mở bằng quyền admin)
```
198.18.1.240  forum.hipe.id.vn api.hipe.id.vn ws.hipe.id.vn
```
> **Bắt buộc đủ cả 3 dòng host** trên MỌI máy client sẽ mở web — trình duyệt gọi
> thẳng `api.` và `ws.` từ phía người dùng.

✅ **Check P8**: `ping forum.hipe.id.vn` (và `api.`, `ws.`) ra `198.18.1.240`.

---

## P9 — Smoke test

### P9.1 REST API (không cần DNS — ép Host header)
```bash
curl -sS -H "Host: api.hipe.id.vn" "http://$LB_IP/api-docs" | head -c 120; echo
```
`Kỳ vọng`: chuỗi JSON bắt đầu `{"openapi":"3.` …

### P9.2 Frontend
```bash
curl -sS -H "Host: forum.hipe.id.vn" "http://$LB_IP/" | grep -o '<title>[^<]*</title>'
```
`Kỳ vọng`: ra thẻ `<title>` của trang (không phải 404).

### P9.3 Socket.IO handshake
```bash
curl -sS -i -H "Host: ws.hipe.id.vn" "http://$LB_IP/socket.io/?EIO=4&transport=polling" | tail -c 200; echo
```
`Kỳ vọng`: `HTTP/1.1 200`, body kiểu `0{"sid":"...","upgrades":["websocket"],...}`.

### P9.4 NetworkPolicy (nếu CNI thực thi — xem P1.1)
```bash
kubectl -n forum run np-test --rm -it --image=busybox:1.36 --restart=Never -- \
  sh -c 'nc -zv -w3 mysql 3306; echo rc=$?'
```
`Kỳ vọng`: **timeout / refused** (`rc` khác 0) — pod lạ (không mang label `component=backend`)
KHÔNG vào được MySQL. Nếu `open` → NetworkPolicy chưa có hiệu lực (CNI không thực thi).

### P9.5 Trình duyệt (sau P8)
1. Mở `http://forum.hipe.id.vn` → trang chủ diễn đàn hiện, feed công khai load được.
2. Mở DevTools → tab Network: các request tới `http://api.hipe.id.vn/...` trả 200,
   **không** có lỗi CORS (đỏ) trong Console.
3. Đăng ký 1 tài khoản → đăng nhập → đăng 1 bài (kèm ảnh) → bài hiện trên feed.
4. Mở `/chat`, tạo/nhắn 1 tin. Mở thêm 1 trình duyệt khác (tài khoản 2), kết bạn, nhắn
   qua lại → tin nhắn hiện **realtime** (Socket.IO chạy).
5. Ảnh upload hiển thị được (đường dẫn `http://api.hipe.id.vn/images/...`).

✅ **Check P9**: 3 lệnh curl đúng kỳ vọng; NetworkPolicy chặn pod lạ; luồng đăng ký →
đăng bài → chat realtime OK.

---

## P10 — Nạp dữ liệu mẫu / dump (tuỳ chọn)

Bỏ qua nếu muốn khởi đầu DB trống.
```bash
# dữ liệu mẫu kèm repo:
bash k8s/seed-db.sh social/db1.sql
# hoặc bản dump khi chuyển hạ tầng:
bash k8s/seed-db.sh backup/prod.sql

kubectl -n forum rollout restart deploy/backend
kubectl -n forum rollout status deploy/backend
```
`Kỳ vọng`: script in `Đã nạp ...`; sau restart, feed hiện dữ liệu vừa nạp.
`Nếu` script than mật khẩu: kiểm tra `k8s/secrets.env` `MYSQL_ROOT_PASSWORD` khớp
với secret đang chạy (`kubectl -n forum get secret forum-secrets -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d; echo`).

✅ **Check P10**: dữ liệu mẫu hiện trên web.

---

## P11 — Kiểm tra CronJob backup

### P11.1 Chạy backup ngay
```bash
kubectl -n forum create job --from=cronjob/mysql-backup backup-now
kubectl -n forum wait --for=condition=complete job/backup-now --timeout=300s
kubectl -n forum logs job/backup-now
```
`Kỳ vọng`: log có `Done: -rw-r--r-- ... /backup/socialapp-<ngày>-<giờ>.sql.gz` và
danh sách `Còn lại:`.

### P11.2 Xem file trong PVC backup
```bash
kubectl -n forum apply -f k8s/backup-shell.yaml
kubectl -n forum wait --for=condition=ready pod/backup-shell --timeout=60s
kubectl -n forum exec backup-shell -- ls -lh /backup
```
`Kỳ vọng`: có file `socialapp-*.sql.gz` kích thước > 0.

### P11.3 (tuỳ chọn) Kéo 1 bản về máy
```bash
kubectl -n forum cp backup-shell:/backup/$(kubectl -n forum exec backup-shell -- sh -c 'ls -1t /backup/*.sql.gz | head -1 | xargs basename') ./backup-test.sql.gz
ls -lh ./backup-test.sql.gz
```

### P11.4 Dọn
```bash
kubectl -n forum delete -f k8s/backup-shell.yaml
kubectl -n forum delete job backup-now
```

### P11.5 Xác nhận lịch
```bash
kubectl -n forum get cronjob mysql-backup
```
`Kỳ vọng`: `SCHEDULE = 30 18 * * *`, `SUSPEND = False`.

✅ **Check P11**: backup thủ công tạo được file `.sql.gz` trong PVC; cronjob active.

---

## P12 — Diễn tập mất node (tuỳ chọn, nên làm 1 lần)

> Làm ngoài giờ. Mục tiêu: xác nhận "mất 1 worker = gián đoạn ngắn, không mất dữ liệu".

### P12.1 Ghi nhận vị trí pod
```bash
kubectl -n forum get pods -o wide          # xem mysql-0 và backend-* đang ở worker nào
```

### P12.2 Rút node chứa `mysql-0`
```bash
NODE=$(kubectl -n forum get pod mysql-0 -o jsonpath='{.spec.nodeName}')
kubectl drain "$NODE" --ignore-daemonsets --delete-emptydir-data --force
```
`Kỳ vọng`:
- `frontend` vẫn phục vụ (PDB giữ ≥1; replica ở node khác).
- `mysql-0` và `backend-*` bị evict → `Pending` vài chục giây → `Running` ở node khác;
  Longhorn re-attach volume (còn 2/3 bản sao). Web gián đoạn ~1-3 phút rồi tự hồi.
```bash
kubectl -n forum get pods -o wide -w
```

### P12.3 Kiểm tra dữ liệu nguyên vẹn
Mở lại web → dữ liệu / bài viết còn đủ. Hoặc:
```bash
kubectl -n forum exec mysql-0 -- sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -N -e "SELECT COUNT(*) FROM socialapp.users;"'
```

### P12.4 Đưa node trở lại
```bash
kubectl uncordon "$NODE"
```
`Kỳ vọng`: Longhorn tự rebuild bản sao thứ 3 trên node vừa về (xem Longhorn UI hoặc
`kubectl -n longhorn-system get volumes.longhorn.io -A`).

✅ **Check P12**: web tự hồi sau 1-3 phút, không mất bài/không mất user.

---

## Sau khi P1–P12 xong

Hệ thống đã **chạy + chịu lỗi node + có backup**. Để lên **mức production đầy đủ**
(HTTPS, SealedSecrets, backup off-site, observability, Pod Security, HA backend/DB) làm
tiếp theo [`PRODUCTION.md`](PRODUCTION.md) — mục "Thứ tự đề xuất để gọi là prod".

---

## Phụ lục A — Gỡ / làm lại

```bash
# Gỡ app, GIỮ dữ liệu (PVC ở lại):
kubectl delete -k k8s/

# Gỡ sạch app + toàn bộ dữ liệu (PVC, DB, ảnh upload):
kubectl delete namespace forum

# Gỡ nền tảng (hiếm khi cần):
helm -n ingress-nginx uninstall ingress-nginx
kubectl delete -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml
# Longhorn: theo hướng dẫn uninstall chính thức (cần set deleting-confirmation-flag)
```

Deploy lại sau khi sửa manifest: `kubectl apply -k k8s/` (idempotent).
Lên phiên bản image mới:
```bash
docker build/push ... :v2
cd k8s && kustomize edit set image \
  forum-backend=ghcr.io/$GHCR_USER/forum-backend:v2 \
  forum-frontend=ghcr.io/$GHCR_USER/forum-frontend:v2
cd .. && kubectl apply -k k8s/
kubectl -n forum rollout status deploy/backend
# quay lui:  kubectl -n forum rollout undo deploy/backend
```

---

## Phụ lục B — Sự cố thường gặp

| Triệu chứng | Nguyên nhân & xử lý |
|---|---|
| **PVC `Pending`** mãi | `storageClassName` không khớp (`kubectl get sc`), hoặc Longhorn chưa Ready (P2). `kubectl -n forum describe pvc <tên>` xem Events. |
| **Pod `ImagePullBackOff`** | Sai tên image / chưa push / package Private mà thiếu secret. `kubectl -n forum describe pod <pod>`. Sửa: tạo lại secret `ghcr` (P6.2) hoặc để package Public. |
| **`backend` CrashLoopBackOff** | Sai thông tin DB. `kubectl -n forum logs deploy/backend --previous`. Kiểm tra `secrets.env` `MYSQL_ROOT_PASSWORD` == mật khẩu MySQL đang chạy; `MYSQL_HOST=mysql` trong configmap. Nếu vừa đổi mật khẩu sau khi PVC đã tạo → xem lưu ý trong README. |
| **`backend` không `Ready`** dù `Running` | `:8090/actuator/health/readiness` != UP (thường DB chưa tới — `db` nằm trong nhóm readiness). Xem chi tiết: `kubectl -n forum port-forward deploy/backend 8090:8090` rồi `curl localhost:8090/actuator/health`. Log: `kubectl -n forum logs deploy/backend`. |
| **ingress `EXTERNAL-IP <pending>`** | MetalLB: (a) pool sai subnet so với node → sửa `k8s/platform/metallb-pool.yaml`; (b) `speaker` không chạy (`kubectl -n metallb-system get pods`); (c) kube-proxy `ipvs` mà chưa bật `strictARP` (P1.2). |
| **`curl http://198.18.1.240` không phản hồi** | IP chưa được quảng bá ra LAN (ARP). Kiểm tra máy test cùng L2; `kubectl -n metallb-system logs -l component=speaker`. |
| **404 cho mọi hostname** | `ingressClassName` không khớp controller. `kubectl get ingressclass` (phải có `nginx` default). `kubectl -n forum describe ingress forum`. |
| **Web lên nhưng gọi API lỗi CORS** | `APP_CORS_ALLOWED_ORIGINS` phải **trùng tuyệt đối** scheme+host trình duyệt đang dùng (`http://forum.hipe.id.vn`). Sửa `k8s/backend/configmap.yaml` → `apply -k` → `rollout restart deploy/backend`. |
| **Trình duyệt gọi `api.hipe.id.vn` = `ERR_NAME_NOT_RESOLVED`** | Máy client thiếu bản ghi/hosts cho `api.` và `ws.` (P8). |
| **Chat không realtime** | (a) client không resolve `ws.hipe.id.vn`; (b) ingress thiếu timeout dài — đã set sẵn `proxy-read/send-timeout: 3600` trong `k8s/ingress.yaml`; (c) proxy/firewall giữa client và LB chặn WebSocket → socket.io tự fallback long-polling, vẫn chạy nhưng trễ hơn. |
| **Ảnh upload 404** | `IMAGE_BASE` = `VITE_API_URL + /images/`. Nếu đổi domain mà chưa build lại FE → sai. Build lại image FE với `--build-arg` đúng. |
| **`mysql-0` không lên sau khi mất node** | Longhorn cần đủ node khoẻ để attach. `kubectl -n longhorn-system get pods`; Longhorn UI xem trạng thái volume `data-mysql-0`. |

---

## Ghi chú vận hành nhanh

```bash
# Log
kubectl -n forum logs deploy/backend -f
kubectl -n forum logs deploy/frontend -f

# Vào MySQL
kubectl -n forum exec -it mysql-0 -- mysql -uroot -p socialapp

# Đổi ConfigMap / Secret
#   sửa file -> kubectl apply -k k8s/ -> kubectl -n forum rollout restart deploy/backend

# Xuất DB thủ công
kubectl -n forum exec mysql-0 -- sh -c 'exec mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction --no-tablespaces socialapp' > backup/manual-$(date +%F).sql

# Sao lưu ảnh upload
POD=$(kubectl -n forum get pod -l app.kubernetes.io/component=backend -o name)
kubectl -n forum cp "${POD#pod/}":/app/uploads ./backup/uploads
```
