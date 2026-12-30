#!/usr/bin/env bash
# Move this server to the newest version that passed CI.
#
# CI pushes the `production` branch only after every test passes. A systemd timer
# runs this script, so the server pulls and nothing outside needs access to it.
# Steps: fetch, fast-forward, install, restart, check /health, roll back on failure.
# Runs as the owner of the checkout, which needs passwordless sudo for systemctl.
set -euo pipefail

APP_DIR=${APP_DIR:-/srv/cetak-kira}
BRANCH=${BRANCH:-production}
HEALTH_URL=${HEALTH_URL:-http://127.0.0.1:5000/health}
HEALTH_TRIES=${HEALTH_TRIES:-30}
UV=${UV:-uv}
PYTHON=${PYTHON:-/usr/bin/python3}
SERVICE=${SERVICE:-cetak-kira-web}

cd "$APP_DIR"
git_dir=$(git rev-parse --absolute-git-dir)
# Remembers a version that failed here, so the timer does not retry it forever.
failed_file=$git_dir/deploy-failed

exec 9>"$git_dir/deploy.lock"
flock -n 9 || { echo "Another deploy is running"; exit 0; }

install_and_restart() {
    "$UV" sync --frozen --no-dev --python "$PYTHON" &&
        sudo -n systemctl restart "$SERVICE"
}

healthy() {
    local try
    for ((try = 0; try < HEALTH_TRIES; try++)); do
        if curl -fsS -m 5 -o /dev/null "$HEALTH_URL" 2>/dev/null &&
            systemctl is-active --quiet "$SERVICE"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
current=$(git rev-parse HEAD)
target=$(git rev-parse "origin/$BRANCH")

# Nothing to do when the server already has the target, or is ahead of it.
if git merge-base --is-ancestor "$target" "$current"; then
    exit 0
fi
if [[ -f $failed_file && $(<"$failed_file") == "$target" ]]; then
    echo "Skipping $target, which failed before. Delete $failed_file to try again."
    exit 0
fi
if ! git diff --quiet HEAD; then
    echo "Tracked files in $APP_DIR were edited by hand. Not deploying." >&2
    exit 1
fi

echo "Deploying $current -> $target"
git merge --ff-only --quiet "$target"
if install_and_restart && healthy; then
    rm -f "$failed_file"
    echo "Deployed $target"
    exit 0
fi

echo "$target failed. Rolling back to $current" >&2
echo "$target" >"$failed_file"
git reset --quiet --keep "$current"
if install_and_restart && healthy; then
    echo "Rolled back to $current" >&2
else
    echo "Rollback to $current is NOT healthy. Fix this by hand." >&2
fi
exit 1
