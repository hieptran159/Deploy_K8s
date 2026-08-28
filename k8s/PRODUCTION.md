# Checklist "chuẩn prod" cho deploy K8s

Trạng thái từng hạng mục để đưa hệ thống lên mức production. Ký hiệu:

- ✅ **Xong** — đã nằm trong `k8s/` (áp dụng bằng `kubectl apply -k k8s/`)
- 🟡 **Có template** — file `*.example.yaml` / script sẵn sàng, cần điền creds/hạ tầng rồi apply riêng
- 🔴 **Cần sửa `social/`** — phải thay đổi mã nguồn backend, ngoài phạm vi repo deploy
- ⚙️ **Cần nền tảng cụm** — thao tác mức cluster/OS, ngoài repo

---

## 1. Bảo mật

| Hạng mục | TT | Ở đâu |
|---|---|---|
| securityContext: non-root, drop ALL caps, seccomp RuntimeDefault, no-priv-escalation | ✅ | mọi Deployment/StatefulSet/CronJob trong `k8s/` |
| readOnlyRootFilesystem (backend, frontend, cronjob) | ✅ | `k8s/backend/deployment.yaml`, `k8s/frontend/deployment.yaml`, `k8s/mysql/backup-cronjob.yaml` |
| Frontend nginx chạy non-root cổng 8080 | ✅ | `k8s/frontend/nginx-config.yaml` + deployment |
| NetworkPolicy default-deny ingress + allow tối thiểu | ✅ | `k8s/networkpolicy.yaml` — **cần CNI thực thi** (Calico/Cilium/Antrea) |
| PriorityClass cho tầng dữ liệu | ✅ | `k8s/priorityclass.yaml` |
| TLS/HTTPS (cert-manager) | 🟡 | `k8s/platform/cluster-issuer.example.yaml` + toggle trong `k8s/ingress.yaml` + rebuild FE `https://` |
| Secret không để plaintext (SealedSecrets) | 🟡 | `k8s/seal-secrets.sh` — cài controller, chạy script, sửa `kustomization.yaml` |
| etcd encryption-at-rest | ⚙️ | `EncryptionConfiguration` trên API server |
| Pod Security Admission — `warn`+`audit`=`restricted` | ✅ | `k8s/namespace.yaml` (chưa CHẶN). Đổi sang `enforce` sau khi deploy sạch (dưới) |
| Quét image (Trivy) | ✅ | `.github/workflows/release.yml` (báo cáo, chưa chặn). Ký cosign + admission Kyverno: ⚙️ |
| Rotate `JWT_SECRET` / mật khẩu DB khỏi giá trị mặc định commit trong `social/` | 🔴/⚙️ | `secrets.env` đặt giá trị mới; defaults trong `application.properties` chỉ là fallback |
| Rate-limit / WAF ở ingress | 🟡 | annotation `nginx.ingress.kubernetes.io/limit-rps`, ModSecurity add-on |

**Chuyển Pod Security sang CHẶN** (sau khi deploy sạch — `kubectl get events -n forum | grep -i
PodSecurity` không có cảnh báo): thêm vào `k8s/namespace.yaml` `metadata.labels`:
```yaml
pod-security.kubernetes.io/enforce: restricted
pod-security.kubernetes.io/enforce-version: latest
```

---

## 2. Tính sẵn sàng cao (HA)

