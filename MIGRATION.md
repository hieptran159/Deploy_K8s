# Chuyển deploy: Docker Compose → Kubernetes

Tài liệu tổng hợp **toàn bộ thay đổi** khi chuyển hệ thống từ `docker-compose.yml` sang
Kubernetes. Đọc file này để nắm bức tranh chung; chi tiết vận hành ở các file được dẫn.

| Tài liệu | Nội dung |
|---|---|
| [`k8s/README.md`](k8s/README.md) | Kiến trúc + bootstrap nền tảng (Longhorn/MetalLB/ingress-nginx) + tham chiếu |
| [`k8s/RUNBOOK.md`](k8s/RUNBOOK.md) | Kịch bản deploy chạy tuần tự P1–P12, check từng bước |
| [`k8s/PRODUCTION.md`](k8s/PRODUCTION.md) | Checklist "chuẩn prod": ✅ đã làm / 🟡 template / 🔴 cần `social/` / ⚙️ cần cụm |
| [`DEPLOY.md`](DEPLOY.md) | Bản Docker Compose (KHÔNG đổi — vẫn dùng được) |

---

## 1. Nguyên tắc

- **Docker Compose không bị đụng.** `docker-compose.yml`, cách build, cổng — nguyên vẹn.
- **Mọi thay đổi mã `social/` đều opt-in**, mặc định giữ hành vi cũ (1 instance). 72 unit
  test vẫn xanh; jar build OK.
