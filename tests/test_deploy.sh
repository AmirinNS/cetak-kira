#!/usr/bin/env bash
# Checks deploy/deploy.sh against real git repositories and fake system commands.
# Run on Linux: bash tests/test_deploy.sh
set -euo pipefail

script=$(cd "$(dirname "$0")/.." && pwd)/deploy/deploy.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# app.txt decides which fake command fails.
mkdir "$tmp/bin"
cat >"$tmp/bin/uv" <<'S'
#!/usr/bin/env bash
echo install >>"$LOG"
! grep -q uninstallable app.txt
S
cat >"$tmp/bin/sudo" <<'S'
#!/usr/bin/env bash
echo restart >>"$LOG"
! grep -q unstartable app.txt
S
cat >"$tmp/bin/curl" <<'S'
#!/usr/bin/env bash
! grep -q broken "$APP_DIR/app.txt"
S
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/bin/systemctl"
chmod +x "$tmp"/bin/*
export PATH="$tmp/bin:$PATH" LOG="$tmp/log" APP_DIR="$tmp/app" HEALTH_TRIES=1

git init -q --bare "$tmp/origin.git"
git init -q -b main "$tmp/dev"
cd "$tmp/dev"
git remote add origin "$tmp/origin.git"

release() { # app version
    echo "$1" >app.txt
    git add .
    git commit -qm "$1"
    git push -q origin main main:production
}

deploy() {
    : >"$LOG"
    status=0
    output=$(bash "$script" 2>&1) || status=$?
}

expect() { # description, app version, exit status, steps in order
    local app steps
    app=$(<"$APP_DIR/app.txt")
    steps=$(paste -sd' ' "$LOG")
    if [[ "$app|$status|$steps" != "$2|$3|$4" ]]; then
        echo "FAIL $1: got $app|$status|$steps, expected $2|$3|$4"
        echo "$output"
        exit 1
    fi
    echo "ok   $1"
}

echo original >notes.txt
release v1
git clone -q -b main "$tmp/origin.git" "$APP_DIR"

deploy
expect "nothing new does nothing" v1 0 ""

release v2
deploy
expect "a new version is deployed" v2 0 "install restart"

release broken
deploy
expect "an unhealthy version rolls back" v2 1 "install restart install restart"
deploy
expect "a version that failed is not retried" v2 0 ""

release v3
deploy
expect "the fix after a failure is deployed" v3 0 "install restart"

release uninstallable
deploy
expect "a failed install rolls back" v3 1 "install install restart"

release unstartable
deploy
expect "a version that does not start rolls back" v3 1 "install restart install restart"

release v4
# A file the release does not touch, so git itself would not object.
echo "edited by hand" >"$APP_DIR/notes.txt"
deploy
expect "stops when tracked files were edited by hand" v3 1 ""
git -C "$APP_DIR" checkout -q notes.txt

echo untested >app.txt
git commit -qam untested
git push -q origin main
deploy
expect "ignores commits that have not passed CI" v4 0 "install restart"

echo "All deploy checks passed"
