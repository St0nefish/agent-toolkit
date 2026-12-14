#!/usr/bin/env bash
# gate.sh — permission-manager v3 PreToolUse hook for the Bash tool.
#
# Decides deterministically for the cases it can prove, before the model-based
# auto-mode classifier:
#   allow  — every executed unit is provably read-only
#   ask    — some unit matches a danger rule (sends the call to the user's prompt),
#            or the command is too large to analyse in time (oversize), or
#            shfmt cannot parse it (parse-error), or the jq engine failed to
#            decide (engine-error), or the write targets of a passthrough
#            could not be checked (write-check)
#   (none) — anything else, including a missing or unsupported dependency:
#            print nothing, exit 0
#
# One shfmt --tojson parse and one jq run (engine.jq + rules/*.json) per command.
# Program text handed to bash -c / eval / watch / env -S or piped into a shell is
# re-parsed (up to depth 4) for danger rules only; it can never produce an allow.
#
# This script never executes the command it classifies, and never exits non-zero.

trap 'exit 0' EXIT
set -u

HERE="${BASH_SOURCE[0]%/*}"
[[ "$HERE" == "${BASH_SOURCE[0]}" ]] && HERE=.
ENGINE="$HERE/engine.jq"
CHECK="$HERE/check.jq"
RULES="$HERE/rules"
MAX_CMD_BYTES=20000  # characters outside quoted-delimiter heredoc bodies
MAX_RAW_BYTES=400000 # characters in all, heredoc bodies included
MAX_AST_BYTES=8388608
MAX_OPS=1500
# Deepest syntax-tree nesting handed to jq. jq 1.6 and Debian's 1.7 reject JSON
# deeper than a 256-entry parser stack, where an object level costs two entries:
# 128 nested objects parse, 129 do not. shfmt indents its JSON one tab per
# nesting level, so a line indented more than MAX_AST_DEPTH tabs means a tree
# deeper than MAX_AST_DEPTH levels, and such a tree is an oversize ask before
# jq runs, the same on every jq build. The depth is checked directly instead of
# being bounded through MAX_OPS because pipes are not the only source: measured
# with shfmt 3.14, each |, &&, || or |& stage adds 2 levels, each $( ) 7, each
# { } or if 3, each $(( )) or ${a:-} 4, while ; and & add none. 120 allows a
# 56-stage pipeline (jq 1.7 fails at 62 stages) and leaves 7 levels of margin
# under the all-object worst case (an empty {} or [] adds at most one level
# past its line's indent).
MAX_AST_DEPTH=120
printf -v AST_TOO_DEEP '%*s' $((MAX_AST_DEPTH + 1)) ''
AST_TOO_DEEP=$'\n'"${AST_TOO_DEEP// /$'\t'}"
MAX_DEPTH=4
MAX_PAYLOADS=16
MAX_PATHS=128
MAX_PATH_BYTES=32768

# Operator probe, parsed in the same shfmt run as the command: shfmt encodes
# operators as integers before v3.14 and as strings since, so engine.jq reads
# the encoding from these five statements and then drops them. Keep in sync
# with the probe block at the top of engine.jq.
PROBE=': >p >>p &>p &>>p >|p <>p >&2 <&0 <p <<<p <<P1 <<-P2
P1
P2
: | :
: |& :
: && :
: || :
'

# Hooks may run with a restricted PATH; probe common user-local install dirs.
if [[ -z "${PM_GATE_NO_PROBE:-}" ]] && { ! command -v shfmt >/dev/null 2>&1 || ! command -v jq >/dev/null 2>&1; }; then
  for _d in "$HOME/.local/bin" "$HOME/go/bin" "$HOME/bin" /usr/local/bin /opt/homebrew/bin; do
    [[ -d "$_d" ]] && PATH="$PATH:$_d"
  done
  unset _d
fi

TO=() TP=()
command -v timeout >/dev/null 2>&1 && TO=(timeout 5) TP=(timeout 3)
HAVE_HEAD=0
command -v head >/dev/null 2>&1 && HAVE_HEAD=1

INPUT=""
IFS= read -r -d '' INPUT || true

