#!/usr/bin/env bash
# herdr-bg-report.sh — mirror Claude Code background work into an hc terminal label.
# Hook events: Stop, SubagentStop (write label `bg`), SessionEnd (remove it).
# Never fails the session: always exits 0, prints nothing.
# Env: HC_TERMINAL_ID (required), HERDR_BG_HC (hc binary, default hc),
#      HERDR_BG_NOW_MS (override clock, tests only).

set -u
exec >/dev/null 2>&1

HC="${HERDR_BG_HC:-hc}"
MAX_BYTES=3500

main() {
  [[ -n "${HC_TERMINAL_ID:-}" ]] || return 0
  command -v "$HC" >/dev/null 2>&1 || return 0
  command -v jq >/dev/null 2>&1 || return 0

  local input event now existing prev value
  input=$(cat)
  event=$(jq -r '.hook_event_name // empty' <<<"$input" 2>/dev/null) || return 0

  if [[ "$event" == "SessionEnd" ]]; then
    "$HC" label "$HC_TERMINAL_ID" "bg=" || true
    return 0
  fi
  [[ "$event" == "Stop" || "$event" == "SubagentStop" ]] || return 0

  now="${HERDR_BG_NOW_MS:-$(date +%s%3N)}"

  # Previous label value (JSON string inside .labels.bg) for `since` carry-over.
  existing=$("$HC" get "$HC_TERMINAL_ID" 2>/dev/null) || existing=""
  prev=$(jq -c '(.labels.bg // "") | (fromjson? // {})' <<<"$existing" 2>/dev/null) || prev="{}"
  [[ -n "$prev" ]] || prev="{}"

  value=$(jq -cn --argjson in "$input" --argjson prev "$prev" --argjson now "$now" --argjson max "$MAX_BYTES" '
    def clip: gsub("[\r\n\t]+"; " ") | .[0:120];
    ($prev.tasks // [] | map({key: (.id | tostring), value: .since}) | from_entries) as $seen
    | [ ($in.background_tasks // [])[]
        | {id: (.id | tostring),
           type: (.type // "unknown"),
           desc: ((.description // .command // .name // "") | tostring | clip),
           agent_type: .agent_type,
           since: ($seen[(.id | tostring)] // $now)}
        | with_entries(select(.value != null)) ] as $tasks
    | [ ($in.session_crons // [])[]
        | {id: (.id | tostring), schedule: .schedule, recurring: (.recurring // false)} ] as $crons
    | def build($t; $trunc):
        {v: 1, at: $now, tasks: $t, crons: $crons}
        + (if $trunc then {truncated: true} else {} end);
      def size: tojson | utf8bytelength;
      if ($tasks | length) == 0 and ($crons | length) == 0 then empty
      else
        build($tasks; false) as $full
        | if ($full | size) <= $max then $full
          else
            ($tasks | map(del(.desc))) as $nodesc
            | build($nodesc; true) as $b
            | if ($b | size) <= $max then $b
              else
                ($nodesc | sort_by(.since) | reverse) as $newest
                | [range($newest | length; -1; -1)
                   | build($newest[0:.]; true) | select(size <= $max)] | first
              end
          end
      end' 2>/dev/null) || return 0

  if [[ -z "$value" ]]; then
    "$HC" label "$HC_TERMINAL_ID" "bg=" || true
  else
    "$HC" label "$HC_TERMINAL_ID" "bg=$value" || true
  fi
}

main || true
exit 0
