#!/usr/bin/env bash
# Main CI gate for pure-MoonBit opraying/reactive. Run once at the end of a change.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

echo "==> 1. tree integrity (scripts/check-tree.sh)"
./scripts/check-tree.sh

echo "==> 1b. MoonBit idiom & overlay ratchet (scripts/check-mbt-idioms.mjs)"
node scripts/check-mbt-idioms.mjs

echo "==> 2. moonfmt (tracked MoonBit sources)"
./scripts/check-fmt.sh check

echo "==> 2b. version() matches moon.mod (scripts/check-version.sh)"
./scripts/check-version.sh Reactive/graph_owner.mbt

echo "==> 3. whole-module 0-warning check (native + js)"
./scripts/reactive-build.sh check

echo "==> 4. package tests (debug: native + js)"
./scripts/reactive-build.sh test

echo "==> 5. package tests (release: native + js)"
./scripts/reactive-build.sh test --release

echo "==> 5c. formal verification (moon prove: ReactiveKernel)"
./scripts/verify-prove.sh ReactiveKernel

echo "==> 6. .moonignore packaging check"
./scripts/reactive-build.sh publish-check

echo "==> 7. consumer SDK tarball & standalone check"
./scripts/pack-sdk.sh --check
./scripts/test-sdk-consumer.sh

VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' moon.mod | head -1)"
baseline="${API_BASELINE_DIR:-}"
if [[ -z "${baseline}" ]]; then
  baselines_root=""
  common_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  common_parent=""
  if [[ -n "${common_dir}" ]]; then
    common_parent="$(cd "${common_dir}/../../.." 2>/dev/null && pwd || true)"
  fi
  for root_cand in \
    "$(cd ../.. && pwd)/mbt-platforms/api-baselines/reactive" \
    "${common_parent:+${common_parent}/mbt-platforms/api-baselines/reactive}"; do
    if [[ -n "${root_cand}" && -d "${root_cand}" ]]; then
      baselines_root="${root_cand}"
      break
    fi
  done
  if [[ -n "${baselines_root}" ]]; then
    if [[ -d "${baselines_root}/${VERSION}" ]]; then
      baseline="${baselines_root}/${VERSION}"
    else
      prior="$(find "${baselines_root}" -mindepth 1 -maxdepth 1 -type d -exec basename {} \; | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 || true)"
      if [[ -n "${prior}" && -d "${baselines_root}/${prior}" ]]; then
        baseline="${baselines_root}/${prior}"
      fi
    fi
  fi
fi
if [[ -n "${baseline}" && -d "${baseline}" ]]; then
  echo "==> 8. public API diff vs ${baseline}"
  ./scripts/api-snapshot.sh diff "${baseline}"
fi

echo "ci: ok"
