def toplevel_class($s):
  if $s.role == "release-manager" then "release-mgr"
  elif ($s.role == null or $s.role == "worker") and ($s.fp | IN("critic", "release-mgr")) then $s.fp
  elif $s.role then $s.role
  else "unknown" end;
def zero: { calls: 0, i: 0, o: 0, cr: 0, c5: 0, c1: 0, nano: 0, unp: 0, models: {} };
def ekey: "\(.day)|\(.session)|\(.phase)" + (if (.account // "unknown") == "unknown" then "" else "|\(.account)" end);
[inputs] as $all
| ( $all | map(select(.meta.parent == null) | { key: .meta.session, value: toplevel_class(.) }) | from_entries ) as $top
| ( [ $all[] | . as $s | $s.meta.parent as $par
      | ( if $par == null then toplevel_class($s)
          elif ($s.meta.agent_type | IN("judge", "judge-ro")) then "judge"
          elif $s.meta.agent_type == "brief-drafter" then "brief-drafter"
          else "subagent" end ) as $class
      | ( if $class | IN("chief", "brief-drafter") then "chief-turns"
          elif $class == "judge" then "judge"
          elif $class | IN("critic", "release-mgr", "graph-eval", "bots") then $class
          elif $class == "subagent" then (if $top[$par] == "chief" then "chief-turns" else "agent" end)
          else null end ) as $whole
      | $s.agg | to_entries[] | (.key | split("|")) as $kp
      | { day: $kp[0], session: $s.meta.session, parent: $par, class: $class, phase: ($whole // $kp[1]), account: ($kp[2] // "unknown"), whole: ($whole != null), v: .value } ]
    | group_by([.day, .session, .phase, .account])
    | map( . as $g | $g[0] as $h
        | ( reduce $g[].v as $v (zero;
              reduce ("calls", "i", "o", "cr", "c5", "c1", "nano", "unp") as $f (.; .[$f] += $v[$f])
              | .models += ($v.models)) ) as $t
        | ( $t.models | keys ) as $ms
        | { kind: "phase-cost", day: $h.day, session: $h.session, parent: $h.parent,
            lane: (if ($ms | all(startswith("claude-"))) then "claude" elif ($ms | all(startswith("gpt-"))) then "codex" else "other" end),
            class: $h.class, model: ($ms | join(",")), phase: $h.phase, account: $h.account, phase_rule: "v1", role_rule: "launch-record-v3", usage_rule: "final-v2",
            calls: $t.calls, in: $t.i, out: $t.o, cache_read: $t.cr, cc_5m: $t.c5, cc_1h: $t.c1,
            usd: (if $t.unp == $t.calls then null else ($t.nano / 1000000000) end),
            mark: (if $t.unp > 0 then "unpriced" elif $h.whole then "counted" else "derived" end) } ) ) as $rows
| ( $rows | map({ key: ekey, value: . }) | from_entries ) as $now
| $em[0] as $prev
| ( $prev | to_entries | map(select(($now[.key]) == null) | (.value | fromjson) | select(.calls != 0)
      | .calls = 0 | .in = 0 | .out = 0 | .cache_read = 0 | .cc_5m = 0 | .cc_1h = 0 | .usd = (if .usd == null then null else 0 end)) ) as $closed
| ( ($rows + $closed) | map(select(($prev[ekey]) != tojson)) ) as $changed
| { rows: $changed, emitted: ($prev + ($changed | map({ key: ekey, value: tojson }) | from_entries)) }
