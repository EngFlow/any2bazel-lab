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

# Is <relpath>, as the build resolves it, the pinned commit's file? Run from the checkout's top directory.
#
#   bash tools/judge/path_identity.sh <commit> <relpath>      # exit 0: identical; 1: not established
#
# WHY. run_measures.py counts a path inside the checkout as the same value on both sides
# when only the checkout root differs, provided the file is the pinned commit's (yugabyte's
# compiler wrappers). The first version checked the named path and its final realpath only. An outside
# review showed that is not enough: with tracked `cc -> middle -> original`, re-pointing only `middle`
# makes `cc` read other bytes while `cc` and the new endpoint are each unmodified. So walk the path one
# component at a time, as the kernel does. EVERY symlink traversed, including a symlinked parent
# directory, must be tracked and unmodified at <commit>, the walk must never leave the checkout, and
# the file reached must be tracked and unmodified too. Plain bash and git: it runs inside a run's
# container, which is not guaranteed to have python.
set -u
commit=${1:?commit}; rel=${2:?relpath}
top=$(pwd -P)
same(){ git ls-files --error-unmatch -- "$1" >/dev/null 2>&1 && git diff --quiet "$commit" -- "$1"; }
IFS=/ read -r -a rest <<< "$rel"
done_=()                                    # resolved components so far: no symlink among them
hops=0
while [ ${#rest[@]} -gt 0 ]; do
  c=${rest[0]}; rest=("${rest[@]:1}")
  case "$c" in
    ""|.) continue ;;
    ..) [ ${#done_[@]} -gt 0 ] || exit 1   # would leave the checkout
        done_=("${done_[@]:0:${#done_[@]}-1}"); continue ;;
  esac
  cand=$(IFS=/; echo "${done_[*]:+${done_[*]}/}$c")
  if [ -L "$top/$cand" ]; then
    hops=$((hops + 1)); [ $hops -le 40 ] || exit 1
    same "$cand" || exit 1                  # the link itself must be the pinned commit's
    tgt=$(readlink -- "$top/$cand")
    case "$tgt" in
      /*) case "$tgt" in "$top"/*) tgt=${tgt#"$top"/}; done_=() ;; *) exit 1 ;; esac ;;
    esac
    IFS=/ read -r -a t <<< "$tgt"
    rest=("${t[@]}" "${rest[@]}")
  else
    [ -e "$top/$cand" ] || exit 1
    done_+=("$c")
  fi
done
final=$(IFS=/; echo "${done_[*]}")
[ -n "$final" ] && [ -f "$top/$final" ] && same "$final"
