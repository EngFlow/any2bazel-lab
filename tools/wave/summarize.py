#!/usr/bin/env python3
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

"""Summarize one wave: did anything break, was the machine the limit, do the runs' conditions hold?

    python3 tools/wave/summarize.py <wave-dir>     # writes <wave-dir>/summary.json

Reads <wave-dir>/wave.json (written by launch_wave.sh: runs, start, end, and the machine and caps the
wave ran under), <wave-dir>/host.tsv (sampler.sh), and each run's run/{resources,quota}.json,
exit_code and transcript. Safe to re-run: run it again after collect_run.sh so the quota and
transcript checks are complete.

SIZES. Utilization and the memory and CPU criteria are fractions of the machine and of the caps, so
the tool needs both. It takes them from the wave's own record (wave.json `machine`). A wave made before
launch_wave.sh recorded that gets them from the records root's conditions/history.json (`wave_machine`,
tools/runlib.py), where a lab says what its early waves ran on; failing that, from this machine and its
settings as they are now, and the summary says so (`sizes_from`).

CRITERIA. `exploded` and `notably bottlenecked` are defined by the thresholds in CRITERIA below. They
are defaults, not a law: a study that wants others puts them in <study>/wave-criteria.json (the same
keys; any subset), before its first wave, and the summary records the ones used. Do not tune them
after seeing a wave. Two memory rules are reported side by side: the one that counts, which looks at
memory that cannot be reclaimed, and the one that also counts page cache, which calls a run
bottlenecked when the kernel is only caching files.

`pending` lists checks that need collect_run.sh first. A flag that one run's transcript names another
concurrent run's paths is resolved only by an inspection recorded in wave.json `cross_run_inspection`
({"not_leak_paths": [...], "evidence": "..."}). An operator's report that the machine was unusable
during the wave is recorded in wave.json by hand, as `operator_reported_desktop_unusable`.
"""
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import history  # noqa: E402

GIB = 1024 ** 3
TOOLS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
CRITERIA = {
    "slice_cap_bound_pct": 10.0,        # % of the wave's wall time during which the slice's CPU cap was binding
    "mem_some_pct": 2.0,                # % of wall time some task waited on memory (pressure), slice or run
    "run_nonreclaimable_frac": 0.90,    # a run's peak of memory that cannot be reclaimed, as a share of its cap
    "slice_nonreclaimable_frac": 0.90,  # the same for all runs together, as a share of the slice's cap
    "peak_incl_cache_frac": 0.90,       # the second, stricter memory rule: peak including page cache
    "host_min_avail_gib": 8.0,          # the machine's available memory must not fall below this
    "slice_io_some_pct": 10.0,          # % of wall time some task waited on disk I/O
    "min_free_gb": None,                # free disk; None: the lab's floor (A2B_MIN_FREE_GB, tools/lab_setting.sh)
}


def _setting(*args):
    try:
        return subprocess.run([os.path.join(TOOLS, "lab_setting.sh"), *args], capture_output=True, text=True, timeout=30).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def _bytes(v, default=None):
    m = re.match(r"^(\d+)([KMGT]?)$", str(v or ""))
    return int(m.group(1)) * {"": 1, "K": 1024, "M": 1024**2, "G": GIB, "T": 1024 * GIB}[m.group(2)] if m else default


def _cores(v, default=None):
    v = str(v or "").rstrip("%")
    return int(v) / 100 if v.isdigit() else default


def machine_now():
    """This machine and its settings, in the form launch_wave.sh records them in wave.json."""
    try:
        mem = int(re.search(r"MemTotal:\s+(\d+)", open("/proc/meminfo").read()).group(1)) * 1024
    except (OSError, AttributeError):
        mem = None
    caps = (_setting("slice-caps").split() + [None] * 4)[:4]
    return {"cores": os.cpu_count(), "mem_bytes": mem, "slice_mem_max": caps[0], "slice_cpu_quota": caps[2]}


