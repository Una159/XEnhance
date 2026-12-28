#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
UPSTREAM="$(cd "$HERE/../upstream" && pwd -P)"
PATCH="$HERE/FLEX-5.22.10-zh-Hans-ui.patch"
EXPECTED="63a6f588841e94e4c3adaa045ff16eb8163f0bb4"

if [[ "$(git -C "$UPSTREAM" rev-parse --show-toplevel)" != "$UPSTREAM" ]]; then
    echo "FLEX submodule is not initialized." >&2
    exit 1
fi
if [[ "$(git -C "$UPSTREAM" rev-parse HEAD)" != "$EXPECTED" ]]; then
    echo "FLEX revision changed; update the Simplified Chinese patch before building." >&2
    exit 1
fi

if git -C "$UPSTREAM" apply --reverse --check --whitespace=nowarn "$PATCH" >/dev/null 2>&1; then
    echo "FLEX Simplified Chinese patch is already applied."
else
    git -C "$UPSTREAM" apply --check --whitespace=nowarn "$PATCH"
    git -C "$UPSTREAM" apply --whitespace=nowarn "$PATCH"
    echo "Applied FLEX Simplified Chinese source patch."
fi
git -C "$UPSTREAM" apply --reverse --check --whitespace=nowarn "$PATCH"