| Hạng mục | TT | Ghi chú |
|---|---|---|
| Frontend nhiều replica + antiAffinity + PDB | ✅ | `k8s/frontend/` |
| Longhorn 3 bản sao (dữ liệu sống sót mất 1 node) | ✅ | StorageClass `longhorn` |
| ingress-nginx 2 replica + MetalLB L2 failover | ✅ | `k8s/README.md` Phần A3 |
| **Backend nhiều replica** | 🟡 | Code ĐÃ xong (opt-in): `RateLimitStore` redis (`RATELIMIT_BACKEND=redis`), netty-socketio `RedissonStoreFactory` + `PresenceRegistry` redis (`SOCKET_STORE=redisson`). Overlay `k8s/overlays/ha/` = Redis + backend 3 replica + RollingUpdate + PDB + HPA + topologySpread + PVC ảnh RWX. **Cần load-test staging** trước khi bật (đường Redis/redisson mới ở mức compile + 72 unit test) |
| **MySQL HA (auto-failover)** | 🟡 | MySQL Operator (InnoDB Cluster) hoặc Bitnami primary-replica; đổi `MYSQL_HOST` trong `backend-config` |
| Graceful shutdown backend | ✅ | `social/`: `server.shutdown=graceful` + `timeout-per-shutdown-phase=25s`; `k8s/backend/deployment.yaml`: `terminationGracePeriodSeconds: 40` |
| Health probe chuẩn (Actuator) | ✅ | `social/`: `spring-boot-starter-actuator`, management port **8090** (không expose Ingress); `k8s/backend`: startup/readiness/liveness → `/actuator/health/{readiness,liveness}` |

---

## 3. Sao lưu & khôi phục

| Hạng mục | TT | Ở đâu |
|---|---|---|
| mysqldump định kỳ (giữ 14, kiểm tra toàn vẹn) | ✅ | `k8s/mysql/backup-cronjob.yaml` |
| Backup **off-site** (S3/MinIO ngoài cụm) | 🟡 | `k8s/mysql/backup-offsite.example.yaml` (mc mirror) |
| Longhorn volume backup off-site | 🟡 | `k8s/platform/longhorn-backuptarget.example.yaml` |
| Sao lưu ảnh upload | ✅ (thủ công) | `k8s/README.md` Phần E; nên thêm vào CronJob off-site |
| **Restore drill** định kỳ | ⚙️ | quy trình trong `k8s/RUNBOOK.md` P11–P12; nên tự động 1 lần/tháng vào cụm staging |
| etcd backup (control-plane) | ⚙️ | `etcdctl snapshot save` theo lịch |

---

## 4. Quan sát (observability)

| Hạng mục | TT | Ở đâu |
|---|---|---|
| Metrics cụm/node/pod + Alertmanager | 🟡 | helm `kube-prometheus-stack` (doc trong `prometheusrule.yaml`) |
| Cảnh báo: crashloop, pod not ready, PVC đầy, backup fail/missing, cert sắp hết hạn, MySQL down | 🟡 | `k8s/platform/monitoring/prometheusrule.yaml` |
| **Metrics ứng dụng** (JVM, HTTP, DB pool) | 🟡 | `social/` ĐÃ có `micrometer-registry-prometheus` → `:8090/actuator/prometheus`. Apply `k8s/platform/monitoring/servicemonitor.yaml` (cần Prometheus Operator) |
| Log tập trung (Loki / ELK) | ⚙️ | helm `loki-stack` / `promtail`; app đã log ra stdout nên chỉ cần thu |
| Tracing (OpenTelemetry) | 🔴 | `social/`: thêm `micrometer-tracing-bridge-otel` + `opentelemetry-exporter-otlp`, đặt `management.otlp.tracing.endpoint` = collector. (Chưa thêm — dependency nằm im nếu không có collector; làm khi dựng Tempo/Jaeger.) |
| Dashboard Grafana cho namespace forum | ⚙️ | import sau khi có Prometheus |

---

## 5. Vận hành