def sizes(wave):
    """(sizes, where they came from). sizes: host_cores, host_mem, slice_cores, slice_mem, and the per-run
    caps to assume for a run that recorded none (run_cores, run_mem)."""
    src, m = "the wave's own record (wave.json machine)", wave.get("machine")
    if not m:
        m = history().get("wave_machine")
        src = "conditions/history.json (wave_machine): this wave did not record its machine"
    if not m:
        m = machine_now()
        src = "this machine and its settings as they are NOW: the wave recorded none, and conditions/history.json names none"
    out = {"host_cores": m.get("cores"), "host_mem": m.get("mem_bytes"),
           "slice_cores": _cores(m.get("slice_cpu_quota")), "slice_mem": _bytes(m.get("slice_mem_max")),
           "run_cores": _cores(m.get("run_cpu_quota")), "run_mem": _bytes(m.get("run_mem_max"))}
    missing = [k for k in ("host_cores", "host_mem", "slice_cores", "slice_mem") if not out[k]]
    if missing:
        sys.exit(f"summarize: no usable sizes for this wave ({', '.join(missing)} unknown; source: {src}). "
                 "Record them in the records root's conditions/history.json as wave_machine (templates/history.example.json).")
    out["run_cores"] = out["run_cores"] or out["slice_cores"]     # a run with no cap of its own has the slice's
    out["run_mem"] = out["run_mem"] or out["slice_mem"]
    return out, src


def criteria(wave_dir):
    """(criteria, where they came from): the defaults, with a study's own wave-criteria.json over them."""
    t, src = dict(CRITERIA), "the tool's defaults"
    study = os.path.dirname(os.path.dirname(os.path.abspath(wave_dir)))
    try:
        own = json.load(open(os.path.join(study, "wave-criteria.json")))
        unknown = sorted(set(own) - set(CRITERIA) - {"about"})
        if unknown:
            sys.exit(f"summarize: {study}/wave-criteria.json has keys this tool does not know: {unknown}")
        t.update({k: v for k, v in own.items() if k != "about"})
        src = f"the tool's defaults, with {sorted(k for k in own if k != 'about')} from the study's wave-criteria.json"
    except OSError:
        pass
    except ValueError as e:
        sys.exit(f"summarize: {study}/wave-criteria.json is not JSON ({e})")
    if t["min_free_gb"] is None:
        try:
            t["min_free_gb"] = int(_setting("min-free-gb"))
        except ValueError:
            t["min_free_gb"] = 100
    return t, src


def rows(path):
    lines = open(path).read().splitlines()
    head = lines[0].split("\t")
    out = []
    for l in lines[1:]:
        v = l.split("\t")
        if len(v) != len(head):
            continue
        r = {}
        for k, x in zip(head, v):
            try:
                r[k] = float(x)
            except ValueError:
                r[k] = None
        out.append(r)
    return out


def delta(rs, k):
    vals = [r[k] for r in rs if r.get(k) is not None]
    return (vals[-1] - vals[0]) if len(vals) >= 2 else 0.0


def worst_window(rs, k, secs=60):
    """Largest stall share (%) over any window of about `secs`, from cumulative usec."""
    best = 0.0
    pts = [(r["epoch"], r[k]) for r in rs if r.get(k) is not None]
    j = 0
    for i in range(len(pts)):
        while j < len(pts) and pts[j][0] - pts[i][0] < secs:
            j += 1
        if j < len(pts):
            dt = pts[j][0] - pts[i][0]
            best = max(best, 100 * (pts[j][1] - pts[i][1]) / 1e6 / dt)
    return round(best, 2)


def load(p):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return None


