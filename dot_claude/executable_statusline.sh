#!/usr/bin/env bash
# Claude Code status line — repo context and usage quotas.
set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  printf 'claude (jq ausente)\n'
  exit 0
fi

input="$(cat)"
# One jq: line 1 holds the fields, then one line per rate-limit window.
out="$(printf '%s' "$input" | jq -r 'objects
  | ([
      (.workspace.project_dir // .workspace.current_dir // ""),
      (.model.display_name // "claude"),
      (.version // "?"),
      (.context_window.used_percentage // 0),
      (.session_id // ""),
      (.session_name // "")
    ] | @tsv),
    ((.rate_limits // {}) as $r
    | (["five_hour", "seven_day"] + (($r | keys) - ["five_hour", "seven_day"]))[] as $k
    | $r[$k] | objects
    | (.used_percentage // empty) as $pct
    | (if $k == "five_hour" then "5h" elif $k == "seven_day" then "7d"
       elif ($k | test("fable")) then "fable" elif ($k | test("opus")) then "opus" else $k end) as $label
    | (.resets_at | tostring
       | if test("^[0-9]+$") then tonumber | strflocaltime(if $k == "five_hour" then "%H:%M" else "%d/%m" end) else "" end) as $at
    | "\($label)\u001f\($pct)\u001f\($at)")' 2>/dev/null)"
if [[ -z "$out" ]]; then
  printf 'claude\n'
  exit 0
fi

# Colorblind-safe severity axis (red-green): cyan = fine,
# orange = warn, bold white = danger. Never green/yellow/red.
OKC=$'\033[38;2;139;233;253m'; WARNC=$'\033[38;2;255;184;108m'; DANGERC=$'\033[1;38;2;248;248;242m'
colorize() {
  local pct="${1%.*}"
  [[ "$pct" =~ ^[0-9]+$ ]] || pct=0
  if (( pct >= 90 )); then printf '%s%d%%\033[0m' "$DANGERC" "$pct"
  elif (( pct >= 75 )); then printf '%s%d%%\033[0m' "$WARNC" "$pct"
  else printf '%s%d%%\033[0m' "$OKC" "$pct"; fi
}
fmt_epoch() {
  # BSD date takes an epoch via -r; GNU date via -d @. This file syncs to
  # both machines, so detect at runtime instead of fitting one side.
  [[ "$1" =~ ^[0-9]+$ ]] || return 0
  date -r "$1" "+$2" 2>/dev/null || date -d "@$1" "+$2" 2>/dev/null || true
}

parts=()
{
  IFS=$'\t' read -r cwd model version used_pct session_id session_name
  while IFS=$'\x1f' read -r label pct at; do
    parts+=("${label} $(colorize "$pct")${at:+ ↻ ${at}}")
  done
} <<<"$out"

# Main worktree name, so a linked worktree still shows its repo, not its slug.
common="$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
[[ -n "$common" ]] && repo="$(basename "$(dirname "$common")")" || repo="$(basename "$cwd")"
repo="${repo#.}"
repo_uc="$(printf '%s' "$repo" | tr '[:lower:]' '[:upper:]')"

# One git status gives branch, ahead/behind and dirty count.
branch="" dirty=0 ahead=0 behind=0
if [[ -n "$common" ]]; then
  while IFS= read -r line; do
    case "$line" in
      '# branch.head '*) branch="${line#\# branch.head }" ;;
      '# branch.ab '*) read -r _ _ ahead behind <<<"$line"; ahead="${ahead#+}" behind="${behind#-}" ;;
      '#'*) ;;
      *) dirty=$((dirty + 1)) ;;
    esac
  done < <(git -C "$cwd" status --porcelain=v2 --branch 2>/dev/null)
  # Detached HEAD, or no work tree (bare repo, inside .git): ask HEAD directly.
  if [[ -z "$branch" || "$branch" == "(detached)" ]]; then
    branch="$(git -C "$cwd" symbolic-ref -q --short HEAD 2>/dev/null)"
    if [[ -z "$branch" ]]; then
      branch="$(git -C "$cwd" rev-parse --short HEAD 2>/dev/null)"
      branch="${branch:+@$branch}"
    fi
  fi
fi
branch="${branch:-no-git}"

RESET=$'\033[0m'; DIM=$'\033[2m'; DIRTY="$WARNC"; SYNC=$'\033[36m'
# Only the repo chip carries bg/fg: color picked per session, so parallel
# sessions are tellable apart at a glance.
CHIPS=(
  '48;2;80;130;210;38;2;255;255;255'   # blue / white
  '48;2;166;227;161;38;2;17;17;27'     # green / dark
  '48;2;203;166;247;38;2;17;17;27'     # mauve / dark
  '48;2;148;226;213;38;2;17;17;27'     # teal / dark
  '48;2;249;226;175;38;2;17;17;27'     # yellow / dark
  '48;2;243;139;168;38;2;17;17;27'     # red / dark
  '48;2;137;220;235;38;2;17;17;27'     # sky / dark
  '48;2;180;190;254;38;2;17;17;27'     # lavender / dark
)
chip_key="${session_id:-$cwd}"
idx=$(( $(printf '%s' "$chip_key" | cksum | cut -d' ' -f1) % ${#CHIPS[@]} ))
REPO=$'\033[1;'"${CHIPS[$idx]}"'m'
state=""
[[ "${dirty:-0}" -gt 0 ]] 2>/dev/null && state+=" ${DIRTY}●${dirty}${RESET}"
[[ "${ahead:-0}" -gt 0 ]] 2>/dev/null && state+=" ${SYNC}↑${ahead}${RESET}"
[[ "${behind:-0}" -gt 0 ]] 2>/dev/null && state+=" ${SYNC}↓${behind}${RESET}"
used_int="${used_pct%.*}"; [[ "$used_int" =~ ^[0-9]+$ ]] || used_int=0
if (( used_int < 50 )); then BARC="$OKC"; elif (( used_int < 80 )); then BARC="$WARNC"; else BARC="$DANGERC"; fi
state+="  ${DIM}ctx${RESET} ${BARC}${used_int}%${RESET}"
conflicts="$("$HOME/.claude/scripts/hooks/sync-conflicts.sh" --count 2>/dev/null)"
[[ "${conflicts:-0}" -gt 0 ]] 2>/dev/null && state+="  ${DANGERC}⚠${conflicts} sync conflict${RESET}"
NAME=$'\033[1;38;2;248;248;242m'

# Open PRs this session created (Ring's pr-opened hook logs them in pr-owners.tsv), as OSC 8
# links. Open = in this machine's snapshot of Fred's open PRs (line 1: its time) or newer than it.
PR_OPEN="${XDG_CACHE_HOME:-$HOME/.cache}/claude-statusline/open-prs"
pr_links() {
  local now last t open u
  [[ -n "$session_id" ]] || return 0
  now="$(date +%s)"; last="$(cat "$PR_OPEN.stamp" 2>/dev/null)"
  if (( now - ${last:-0} >= 60 )); then
    mkdir -p "${PR_OPEN%/*}" && printf '%s' "$now" >"$PR_OPEN.stamp"
    # Back-dated 2 min because the search index lags a fresh PR.
    t="$(TZ=UTC fmt_epoch $((now - 120)) '%Y-%m-%dT%H:%M:%SZ')"
    { open="$(timeout 20 gh search prs --author=@me --state=open --limit=1000 --json url --jq '.[].url')" &&
      printf '%s\n%s\n' "$t" "$open" >"$PR_OPEN.$$" && mv "$PR_OPEN.$$" "$PR_OPEN"; } >/dev/null 2>&1 &
  fi
  open="$(grep -F -- "$session_id" "$HOME/.claude/pr-owners.tsv" 2>/dev/null | awk -F'\t' -v s="$session_id" '
    FNR == NR { if (FNR == 1) t = $0; else o[$0]; next }
    $3 == s && !seen[$2]++ && ($2 in o || $1 > t) { print $2 }' "$PR_OPEN" - 2>/dev/null)"
  [[ -n "$open" ]] || return 0
  printf '  %sPR%s' "$DIM" "$RESET"
  for u in $open; do printf ' \033]8;;%s\007%s#%s%s\033]8;;\007' "$u" "$OKC" "${u##*/}" "$RESET"; done
}
prs="$(pr_links)"

printf '%s\n' "${REPO} ${repo_uc} ${RESET}  ${DIM}⎇ ${branch}${RESET}${state}"
if [[ -n "$session_name" ]]; then printf '%s\n' "${NAME}${session_name}${RESET}${prs}"; else printf '%s\n' "${DIM}sem nome${RESET}${prs}"; fi
printf '%s\n' "${DIM}${model} · v${version} · ⌁ ${session_id:-?}${RESET}"
usage="$(printf '%s · ' "${parts[@]}")"
if [[ -n "${usage% · }" ]]; then printf '%s\n' "${usage% · }"; fi
