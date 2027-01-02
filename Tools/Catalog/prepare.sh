#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
checkout=.upstream/pokemon-showdown
Tools/Catalog/prepare-validator.sh
node Tools/Catalog/extract.cjs "$checkout" .upstream/catalog.json
python3 Tools/Catalog/package.py .upstream/catalog.json
python3 Tools/Catalog/check.py
python3 -m unittest discover -s Tools/Catalog
