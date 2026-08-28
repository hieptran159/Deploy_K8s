# Flyway migrations

Từ nhánh `k8s` trở đi, **mọi thay đổi schema được viết thành file migration có version**
ở thư mục này, không sửa schema bằng tay và dần bỏ `hibernate.ddl-auto`.

## Quy ước đặt tên

```
V<số>__<mô_tả_ngắn>.sql      ví dụ: V2__add_message_edited_at.sql
```

- Số tăng dần, không trùng, không sửa lại file đã phát hành (Flyway lưu checksum —
  đổi nội dung file cũ sẽ làm `validate` fail). Cần sửa thì thêm `V<n+1>__...`.
- SQL thuần MySQL 8. Mỗi file là một bước tiến hoá schema.

## Cách hoạt động khi khởi động

Spring Boot chạy Flyway **trước** khi Hibernate khởi tạo `EntityManagerFactory`.

| Tình huống | Điều xảy ra |
|---|---|
| DB đã có bảng (do `ddl-auto` cũ), chưa có `flyway_schema_history` | `baseline-on-migrate=true` → Flyway ghi 1 dòng baseline ở **version 1**, **không** chạy `V1__baseline_schema.sql`. Sau đó chạy `V2+`. |
| DB trống (CI, máy mới, không nạp `social/db.sql`) | Flyway vẫn baseline ở version 1 nên `V1` bị bỏ qua → hiện tại schema do `ddl-auto=update` dựng. Khi cắt sang `validate` (xem dưới) sẽ đổi để `V1` chạy thật. |
| Mỗi lần khởi động sau đó | Flyway chỉ chạy các version **lớn hơn** version cao nhất đã ghi. |

`ddl-auto` hiện vẫn để `${JPA_DDL_AUTO:update}` làm **lưới an toàn** cho các DB còn
lệch entity. Flyway và Hibernate cùng bật là trạng thái quá độ có chủ đích.

## Lộ trình bỏ hẳn `ddl-auto` (bước tiếp theo, chưa làm trong commit này)

1. Chạy `scripts/flyway-baseline.sh` trên **một DB thật đã qua `ddl-auto`** để sinh
   lại `V1__baseline_schema.sql` khớp 100% (kiểu cột `datetime(6)`, `varchar` độ dài
   thật, FK, index…). File `V1` hiện tại dựng từ `@Entity` nên có thể lệch vài chi tiết.
2. Khởi động app một lần với `JPA_DDL_AUTO=validate` ở staging. Sửa `V1` (hoặc thêm
   `V2` vá) đến khi `validate` sạch.
3. Đổi mặc định sang `JPA_DDL_AUTO=none`; với DB trống, hạ `baseline-version` (hoặc
   tắt `baseline-on-migrate`) để `V1` thực sự chạy; bỏ mount `social/db.sql` trong
   `docker-compose.yml`, chuyển seed dữ liệu mẫu thành `afterMigrate` script hoặc
   import tay.
4. Trên K8s: chạy migration bằng **Job riêng trước khi rollout** (Helm `pre-upgrade`
   hook / Argo PreSync), đặt `spring.flyway.enabled=false` ở pod ứng dụng.

## Tắt Flyway (khẩn cấp)

`FLYWAY_ENABLED=false` (biến môi trường) — app quay về chỉ dùng `ddl-auto`.
