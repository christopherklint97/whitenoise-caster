# Whitenoise Caster

## Project Overview
Go service that casts looped white noise to Chromecast/Google Home speakers via a mobile-first web UI. Runs on a Raspberry Pi on the home LAN, with Cloudflare Tunnel for public HTTPS access. Audio served directly over LAN to Chromecasts.

## Tech Stack
- **Language**: Go 1.26+
- **Cast library**: github.com/vishen/go-chromecast (application.Application high-level API)
- **Config**: gopkg.in/yaml.v3
- **Web UI**: TypeScript (esbuild bundle) + vanilla HTML/CSS, embedded via `//go:embed`
- **Frontend tooling**: esbuild (bundler), vitest + jsdom (tests)
- **Deployment**: CI-built arm64 image from GHCR, run with Docker Compose on Raspberry Pi + Cloudflare Tunnel (HTTPS)

## Project Structure
```
main.go              — entrypoint, embeds web/, wires everything, graceful shutdown
config/config.go     — YAML config loading + validation
cast/controller.go   — thread-safe Chromecast controller with monitor loop
handlers/api.go      — HTTP routes (Go 1.22+ ServeMux pattern routing)
handlers/api_test.go — unit tests (function-level mocks, httptest.NewRecorder)
handlers/e2e_test.go — E2E tests (stateful mock, httptest.NewServer, real web files)
web/                 — embedded static files (index.html, app.js, manifest.json, icon.png)
web/src/             — TypeScript source files (types, api, ui, timer, main)
web/src/__tests__/   — vitest unit tests for frontend
web/app.js           — esbuild output (gitignored, built by Makefile/Docker/CI)
package.json         — esbuild + vitest devDependencies, build/test scripts
vitest.config.ts     — vitest config (jsdom environment)
config.example.yaml       — example configuration (committed)
config.yaml               — runtime config with credentials (gitignored)
Dockerfile                — multi-stage build (Node.js frontend + Go backend)
docker-compose.yml        — app service; runs whitenoise-caster:latest (tagged by scripts/deploy.sh)
scripts/deploy.sh         — pull the CI image for HEAD, rollback tag, compose up, health wait
Makefile                  — build targets (deploy-prod for production)
docs/deployment.md        — full deployment guide (Raspberry Pi + Cloudflare Tunnel)
.github/workflows/        — CI (tests on PRs; on main also the GHCR image sha-<commit>)
```

## Key Patterns
- **Concurrency**: All Controller state guarded by sync.RWMutex. One cast session at a time.
- **Looping**: monitorLoop goroutine polls every 3s, re-issues Load() on IDLE/FINISHED.
- **Reconnect**: 3 consecutive errors trigger full disconnect/reconnect.
- **Auth**: Basic auth wraps API endpoints but NOT the audio endpoint (Chromecast needs unauthenticated access).
- **Audio serving**: http.ServeContent for Range/byte-range support.
- **Sleep Timer**: Server-side timer goroutine (timerLoop) fires after a user-set duration to stop playback or reduce volume. Timer state rides along in Status struct via 3s polls. Auto-cancelled on Stop/Play/Close via cancelTimerLocked() in stopLocked().

## go-chromecast API (important signatures)
```go
app.Start(addr string, port int) error
app.Load(filenameOrUrl string, startTime int, contentType string, transcode, detach, forceDetach bool) error
app.Pause() error
app.Unpause() error
app.StopMedia() error
app.Close(stopMedia bool) error
app.Status() (*cast.Application, *cast.Media, *cast.Volume)
```

## Commands
- `npm install` — install frontend devDependencies
- `npm run build` — bundle TS → web/app.js via esbuild
- `npm test` — run vitest frontend unit tests
- `make build` — build frontend + Go binary
- `make test` — build frontend + run all Go tests (unit + E2E)
- `make web-test` — run frontend tests only
- `make vet` — lint Go code
- `make run` — build and run with config.yaml
- `make dev` — hot-reload with air (watches Go, TS, HTML)
- `make docker-up` — docker compose up (dev)
- `make deploy-prod` / `./scripts/deploy.sh --wait` — deploy main's CI-built image (`--rollback` undoes)

## Style
- Use log/slog for structured logging
- Keep the single-binary approach — frontend bundled into Go binary via embed
- No frameworks — stdlib HTTP + embedded FS, vanilla HTML/CSS + TypeScript
- Frontend modules: types.ts, api.ts, ui.ts, timer.ts, main.ts (entry point)
