#!/usr/bin/env bash
# Builds app/libs/exitnode.aar from the Go package in this directory.
#
# Needs Go, the Android SDK (ANDROID_HOME) and NDK (ANDROID_NDK_HOME, or the
# ndk/ directory of the SDK). gomobile and gobind are installed at the
# golang.org/x/mobile version go.mod pins.
set -euo pipefail

cd "$(dirname "$0")"
out="../app/libs/exitnode.aar"

version="$(go list -m -f '{{.Version}}' golang.org/x/mobile)"
bin="$(go env GOPATH)/bin"
go install "golang.org/x/mobile/cmd/gomobile@${version}" "golang.org/x/mobile/cmd/gobind@${version}"
export PATH="${bin}:${PATH}"

# -androidapi matches minSdk in app/build.gradle.kts.
# -ldflags=-s -w drops debug symbols, which roughly halves the AAR.
# Set ELF segment alignment explicitly for NDK r27 and 16 KB devices.
export CGO_LDFLAGS="${CGO_LDFLAGS:+$CGO_LDFLAGS }-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384"
gomobile bind \
  -target=android \
  -androidapi 26 \
  -ldflags="-s -w" \
  -o "${out}" \
  ./exitnode

echo "wrote ${out}"
