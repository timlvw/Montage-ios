#!/bin/bash
# Gets the depth model that phones without a depth scanner need, checks it, and compiles it for the app.
# Depth Anything V2 Small, converted by Apple, Apache 2.0: https://huggingface.co/apple/coreml-depth-anything-v2-small
set -euo pipefail
cd "$(dirname "$0")"; P=Models/DepthAnythingV2SmallF16.mlpackage
[ -d Models/DepthAnythingV2SmallF16.mlmodelc ] && exit 0
for f in Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin Manifest.json; do
  mkdir -p "$P/$(dirname $f)"
  curl -sfL --retry 5 --retry-delay 10 -o "$P/$f" "https://huggingface.co/apple/coreml-depth-anything-v2-small/resolve/cfef6f6f2a70783dedc0bfae40cecbc2052285d3/DepthAnythingV2SmallF16.mlpackage/$f"
done
(cd "$P" && shasum -a 256 -c - <<'SUMS'
44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042  Data/com.apple.CoreML/model.mlmodel
fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed  Data/com.apple.CoreML/weights/weight.bin
2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7  Manifest.json
SUMS
)
xcrun coremlcompiler compile "$P" Models --platform iOS --deployment-target 18.0
rm -rf "$P"; ls Models
