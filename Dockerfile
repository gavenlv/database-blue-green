# syntax=docker/dockerfile:1.7

# ---------- frontend ----------
FROM node:22-alpine AS frontend
WORKDIR /workspace/frontend
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY frontend/ ./
RUN npm run build

# ---------- backend ----------
FROM maven:3.9-eclipse-temurin-25 AS build
WORKDIR /workspace
# 保持与仓库一致的目录结构：pom 里的 ../migrations 与 ../frontend/dist 才能解析
COPY backend/pom.xml ./backend/pom.xml
RUN mvn -B -q -f backend/pom.xml -DskipTests dependency:go-offline
COPY backend/src ./backend/src
COPY migrations ./migrations
COPY --from=frontend /workspace/frontend/dist ./frontend/dist
RUN mvn -B -q -f backend/pom.xml -DskipTests package

# ---------- runtime ----------
FROM eclipse-temurin:25-jre AS runtime
WORKDIR /app
RUN groupadd --system --gid 10001 app \
    && useradd --system --uid 10001 --gid app --home-dir /app --shell /usr/sbin/nologin app
COPY --from=build /workspace/backend/target/bluegreen-sync-service.jar /app/app.jar
USER 10001
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