# Missing dependency: pass through, with one stderr note per session.
note_missing() {
  local sid="nosession" dir marker
  [[ "$INPUT" =~ \"(session_id|sessionId)\"[[:space:]]*:[[:space:]]*\"([A-Za-z0-9_.-]+)\" ]] && sid="${BASH_REMATCH[2]}"
  dir="${TMPDIR:-/tmp}/permission-manager-${UID:-0}"
  marker="$dir/missing-$1-$sid"
  [[ -e "$marker" ]] && return 0
  mkdir -p "$dir" 2>/dev/null && : >"$marker" 2>/dev/null
  echo "permission-manager: $1 not found; Bash commands pass through unclassified (install shfmt >= 3 and jq)" >&2
}
for _dep in jq shfmt; do
  if ! command -v "$_dep" >/dev/null 2>&1; then
    note_missing "$_dep"
    exit 0
  fi
done
unset _dep

# One jq pass over the hook payload: tool, mode, cwd, command, native flag (NUL
# separated). Two payload shapes are read: Claude Code's (tool_name, tool_input
# object) and Copilot CLI's native one (toolName, toolArgs as a JSON string; a
# toolArgs that is not valid JSON yields an empty command and so a passthrough).
mapfile -d '' -t F < <(printf '%s' "$INPUT" | "${TO[@]}" jq -j '
  (.toolArgs | if type == "string" then (try fromjson catch null) else . end) as $args
  | [(.tool_name // .toolName // ""), (.permission_mode // ""), (.cwd // ""),
     (.tool_input.command // ($args | objects | .command) // ""),
     (if has("toolName") or has("toolArgs") then "1" else "" end)]
  | map(tostring | gsub("\u0000"; "")) | join("\u0000") + "\u0000"' 2>/dev/null)
[[ ${#F[@]} -eq 5 ]] || exit 0
TOOL="${F[0]}" MODE="${F[1]}" HOOK_CWD="${F[2]}" CMD="${F[3]}" NATIVE="${F[4]}"

# Host: PERMISSION_MANAGER_HOST (claude|copilot) wins (both plugins' hooks.json
# pin it, since Copilot also sends the Claude-named payload to Claude-style
# hooks). Unpinned, only the payload shape decides: Copilot's native
# toolName/toolArgs means Copilot, everything else stays Claude (nested output).
# Environment markers such as COPILOT_CLI are deliberately ignored: they can leak
# into a Claude Code session and would silently drop its ask/deny output.
HOST=claude
case "${PERMISSION_MANAGER_HOST:-}" in
  copilot | claude) HOST="$PERMISSION_MANAGER_HOST" ;;
  *) [[ -n "$NATIVE" ]] && HOST=copilot ;;
esac

if [[ "$HOST" == copilot ]]; then
  [[ "$TOOL" == bash || "$TOOL" == Bash ]] || exit 0
  # Copilot's allow-all (COPILOT_ALLOW_ALL, read from the launch environment)
  # stands in for Claude's bypassPermissions: stay silent.
  _aa="${COPILOT_ALLOW_ALL:-}"
  _aa="${_aa//[[:space:]]/}"
  case "${_aa,,}" in true | 1 | yes | on | y) exit 0 ;; esac
  unset _aa
else
  [[ "$TOOL" == "Bash" ]] || exit 0
fi
[[ "$MODE" == "bypassPermissions" ]] && exit 0
[[ -n "${CMD//[[:space:]]/}" ]] || exit 0
[[ -n "$HOOK_CWD" ]] || HOOK_CWD="$PWD"
[[ "$HOOK_CWD" == /* ]] || exit 0

# audit_write JSON — append one line to the audit log. The log is private:
# created under umask 077 (file 600, new dirs 700); an existing regular file we
# own is narrowed to 600 (never through a symlink).
audit_write() {
  local log="${PERMISSION_AUDIT_LOG:-}" base
  if [[ -z "$log" ]]; then
    if [[ "$HOST" == copilot ]]; then base="${COPILOT_HOME:-$HOME/.copilot}"; else base="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"; fi
    log="$base/permission-audit.jsonl"
  fi
  [[ -n "$1" ]] || return 0
  (
    umask 077
    [[ -d "${log%/*}" ]] || mkdir -p "${log%/*}" 2>/dev/null
    if [[ -f "$log" && ! -L "$log" && -O "$log" ]]; then
      chmod 600 "$log" 2>/dev/null
    fi
    printf '%s\n' "$1" >>"$log" 2>/dev/null
  )
}

# note_rules MSG — a rule-layer problem: one stderr note and one RULES_ERROR
# audit line per session (marker scheme of note_missing). Never blocks.
note_rules() {
  local sid="nosession" dir marker
  [[ "$INPUT" =~ \"(session_id|sessionId)\"[[:space:]]*:[[:space:]]*\"([A-Za-z0-9_.-]+)\" ]] && sid="${BASH_REMATCH[2]}"
  dir="${TMPDIR:-/tmp}/permission-manager-${UID:-0}"
  marker="$dir/rules-error-$sid"
  [[ -e "$marker" ]] && return 0
  mkdir -p "$dir" 2>/dev/null && : >"$marker" 2>/dev/null
  echo "permission-manager: $1" >&2
  audit_write "$(jq -n -c --arg r "$1" --arg c "$HOOK_CWD" \
    '{ts: (now | todate), decision: "RULES_ERROR", reason: $r, command: "", cwd: $c}' 2>/dev/null)"
}

# ---------- tier ----------
# strict | standard | lenient. PERMISSION_MANAGER_TIER wins; otherwise auto mode
# (Claude Code's own classifier reviews what the hook leaves undecided) is
# lenient and every other mode is standard. An invalid value is standard, with a
# note, so a typo can never loosen the gate. Only `lenient` changes behaviour: it
# hands the ASKs in LENIENT_IDS to the normal permission flow (see tier_demote).
TIER=standard
case "${PERMISSION_MANAGER_TIER:-}" in
  strict | standard | lenient) TIER="$PERMISSION_MANAGER_TIER" ;;
  "") [[ "$MODE" == auto ]] && TIER=lenient ;;
  *) note_rules "ignoring PERMISSION_MANAGER_TIER=${PERMISSION_MANAGER_TIER:0:20}: expected strict, standard or lenient" ;;
esac

# ---------- rule layers ----------
# shipped (scripts/rules) < system < user < project. With no layer file the
# shipped tables are used directly and nothing below costs a process. Otherwise
# merge.jq builds the merged tables once and caches them, keyed on the path and
# content of every input. Any failure falls back to the shipped rules,
# never to an empty table.
SHIPPED_RULES="$RULES"
PUSH_TARGET=""
PUSH_HEAD=""
layer_files=() layer_names=()
REPO_TOP="" REPO_TOP_DONE=""
add_layer() { # add_layer NAME DIR
  local f real
  [[ -d "$2" ]] || return 0
  # A repository can set environment variables for hooks (settings.json env), so
  # a system/user layer directory inside the repository being worked in is
  # ignored: a checkout must never be able to widen permissions.
  # Only a redirected location can point a layer into the repository; the repo
  # root is looked up once, and only when such a directory actually exists.
  if [[ "$1" != *project && (-n "${PERMISSION_MANAGER_RULES_PATH:-}" || -n "${XDG_CONFIG_HOME:-}") && -z "$REPO_TOP" && -z "$REPO_TOP_DONE" ]]; then
    REPO_TOP_DONE=1
    REPO_TOP=$(GIT_CONFIG_GLOBAL=/dev/null "${TO[@]}" git -C "$HOOK_CWD" rev-parse --show-toplevel 2>/dev/null) || REPO_TOP=""
    [[ -n "$REPO_TOP" ]] && REPO_TOP=$(realpath -m -- "$REPO_TOP" 2>/dev/null || printf '%s' "$REPO_TOP")
  fi
  if [[ "$1" != *project && -n "$REPO_TOP" ]]; then
    real=$(realpath -m -- "$2" 2>/dev/null) || real="$2"
    if [[ "$real" == "$REPO_TOP" || "$real" == "$REPO_TOP"/* ]]; then
      note_rules "ignoring rule directory $2: it is inside the repository ($REPO_TOP)"
      return 0
    fi
  fi
  for f in "$2"/*.json; do
    [[ -f "$f" ]] && { layer_names+=("$1") layer_files+=("$f"); }
  done
  return 0
}

# build_layers CACHE_DIR KEY — merge into CACHE_DIR/KEY; non-zero on failure.
build_layers() (
  local cache="$1" key="$2" tmp layers="" line merged i t
  umask 077
  mkdir -p "$cache" 2>/dev/null || return 1
  tmp=$(mktemp -d "$cache/.build.XXXXXX" 2>/dev/null) || return 1
  for i in "${!layer_files[@]}"; do
    line=$("${TO[@]}" jq -s -c --arg layer "${layer_names[i]}" --arg path "${layer_files[i]}" \
      'if length == 1 then {layer: $layer, path: $path, doc: .[0]} else error("not one document") end' \
      "${layer_files[i]}" 2>/dev/null) ||
      line=$(jq -n -c --arg layer "${layer_names[i]}" --arg path "${layer_files[i]}" '{layer: $layer, path: $path, bad: true}')
    layers+="$line"$'\n'
  done
  merged=$(printf '%s' "$layers" | "${TO[@]}" jq -s -c -L "$HERE" -f "$HERE/merge.jq" \
    --slurpfile paths "$SHIPPED_RULES/paths.json" --slurpfile danger "$SHIPPED_RULES/danger.json" \
    --slurpfile tools "$SHIPPED_RULES/tools.json" --slurpfile allow "$SHIPPED_RULES/allow.json" \
    --slurpfile regex "$SHIPPED_RULES/regex.json" 2>/dev/null) && [[ -n "$merged" ]] || {
    rm -rf "$tmp"
    return 1
  }
  for t in danger allow regex tools paths; do
    printf '%s' "$merged" | jq -c ".rules.$t" >"$tmp/$t.json" 2>/dev/null && [[ -s "$tmp/$t.json" ]] || {
      rm -rf "$tmp"
      return 1
    }
  done
  printf '%s' "$merged" | jq -c '.errors' >"$tmp/errors.json" 2>/dev/null || {
    rm -rf "$tmp"
    return 1
  }
  if printf '%s' "$merged" | jq -e '.rules.danger | tostring | contains("\"push_target_re\"")' >/dev/null 2>&1; then
    : >"$tmp/uses-push-target"
  fi
  : >"$tmp/ok"
  [[ -d "$cache/$key" ]] || mv "$tmp" "$cache/$key" 2>/dev/null
  [[ -d "$tmp" ]] && rm -rf "$tmp"
  [[ -f "$cache/$key/ok" ]]
)

resolve_layers() {
  local cache="${XDG_CACHE_HOME:-${HOME:-/nonexistent}/.cache}/permission-manager"
  local -a inputs=("$SHIPPED_RULES"/*.json "$HERE/merge.jq" "$HERE/validate.jq" "${layer_files[@]}")
  local key dir msg
  # The key hashes the path and content of every input (cat follows symlinks,
  # so a rule file linked into a dotfiles checkout is tracked too).
  if command -v sha256sum >/dev/null 2>&1; then
    key=$({ printf '%s\n' "${inputs[@]}" "${layer_names[@]}" && cat "${inputs[@]}"; } 2>/dev/null | sha256sum)
  elif command -v shasum >/dev/null 2>&1; then
    key=$({ printf '%s\n' "${inputs[@]}" "${layer_names[@]}" && cat "${inputs[@]}"; } 2>/dev/null | shasum -a 256)
  else
    key=$({ printf '%s\n' "${inputs[@]}" "${layer_names[@]}" && cat "${inputs[@]}"; } 2>/dev/null | cksum)
  fi
  if [[ -z "$key" ]]; then
    note_rules "cannot hash rule files; using the shipped rules only"
    return 0
  fi
  key="${key%% *}"
  key="${key//[^A-Za-z0-9]/}"
  dir="$cache/$key"
  if [[ ! -f "$dir/ok" ]]; then
    if ! build_layers "$cache" "$key"; then
      note_rules "could not merge rule layers; using the shipped rules only"
      return 0
    fi
    # Drop merged sets built over a month ago (they are rebuilt on demand).
    find "$cache" -mindepth 1 -maxdepth 1 -type d -mtime +30 -exec rm -rf {} + 2>/dev/null
  fi
  RULES="$dir"
  if [[ "$(<"$dir/errors.json")" != '[]' ]]; then
    msg=$(jq -r '.[] | "\(.path): \(.msg)"' "$dir/errors.json" 2>/dev/null | head -n 5)
    [[ -n "$msg" ]] && note_rules "rule file problems (those files or entries are skipped): ${msg//$'\n'/; }"
  fi
  return 0
}

# The push target is the hook's working directory's branch, so it is only
# trusted when the whole command is one plain `git push` (no cd, -C, branch
# switch, env prefix, quoting or compound). Anything else leaves it empty, and
# push_target_re then holds (the rule asks). The shipped force-push rules use
# push_target_re, so this runs whether or not any rule layer exists.
resolve_push_target() {
  local push_re=$'^[[:space:]]*git[[:space:]]+push([[:space:]]+[^;&|<>$`(){}"\'\\\\\n\r]*)?[[:space:]]*$'
  [[ "$CMD" =~ $push_re ]] || return 0
  local pt
  # An explicit HEAD refspec always updates the ref named after the current branch.
  PUSH_HEAD=$("${TO[@]}" git -C "$HOOK_CWD" symbolic-ref --short HEAD 2>/dev/null) || PUSH_HEAD=""
  pt=$("${TO[@]}" git -C "$HOOK_CWD" rev-parse --abbrev-ref --symbolic-full-name '@{push}' 2>/dev/null) && pt="${pt#*/}" ||
    pt=$("${TO[@]}" git -C "$HOOK_CWD" symbolic-ref --short HEAD 2>/dev/null) || pt=""
  PUSH_TARGET="$pt"
}

if [[ -n "${PERMISSION_MANAGER_RULES_PATH:-}" ]]; then
  IFS=: read -r -a _dirs <<<"$PERMISSION_MANAGER_RULES_PATH"
  for _d in "${_dirs[@]}"; do [[ -n "$_d" ]] && add_layer user "$_d"; done
  unset _dirs _d
else
  case "$OSTYPE" in
    darwin*) add_layer system "/Library/Application Support/ClaudeCode/permission-manager.d" ;;
    *) add_layer system "/etc/claude-code/permission-manager.d" ;;
  esac
  add_layer user "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/permission-manager/rules.d"
  # Host-specific rules load after (so they win over) the shared user rules.
  [[ "$HOST" == copilot ]] && add_layer user "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/permission-manager/rules.d/copilot"
fi
if [[ "${PERMISSION_MANAGER_PROJECT_RULES:-}" == 1 ]]; then
  _top=$(git -C "$HOOK_CWD" rev-parse --show-toplevel 2>/dev/null) && add_layer project "$_top/.claude/permission-manager"
  unset _top
fi
# Copilot project layer: <repo>/.github/permission-manager/*.json. Its ask/deny
# rules always load. Its allow rules, and path-qualified scripts inside the repo
# (./gradlew), need the repository listed in trusted-projects (user config, never
# read from inside the repository): a cloned repo cannot grant itself an allow.
PROJ=""
trusted_project() { # trusted_project TOP — TOP (or its main worktree) is listed in trusted-projects
  local f="${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/permission-manager/trusted-projects" line real top="$1" main="" common
  [[ -f "$f" ]] || return 1
  real=$(realpath -m -- "$f" 2>/dev/null) || return 1
  [[ "$real" == "$top"/* ]] && return 1
  common=$(GIT_CONFIG_GLOBAL=/dev/null "${TO[@]}" git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
  [[ "${common##*/}" == .git ]] && main=$(realpath -m -- "${common%/*}" 2>/dev/null)
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] || continue
    [[ "$line" == "~" || "$line" == "~/"* ]] && line="${HOME:-/nonexistent}${line#\~}"
    [[ "$line" == /* ]] || continue
    real=$(realpath -m -- "$line" 2>/dev/null) || continue
    [[ "$real" == "$top" || (-n "$main" && "$real" == "$main") ]] && return 0
  done <"$f"
  return 1
}
if [[ "$HOST" == copilot ]]; then
  _top=$(GIT_CONFIG_GLOBAL=/dev/null "${TO[@]}" git -C "$HOOK_CWD" rev-parse --show-toplevel 2>/dev/null) && _top=$(realpath -m -- "$_top" 2>/dev/null)
  if [[ -n "${_top:-}" ]]; then
    trusted_project "$_top" && PROJ="$_top"
    if [[ -n "$PROJ" ]]; then
      add_layer tproject "$_top/.github/permission-manager"
    else
      add_layer project "$_top/.github/permission-manager"
    fi
  fi
  unset _top
fi
((${#layer_files[@]} > 0)) && resolve_layers
resolve_push_target

# Literal variable resolution (lits.jq): on for Copilot and for the standard and
# lenient tiers; off in the strict tier. PERMISSION_MANAGER_LITERALS=1 forces it
# on and =0 forces it off.
LITS=false
[[ "$HOST" == copilot || "$TIER" != strict ]] && LITS=true
[[ "${PERMISSION_MANAGER_LITERALS:-}" == 1 ]] && LITS=true
[[ "${PERMISSION_MANAGER_LITERALS:-}" == 0 ]] && LITS=false
BASE_ARGS=(-L "$HERE" --arg cmd "$CMD" --arg cwd "$HOOK_CWD" --arg home "${HOME:-/nonexistent}"
  --argjson lits "$LITS" --arg push_target "$PUSH_TARGET" --arg push_head "$PUSH_HEAD" --arg proj "$PROJ"
  --slurpfile paths "$RULES/paths.json" --slurpfile danger "$RULES/danger.json")
JQ_ARGS=("${BASE_ARGS[@]}" --slurpfile tools "$RULES/tools.json"
  --slurpfile allow "$RULES/allow.json" --slurpfile regex "$RULES/regex.json")

# check_res — validate RES (NUL-separated engine items) after an engine run.
check_res() {
  [[ ${#RES[@]} -ge 5 && "${RES[-1]}" == END ]] || return 1
  unset "RES[-1]"
  case "${RES[0]}" in ALLOW | ASK | DENY | PASS | OK) ;; *) return 1 ;; esac
  [[ -n "${PM_GATE_DEBUG:-}" ]] && printf 'engine: %s %s\n' "${RES[0]}" "${RES[1]}" >&2
  if [[ "${RES[0]}" != PASS && "${RES[0]}" != OK && "${RES[2]}" != '{"hookSpecificOutput":'* ]]; then
    return 1
  fi
  return 0
}

# ask_reason REASON — sets RES to an ASK with REASON. If jq cannot even render
# it, a fixed hook JSON is used instead (no audit line), so the ask is never
# lost. REASON is gate text: no quotes, backslashes or control characters.
ask_reason() {
  RES=()
  DEFERRABLE=${2:-0}
  # shellcheck disable=SC2016 # $why is a jq variable
  mapfile -d '' -t RES < <("${TO[@]}" jq -n -j -L "$HERE" "${BASE_ARGS[@]}" --arg why "$1" \
    'include "pathclass"; render("ASK"; $why; [])' 2>/dev/null)
  check_res && return 0
  RES=(ASK "$1" '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"'"$1"'"}}' "")
}

# oversize WHY — sets RES to an ASK: a command too large to analyse within the
# hook timeout must not lose a danger ask by falling through. Never an allow.
oversize() {
  ask_reason "permission-manager: command too large to analyse ($1) [oversize]" 1
}

# engine_failed RC — RES holds the output and stderr of an engine run that
# exited RC or produced no valid verdict. The engine did not decide, so this
# asks: a passthrough could lose a danger ask. The exceptions point at shfmt,
# not the engine, and pass through like a missing dependency (returns 1): an
# operator probe the engine cannot read (unsupported encoding) and output that
# is not valid JSON (jq's input "parse error", other than the depth limit,
# which is checked first because its message has the same prefix).
engine_failed() {
  local IFS=' ' msg
  msg="${RES[*]}"
  if [[ "$1" == 124 ]]; then
    oversize "analysis over ${TO[1]:-?} s"
  elif [[ "$msg" == *"Exceeds depth limit"* ]]; then
    oversize "syntax tree too deep for jq"
  elif [[ "$msg" == *"shfmt operator probe failed"* || "$msg" == *"parse error: "* ]]; then
    return 1
  else
    ask_reason "permission-manager: could not analyse command (engine exit $1) [engine-error]" 1
  fi
}

# classify TEXT DEPTH — sets RES; non-zero only for an unsupported shfmt (no
# JSON output, or an operator probe the engine cannot read). A command shfmt
# cannot parse is a parse-error ask. shfmt indents its JSON by
# nesting depth, so a long pipeline or deep nesting is quadratic in time and
# size. Each of these is an oversize ask, never a passthrough that would lose a
# danger ask: output over MAX_AST_BYTES (the end marker is cut off), a parse
# over the TP time limit (timeout's 124), shfmt's own nesting limit, and a tree
# deeper than MAX_AST_DEPTH. A failed engine run asks too (engine_failed).
classify() {
  local ast rc
  RES=()
  DEFERRABLE=0
  if ((HAVE_HEAD)); then
    ast=$({
      "${TP[@]}" shfmt -ln bash --tojson <<<"$PROBE$1" 2>&1 || printf '\n#PMRC%s' "$?"
      printf '\n#PMEND'
    } |
      head -c "$MAX_AST_BYTES")
    if [[ "$ast" != *$'\n#PMEND' ]]; then
      local LC_ALL=C # byte length
      ((${#ast} >= MAX_AST_BYTES)) || return 1
      oversize "syntax tree over $((MAX_AST_BYTES / 1048576)) MB"
      return
    fi
    ast=${ast%$'\n#PMEND'}
  else
    ast=$("${TP[@]}" shfmt -ln bash --tojson <<<"$PROBE$1" 2>&1) || ast+=$'\n#PMRC'"$?"
  fi
  if [[ "$ast" == *$'\n#PMRC'* ]]; then
    rc=${ast##*$'\n#PMRC'}
    if [[ "$rc" == 124 ]]; then
      oversize "parse over ${TP[1]:-?} s"
      return
    elif [[ "$ast" == *"exceeded max depth"* ]]; then
      oversize "nesting too deep to parse"
      return
    fi
    # bash runs every complete statement before the one with the syntax error
    # (`git push -f` then a stray `(`), and shfmt rejects some syntax bash
    # accepts (`! ! cmd`), so a parse failure is an ask, never a passthrough.
    ask_reason "permission-manager: could not parse command (shfmt exit $rc) [parse-error]" 1
    return
  fi
  # shfmt exited 0 but printed no JSON object: an unsupported shfmt, which
  # passes through like a missing dependency.
  [[ "$ast" == \{* ]] || return 1
  if [[ "$ast" == *"$AST_TOO_DEEP"* ]]; then
    oversize "syntax tree nested over $MAX_AST_DEPTH levels"
    return
  fi
  # stderr joins the items so engine_failed can read it; the exit status is
  # the last item.
  mapfile -d '' -t RES < <(
    "${TO[@]}" jq -j -f "$ENGINE" --arg depth "$2" "${JQ_ARGS[@]}" <<<"$ast" 2>&1
    printf '\0#PMRC%s\0' "$?"
  )
  rc=${RES[-1]#\#PMRC}
  unset 'RES[-1]'
  [[ ${#RES[@]} -gt 0 && -z "${RES[-1]}" ]] && unset 'RES[-1]'
  [[ "$rc" == 0 ]] && check_res && return 0
  engine_failed "$rc"
}

# resolve_check ITEM... — ITEM is "K<TAB>path" (K = r, a, x or w). Resolves every
# path (plus $HOME, the cwd and /tmp) with ONE realpath call, then classifies the
# results with ONE engine run in check mode. An operand of a recursive reader
# (a) that does not resolve to a directory is an ordinary read (r). Sets RES;
# 1 on overflow (over MAX_PATHS targets or MAX_PATH_BYTES) or a realpath
# failure, 2 when the check engine run fails, 3 when realpath is missing or is
# not GNU realpath (an unsupported dependency).
resolve_check() {
  local -a paths=() out=() args=()
  local total=0 i n k
  (($# <= MAX_PATHS)) || return 1
  for i in "$@"; do
    paths+=("${i#*$'\t'}")
    total=$((total + ${#i}))
  done
  ((total <= MAX_PATH_BYTES)) || return 1
  command -v realpath >/dev/null 2>&1 || return 3
  mapfile -d '' -t out < <(
    "${TO[@]}" realpath -m -z -- "${paths[@]}" "${HOME:-/nonexistent}" "$HOOK_CWD" /tmp 2>/dev/null
    printf 'rc=%s\0' "$?"
  )
  n=$#
  if [[ "${out[-1]:-}" != rc=0 ]]; then
    # A realpath without GNU -m -z (BSD) is a missing dependency, not a
    # failure; this probe runs only after a failed call.
    "${TO[@]}" realpath -m -z -- / >/dev/null 2>&1 || return 3
    return 1
  fi
  [[ ${#out[@]} -eq $((n + 4)) ]] || return 1
  for ((i = 0; i <= n + 2; i++)); do
    [[ "${out[i]}" == /* ]] || return 1
  done
  i=0
  for item in "$@"; do
    k="${item%%$'\t'*}"
    [[ "$k" == a && ! -d "${out[i]}" ]] && k=r
    args+=("$k"$'\t'"${out[i]}")
    i=$((i + 1))
  done
  RES=()
  mapfile -d '' -t RES < <("${TO[@]}" jq -n -j -f "$CHECK" --arg rhome "${out[n]}" \
    --arg rcwd "${out[n + 1]}" --arg rtmp "${out[n + 2]}" \
    "${BASE_ARGS[@]}" --args "${args[@]}" 2>/dev/null)
  check_res || return 2
}

# git_clean DIR — true only if DIR is inside a git repo whose repo-local config
# (includes followed) sets none of the keys that make read-only git commands
# run programs, except the harmless values git_key_benign accepts. One git call
# (two when extensions.worktreeConfig is on); global/system config are not read.
GIT_EXEC_KEYS='^(core\.(fsmonitor|pager|editor|sshcommand|hookspath|askpass|gitproxy|attributesfile|worktree|alternaterefscommand)|sequence\.editor|diff\..*\.(textconv|command)|diff\.external|filter\..*|merge\..*\.driver|credential\..*helper|alias\..*|include\..*|includeif\..*|pager\..*|gpg\..*program|uploadpack\.packobjectshook|remote\..*\.(uploadpack|receivepack|proxy)|protocol\.(ext\.)?allow|url\..*\.(insteadof|pushinsteadof)|submodule\..*|extensions\.worktreeconfig)$'

# git_key_benign KEY VALUE — a matched config key that cannot run a program for
# the read-only commands the gate allows. Sets WTCFG=1 for a true
# extensions.worktreeConfig. Anything not listed here is rejected.
#  - extensions.worktreeConfig: only makes git read config.worktree, which the
#    --local read does not see, so git_clean reads that scope too.
#  - core.hooksPath: hooks run for commit, checkout, merge and the like, never
#    for the read-only commands allowed here; accepted only as a plain relative
#    path (no .., ~ or variable), i.e. repo code already checked out. Hook-firing
#    commands a user rule allows (fetch runs reference-transaction) are the rule
#    author's call.
#  - pager.<cmd>: a boolean or a known pager without arguments that can run
#    code (core.pager stays rejected: it applies to every command).
#  - alias.<name>: git ignores an alias that shadows a built-in, and the engine
#    only allows built-in subcommands, so a plain alias is never run; a "!"
#    shell alias, or one starting with an option (-c core.pager=...), is not
#    accepted.
git_key_benign() {
  local k="${1,,}" v="$2"
  case "$k" in
    extensions.worktreeconfig)
      case "${v,,}" in false | no | off | 0) ;; true | yes | on | 1 | "") WTCFG=1 ;; *) return 1 ;; esac
      ;;
    core.hookspath)
      [[ "$v" =~ ^[A-Za-z0-9_.][A-Za-z0-9_./-]*$ && "/$v/" != */../* ]] || return 1
      ;;
    pager.*)
      [[ "$v" =~ ^(true|false|yes|no|on|off|0|1|cat|more|less( -[FRSXKqi]+)*|delta)$ || -z "$v" ]] || return 1
      ;;
    alias.*)
      [[ "$v" =~ ^[A-Za-z0-9] ]] || return 1
      ;;
    *) return 1 ;;
  esac
}
git_clean() {
  local scope rc rec k v
  local -a recs
  WTCFG=0
  command -v git >/dev/null 2>&1 || return 1
  for scope in --local --worktree; do
    [[ "$scope" == --worktree && "$WTCFG" != 1 ]] && break
    recs=()
    mapfile -d '' -t recs < <(
      GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        "${TO[@]}" git -C "$1" config "$scope" --includes --null --get-regexp "$GIT_EXEC_KEYS" \
        </dev/null 2>/dev/null
      printf 'rc=%s\0' "$?"
    )
    rec="${recs[-1]:-}"
    [[ "$rec" == rc=* ]] || return 1
    rc="${rec#rc=}"
    unset 'recs[-1]'
    # 1 = no such key; 0 = keys matched; 128 = not a repository / error
    [[ "$rc" == 1 || "$rc" == 0 ]] || return 1
    for rec in ${recs[@]+"${recs[@]}"}; do
      k="${rec%%$'\n'*}" v=""
      # No newline = bare key = boolean true in git; read the worktree scope
      # for it (and for an empty value) rather than assume false.
      if [[ "$rec" == *$'\n'* ]]; then v="${rec#*$'\n'}"; else v="true"; fi
      git_key_benign "$k" "$v" || return 1
    done
  done
  return 0
}

# ---------- state-checked deletes ----------
# A top-level ASK whose every danger id is in DEMOTE_IDS, and for which the
# engine produced d items (see dshape in engine.jq), is demoted to PASS (never
# to allow) when the repository state shows that nothing would be lost. Every
# probe failure, timeout or unexpected output keeps the ASK. Probes read the
# repository only: global/system config is ignored, the repo-local config must
# pass git_clean, and fsmonitor and optional index locks are off. Worktree
# removes are allowed by rule; their d items only tell branch_safe which
# worktrees the command removes before a branch delete.
DEMOTE_IDS=" git-branch-force-delete "
PROBE_DEADLINE=5 # seconds since start; each probe call is bounded by PTO too
PTO=()
command -v timeout >/dev/null 2>&1 && PTO=(timeout 2)

pgit() { # pgit DIR ARGS... — one read-only git call in DIR
  ((SECONDS < PROBE_DEADLINE)) || return 125
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 GIT_NO_REPLACE_OBJECTS=1 \
    "${PTO[@]}" git --no-pager -c core.fsmonitor=false -C "$@" </dev/null 2>/dev/null
}

declare -A CLEAN_OK=() COMMON=()
repo_ok() { # repo_ok DIR — git_clean (bounded by PTO) and no grafts file, cached per
  # directory; COMMON[DIR] is its common git dir.
  local -a TO=("${PTO[@]}")
  local c
  [[ -n "${CLEAN_OK[$1]:-}" ]] && return 0
  ((SECONDS < PROBE_DEADLINE)) && git_clean "$1" || return 1
  # Grafts rewrite history for every reader (replace refs are off in pgit).
  c=$(pgit "$1" rev-parse --path-format=absolute --git-common-dir) && [[ "$c" == /* && ! -e "$c/info/grafts" ]] || return 1
  CLEAN_OK[$1]=1 COMMON[$1]="$c"
}

# load_wts DIR — the worktrees of DIR's repository (index 0 is the main one):
# WT_PATH, WT_REAL (realpath -m), WT_BRANCH (full ref or ""), WT_HEAD, WT_FLAG
# (bare/locked/prunable/detached words seen). Non-zero on any failure.
load_wts() {
  local -a f=()
  local x i=-1 fb=0
  WT_PATH=() WT_REAL=() WT_BRANCH=() WT_HEAD=() WT_FLAG=()
  # git before 2.36 has no worktree list -z (usage error, exit 129): read the
  # newline form instead, one field per line, and accept only known keywords so
  # a path holding a newline cannot forge a field.
  mapfile -d '' -t f < <(
    pgit "$1" worktree list --porcelain -z 2>/dev/null
    rc=$?
    if ((rc == 129)); then
      printf '@fallback\0'
      pgit "$1" worktree list --porcelain | tr '\n' '\0'
      rc=${PIPESTATUS[0]}
    fi
    printf 'rc=%s\0' "$rc"
  )
  [[ "${f[-1]:-}" == rc=0 ]] || return 1
  unset 'f[-1]'
  if [[ "${f[0]:-}" == @fallback ]]; then
    fb=1
    f=("${f[@]:1}")
  fi
  for x in "${f[@]}"; do
    case "$x" in
      "worktree "*)
        i=$((i + 1))
        WT_PATH[i]="${x#worktree }" WT_BRANCH[i]="" WT_HEAD[i]="" WT_FLAG[i]=" "
        ;;
      "") ;;
      *)
        ((i >= 0)) || return 1
        case "$x" in
          "HEAD "*) WT_HEAD[i]="${x#HEAD }" ;;
          "branch "*) WT_BRANCH[i]="${x#branch }" ;;
          bare | detached | locked* | prunable*) WT_FLAG[i]+="${x%% *} " ;;
          *) ((fb)) && return 1 || WT_FLAG[i]+="${x%% *} " ;;
        esac
        ;;
    esac
  done
  ((i >= 0)) || return 1
  [[ "${WT_PATH[0]}" == /* ]] || return 1
  mapfile -d '' -t WT_REAL < <("${TO[@]}" realpath -m -z -- "${WT_PATH[@]}" 2>/dev/null)
  [[ ${#WT_REAL[@]} -eq ${#WT_PATH[@]} ]]
}

# default_branch DIR — DEF: origin/HEAD's branch, else master or main when
# exactly one of them exists. Non-zero when neither can be told.
default_branch() {
  local r
  DEF=""
  if r=$(pgit "$1" symbolic-ref -q refs/remotes/origin/HEAD) && [[ "$r" == refs/remotes/origin/?* ]]; then
    DEF="${r#refs/remotes/origin/}"
  else
    r=$(pgit "$1" for-each-ref --format='%(refname)' refs/heads/master refs/heads/main) || return 1
    [[ "$r" == refs/heads/master || "$r" == refs/heads/main ]] && DEF="${r#refs/heads/}"
  fi
  [[ -n "$DEF" ]]
}

# tip_safe DIR SHA [NAME] — no commit of SHA exists only locally: (a) it is an
# ancestor of the default branch, (b) a remote-tracking ref contains it, or
# (c) NAME's upstream is a remote-tracking ref that is [gone].
tip_safe() {
  local r
  [[ "$2" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || return 1
  if default_branch "$1" && pgit "$1" rev-parse -q --verify "refs/heads/$DEF^{commit}" >/dev/null &&
    pgit "$1" merge-base --is-ancestor "$2" "refs/heads/$DEF"; then
    return 0
  fi
  r=$(pgit "$1" for-each-ref --count=1 --contains "$2" --format='%(refname)' refs/remotes/) && [[ "$r" == refs/remotes/?* ]] && return 0
  [[ -n "${3:-}" ]] || return 1
  r=$(pgit "$1" for-each-ref --format='%(refname)%09%(upstream)%09%(upstream:track)' "refs/heads/$3") || return 1
  [[ "$r" == "refs/heads/$3"$'\t'refs/remotes/?*$'\t[gone]' ]]
}

# branch_safe DIR NAME — `git -C DIR branch -D NAME` loses no commit: NAME is a
# valid branch other than the default, checked out in no worktree (except one
# this command removes first, after its own probe), and its tip passes tip_safe.
branch_safe() {
  local sha i
  [[ "$2" =~ ^[A-Za-z0-9_][A-Za-z0-9._/+-]*$ && "$2" != HEAD ]] || return 1
  repo_ok "$1" || return 1
  pgit "$1" check-ref-format "refs/heads/$2" || return 1
  default_branch "$1" && [[ "$2" != "$DEF" ]] || return 1
  load_wts "$1" || return 1
  for i in "${!WT_PATH[@]}"; do
    if [[ "${WT_BRANCH[i]}" == "refs/heads/$2" ]]; then
      [[ "$REMOVED" == *$'\n'"${WT_REAL[i]}"$'\n'* ]] || return 1
    fi
  done
  sha=$(pgit "$1" rev-parse -q --verify "refs/heads/$2^{commit}") || return 1
  tip_safe "$1" "$sha" "$2"
}

# worktree_removed DIR PATH — record in REMOVED every worktree that
# `git -C DIR worktree remove --force PATH` could pick, so a later `branch -D` of
# its branch is not refused as checked out. The remove itself is allowed
# outright (rule git-worktree-remove); this only resolves the target. git
# matches PATH as a unique suffix of a worktree path first, then by real path,
# so every worktree either way would pick must be linked (not the main one, not
# bare), present, and the top of a worktree of the same repository.
worktree_removed() {
  local abs real i w lt lp add=""
  local -a cand=()
  repo_ok "$1" || return 1
  load_wts "$1" || return 1
  if [[ "$2" == /* ]]; then abs="$2"; else abs="$1/$2"; fi
  real=$("${TO[@]}" realpath -m -- "$abs" 2>/dev/null) && [[ "$real" == /* ]] || return 1
  lt="${2,,}"
  for i in "${!WT_PATH[@]}"; do
    lp="${WT_PATH[i],,}"
    if [[ "${WT_REAL[i]}" == "$real" || "$lp" == "$lt" || "$lp" == */"$lt" || "${WT_REAL[i],,}" == */"$lt" ]]; then
      cand+=("$i")
    fi
  done
  ((${#cand[@]} > 0)) || return 1
  for i in "${cand[@]}"; do
    ((i > 0)) || return 1
    [[ "${WT_FLAG[i]}" != *" bare "* ]] || return 1
    w="${WT_REAL[i]}"
    [[ -d "$w" && ! -L "$w" ]] || return 1
    repo_ok "$w" || return 1
    [[ "${COMMON[$w]}" == "${COMMON[$1]}" ]] || return 1
    [[ "$(pgit "$w" rev-parse --show-toplevel)" == "$w" ]] || return 1
    add+="$w"$'\n'
  done
  REMOVED+="$add"
  return 0
}

# demote_deletes — RES holds a top-level ASK. Sets RES[0]=PASS and returns 0
# only if every danger id is demotable, the engine sent d items, and each
# probes safe in order (a worktree removed earlier frees its branch; a
# worktree d item is only resolved, see worktree_removed).
demote_deletes() {
  local i item ids=0 v rest kind dir t
  local -a ds=() fld=()
  ((${#PTO[@]} > 0)) || return 1
  command -v git >/dev/null 2>&1 && command -v realpath >/dev/null 2>&1 || return 1
  for v in GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT \
    GIT_REPLACE_REF_BASE GIT_GRAFT_FILE; do
    [[ -z "${!v:-}" ]] || return 1
  done
  for ((i = 4; i < ${#RES[@]}; i++)); do
    item="${RES[i]}"
    case "${item%%$'\t'*}" in
      i)
        [[ "$DEMOTE_IDS" == *" ${item#*$'\t'} "* ]] || return 1
        ids=$((ids + 1))
        ;;
      d) ds+=("${item#*$'\t'}") ;;
    esac
  done
  ((ids > 0 && ${#ds[@]} > 0)) || return 1
  REMOVED=$'\n'
  for item in "${ds[@]}"; do
    fld=()
    rest="$item"
    while [[ "$rest" == *$'\t'* ]]; do
      fld+=("${rest%%$'\t'*}")
      rest="${rest#*$'\t'}"
    done
    fld+=("$rest")
    ((${#fld[@]} >= 4)) || return 1
    kind="${fld[0]}" dir="${fld[2]}"
    [[ "$dir" == /* ]] || return 1
    case "$kind" in
      branch)
        for t in "${fld[@]:3}"; do
          branch_safe "$dir" "$t" || return 1
        done
        ;;
      worktree)
        [[ ${#fld[@]} -eq 4 ]] || return 1
        worktree_removed "$dir" "${fld[3]}" || : # unresolved: its branch stays checked out
        ;;
      *) return 1 ;;
    esac
  done
  [[ -n "${PM_GATE_DEBUG:-}" ]] && printf 'demoted: %s\n' "${RES[1]}" >&2
  RES[0]=PASS
  return 0
}

# ---------- lenient tier ----------
# Rules whose ASK the lenient tier hands to the normal permission flow (Claude's
# auto-mode classifier, the user's own rules): they fire on keywords or force
# flags and are mostly benign in practice. Everything else keeps asking:
# persistence, zfs/zpool, secret upload, history rewrites on a remote, reset
# --hard, device and filesystem wipes, power, firewall and every structural ask
# (write-check). Structural asks the hook could not analyse (oversize,
# parse-error, engine-error) are deferred too, see structural_defer.
LENIENT_IDS=" interp-inline-exec fs-rm-recursive-broad git-branch-force-delete git-branch-delete-force
 git-worktree-remove-force docker-rm-force docker-obj-rm-force git-c-exec-key git-config-exec-key "

# tier_demote — RES holds an ASK. In the lenient tier, when every danger id of
# the ASK is in LENIENT_IDS, turns it into a PASS (never an allow), logs it as
# `defer-tier`, and returns 0. Any other ASK (no ids, unknown id) returns 1.
tier_demote() {
  local i item ids=0 aud
  [[ "$TIER" == lenient ]] || return 1
  for ((i = 4; i < ${#RES[@]}; i++)); do
    item="${RES[i]}"
    [[ "${item%%$'\t'*}" == i ]] || continue
    [[ "$LENIENT_IDS" == *" ${item#*$'\t'} "* ]] || return 1
    ids=$((ids + 1))
  done
  ((ids > 0)) || return 1
  aud=$("${TO[@]}" jq -c '.decision = "defer-tier"' <<<"${RES[3]}" 2>/dev/null) && [[ -n "$aud" ]] && audit_write "$aud"
  [[ -n "${PM_GATE_DEBUG:-}" ]] && printf 'tier-demoted: %s\n' "${RES[1]}" >&2
  RES[0]=PASS
  return 0
}

# structural_defer — RES holds an ASK from ask_reason. In the lenient tier a
# structural ask the hook could not analyse (oversize, parse-error, engine-error)
# is handed to the normal permission flow instead of prompting: logs it as
# `defer-tier` and returns 0. Never an allow. Write-check asks do not defer.
structural_defer() {
  local aud
  [[ "$TIER" == lenient && "${DEFERRABLE:-0}" == 1 ]] || return 1
  aud=$("${TO[@]}" jq -c '.decision = "defer-tier"' <<<"${RES[3]}" 2>/dev/null) && [[ -n "$aud" ]] && audit_write "$aud"
  [[ -n "${PM_GATE_DEBUG:-}" ]] && printf 'tier-deferred: %s\n' "${RES[1]}" >&2
  return 0
}

emit() { # emit HOOK_JSON AUDIT_JSON
  local out="$1" flat
  if structural_defer; then exit 0; fi
  audit_write "$2"
  # Copilot reads flat fields; the engine renders Claude's nested hookSpecificOutput.
  if [[ "$HOST" == copilot ]]; then
    flat=$(printf '%s' "$out" | "${TO[@]}" jq -c '.hookSpecificOutput | {permissionDecision, permissionDecisionReason}' 2>/dev/null) || flat=""
    [[ -n "$flat" ]] || exit 0
    out="$flat"
  fi
  printf '%s\n' "$out"
  exit 0
}

# split_extras DEPTH REMOTE — sort the tagged engine items in RES[4..].
split_extras() {
  local i item tag
  for ((i = 4; i < ${#RES[@]}; i++)); do
    item="${RES[i]}"
    tag="${item%%$'\t'*}"
    case "$tag" in
      p) ((${1} < MAX_DEPTH)) && queue+=("$(($1 + 1))"$'\t'"$2"$'\t'"${item#*$'\t'}") ;;
      s) ((${1} < MAX_DEPTH)) && queue+=("$(($1 + 1))"$'\t'1$'\t'"${item#*$'\t'}") ;;
      r | a | x) cands+=("$item") ;;
      g) gits+=("${item#*$'\t'}") ;;
      c) chdirs+=("${item#*$'\t'}") ;;
      t) tscripts+=("${item#*$'\t'}") ;;
      w) [[ "$2" == 0 ]] && writes+=("$item") ;;
    esac
  done
}

# strip_quoted_heredocs TEXT — TEXT without the bodies of heredocs whose
# delimiter is quoted (<<'EOF', <<"EOF", <<-'EOF'). Such a body is inert data, one
# literal to the parser, so it must not count toward the size and operator limits
# below: `cat > file <<'EOF'` with a long Markdown table is a plain file write.
# Only those limits read the result; the full text is still parsed and classified
# (shfmt's time limit, MAX_AST_BYTES and MAX_AST_DEPTH still ask when it is
# padded), so a body this scan misjudges can only make a check stricter. One
# heredoc per line is recognised; an unquoted delimiter (its body expands) and a
# second heredoc on the same line keep counting in full.
strip_quoted_heredocs() {
  local line out="" delim="" dash=0 body
  local re="<<(-?)[[:space:]]*('([A-Za-z0-9_.-]+)'|\"([A-Za-z0-9_.-]+)\")"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -n "$delim" ]]; then
      body="$line"
      ((dash)) && body="${body#"${body%%[!$'\t']*}"}"
      [[ "$body" == "$delim" ]] && delim=""
      continue
    fi
    out+="$line"$'\n'
    if [[ "$line" =~ $re ]]; then
      delim="${BASH_REMATCH[3]:-${BASH_REMATCH[4]}}"
      [[ "${BASH_REMATCH[1]}" == - ]] && dash=1 || dash=0
    fi
  done <<<"$1"
  printf '%s' "$out"
}

queue=() cands=() gits=() chdirs=() tscripts=() writes=()
RES=()
SIZED="$CMD"
[[ "$CMD" == *'<<'* ]] && SIZED=$(strip_quoted_heredocs "$CMD")
# A bound on the raw text too, so heredoc bodies cannot grow without limit.
if ((${#CMD} > MAX_RAW_BYTES)); then
  oversize "over $MAX_RAW_BYTES characters" && emit "${RES[2]}" "${RES[3]}"
  exit 0
fi
if ((${#SIZED} > MAX_CMD_BYTES)); then
  oversize "over $MAX_CMD_BYTES characters" && emit "${RES[2]}" "${RES[3]}"
  exit 0
fi
# Each | or & usually nests the syntax tree one level deeper (see classify):
# skip a parse that would take seconds.
_ops=${SIZED//[^|&]/}
if ((${#_ops} > MAX_OPS)); then
  oversize "over $MAX_OPS pipe and list operators" && emit "${RES[2]}" "${RES[3]}"
  exit 0
fi
unset _ops
classify "$CMD" 0 || exit 0
case "${RES[0]}" in
  DENY) emit "${RES[2]}" "${RES[3]}" ;;
  # A demoted ASK continues as a PASS: its payloads and write targets are
  # still checked below.
  ASK) demote_deletes || tier_demote || emit "${RES[2]}" "${RES[3]}" ;;
esac
split_extras 0 0

if [[ "${RES[0]}" == ALLOW ]]; then
  hook="${RES[2]}" audit="${RES[3]}"
  if ((${#gits[@]} > 0)); then
    ((${#gits[@]} == 1)) || exit 0
    git_clean "${gits[0]}" || exit 0
  fi
  if ((${#tscripts[@]} > 0)); then
    # The engine resolved each script lexically inside the trusted project; a
    # symlink must not lead out of it.
    real=$(realpath -m -- "$PROJ" 2>/dev/null) || exit 0
    for _s in "${tscripts[@]}"; do
      _r=$(realpath -m -- "$_s" 2>/dev/null) || exit 0
      [[ "$_r" == "$real"/* ]] || exit 0
    done
  fi
  if ((${#cands[@]} > 0)); then
    resolve_check "${cands[@]}" || exit 0
    [[ "${RES[0]}" == OK ]] || exit 0
  fi
  emit "$hook" "$audit"
fi

# PASS: re-parse program-text payloads for danger rules (breadth first). A
# payload of ssh/mosh is remote: its write targets are not resolved locally.
seen=0
while ((${#queue[@]} > 0 && seen < MAX_PAYLOADS)); do
  item="${queue[0]}"
  queue=("${queue[@]:1}")
  seen=$((seen + 1))
  depth="${item%%$'\t'*}"
  rest="${item#*$'\t'}"
  remote="${rest%%$'\t'*}"
  text="${rest#*$'\t'}"
  [[ -n "$text" ]] || continue
  classify "$text" "$depth" || continue
  case "${RES[0]}" in
    ASK)
      structural_defer && continue # payload not analysable: defer, keep the rest
      tier_demote || emit "${RES[2]}" "${RES[3]}"
      ;;
    DENY) emit "${RES[2]}" "${RES[3]}" ;;
  esac
  cands=() gits=()
  split_extras "$depth" "$remote"
done

# Write targets of a PASS: promote to ASK when a symlink makes one resolve to a
# persistence, registry-config, device or kernel-trigger path. A check that
# could not run asks (padding a symlinked target with 130 others must not hide
# it): an overflow, a realpath failure or a failed check engine run. Only a
# missing or non-GNU realpath passes through, like any missing dependency. A
# failed allow check above only loses the allow, so it passes through.
if ((${#writes[@]} > 0)); then
  rc=0
  DEFERRABLE=0 # a deferred payload must not defer the write-check ask
  resolve_check "${writes[@]}" || rc=$?
  case "$rc" in
    0) [[ "${RES[0]}" == ASK ]] && emit "${RES[2]}" "${RES[3]}" ;;
    1)
      ask_reason "permission-manager: could not check write targets (over $MAX_PATHS targets, $MAX_PATH_BYTES bytes, or realpath failed) [write-check]"
      emit "${RES[2]}" "${RES[3]}"
      ;;
    2)
      ask_reason "permission-manager: could not check write targets [engine-error]"
      emit "${RES[2]}" "${RES[3]}"
      ;;
  esac
fi
exit 0