| Hạng mục | TT | Ở đâu |
|---|---|---|
| CI (test + kustomize build + FE build) | ✅ | `.github/workflows/ci.yml` |
| Release image lên GHCR khi tag `v*` (+ Trivy scan) | ✅ | `.github/workflows/release.yml` (đặt Repo vars `PUBLIC_API_URL`/`PUBLIC_SOCKET_URL` nếu domain khác) |
| Dependabot (maven/npm/actions/docker) | ✅ | `.github/dependabot.yml` |
| Image chạy non-root, JRE (nhẹ) | ✅ | `social/Dockerfile` (JRE 17 + user `app` uid 1000); FE non-root ở tầng k8s |
| ResourceQuota + LimitRange cho ns | ✅ | `k8s/resourcequota.yaml` |
| GitOps (Argo CD) | 🟡 | `k8s/platform/argocd-application.example.yaml` — **yêu cầu** SealedSecret trước |
| Schema migration bằng Job (bỏ `ddl-auto`) | 🟡 | `k8s/migrate/` (Job Flyway + ConfigMap + `gen-migration-cm.sh`). Cutover cần vòng `validate` ở staging — xem `k8s/migrate/README.md` |
| Staging / canary | ⚙️ | overlay `k8s/overlays/staging` + Argo Rollouts |
| Resource requests/limits | ✅ | mọi container (backend limit CPU 2 — tránh throttle JVM); + LimitRange điền mặc định |
| HPA cho backend | ✅ (overlay) | `k8s/overlays/ha/backend-hpa.yaml` (3→8, CPU 70%, cần metrics-server) |
| HPA cho frontend | ✅ | `k8s/frontend/hpa.yaml` (2→6, CPU 75%; nằm im nếu chưa có metrics-server) |
| Rút pod êm (graceful drain) | ✅ | backend `server.shutdown=graceful`; frontend `preStop: sleep 5; nginx -s quit` |
| Cluster autoscaler | ⚙️ | tuỳ nhà cung cấp node |
| Runbook sự cố | ✅ | `k8s/RUNBOOK.md` (P1–P12 + Phụ lục B) |

---

## Thứ tự đề xuất để "gọi là prod"

0. **CI** — bật GitHub Actions (`ci.yml` chạy sẵn khi PR). Tạo Repo vars
   `PUBLIC_API_URL`/`PUBLIC_SOCKET_URL` nếu domain khác `hipe.id.vn`, rồi `git tag v1.0.0 &&
   git push --tags` để `release.yml` build/push image lên GHCR.
1. **CNI enforce NetworkPolicy** — xác nhận (`kubectl get pods -n kube-system` có calico/cilium). Nếu Flannel: cân nhắc chuyển Calico hoặc chấp nhận NP không hiệu lực.
2. **HTTPS** — cài cert-manager, tạo Issuer (`k8s/platform/cluster-issuer.example.yaml`), rebuild FE `https://`, bật `spec.tls` trong Ingress.
3. **SealedSecrets** — `k8s/seal-secrets.sh`, bỏ `secretGenerator`.
4. **Backup off-site** — tạo secret S3, apply `backup-offsite.example.yaml` + `longhorn-backuptarget.example.yaml`; chạy thử restore.
5. **Observability** — `kube-prometheus-stack` + `prometheusrule.yaml` + `servicemonitor.yaml`; nối Alertmanager tới kênh trực.
6. **Pod Security `restricted`** — đổi `warn/audit` → `enforce` trong `k8s/namespace.yaml` sau khi deploy sạch.
7. **HA backend** — build lại image backend (đã có code), dựng staging, `kubectl apply -k k8s/overlays/ha/`
   + `kubectl patch` (xem overlay), load-test (đăng nhập dồn dập kiểm rate-limit dùng chung; 2 client
   trên 2 pod khác nhau chat + presence realtime). Xanh thì mới lên prod.
8. **Schema**: chuyển sang `k8s/migrate/` + `FLYWAY_ENABLED=false`/`JPA_DDL_AUTO=none` (cần vòng
   `validate` staging — `k8s/migrate/README.md`).
9. **MySQL HA** — MySQL Operator / Bitnami; đổi `MYSQL_HOST`.

Mục 0–6, 8 làm được với repo này + thao tác cụm. Mục 7 dùng `k8s/overlays/ha/` (code `social/`
đã sẵn, opt-in). Mục 9 cần dựng thêm hạ tầng DB.
