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
| Pod Security Admission (enforce `restricted`) | 🟡 | thêm label vào `k8s/namespace.yaml`: `pod-security.kubernetes.io/enforce: restricted` sau khi xác nhận pod chạy được |
| Quét image (Trivy) + ký (cosign) + admission (Kyverno/Gatekeeper) | ⚙️ | pipeline CI + policy controller |
| Rotate `JWT_SECRET` / mật khẩu DB khỏi giá trị mặc định commit trong `social/` | 🔴/⚙️ | `secrets.env` đặt giá trị mới; defaults trong `application.properties` chỉ là fallback |
| Rate-limit / WAF ở ingress | 🟡 | annotation `nginx.ingress.kubernetes.io/limit-rps`, ModSecurity add-on |

**Bật Pod Security `restricted`** (sau khi deploy chạy ổn, xác nhận không pod nào vi phạm):
```yaml
# k8s/namespace.yaml -> metadata.labels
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
| **Backend nhiều replica** | 🔴 | cần: Redis cho `RateLimitFilter`; `RedissonStoreFactory` cho netty-socketio; S3/MinIO (hoặc PVC RWX) cho `uploads`. Xong 3 việc → `replicas≥2`, bỏ `strategy: Recreate`, thêm PDB + HPA + `topologySpreadConstraints` |
| **MySQL HA (auto-failover)** | 🟡 | MySQL Operator (InnoDB Cluster) hoặc Bitnami primary-replica; đổi `MYSQL_HOST` trong `backend-config` |
| Graceful shutdown backend | 🔴 | thêm `server.shutdown=graceful` + `spring.lifecycle.timeout-per-shutdown-phase=20s` vào `application.properties`; đặt `terminationGracePeriodSeconds: 30` ở Deployment |
| Health probe chuẩn (Actuator) | 🔴 | thêm `spring-boot-starter-actuator` → probe `/actuator/health/{readiness,liveness}` thay cho `/api-docs` + TCP |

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
| **Metrics ứng dụng** (JVM, HTTP, socket, DB pool) | 🔴 | cần Actuator + Micrometer + `ServiceMonitor` trong `social/` |
| Log tập trung (Loki / ELK) | ⚙️ | helm `loki-stack` / `promtail`; app đã log ra stdout nên chỉ cần thu |
| Tracing (OpenTelemetry) | 🔴 | agent + cấu hình trong `social/` |
| Dashboard Grafana cho namespace forum | ⚙️ | import sau khi có Prometheus |

---

## 5. Vận hành

| Hạng mục | TT | Ở đâu |
|---|---|---|
| GitOps (Argo CD) | 🟡 | `k8s/platform/argocd-application.example.yaml` — **yêu cầu** SealedSecret trước |
| Schema migration bằng Job (bỏ `ddl-auto`) | 🔴 | lộ trình trong `social/src/main/resources/db/migration/README.md`; Job `pre-sync` + `FLYWAY_ENABLED=false` ở pod app |
| Staging / canary | ⚙️ | overlay `k8s/overlays/staging` + Argo Rollouts |
| Resource requests/limits | ✅ | đã đặt cho mọi container (backend không giới hạn CPU cứng thấp — tránh throttle JVM, limit 2) |
| HPA cho frontend | 🟡 | `kubectl -n forum autoscale deploy/frontend --min=2 --max=6 --cpu-percent=70` (cần metrics-server) |
| Cluster autoscaler | ⚙️ | tuỳ nhà cung cấp node |
| Runbook sự cố | ✅ | `k8s/RUNBOOK.md` (P1–P12 + Phụ lục B) |

---

## Thứ tự đề xuất để "gọi là prod"

1. **CNI enforce NetworkPolicy** — xác nhận (`kubectl get pods -n kube-system` có calico/cilium). Nếu Flannel: cân nhắc chuyển Calico hoặc chấp nhận NP không hiệu lực.
2. **HTTPS** — cài cert-manager, tạo Issuer (`k8s/platform/cluster-issuer.example.yaml`), rebuild FE `https://`, bật `spec.tls` trong Ingress.
3. **SealedSecrets** — `k8s/seal-secrets.sh`, bỏ `secretGenerator`.
4. **Backup off-site** — tạo secret S3, apply `backup-offsite.example.yaml` + `longhorn-backuptarget.example.yaml`; chạy thử restore.
5. **Observability** — `kube-prometheus-stack` + `prometheusrule.yaml`; nối Alertmanager tới kênh trực.
6. **Pod Security `restricted`** trên namespace.
7. Rồi mới tới **HA backend** (Redis + object storage ở `social/`) và **MySQL HA**.

Mục 1–6 làm được ngay với repo này + thao tác cụm. Mục 7 cần thay đổi mã nguồn `social/`.