- Cụm đích: **bare-metal 3 control-plane (8/16/80) + 3 worker (4/8/80)**, domain `hipe.id.vn`,
  IP LoadBalancer `198.18.1.240` (MetalLB). Mặc định chạy **HTTP** (dải `198.18.0.0/15`
  không định tuyến công khai → Let's Encrypt HTTP-01 bất khả).

---

## 2. Các commit (8, `b415d82` → `3b7838e`)

| Commit | Nội dung |
|---|---|
| `b415d82` | Bộ manifest kustomize gốc (namespace, mysql StatefulSet + backup CronJob, backend, frontend, ingress 3 hostname, secretGenerator) |
| `1cd94ac` | `k8s/RUNBOOK.md` — kịch bản deploy P1–P12 |
| `ddb943e` | Siết bảo mật: `securityContext` non-root toàn bộ workload, `NetworkPolicy` default-deny, `PriorityClass` |
| `e59e085` | Template cần creds: HTTPS (cluster-issuer), backup off-site, Prometheus rules, Argo CD, SealedSecrets script + `PRODUCTION.md` |
| `08ba829` | **`social/` sẵn sàng K8s**: Actuator + graceful shutdown + Redis rate-limiter + netty-socketio Redisson store (opt-in) |
| `3d7542a` | Actuator probes trong manifest + overlay HA (`k8s/overlays/ha/`: Redis, 3 replica, HPA, PDB) |
| `c240341` | Pod Security `warn/audit=restricted`, frontend HPA + graceful drain |
| `3b7838e` | CI/CD (GitHub Actions), Dockerfile hardening, ResourceQuota, migration Job, dependabot |

---

## 3. Kiến trúc K8s

```
                    Người dùng (LAN)  →  198.18.1.240 (MetalLB)
                                 │
                    ┌────────────▼────────────┐
                    │ ingress-nginx (2 replica)│
                    └────────────┬────────────┘
   forum.hipe.id.vn        api.hipe.id.vn        ws.hipe.id.vn
          │                      │                     │
   Service frontend:80    Service backend:8081   Service backend:8082   (+ :8090 Actuator, nội bộ)
          │                      │
   Deployment frontend     Deployment backend
   nginx tĩnh non-root     1 replica (base) / 3 replica (overlay HA)
   :8080, 2 replica        initContainer chờ mysql:3306
   antiAffinity + PDB + HPA  probes → /actuator/health/*
          │                      │ jdbc
          │             Service mysql (headless)
          │                      │
          │             StatefulSet mysql (1)  ── PVC data 10Gi (Longhorn ×3)
          │                      │
          │             CronJob mysql-backup ── PVC mysql-backup 10Gi (mysqldump/ngày, giữ 14)
          │
   PVC backend-uploads 5Gi (RWO base / RWX overlay HA) → backend:/app/uploads

   ConfigMap backend-config   ·  Secret forum-secrets  ·  Secret ghcr (pull image)
   NetworkPolicy (default-deny ingress)  ·  PriorityClass forum-high
   ResourceQuota + LimitRange (ns forum)
```

### Đối chiếu Compose ↔ K8s

| docker-compose | Kubernetes |
|---|---|
| `db` + volume `mysql-data` | `StatefulSet/mysql` + `Service/mysql` headless + PVC `data` (Longhorn ×3) |
| *(không có)* | `CronJob/mysql-backup` + PVC `mysql-backup` (mysqldump/ngày, kiểm `gzip -t`, giữ 14) |
| `backend` + volume `uploads` | `Deployment/backend` + `Service` (8081/8082/8090) + PVC `backend-uploads` |
| `frontend` | `Deployment/frontend` (nginx non-root :8080) + `Service` + `PDB` + `HPA` |
| block `environment` | `ConfigMap/backend-config` (thường) + `Secret/forum-secrets` (bí mật, `secretGenerator` ← `k8s/secrets.env` gitignored) |
| publish cổng | `Ingress/forum` 3 hostname → LoadBalancer (MetalLB) → ingress-nginx |
| mount `db.sql` initdb | *bỏ* — backend `JPA_DDL_AUTO=update` tự dựng schema trên DB trống |
| healthcheck + `depends_on` | `initContainer` chờ TCP + `startup`/`readiness`/`liveness` → `:8090/actuator/health/*` |

---

## 4. Thay đổi trong `social/` (mã backend)

**Tất cả opt-in — mặc định = hành vi cũ. Bật khi chạy nhiều replica.**

### 4.1 Actuator + probe chuẩn + tắt máy êm  (`08ba829`)
- `pom.xml`: `spring-boot-starter-actuator`, `micrometer-registry-prometheus`.
- `application.properties`:
  - `management.server.port=8090` — cổng quản trị **riêng**, KHÔNG expose qua Ingress.
  - Endpoints: `health,info,prometheus`; `health.probes.enabled=true`;
    nhóm readiness = `readinessState,db`.
  - `management.health.redis.enabled=false` (mặc định) — bật khi thực dùng Redis, nếu
    không `/health/readiness` sẽ DOWN vì không có Redis.
  - `server.shutdown=graceful` + `spring.lifecycle.timeout-per-shutdown-phase=25s`.

### 4.2 Rate limiter đa-instance  (`08ba829`)
- Mới: `security/RateLimitStore` (interface), `InMemoryRateLimitStore`
  (`@ConditionalOnProperty app.ratelimit.backend=memory`, **mặc định**),
  `RedisRateLimitStore` (`=redis`, `INCR`/`EXPIRE`, **fail-open** khi Redis lỗi).
- `RateLimitFilter` uỷ việc đếm cho `RateLimitStore`; `new RateLimitFilter()` (test dùng)
  vẫn mặc định in-memory → `RateLimitFilterTest` không đổi.
- Bật: `RATELIMIT_BACKEND=redis` + `SPRING_DATA_REDIS_HOST`.

### 4.3 Socket (netty-socketio) đa-instance  (`08ba829`)
- `pom.xml`: `org.redisson:redisson:3.27.2`.
- `config/SocketIOConfig`: tạo `RedissonStoreFactory` khi `app.socket.store=redisson`
  (bean `RedissonClient` `@ConditionalOnProperty`, opt-in) → phòng chat/broadcast/session
  đồng bộ qua Redis pub-sub.
- `socket/SocketService.sendSocketMessage`/`broadcastExcept`: đổi vòng lặp client thủ công
  sang `roomOps.sendEvent(event, excludedClient, data)` — **tương đương** khi 1 instance,
  publish cross-instance khi có store.
- Presence: mới `socket/PresenceRegistry` (interface) + `InMemoryPresenceRegistry`
  (mặc định, chính là map `lastSeen` cũ) + `RedisPresenceRegistry` (`presence:<uid>` TTL 45s).
  `SocketModule` dùng registry thay cho map nội bộ.
- Bật: `SOCKET_STORE=redisson` + `SPRING_DATA_REDIS_HOST`.
- ⚠️ Đường Redis (4.2) và redisson (4.3) mới ở mức **compile + 72 unit test**. Cần
  **load-test staging** trước khi bật cùng `replicas>1`.

### 4.4 Dockerfile  (`3b7838e`)
- `social/Dockerfile`: build (JDK, `dependency:go-offline` cache) → runtime
  **`eclipse-temurin:17-jre-jammy`** (nhẹ hơn JDK ~150MB), user **`app` uid 1000**
  (khớp `securityContext.runAsUser` của k8s), `/app/uploads` tạo sẵn owned 1000 nên
  volume Docker (compose) và PVC (k8s) đều ghi được. `EXPOSE 8081 8082 8090`.
- `forum_fe/Dockerfile`: `node:18` → `node:20-alpine`, `npm ci`.

> `social/src/main/resources/db/migration/README.md` (đã có sẵn từ trước) — lộ trình bỏ
> `hibernate.ddl-auto`. Chưa cutover; `k8s/migrate/` là scaffolding cho việc đó.

---

## 5. File mới trong `k8s/`

### Base (`kubectl apply -k k8s/`)
```
k8s/
  kustomization.yaml            namespace: forum, image GHCR :v1, secretGenerator
  namespace.yaml                + Pod Security warn/audit = restricted
  priorityclass.yaml            forum-high (mysql + backend)
  resourcequota.yaml            LimitRange + ResourceQuota cho ns
  networkpolicy.yaml            default-deny ingress + allow tối thiểu
  ingress.yaml                  3 hostname → frontend / backend:8081 / backend:8082
  mysql/{service,statefulset,backup-pvc,backup-cronjob}.yaml
  backend/{configmap,pvc-uploads,deployment,service}.yaml
  frontend/{nginx-config,deployment,service,pdb,hpa}.yaml
```
Điểm bảo mật: mọi pod non-root + `seccompProfile: RuntimeDefault` + drop ALL caps +
`allowPrivilegeEscalation:false`; backend/frontend/cronjob `readOnlyRootFilesystem` +
emptyDir scratch (mysql miễn — dễ vỡ tầng DB). Frontend chạy nginx **cổng 8080** qua
`ConfigMap/frontend-nginx` (Service vẫn 80 → Ingress không đổi).

### Overlay HA — opt-in (`kubectl apply -k k8s/overlays/ha/` + `kubectl patch`)
```
k8s/overlays/ha/
  kustomization.yaml            resource THÊM: redis + pdb + hpa + netpol
  redis.yaml                    Redis 1 pod non-root + PVC 1Gi + Service
  redis-networkpolicy.yaml      backend → redis:6379
  backend-pdb.yaml              minAvailable 2
  backend-hpa.yaml              3 → 8, CPU 70%
  backend-ha-patch.yaml         kubectl patch: 3 replica, RollingUpdate, topologySpread,
                                env RATELIMIT_BACKEND=redis / SOCKET_STORE=redisson / ...
  uploads-rwx-patch.yaml        PVC ảnh → ReadWriteMany (Longhorn share-manager)
```

### Migration — opt-in (`k8s/migrate/`)
`gen-migration-cm.sh` (sinh `migration-cm.yaml` từ `social/.../db/migration/*.sql`),
`migrate-job.yaml` (Job `flyway/flyway` chạy `migrate` với baseline v1), `README.md` (cutover).

### Template cần creds/hạ tầng (`*.example.yaml`, apply riêng)
```
k8s/platform/
  metallb-pool.yaml                    dải IP 198.18.1.240-250
  cluster-issuer.example.yaml          cert-manager: DNS-01 (Cloudflare) | CA nội bộ
  longhorn-backuptarget.example.yaml   Longhorn backup ra S3 + RecurringJob
  argocd-application.example.yaml      Argo CD theo dõi k8s/
  monitoring/prometheusrule.yaml       cảnh báo ns forum (crashloop, PVC đầy, backup fail...)
  monitoring/servicemonitor.yaml       scrape :8090/actuator/prometheus
k8s/mysql/backup-offsite.example.yaml  CronJob mc mirror PVC backup → S3/MinIO
k8s/seal-secrets.sh                    secrets.env → SealedSecret (thay secretGenerator)
```

### Helper / thủ công
`k8s/seed-db.sh` (nạp dump), `k8s/backup-shell.yaml` (xem PVC backup),
`k8s/secrets.env.example` (→ `k8s/secrets.env`, **gitignored**).

---

## 6. CI/CD & khác (`3b7838e`)

- `.github/workflows/ci.yml` — PR/push: backend unit test (`*Test`), `kustomize build`
  base + `overlays/ha`, YAML parse, frontend `npm run build`.
- `.github/workflows/release.yml` — tag `v*`: buildx push `ghcr.io/hieptran159/forum-{backend,
  frontend}` (semver + `latest`) + Trivy scan (báo cáo). FE URL từ repo vars
  `PUBLIC_API_URL` / `PUBLIC_SOCKET_URL` (mặc định `http://api|ws.hipe.id.vn`).
- `.github/dependabot.yml` — maven `/social`, npm `/forum_fe`, github-actions, docker.
- Xoá `.github/workflows/jekyll-gh-pages.yml` (cruft template).

---

## 7. Đã kiểm chứng

| Kiểm tra | Kết quả |
|---|---|
| `./mvnw test -Dtest='*Test'` (72 unit test, không cần MySQL) | **72/72 pass** |
| `./mvnw package -DskipTests` | jar OK |
| `kustomize build k8s/` | **23 resource**, không lỗi |
| `kustomize build k8s/overlays/ha/` | **6 resource**, không lỗi |
| YAML parse toàn bộ `k8s/**` + `.github/**` | sạch |
| Render: securityContext / probe / port / PVC / HPA / PSS / NetworkPolicy | đúng |

**Chưa kiểm được ở đây** (không có Docker / cluster / Redis): `docker build`, deploy thật,
đường Redis rate-limit + redisson socket khi chạy nhiều pod.

---

## 8. Triển khai

Theo [`k8s/RUNBOOK.md`](k8s/RUNBOOK.md):

1. **Phần A** (1 lần): `open-iscsi` mọi worker → cài **Longhorn**, **MetalLB** +
   `k8s/platform/metallb-pool.yaml`, **ingress-nginx** (ghim `198.18.1.240`).
2. **Phần B**: build/push 2 image lên GHCR (FE với `--build-arg VITE_API_URL=http://api.hipe.id.vn`,
   `VITE_SOCKET_URL=http://ws.hipe.id.vn`); tạo secret `ghcr`.
3. **Phần C**: `cp k8s/secrets.env.example k8s/secrets.env` (điền mật khẩu) → `kubectl apply -k k8s/`.
4. **Phần D**: 3 bản ghi A `forum|api|ws.hipe.id.vn → 198.18.1.240`.
5. **Phần E–P12**: nạp dữ liệu, kiểm backup, diễn tập mất node.

Bật HA (sau khi load-test staging): `kubectl apply -k k8s/overlays/ha/` + `kubectl patch`
theo hướng dẫn trong overlay.

---

## 9. Còn lại (KHÔNG làm được trong repo — cần cụm/creds của bạn)

| Việc | Chặn ở đâu |
|---|---|
| Cài cert-manager / kube-prometheus-stack / sealed-secrets / Argo CD / Loki | helm vào cụm (template đã sẵn) |
| **HTTPS** thật | API token DNS provider `hipe.id.vn` (198.18 không public → không HTTP-01) |
| **Bật `overlays/ha`** | load-test staging (code xong, chưa verify multi-pod) |
| **MySQL HA** (Operator / primary-replica) | dựng thêm hạ tầng DB |
| **Cutover bỏ `ddl-auto`** | vòng `validate` trên DB staging thật |
| etcd encryption-at-rest / Kyverno / cosign | thao tác control-plane / CI runner |
| Đổi Pod Security `warn`→`enforce` | sau khi deploy sạch, xác nhận không pod nào vi phạm |
