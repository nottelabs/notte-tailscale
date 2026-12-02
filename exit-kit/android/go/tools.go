//go:build tools

// This file keeps golang.org/x/mobile in go.mod, which gomobile bind needs.
package tools

import _ "golang.org/x/mobile/bind"
