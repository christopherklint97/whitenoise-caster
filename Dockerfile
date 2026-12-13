# Built by CI (.github/workflows/ci.yml) and pushed as ghcr.io/<owner>/whitenoise-caster:sha-<commit>;
# scripts/deploy.sh pulls it. Dependencies are installed before the source is copied so the
# dependency layers survive source-only changes.
FROM node:22-alpine AS frontend

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

COPY web/src/ web/src/
RUN npm run build

FROM golang:1.26-alpine AS builder

WORKDIR /app

COPY go.mod go.sum ./
RUN go mod download

COPY . .
COPY --from=frontend /app/web/app.js web/app.js
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o whitenoise-caster .

FROM alpine:3.25

RUN apk --no-cache add ca-certificates tzdata

WORKDIR /app

COPY --from=builder /app/whitenoise-caster .

EXPOSE 8080

# GET / serves the embedded web UI without auth (assumes the default listen_addr :8080).
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/ || exit 1

ENTRYPOINT ["./whitenoise-caster"]
CMD ["-config", "config.yaml"]
