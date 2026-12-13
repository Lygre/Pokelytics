#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
checkout=.upstream/pokemon-showdown
revision=24c80eefdadc02bbcac1d3a3e69c9f89dad244f7
if [[ ! -d "$checkout/.git" ]]; then
  git clone --filter=blob:none --no-checkout https://github.com/smogon/pokemon-showdown.git "$checkout"
fi
[[ "$(git -C "$checkout" remote get-url origin)" == https://github.com/smogon/pokemon-showdown.git ]]
# Reject tracked changes before switching the isolated build input.
[[ -z "$(git -C "$checkout" status --porcelain --untracked-files=no)" || -z "$(git -C "$checkout" ls-files)" ]]
git -C "$checkout" checkout --detach "$revision"
cmp "$checkout/LICENSE" Sources/PokelyticsCore/Resources/Showdown-LICENSE.txt
(cd "$checkout" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund && node build)
node Tools/Catalog/extract.cjs "$checkout" .upstream/catalog.json
python3 Tools/Catalog/package.py .upstream/catalog.json
python3 Tools/Catalog/check.py
python3 -m unittest discover -s Tools/Catalog
