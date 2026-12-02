#!/usr/bin/env bash
# Builds TailscaleKit.xcframework (device + simulator) from a pinned
# libtailscale commit with the exit node shim from ios/libtailscale added,
# against a tailscale.com module with the patches in
# ios/libtailscale/tailscale-patches applied.
#
# Output: ios/build/TailscaleKit.xcframework, which ios/NotteExitKit uses as
# a binary target.
#
# Needs Xcode, Go (the toolchain version libtailscale asks for is fetched
# automatically) and git.
set -euo pipefail

LIBTAILSCALE_REPO="https://github.com/tailscale/libtailscale.git"
LIBTAILSCALE_COMMIT="dacde75057ff350e146505829beff446e6823966"

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$IOS_DIR/build"
SRC="$BUILD_DIR/libtailscale"

mkdir -p "$BUILD_DIR"
if [ ! -d "$SRC/.git" ]; then
  git clone --quiet "$LIBTAILSCALE_REPO" "$SRC"
fi
git -C "$SRC" fetch --quiet origin "$LIBTAILSCALE_COMMIT"
git -C "$SRC" checkout --quiet --force "$LIBTAILSCALE_COMMIT"
git -C "$SRC" clean -fdxq

# Add the shim to libtailscale's package main. The C wrappers go at the end
# of tailscale.c rather than in their own file: TailscaleKit links the
# static archive, which only pulls in object files the framework references,
# so a separate object would be dropped.
cp "$IOS_DIR/libtailscale/exitnode_shim.go" "$SRC/"
cat "$IOS_DIR/libtailscale/exitnode_shim.c" >> "$SRC/tailscale.c"

# Declare the two new functions in both C headers (libtailscale's and the
# copy TailscaleKit.framework exports to Swift), before the closing
# extern "C" block.
python3 - "$IOS_DIR/libtailscale/tailscale-exit-node.h" \
  "$SRC/tailscale.h" "$SRC/swift/TailscaleKit/TailscaleKit.h" <<'EOF'
import sys
decls = open(sys.argv[1]).read()
for path in sys.argv[2:]:
    text = open(path).read()
    marker = "#ifdef __cplusplus\n}"
    i = text.rfind(marker)
    if i < 0:
        sys.exit(f"{path}: closing extern \"C\" block not found")
    open(path, "w").write(text[:i] + decls + "\n" + text[i:])
EOF

# Point libtailscale at the exit node Go package in this repository.
(
  cd "$SRC"
  go mod edit \
    -require=github.com/nottelabs/notte-tailscale/exit-kit/ios/go@v0.0.0 \
    -replace=github.com/nottelabs/notte-tailscale/exit-kit/ios/go="$IOS_DIR/go"
  go mod tidy
)

# Build against a patched copy of the tailscale.com module that libtailscale
# resolved. The patches are in ios/libtailscale/tailscale-patches; see the
# comment at the top of each. A patch that no longer applies stops the build.
TS_VERSION="$(cd "$SRC" && go list -m -f '{{.Version}}' tailscale.com)"
TS_MODULE_DIR="$(cd "$SRC" && go mod download -json "tailscale.com@$TS_VERSION" |
  python3 -c 'import json, sys; print(json.load(sys.stdin)["Dir"])')"
TS_SRC="$BUILD_DIR/tailscale.com"
rm -rf "$TS_SRC"
cp -R "$TS_MODULE_DIR" "$TS_SRC"
chmod -R u+w "$TS_SRC"
for p in "$IOS_DIR"/libtailscale/tailscale-patches/*.patch; do
  patch --quiet --forward --fuzz=0 -p1 -d "$TS_SRC" < "$p"
done
(
  cd "$SRC"
  go mod edit -replace=tailscale.com="$TS_SRC"
  go mod tidy
  go vet .
)

(cd "$SRC/swift" && XCODE_XCCONFIG_FILE="$IOS_DIR/libtailscale/TailscaleKit.xcconfig" make ios-fat)

rm -rf "$BUILD_DIR/TailscaleKit.xcframework"
cp -R "$SRC/swift/build/Build/Products/Release-iphonefat/TailscaleKit.xcframework" "$BUILD_DIR/"
echo "Built $BUILD_DIR/TailscaleKit.xcframework"
