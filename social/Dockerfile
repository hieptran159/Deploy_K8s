# ---- build: cần JDK để biên dịch ----
FROM eclipse-temurin:22-jdk-jammy AS build
WORKDIR /workspace/app

# Lớp phụ thuộc riêng để cache: đổi src không phải tải lại Maven deps
COPY mvnw .
COPY .mvn .mvn
COPY pom.xml .
RUN chmod +x mvnw && ./mvnw -q -B dependency:go-offline

COPY src src
RUN ./mvnw -q -B -DskipTests clean package

# ---- runtime: JRE (nhẹ hơn JDK ~150MB), chạy non-root ----
FROM eclipse-temurin:22-jre-jammy
WORKDIR /app

# user "app" uid 1000 — khớp securityContext.runAsUser trong k8s; /app/uploads owned 1000
# để volume Docker (compose) và PVC (k8s) đều ghi được.
RUN groupadd -g 1000 app && useradd -u 1000 -g app -s /usr/sbin/nologin -M app \
    && mkdir -p /app/uploads && chown -R app:app /app

COPY --from=build --chown=app:app /workspace/app/target/*.jar app.jar

USER app
# 8081 REST · 8082 Socket.IO · 8090 Actuator (health/metrics)
EXPOSE 8081 8082 8090
ENTRYPOINT ["java","-jar","/app/app.jar"]
