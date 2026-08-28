# DB migration bằng Job (bỏ dần `hibernate.ddl-auto`)

Hiện tại app tự chạy Flyway lúc khởi động (`FLYWAY_ENABLED=true`) + `ddl-auto=update` làm
lưới an toàn. Với nhiều replica, nên tách migration thành **một Job chạy trước rollout**
và tắt cả Flyway lẫn ddl-auto ở pod app.

## File

| File | Vai trò |
|---|---|
| `gen-migration-cm.sh` | Sinh `migration-cm.yaml` từ `social/src/main/resources/db/migration/*.sql` |
| `migration-cm.yaml` | ConfigMap `flyway-migrations` (TỰ SINH — chạy lại khi thêm `V2+`) |
| `migrate-job.yaml` | Job `flyway/flyway` chạy `migrate` với `-baselineOnMigrate -baselineVersion=1` |

## Chạy một lần (trước mỗi lần deploy có đổi schema)

```bash
./k8s/migrate/gen-migration-cm.sh
kubectl -n forum apply -f k8s/migrate/migration-cm.yaml
kubectl -n forum apply -f k8s/migrate/migrate-job.yaml
kubectl -n forum wait --for=condition=complete job/flyway-migrate --timeout=300s
kubectl -n forum logs job/flyway-migrate
```

## Cutover bỏ `ddl-auto` (theo `social/src/main/resources/db/migration/README.md`)

1. Trên **staging** đã qua `ddl-auto`: `scripts/flyway-baseline.sh` sinh lại
   `V1__baseline_schema.sql` khớp 100% schema thật.
2. Khởi động app staging với `JPA_DDL_AUTO=validate`. Sửa `V1` (hoặc thêm `V2` vá) đến khi
   `validate` sạch. `gen-migration-cm.sh` lại.
3. Đổi mặc định pod app: `FLYWAY_ENABLED=false` + `JPA_DDL_AUTO=none` (sửa
   `k8s/backend/configmap.yaml`). Từ đây **luôn** chạy `migrate-job` trước khi rollout.
4. GitOps: gắn `migrate-job.yaml` làm Helm `pre-upgrade` hook hoặc Argo CD PreSync wave.

> Job dùng Secret `forum-secrets/MYSQL_ROOT_PASSWORD`. NetworkPolicy base đã cho
> `component: db-migrate` → `mysql:3306`.
