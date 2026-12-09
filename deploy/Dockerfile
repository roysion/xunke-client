# syntax=docker/dockerfile:1
# 多阶段：Rust 编评分 CLI → Node 运行时

FROM rust:1-bookworm AS rust
WORKDIR /src
COPY core ./core
COPY docs ./docs
RUN cargo build --release -p xunke-score-cli

FROM node:22-bookworm-slim
# ffmpeg 用于信号质量探测（黑屏判定），openssl 用于自签证书
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg openssl ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY server/bff/package.json ./
COPY server/bff/src ./src
COPY docs/rubric ./rubric
COPY --from=rust /src/core/target/release/xunke-score /usr/local/bin/xunke-score

ENV RUBRIC_PATH=/app/rubric/liuwei-v1.json \
    BFF_PORT_HTTP=8080 \
    BFF_ENABLE_HTTP=1

EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
  CMD node -e "fetch('http://127.0.0.1:8080/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node", "src/server.mjs"]
