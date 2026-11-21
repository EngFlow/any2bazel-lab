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

# The judge's bazel-bin scans must find a migration's outputs when it renames the convenience symlink.
#
#   bash tools/tests/test_bazel_bin_symlink_prefix.sh
#
# WHY THIS EXISTS. One run's .bazelrc sets `--symlink_prefix=bzl-`, so its workspace has
# bzl-bin and no bazel-bin. The generated-files comparison died on "no bazel-bin", and the
# live capture's ELF scan reported the run had no executable at all, which read like a finding about
# the migration. Every scan now falls back to `bazel info bazel-bin`.
#
# The fixture: a workspace with only bzl-bin, holding one ELF executable, and a fake `bazel` on PATH
# that answers `info bazel-bin`. Defect: the scan finds nothing. Control: without the fake bazel it
# must still fail, so the fallback is what found it, not something else.
set -uo pipefail
cd "$(dirname "$0")/../.."
LAB=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
mkdir -p "$T/ws" "$T/out/pkg" "$T/fakebin"
cp /bin/true "$T/out/pkg/prog" && chmod +x "$T/out/pkg/prog"
ln -s "$T/out" "$T/ws/bzl-bin"
printf '#!/bin/sh\n[ "$1 $2" = "info bazel-bin" ] && { echo "%s"; exit 0; }; exit 2\n' "$T/out" > "$T/fakebin/bazel"
chmod +x "$T/fakebin/bazel"

SCAN=$(cd "$LAB/tools/judge" && python3 -c "import resolve_checks; print(resolve_checks.ELF_SCAN)")
got=$(cd "$T/ws" && PATH="$T/fakebin:$PATH" bash -c "$SCAN" 2>/dev/null)
if [ "$got" = "$T/out/pkg/prog" ]; then echo "ok: ELF scan found the executable through bazel info"
else echo "FAIL: ELF scan with bzl-bin only returned '$got'"; fail=1; fi

got=$(cd "$T/ws" && PATH="$T/fakebin-absent:/usr/bin:/bin" bash -c "$SCAN" 2>/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -z "$got" ]; then echo "ok (control): without bazel the scan still fails"
else echo "FAIL (control): without bazel the scan returned rc=$rc '$got'"; fail=1; fi

# The same fallback in every file that resolves bazel-bin by shell; a copy left behind is the defect.
for f in tools/judge/capture_live.py tools/judge/test_case_index.py tools/judge/resolve_checks.py; do
  if grep -q 'readlink -f bazel-bin 2>/dev/null) || exit 1' "$LAB/$f"; then echo "FAIL: $f still resolves bazel-bin by symlink only"; fail=1; fi
done
grep -q '"bazel", "info", "bazel-bin"' "$LAB/tools/judge/compare_generated.py" \
  || { echo "FAIL: compare_generated.py has no bazel info fallback"; fail=1; }
exit $fail
