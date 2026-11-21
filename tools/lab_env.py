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

"""Where the records are, for the Python tools: tools/lab_env.sh's rule, in Python.

The tools are one repository and an operator's records another directory, the records root, which holds
a link named `tools` back to this repository's tools/ (tools/lab_setting.sh --init-records). A tool
reached through that link finds the records beside it. A tool started from the tools' own checkout
would find none, and one that writes an index would write it in the wrong place.

    records_root()          the records root; exits with the reason if there is none
    records_root(None)      the same, or the root this tool was started under when none is set
    enter_records_root()    records_root(), and make it the working directory

A tool that only works on paths it is given needs none of this.
"""
import os
import subprocess
import sys

_TOOLS = os.path.dirname(os.path.abspath(__file__))        # .../tools, as this file was reached
_STARTED_UNDER = os.path.dirname(_TOOLS)
LAB_CHECKOUT = os.path.dirname(os.path.realpath(_TOOLS))   # the checkout tools/ is really in
_REQUIRED = object()


def records_root(default=_REQUIRED):
    if os.path.isfile(os.path.join(_STARTED_UNDER, ".a2b-records")):
        return _STARTED_UNDER
    r = subprocess.run([os.path.join(_TOOLS, "lab_setting.sh"), "records-root"], capture_output=True, text=True)
    root = r.stdout.strip()
    if r.returncode == 0 and os.path.isdir(os.path.join(root, "tools")) \
            and os.path.samefile(os.path.join(root, "tools"), _TOOLS):
        return root
    if default is not _REQUIRED:
        return _STARTED_UNDER if default is None else default
    if r.returncode == 0:
        sys.exit(f"the records root {root} has no `tools` link to {LAB_CHECKOUT}/tools. "
                 f"Make it: {LAB_CHECKOUT}/tools/lab_setting.sh --init-records {root}")
    sys.exit(r.stderr.strip() or "no records root is set (tools/lab_setting.sh)")


def enter_records_root():
    root = records_root()
    os.chdir(root)
    return root
