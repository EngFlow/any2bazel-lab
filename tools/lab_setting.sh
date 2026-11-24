#!/usr/bin/env bash
# Copyright 2026 EngFlow Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Where this lab's records live: the one place that answers it.
#
#   tools/lab_setting.sh records-root           print the records root, or fail saying how to set it
#   tools/lab_setting.sh status-file            print the path of the outer agent's task list
#   tools/lab_setting.sh harness-version        print the inner agent's client version, or fail saying how to set it
#   tools/lab_setting.sh bazel-seed             print "VERSION SHA256": the Bazel each run starts with
#   tools/lab_setting.sh slice-caps             print "MEMORY SWAP CPU TASKS": the caps on all runs together
#   tools/lab_setting.sh min-free-gb            print the free disk, in GB, below which preflight refuses a launch
#   tools/lab_setting.sh model                  print the model every inner agent is launched with, or fail saying how to set it
#   tools/lab_setting.sh judge-sha [FALLBACK]   print the commit of the judge to compare with (see A2B_JUDGE_SHA)
#   tools/lab_setting.sh --init-records DIR     make DIR a records root (creates it if needed), and link
#                                               this checkout's tools/ into it; safe to run again
#
# The tools and documents are in this repository. The records an operator's experiments produce
# (runs/, verification/, the run index, a study's working files) are kept somewhere else, the
# RECORDS ROOT, which is usually a git repository of the operator's own.
#
# A setting is looked up in this order:
#   1. the environment variable of the same name
#   2. the line NAME=value in lab.local.conf at this repository's root (git-ignored; copy
#      lab.local.conf.example). The file is read as text and never executed.
#
# Settings:
#   A2B_RECORDS_ROOT   an absolute path. No default: with it unset this script REFUSES. A silent
#                      default would start a second set of records the first time a variable failed
#                      to reach a subshell, and allocate run 001 twice.
#   A2B_STATUS_FILE    an absolute path, or a path relative to the records root. Default: STATUS.md
#                      in the records root. This file need not exist.
#
#   A2B_HARNESS_VERSION  the version of the client that runs the inner agent, which is a condition of
#                      every run: for Claude Code, what `claude --version` prints first, e.g. 2.1.270.
#                      No default: the operator decides it and declares it. preflight.sh refuses to
#                      launch unless the runner's client is this version, and collect_run.sh checks
#                      each transcript against it.
#   A2B_HARNESS        which client that is. Only `claude-code` is implemented, and it is the default.
#
#   A2B_BAZEL_VERSION, A2B_BAZEL_SHA256
#                      the Bazel release copied into each run's cold cache, and the sha256 of its
#                      linux-x86_64 binary (the .sha256 file beside the release asset). Set both or
#                      neither. Default: 9.2.0, the version the first lab's runs used.
#
#   A2B_SLICE_MEM_MAX, A2B_SLICE_SWAP_MAX, A2B_SLICE_CPU_QUOTA, A2B_SLICE_TASKS_MAX
#                      the caps on all runs together, as systemd writes them (80G, 8G, 2800%, 32768).
#                      tools/caps/install_slice.sh installs them and tools/run_capped.sh gives a run
#                      that is alone the whole of them. Default, from this machine: memory is what is
#                      left after reserving an eighth of RAM (at least 4 GiB) for everything else;
#                      CPU is what is left after reserving an eighth of the cores (at least 2); swap
#                      is a tenth of the memory cap; 32768 tasks.
#
#   A2B_JUDGE_SHA      the full commit of the installed judge (tools/judge/install_judge.sh) that a
#                      study compares every run with, when that is not each run's own skill version.
#                      Unset, a tool that works on one run uses that run's skill commit; a tool with
#                      no run to ask uses the installed judge if exactly one is installed.
#
#   A2B_MIN_FREE_GB    free disk, in GB, on the filesystem of your home directory, below which
#                      preflight refuses a launch. Default: 100. Builds fill disks quickly; lower it
#                      knowingly. (A wave of runs also stops itself below 50 GB free:
#                      tools/wave/sampler.sh, A2B_ABORT_DISK_GB.)
#
# A records root is a directory holding the marker file .a2b-records, which only --init-records
# writes. A mistyped path is therefore refused instead of being filled with records. --init-records
# also puts a link named `tools` there, to this checkout's tools/, and lists it in the root's
# .gitignore. The records root is where an operator works: `tools/new_run.sh`, `runs/NNN-slug`. A tool
# that handles records and is started from this checkout instead goes there by itself
# (tools/lab_env.sh).
#
# A2B_LAB_CONF names a different settings file; the tests use it.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
CONF=${A2B_LAB_CONF:-$LAB/lab.local.conf}
MARKER=.a2b-records

die(){ echo "lab_setting: $*" >&2; exit 1; }