def main():
    W = sys.argv[1].rstrip("/")
    wave = json.load(open(f"{W}/wave.json"))
    Z, sizes_from = sizes(wave)
    T, criteria_from = criteria(W)
    HOST_CORES, HOST_MEM_BYTES, SLICE_CORES, SLICE_MEM = Z["host_cores"], Z["host_mem"], Z["slice_cores"], Z["slice_mem"]
    RUN_CORES, RUN_MEM = Z["run_cores"], Z["run_mem"]
    # A field a lab recorded under another name in its early waves (conditions/history.json, wave_field_aliases).
    aliases = (history().get("wave_field_aliases") or {})
    def wave_field(name):
        return next((wave[k] for k in [name] + list(aliases.get(name, [])) if wave.get(k) is not None), None)
    rs = rows(f"{W}/host.tsv")
    if len(rs) < 2:
        sys.exit("host.tsv has fewer than 2 samples")
    wall = rs[-1]["epoch"] - rs[0]["epoch"]
    pct = lambda usec: round(100 * usec / 1e6 / wall, 2) if wall else None

    period_s = (rs[-1].get("slice_period_usec") or 100000) / 1e6
    host = {
        "wall_s": wall,
        "slice_cap_bound_pct": round(100 * delta(rs, "slice_nr_throttled") * period_s / wall, 2) if wall else None,
        "slice_throttled_cpu_s_summed_over_cpus": round(delta(rs, "slice_throttled_usec") / 1e6, 1),
        "slice_cpu_avg_cores": round(delta(rs, "slice_cpu_usec") / 1e6 / wall, 2),
        "host_cpu_some_pct": pct(delta(rs, "host_cpu_some")),
        "slice_cpu_some_pct": pct(delta(rs, "slice_cpu_some")),
        "slice_mem_some_pct": pct(delta(rs, "slice_mem_some")),
        "slice_io_some_pct": pct(delta(rs, "slice_io_some")),
        "host_mem_some_pct": pct(delta(rs, "host_mem_some")),
        "host_io_some_pct": pct(delta(rs, "host_io_some")),
        "slice_mem_peak_bytes": max(r["slice_mem"] or 0 for r in rs),
        "host_min_mem_avail_gib": round(min(r["host_mem_avail_kb"] or 0 for r in rs) / 1024 ** 2, 2),
        "max_load1": max(r["load1"] or 0 for r in rs),
        "min_free_gb": min(r["disk_free_gb"] or 0 for r in rs),
        "disk_read_gib": round(delta(rs, "disk_rd") * 512 / GIB, 2),
        "disk_write_gib": round(delta(rs, "disk_wr") * 512 / GIB, 2),
        "net_rx_gib": round(delta(rs, "net_rx") / GIB, 2),
        "net_tx_gib": round(delta(rs, "net_tx") / GIB, 2),
        "slice_oom_kills": int(delta(rs, "slice_oom_kill")),
        "worst_60s_pct": {k: worst_window(rs, k) for k in
                          ("slice_cpu_some", "host_cpu_some", "slice_mem_some", "slice_io_some")},
    }
    peaks = []
    for a, b in zip(rs, rs[1:]):
        dt = b["epoch"] - a["epoch"]
        if dt > 0 and a["slice_cpu_usec"] is not None and b["slice_cpu_usec"] is not None:
            peaks.append((b["slice_cpu_usec"] - a["slice_cpu_usec"]) / 1e6 / dt)
    host["slice_cpu_peak_cores_sampled"] = round(max(peaks, default=0), 2)
    host["utilization"] = {
        "cpu_avg_of_host": round(host["slice_cpu_avg_cores"] / HOST_CORES, 3),
        "cpu_avg_of_slice_cap": round(host["slice_cpu_avg_cores"] / SLICE_CORES, 3),
        "cpu_peak_of_slice_cap": round(host["slice_cpu_peak_cores_sampled"] / SLICE_CORES, 3),
        "mem_peak_of_host": round(host["slice_mem_peak_bytes"] / HOST_MEM_BYTES, 3),
        "mem_peak_of_slice_cap": round(host["slice_mem_peak_bytes"] / SLICE_MEM, 3),
    }

    runs, exploded, bottleneck, cap_bound, pending, violations, literal = [], [], [], [], [], [], []
    paths, t_models = {}, {}
    def tmp_written(d):
        # /tmp paths a run's own tool calls name: every run is the same runner user,
        # so another run in the wave could read them (two early runs wrote there)
        out = set()
        try:
            for line in open(f"{d}/run/transcript.jsonl", errors="replace"):
                if '"tool_use"' in line:
                    out |= set(re.findall(r"/tmp/[A-Za-z0-9._-]{3,}", line))
        except OSError:
            pass
        return {p for p in out if not re.match(r"/tmp/(claude-\d+|cc-socks|hsperfdata_)", p)}
    for d in wave["runs"]:
        t = load(f"{d}/run/target.json") or {}
        # With a private /tmp equal names don't collide; only the shared-/tmp runs are checked.
        paths[d] = [p for p in (t.get("workspace"), t.get("tmpdir")) if p] + ([] if t.get("private_tmp") else sorted(tmp_written(d)))
        m = load(f"{d}/run/metrics.json") or {}
        t_models[d] = (t.get("model"), [x for x in m.get("models", []) if x != "<synthetic>"] if m else None)
    for d in wave["runs"]:
        res = load(f"{d}/run/resources.json") or {}
        q = load(f"{d}/run/quota.json")
        ec = None
        try:
            ec = int(open(f"{d}/run/exit_code").read().strip())
        except (OSError, ValueError):
            pass
        pr = res.get("pressure") or {}
        anon_peak = res.get("memory_nonreclaimable_peak_bytes")
        if anon_peak is None:
            try:
                rr = rows(f"{d}/run/resources.tsv")
                vals = [x.get("mem_anon_shmem_bytes") for x in rr if x.get("mem_anon_shmem_bytes") is not None]
                anon_peak = max(vals) if vals else None
            except (OSError, IndexError):
                anon_peak = None
        mem_some_s = (pr.get("memory") or {}).get("some_s") or 0.0
        peak = res.get("memory_peak_bytes") or 0
        # Caps as actually applied (run_capped.sh records them with each run); the wave's defaults when absent.
        lim = res.get("limits") or {}
        run_mem = _bytes(lim.get("memory_max"), RUN_MEM)
        run_cores = _cores(lim.get("cpu_quota"), RUN_CORES)
        transcript = f"{d}/run/transcript.jsonl"
        has_t = os.path.exists(transcript) and os.path.getsize(transcript) > 0
        cross = []
        if has_t:
            text = open(transcript, errors="replace").read()
            for other, ps in paths.items():
                if other != d:
                    cross += [p for p in ps if re.search(re.escape(p) + r"(/|\b)", text)]
        r = {
            "run": d, "exit_code": ec, "wall_s": res.get("wall_s"),
            "oom_kill": (res.get("memory_events") or {}).get("oom_kill"),
            "memory_cap_bytes": run_mem, "cpu_cap_cores": run_cores,
            "memory_peak_bytes": peak, "memory_peak_of_cap": round(peak / run_mem, 3),
            "memory_nonreclaimable_peak_bytes": anon_peak,
            "memory_nonreclaimable_peak_of_cap": round(anon_peak / run_mem, 3) if anon_peak else None,
            "mem_some_pct_of_turn": round(100 * mem_some_s / wall, 2) if wall else None,
            "cpu_cap_bound_s": res.get("cpu_cap_bound_s"), "cpu_busy_wall_s": res.get("cpu_busy_wall_s"),
            "model_pin": t_models.get(d, (None, None))[0], "models_seen": t_models.get(d, (None, None))[1],
            "cpu_usage_s": res.get("cpu_usage_s"),
            "quota_verdict": q.get("verdict") if q else None, "quota_kind": q.get("fatal_kind") if q else None,
            "transcript": has_t, "cross_run_paths_in_transcript": sorted(set(cross)),
        }
        runs.append(r)
        # exploded
        if r["oom_kill"]:
            exploded.append(f"{d}: OOM kill")
        lec = (wave.get("launch_exit_codes") or {}).get(d)
        if lec in (90, 91):   # launch.sh: preflight (90) or containment (91) refused; no run/exit_code
            exploded.append(f"{d}: harness refused launch (launch.sh exit {lec})")
        if ec == 137 and not r["oom_kill"]:
            exploded.append(f"{d}: killed from outside (exit 137)")
        if not res:
            exploded.append(f"{d}: no resources.json (run_capped failed)")
        inspected = set((wave.get("cross_run_inspection") or {}).get("not_leak_paths", []))
        r["cross_run_paths_inspected_not_leak"] = sorted(set(r["cross_run_paths_in_transcript"]) & inspected)
        r["cross_run_paths_in_transcript"] = sorted(set(r["cross_run_paths_in_transcript"]) - inspected)
        if r["cross_run_paths_in_transcript"]:
            exploded.append(f"{d}: transcript names another concurrent run's paths {r['cross_run_paths_in_transcript']} (inspect: LEAK if it read them)")
        if q is None:
            pending.append(f"{d}: quota.json (collect_run.sh)")
        if not has_t:
            pending.append(f"{d}: transcript (collect_run.sh; if still absent after it, a harness failure)")
        # notably bottlenecked, per run
        if r["mem_some_pct_of_turn"] is not None and r["mem_some_pct_of_turn"] >= T["mem_some_pct"]:
            bottleneck.append(f"{d}: memory pressure {r['mem_some_pct_of_turn']}% of turn >= {T['mem_some_pct']}%")
        cap_g = f"{run_mem / GIB:.0f}G"
        if anon_peak is not None and anon_peak >= T["run_nonreclaimable_frac"] * run_mem:
            bottleneck.append(f"{d}: non-reclaimable memory peak {r['memory_nonreclaimable_peak_of_cap']:.0%} of {cap_g} >= {T['run_nonreclaimable_frac']:.0%}")
        if peak >= T["peak_incl_cache_frac"] * run_mem:
            literal.append(f"{d}: memory peak incl. page cache {r['memory_peak_of_cap']:.0%} of {cap_g} >= {T['peak_incl_cache_frac']:.0%} (the rule that also counts page cache)")
        if (res.get("cpu_cap_bound_s") or 0) > 0:
            cap_bound.append(f"{d}: its own {run_cores:.0f}-core cap bound for {res.get('cpu_cap_bound_s')} s")
        pin, seen = t_models[d]
        if pin and seen is not None and seen != [pin]:
            violations.append(f"{d}: model {seen} != pinned {pin} (the run is void)")

    if host["slice_oom_kills"]:
        exploded.append(f"a2b.slice: {host['slice_oom_kills']} OOM kill(s) during the wave")
    if os.path.exists(f"{W}/abort.json"):
        exploded.append(f"host-safety abort: {load(f'{W}/abort.json')}")
    if wave_field("operator_reported_desktop_unusable"):
        exploded.append("the operator reported the desktop unusable")
    quota_limited = [r["run"] for r in runs if r["quota_verdict"] == "fatal" and r["quota_kind"] == "quota"]

    h = host
    if h["slice_cap_bound_pct"] >= T["slice_cap_bound_pct"]:
        bottleneck.append(f"CPU: the {SLICE_CORES:g}-core slice cap bound {h['slice_cap_bound_pct']}% of wall >= {T['slice_cap_bound_pct']:g}%")
    if h["slice_mem_some_pct"] >= T["mem_some_pct"]:
        bottleneck.append(f"memory: slice pressure {h['slice_mem_some_pct']}% >= {T['mem_some_pct']:g}%")
    sa = [r.get("slice_anon_shmem") for r in rs if r.get("slice_anon_shmem") is not None]
    h["slice_nonreclaimable_peak_bytes"] = max(sa) if sa else None
    if sa and max(sa) >= T["slice_nonreclaimable_frac"] * SLICE_MEM:
        bottleneck.append(f"memory: slice non-reclaimable peak {max(sa) / SLICE_MEM:.0%} of {SLICE_MEM / GIB:.0f}G >= {T['slice_nonreclaimable_frac']:.0%}")
    if h["slice_mem_peak_bytes"] >= T["peak_incl_cache_frac"] * SLICE_MEM:
        literal.append(f"memory: slice peak incl. page cache {h['utilization']['mem_peak_of_slice_cap']:.0%} of {SLICE_MEM / GIB:.0f}G >= {T['peak_incl_cache_frac']:.0%} (the rule that also counts page cache)")
    if not sa:
        pending.append("slice non-reclaimable memory unmeasured for this wave (the sampler did not record it for early waves)")
    if h["host_min_mem_avail_gib"] < T["host_min_avail_gib"]:
        bottleneck.append(f"memory: host MemAvailable min {h['host_min_mem_avail_gib']} GiB < {T['host_min_avail_gib']:g}")
    if h["slice_io_some_pct"] >= T["slice_io_some_pct"]:
        bottleneck.append(f"disk I/O: slice io pressure {h['slice_io_some_pct']}% >= {T['slice_io_some_pct']:g}%")
    if h["min_free_gb"] < T["min_free_gb"]:
        bottleneck.append(f"disk space: min free {h['min_free_gb']} GB < {T['min_free_gb']}")

    measures = {  # value / threshold, for "closest to binding"
        "cpu (slice cap bound)": h["slice_cap_bound_pct"] / T["slice_cap_bound_pct"],
        "memory (slice pressure)": h["slice_mem_some_pct"] / T["mem_some_pct"],
        "memory (slice non-reclaimable peak)": (h["slice_nonreclaimable_peak_bytes"] or 0) / SLICE_MEM / T["slice_nonreclaimable_frac"],
        "memory (run non-reclaimable peak)": max((r["memory_nonreclaimable_peak_of_cap"] or 0 for r in runs), default=0) / T["run_nonreclaimable_frac"],
        "memory (run peak incl. page cache, the second rule)": max((r["memory_peak_of_cap"] for r in runs), default=0) / T["peak_incl_cache_frac"],
        "disk I/O (slice pressure)": h["slice_io_some_pct"] / T["slice_io_some_pct"],
    }
    summary = {
        "wave": wave.get("id"), "phase": wave.get("phase"), "arm": wave.get("arm"), "width": len(wave["runs"]),
        "thresholds": T, "criteria_from": criteria_from,
        "sizes": {"host_cores": HOST_CORES, "host_mem_bytes": HOST_MEM_BYTES, "slice_cores": SLICE_CORES, "slice_mem_bytes": SLICE_MEM},
        "sizes_from": sizes_from, "host": host, "runs": runs,
        "exploded": bool(exploded), "exploded_reasons": exploded,
        "quota_limited_runs": quota_limited,
        "notably_bottlenecked": bool(bottleneck) and not exploded, "bottleneck_reasons": bottleneck,
        "memory_rule_counting_page_cache": {"would_be_bottlenecked": bool(literal), "reasons": literal},
        "per_run_cap_bound": cap_bound,
        "condition_violations": violations,
        "reported_not_decisive": {"host_cpu_some_pct": h["host_cpu_some_pct"],
                                  "why": "includes stall from per-run cap throttling"},
        "closest_to_binding": sorted(((k, round(v, 3)) for k, v in measures.items()), key=lambda x: -x[1]),
        "pending": pending,
    }
    json.dump(summary, open(f"{W}/summary.json", "w"), indent=2)
    print(f"wave {summary['wave']}: width {summary['width']}, wall {wall:.0f} s")
    print(f"  exploded: {summary['exploded']}  {exploded}")
    print(f"  quota-limited runs: {quota_limited}")
    print(f"  notably bottlenecked: {summary['notably_bottlenecked']}  {bottleneck}")
    print(f"  the rule that also counts page cache: {'WOULD be bottlenecked' if literal else 'not triggered'}  {literal}")
    print(f"  sizes: {HOST_CORES} cores, {HOST_MEM_BYTES / GIB:.0f} GiB; slice {SLICE_CORES:g} cores, {SLICE_MEM / GIB:.0f} GiB; from {sizes_from}")
    print(f"  per-run cap bound (not a concurrency bottleneck): {cap_bound}")
    print(f"  condition violations: {violations}")
    print(f"  utilization: {host['utilization']}")
    print(f"  closest to binding: {summary['closest_to_binding'][:3]}")
    if pending:
        print(f"  PENDING (re-run after collect_run.sh): {pending}")


if __name__ == "__main__":
    main()
