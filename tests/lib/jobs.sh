#!/usr/bin/env bash
# jobs.sh — how many things to run at once.
#
# Sourced, not executed. `default_jobs` prints the effective CPU count: nproc,
# capped by the cgroup CPU quota when one is set. Containers routinely report the
# host's core count from nproc while throttling the process to a few CPUs (a
# 32-core host with a 4-CPU quota), and sizing a worker pool off nproc there only
# adds contention.
#
# Callers let an environment variable override the result and treat "1" as
# "run serially" (useful for debugging and for a clean baseline timing).

default_jobs() {
  local n quota period
  n=$(nproc 2>/dev/null || echo 4)
  if read -r quota period </sys/fs/cgroup/cpu.max 2>/dev/null && [[ "$quota" =~ ^[0-9]+$ && "$period" =~ ^[0-9]+$ && "$period" -gt 0 ]]; then
    local cpus=$(((quota + period - 1) / period))
    ((cpus < n)) && n=$cpus
  fi
  ((n < 1)) && n=1
  echo "$n"
}