# setting NAME: the environment's value, else the settings file's, else empty.
setting(){
  local name=$1 v=${!1:-}
  if [ -z "$v" ] && [ -f "$CONF" ]; then
    v=$(sed -n "s/^[[:space:]]*$name[[:space:]]*=[[:space:]]*//p" "$CONF" | tail -1 | sed 's/[[:space:]]*$//')
    v=${v#\"}; v=${v%\"}
  fi
  printf '%s' "$v"
}

records_root(){
  local r; r=$(setting A2B_RECORDS_ROOT)
  [ -n "$r" ] || die "no records root is set. Set A2B_RECORDS_ROOT in $CONF (see lab.local.conf.example) or in the environment. To make a new one: tools/lab_setting.sh --init-records DIR"
  case "$r" in /*) ;; *) die "A2B_RECORDS_ROOT must be an absolute path, got '$r'" ;; esac
  [ -d "$r" ] || die "the records root '$r' is not a directory"
  [ -f "$r/$MARKER" ] || die "'$r' is not a records root: it has no $MARKER file. If it should be one: tools/lab_setting.sh --init-records '$r'"
  (cd "$r" && pwd -P)
}

case "${1:-}" in
  records-root) records_root ;;
  status-file)
    s=$(setting A2B_STATUS_FILE)
    case "$s" in
      /*) printf '%s\n' "$s" ;;
      *) r=$(records_root) || exit 1; printf '%s\n' "$r/${s:-STATUS.md}" ;;
    esac ;;
  harness-version)
    h=$(setting A2B_HARNESS); [ -z "$h" ] || [ "$h" = claude-code ] || die "A2B_HARNESS is '$h'; only claude-code is implemented"
    v=$(setting A2B_HARNESS_VERSION)
    [ -n "$v" ] || die "no harness version is set. Decide which version of the inner agent's client your runs use, and set A2B_HARNESS_VERSION in $CONF (see lab.local.conf.example) or in the environment"
    [[ "$v" =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "A2B_HARNESS_VERSION must be a version number like 2.1.270, got '$v'"
    printf '%s\n' "$v" ;;
  bazel-seed)
    v=$(setting A2B_BAZEL_VERSION); h=$(setting A2B_BAZEL_SHA256)
    if [ -z "$v" ] && [ -z "$h" ]; then
      v=9.2.0; h=7668a95db1250f12c40407251e4e203b4ec8bf39bc495d2f485b2d8c99048694   # = bazel-9.2.0-linux-x86_64.sha256 on GitHub, checked 2026-09-13
    fi
    [ -n "$v" ] && [ -n "$h" ] || die "A2B_BAZEL_VERSION and A2B_BAZEL_SHA256 go together: set both in $CONF, or neither for the default"
    [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "A2B_BAZEL_VERSION must be a release like 9.2.0, got '$v'"
    [[ "$h" =~ ^[0-9a-f]{64}$ ]] || die "A2B_BAZEL_SHA256 must be the 64 hex digits of bazel-$v-linux-x86_64.sha256, got '$h'"
    printf '%s %s\n' "$v" "$h" ;;
  judge-sha)
    j=$(setting A2B_JUDGE_SHA); [ -n "$j" ] || j=${2:-}
    if [ -z "$j" ]; then
      mapfile -t inst < <(find "${A2B_JUDGE_DIR:-/srv/a2b/judge}" -mindepth 2 -maxdepth 2 -type d -name scripts 2>/dev/null | awk -F/ '{print $(NF-1)}' | sort)
      case ${#inst[@]} in
        1) j=${inst[0]} ;;
        0) die "no judge is installed: tools/judge/install_judge.sh <commit>" ;;
        *) die "${#inst[@]} judges are installed and this tool has no run to take one from. Say which: A2B_JUDGE_SHA=<full commit> in $CONF (installed: ${inst[*]})" ;;
      esac
    fi
    [[ "$j" =~ ^[0-9a-f]{40}$ ]] || die "the judge's commit must be 40 hex digits, got '$j' (A2B_JUDGE_SHA)"
    printf '%s\n' "$j" ;;
  model)
    m=$(setting A2B_MODEL)
    [ -n "$m" ] || die "no model is set. The operator decides which model the inner agents run on; set A2B_MODEL in $CONF (see lab.local.conf.example) or in the environment"
    [[ "$m" =~ ^[A-Za-z0-9._:@/-]+$ ]] || die "A2B_MODEL must be a model id with no spaces, got '$m'"
    printf '%s\n' "$m" ;;
  min-free-gb)
    g=$(setting A2B_MIN_FREE_GB); g=${g:-100}
    [[ "$g" =~ ^[0-9]+$ ]] || die "A2B_MIN_FREE_GB must be a whole number of GB, got '$g'"
    printf '%s\n' "$g" ;;
  slice-caps)
    mem=$(setting A2B_SLICE_MEM_MAX); swap=$(setting A2B_SLICE_SWAP_MAX); cpu=$(setting A2B_SLICE_CPU_QUOTA); tasks=$(setting A2B_SLICE_TASKS_MAX)
    if [ -z "$mem" ]; then
      gib=$(( $(awk '/^MemTotal:/{print $2}' "${A2B_MEMINFO:-/proc/meminfo}") / 1048576 )); keep=$(( gib / 8 )); [ "$keep" -ge 4 ] || keep=4
      m=$(( gib - keep )); [ "$m" -ge 1 ] || m=1; mem=${m}G
    fi
    [[ "$mem" =~ ^[0-9]+[KMGT]$ ]] || die "A2B_SLICE_MEM_MAX must look like 80G, got '$mem'"
    if [ -z "$swap" ]; then s=$(( $(numfmt --from=iec "$mem") / 10737418240 )); [ "$s" -ge 1 ] || s=1; swap=${s}G; fi
    [[ "$swap" =~ ^[0-9]+[KMGT]$ ]] || die "A2B_SLICE_SWAP_MAX must look like 8G, got '$swap'"
    if [ -z "$cpu" ]; then
      n=${A2B_NPROC:-$(nproc)}; keep=$(( n / 8 )); [ "$keep" -ge 2 ] || keep=2
      c=$(( n - keep )); [ "$c" -ge 1 ] || c=1; cpu=$(( c * 100 ))%
    fi
    [[ "$cpu" =~ ^[0-9]+%$ ]] || die "A2B_SLICE_CPU_QUOTA must look like 2800% (100% is one core), got '$cpu'"
    tasks=${tasks:-32768}; [[ "$tasks" =~ ^[0-9]+$ ]] || die "A2B_SLICE_TASKS_MAX must be a number, got '$tasks'"
    printf '%s %s %s %s\n' "$mem" "$swap" "$cpu" "$tasks" ;;
  --init-records)
    d=${2:-}; case "$d" in /*) ;; *) die "--init-records needs an absolute path" ;; esac
    mkdir -p "$d" || die "cannot create '$d'"
    if [ -f "$d/$MARKER" ]; then echo "already a records root: $d"
    else
      printf 'any2bazel-lab records root. Created %s by tools/lab_setting.sh --init-records.\n' "$(date -I)" > "$d/$MARKER" \
        || die "cannot write $d/$MARKER"
      echo "records root created: $d"
      echo "now set A2B_RECORDS_ROOT=$d in $CONF"
    fi
    # The link that makes the records root the place to work: inside it, tools/..., runs/... and
    # verification/... are the paths the tools and the documents use (tools/lab_env.sh).
    if [ "$d/tools" -ef "$LAB/tools" ]; then :
    elif [ -e "$d/tools" ] || [ -L "$d/tools" ]; then
      die "'$d/tools' exists and is not this checkout's tools ($LAB/tools). Move it away, then run this again"
    else
      ln -s "$LAB/tools" "$d/tools" || die "cannot link $d/tools"
      echo "linked $d/tools -> $LAB/tools"
    fi
    # An agent started in the records root reads that directory's CLAUDE.md, not this repository's.
    if [ ! -e "$d/CLAUDE.md" ]; then
      printf '%s\n' '# CLAUDE.md' '' \
        'This directory is the records root of an any2bazel lab: its runs, its verification log and its' \
        "studies. The lab's tools are linked here as \`tools/\`; their documents are beside them, in the tools'" \
        'own repository.' '' \
        "**Read \`$LAB/CLAUDE.md\` before doing anything here.** It says what your role is and which" \
        "documents to read next (\`$LAB/RUNBOOK.md\` first). Add what is particular to this lab below." > "$d/CLAUDE.md" \
        || die "cannot write $d/CLAUDE.md"
      echo "wrote $d/CLAUDE.md (a pointer to the tools' CLAUDE.md; add this lab's own instructions to it)"
    fi
    if ! grep -qxF '/tools' "$d/.gitignore" 2>/dev/null; then
      printf '%s\n' '# the lab tools, linked here by tools/lab_setting.sh --init-records; they are another repository' '/tools' >> "$d/.gitignore" \
        || die "cannot write $d/.gitignore"
    fi
    # What the tools leave under runs/ that is this machine's and not the record's.
    if ! grep -qxF 'runs/*/target' "$d/.gitignore" 2>/dev/null; then
      printf '%s\n' "# a link to a run's workspace on this machine, and the lock that allocates run numbers" 'runs/*/target' 'runs/.alloc.lock' >> "$d/.gitignore" \
        || die "cannot write $d/.gitignore"
    fi ;;
  *) die "usage: lab_setting.sh records-root | status-file | harness-version | model | bazel-seed | slice-caps | min-free-gb | judge-sha [FALLBACK] | --init-records DIR" ;;
esac
