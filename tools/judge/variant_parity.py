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

"""Variant-aware parity: the pinned diff.py, with library TU variants paired by best match.

    python3 variant_parity.py SCRIPTS_DIR MODEL_CMAKE MODEL_BAZEL [CONFIG]      (as runner, like diff.py)

At 210b25a, diff.py pools library TUs into one map keyed by source with dict.setdefault while
iterating a set of target names: a source compiled into several libraries with different flags
(MySQL: libprotobuf and libprotobuf-lite, mysys variants, ...) is compared through ONE arbitrary
variant per side, chosen by string hash order. The verdict then varies with PYTHONHASHSEED
(a MySQL run: 4,715-4,817 errors over 10 seeds; tools/judge/README.md).

This wrapper changes only that pairing, without editing the pinned scripts:
  - _union_tus keeps EVERY distinct variant per source on each side;
  - for each CMake variant, the Bazel variant with the fewest errors (then warnings, then a
    stable text order) is compared, exactly as diff.py's _diff_tu compares a pair;
  - so every CMake variant must be matched by some Bazel variant: nothing is suppressed, and a
    missing variant still shows up as that variant's best-match discrepancies.
A source with one variant per side takes exactly diff.py's path, so projects without variants
reproduce diff.py's result (checked on every saved model pair of the lab's first study).
Output: diff.py's summary JSON, plus "variant_pairing": counts of multi-variant sources.
"""
import json
import os
import sys

scripts, m_cmake, m_bazel = sys.argv[1:4]
cfg_path = sys.argv[4] if len(sys.argv) > 4 else None
sys.path.insert(0, os.path.abspath(scripts))
import diff  # noqa: E402
import config as config_mod  # noqa: E402
from serialize import load_model  # noqa: E402

_orig_diff_tu = diff._diff_tu
stats = {"cmake_multi_variant_sources": 0, "bazel_multi_variant_sources": 0,
         "cmake_variants_compared": 0, "pairs_evaluated": 0}


class Variants:
    """All distinct TU variants of one source on one side (diff.py only reads .key()/.source)."""
    def __init__(self, first):
        self.items = [first]
        self.source = first.source

    def key(self):
        return self.items[0].key()

    def add(self, tu):
        if tu not in self.items:
            self.items.append(tu)


def _union_tus(views, names, cfg):
    out = {}
    for n in sorted(names):
        for tu in views[n].tus:
            k = cfg.map_source(tu.key())
            if k in out:
                out[k].add(tu)
            else:
                out[k] = Variants(tu)
    return out


def _rank(discs):
    e = sum(1 for d in discs if d.severity == diff.Severity.ERROR.value)
    return (e, len(discs) - e, json.dumps([d.__dict__ for d in discs], sort_keys=True, default=str))


def _diff_tu(target, a, b, cfg):
    if not isinstance(a, Variants) and not isinstance(b, Variants):
        return _orig_diff_tu(target, a, b, cfg)
    av = a.items if isinstance(a, Variants) else [a]
    bv = b.items if isinstance(b, Variants) else [b]
    if len(av) == 1 and len(bv) == 1:
        return _orig_diff_tu(target, av[0], bv[0], cfg)
    stats["cmake_multi_variant_sources"] += len(av) > 1
    stats["bazel_multi_variant_sources"] += len(bv) > 1
    out = []
    for x in av:
        cands = [_orig_diff_tu(target, x, y, cfg) for y in bv]
        stats["pairs_evaluated"] += len(cands)
        stats["cmake_variants_compared"] += 1
        out.extend(min(cands, key=_rank))
    return out


diff._union_tus = _union_tus
diff._diff_tu = _diff_tu
a = load_model(m_cmake)
b = load_model(m_bazel)
cfg = config_mod.load(cfg_path) if cfg_path else diff.MigrationConfig()
res = diff.summarize(diff.diff_models(a, b, cfg), a, b, cfg)
res["variant_pairing"] = dict(stats, method="best match per CMake variant (tools/judge/variant_parity.py)")
print(json.dumps(res, indent=2))
