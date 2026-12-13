#!/usr/bin/env bash
# Deploy the CI-built image of the current main commit on this host. Nothing is built here.
#
#   ./scripts/deploy.sh               git pull, deploy origin/main's green image
#   ./scripts/deploy.sh --wait        same, but wait (up to 20 min) for CI to publish it
#   ./scripts/deploy.sh --no-pull     deploy the checked-out HEAD without git pull
#   ./scripts/deploy.sh --rollback [tag]   put a rollback image back (default: newest)
#
# Steps: git pull → find ghcr.io/<owner>/<repo>:sha-<HEAD> (CI publishes it only when the tests
# passed) → pull it → tag the running image whitenoise-caster:rollback-deploy-<time> → tag the
# new one whitenoise-caster:latest → docker compose up -d → wait for the web UI to answer.
# No database snapshot: the server stores nothing (config.yaml and the MP3 are read-only mounts).
# One-time: `docker login ghcr.io` with a token that can read packages.
set -euo pipefail
cd "$(dirname "$0")/.."

# ghcr.io/<owner>/<repo> from the origin remote (override with WHITENOISE_IMAGE).
origin=$(git remote get-url origin 2>/dev/null || true)
slug=$(printf '%s' "$origin" | sed -E 's#^.*github\.com[:/]##; s#\.git$##' | tr '[:upper:]' '[:lower:]')
REPO=${WHITENOISE_IMAGE:-ghcr.io/$slug}
[ -n "${WHITENOISE_IMAGE:-}" ] || [ -n "$slug" ] || {
	echo "deploy: no origin remote; set WHITENOISE_IMAGE=ghcr.io/<owner>/<repo>" >&2
	exit 1
}
NAME=whitenoise-caster
LOCAL=$NAME:latest
SERVICE=app
# Compose's default name (project whitenoise-caster, service app).
CONTAINER=whitenoise-caster-app-1
# GET / serves the embedded web UI without auth.
HEALTH_URL=${WHITENOISE_HEALTH_URL:-http://127.0.0.1:8080/}
KEEP_ROLLBACKS=5

wait_ci=0 git_pull=1 rollback=""
while [ $# -gt 0 ]; do
	case "$1" in
	--wait) wait_ci=1 ;;
	--no-pull) git_pull=0 ;;
	--rollback)
		rollback=latest-rollback
		case "${2:-}" in "" | -*) ;; *) rollback=$2; shift ;; esac
		;;
	-h | --help) sed -n '2,13p' "$0"; exit 0 ;;
	*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
	shift
done

say() { printf '\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\033[31mdeploy: %s\033[0m\n' "$*" >&2; exit 1; }

# Production runs from the main checkout; a worktree would get its own compose project.
[ "$(git rev-parse --git-dir)" = "$(git rev-parse --git-common-dir)" ] || die "run from the main checkout, not a worktree"
[ -f config.yaml ] || die "config.yaml missing: not the production checkout?"

health() {
	say "waiting for $HEALTH_URL"
	for _ in $(seq 1 60); do
		if curl -sf --max-time 3 -o /dev/null "$HEALTH_URL"; then
			echo "healthy"
			return 0
		fi
		sleep 2
	done
	docker logs --tail 30 "$CONTAINER" >&2 || true
	return 1
}

up() {
	docker compose up -d --no-build --pull never "$SERVICE"
}

if [ -n "$rollback" ]; then
	if [ "$rollback" = latest-rollback ]; then
		rollback=$(docker image ls "$NAME" --format '{{.Tag}}' | grep '^rollback-deploy-' | sort -r | head -1 || true)
		[ -n "$rollback" ] || die "no rollback-deploy-* image found; pass a tag (docker image ls $NAME)"
	fi
	rollback=${rollback#"$NAME":}
	docker image inspect "$NAME:$rollback" >/dev/null || die "no image $NAME:$rollback"
	say "rolling back to $NAME:$rollback"
	docker tag "$NAME:$rollback" "$LOCAL"
	up
	health || die "rollback is not healthy"
	exit 0
fi

if [ "$git_pull" = 1 ]; then
	[ "$(git branch --show-current)" = main ] || die "checkout is on $(git branch --show-current), not main"
	git diff --quiet HEAD || die "tracked files have local changes"
	say "git pull"
	git pull --ff-only -q
fi
sha=$(git rev-parse HEAD)
remote="$REPO:sha-$sha"
say "deploying $(git log -1 --format='%h %s')"

if ! docker buildx imagetools inspect "$remote" >/dev/null 2>&1; then
	if [ "$wait_ci" = 0 ]; then
		echo "No green image for ${sha:0:7} yet. CI is still running, failed, or you are not logged in to ghcr.io:"
		gh run list --workflow ci.yml --commit "$sha" --limit 1 2>/dev/null || true
		die "retry with --wait, or check the run above"
	fi
	say "waiting for CI to publish $remote"
	for i in $(seq 1 80); do
		docker buildx imagetools inspect "$remote" >/dev/null 2>&1 && break
		[ "$i" = 80 ] && die "timed out waiting for $remote"
		sleep 15
	done
fi

say "pull"
docker pull -q "$remote"

stamp=$(date +%Y%m%d-%H%M%S)
running=$(docker inspect -f '{{.Image}}' "$CONTAINER" 2>/dev/null || true)
if [ -n "$running" ]; then
	say "rollback tag $NAME:rollback-deploy-$stamp"
	docker tag "$running" "$NAME:rollback-deploy-$stamp"
	docker image ls "$NAME" --format '{{.Tag}}' | grep '^rollback-deploy-' | sort -r |
		tail -n +$((KEEP_ROLLBACKS + 1)) | sed "s/^/$NAME:/" | xargs -r docker image rm -f >/dev/null
fi

docker tag "$remote" "$LOCAL"
docker image rm "$remote" >/dev/null # untag only; the image stays as $LOCAL
say "docker compose up -d"
up

if health && [ "$(docker inspect -f '{{.Image}}' "$CONTAINER")" = "$(docker image inspect -f '{{.Id}}' "$LOCAL")" ]; then
	printf '\033[32mdeployed %s\033[0m\n' "$(git log -1 --format='%h %s')"
	if [ -n "$running" ]; then echo "rollback: ./scripts/deploy.sh --rollback rollback-deploy-$stamp"; fi
else
	[ -z "$running" ] || echo "rollback: ./scripts/deploy.sh --rollback rollback-deploy-$stamp" >&2
	die "new container is not healthy"
fi
