#!/usr/bin/env bash
# Self-check for the status line's JSON and git parsing: bash scripts/test-statusline.sh
set -euo pipefail
SL="$(cd "$(dirname "$0")/.." && pwd)/dot_claude/executable_statusline.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export HOME="$T" XDG_CACHE_HOME="$T/cache" TZ=UTC GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

render() { # cwd -> plain text, no colors
  printf '{"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":12.7},"rate_limits":{"seven_day_opus":{"used_percentage":91,"resets_at":86400},"five_hour":{"used_percentage":5,"resets_at":3600}}}' "$1" |
    bash "$SL" | sed $'s/\033\\[[0-9;]*m//g'
}
expect() { case "$out" in *"$1"*) ;; *) printf 'FAIL: want [%s] in:\n%s\n' "$1" "$out"; exit 1 ;; esac; }

git init -q -b main "$T/up"; git -C "$T/up" commit -q --allow-empty -m a
git clone -q "$T/up" "$T/repo"
git -C "$T/up" commit -q --allow-empty -m b; git -C "$T/repo" fetch -q
git -C "$T/repo" commit -q --allow-empty -m c; git -C "$T/repo" commit -q --allow-empty -m d
touch "$T/repo/x" "$T/repo/y"
out="$(render "$T/repo")"
expect ' REPO '; expect '⎇ main ●2 ↑2 ↓1  ctx 12%'; expect '5h 5% ↻ 01:00 · opus 91% ↻ 02/01'

git -C "$T/repo" checkout -q --detach
out="$(render "$T/repo")"; expect "⎇ @$(git -C "$T/repo" rev-parse --short HEAD) ●2  ctx"

mkdir "$T/plain"; out="$(render "$T/plain")"; expect ' PLAIN '; expect '⎇ no-git  ctx'

out="$(printf 'not json' | bash "$SL")"; [ "$out" = claude ] || { echo "FAIL: bad input gave $out"; exit 1; }
echo ok
