#!/bin/bash
# Downloads the files behind the "Gemma 3 270M" backend into Vendor/ (ignored by Git).
# Device builds pick them up automatically. Without them, the app builds without that backend.
set -euo pipefail

LLAMA_TAG=b13665
LLAMA_SHA256=edbd73d55c4a3e103c119b8de9645b2fbcb7a75c9f6d069b2fd4969e317ddce5
MODEL_REVISION=360e988e4c99209d62d171ca1a46aceb4b224791
MODEL_SHA256=e00cf79514204dfe2f4d6943f277ffea7fd8a4c8e955b4b7a869cfc157694881

vendor="$(cd "$(dirname "$0")/.." && pwd)/Vendor"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$vendor"

# download <url> <sha256> <file>
download() {
  curl --fail --location --silent --show-error --retry 3 --output "$3" "$1"
  echo "$2  $3" | shasum -a 256 --check --quiet
}

echo "Downloading llama.cpp $LLAMA_TAG (82 MB) and Gemma 3 270M (292 MB)..."
download "https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_TAG/llama-$LLAMA_TAG-xcframework.zip" \
  "$LLAMA_SHA256" "$work/llama.zip" &
llama_download=$!
download "https://huggingface.co/ggml-org/gemma-3-270m-GGUF/resolve/$MODEL_REVISION/gemma-3-270m-Q8_0.gguf" \
  "$MODEL_SHA256" "$work/gemma-3-270m.gguf"
wait "$llama_download"

unzip -q "$work/llama.zip" 'build-apple/llama.xcframework/ios-arm64/llama.framework/*' -d "$work"
rm -rf "$vendor/llama.framework"
mv "$work/build-apple/llama.xcframework/ios-arm64/llama.framework" "$vendor/"
# Importing the module should also link it, so that projects need no linker flag for an optional framework.
sed -i '' 's/link "c++"/link framework "llama"\
    &/' "$vendor/llama.framework/Modules/module.modulemap"
mv "$work/gemma-3-270m.gguf" "$vendor/"
echo "Ready in $vendor. In Xcode, choose Product > Clean Build Folder, then build for a physical device."
