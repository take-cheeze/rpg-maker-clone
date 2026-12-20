#!/usr/bin/env bash

set -eux -o pipefail

# Retried because these external clones fail intermittently in CI.
. "$(dirname "$0")/../git-clone-retry.bash"

# Fetch the TyranoScript engine (tyrano/**) and the SDK's default system config
# into the committed sample project (data/tyrano-sample). The sample commits
# only our authored scenario and page shell; the engine is fetched here so it is
# never redistributed by this repository — the same arrangement as
# data/mv-sample and data/mz-sample. See data/tyrano-sample/README.md.
#
# Upstream (ShikemokuMK/tyranoscript) is the TyranoScript distribution itself
# and its LICENCE.txt forbids redistributing the engine, so only the fetched
# copy lives under data/, which is gitignored.

here="$(cd "$(dirname "$0")/../.." && pwd)"
sample="$here/data/tyrano-sample"
cache="$here/data/.tyrano-corescript"

if [ ! -d "$cache" ]; then
    clone_retry --quiet --depth 1 https://github.com/ShikemokuMK/tyranoscript.git "$cache"
fi

rm -rf "$sample/tyrano"
cp -a "$cache/tyrano" "$sample/tyrano"

mkdir -p "$sample/data/system"
# The SDK's default config: Config.tjs carries scWidth/scHeight and the rest of
# the engine's settings, KeyConfig.js the default key map.
cp "$cache/data/system/Config.tjs" "$sample/data/system/Config.tjs"
cp "$cache/data/system/KeyConfig.js" "$sample/data/system/KeyConfig.js"

echo "TyranoScript engine ready in $sample/tyrano"
