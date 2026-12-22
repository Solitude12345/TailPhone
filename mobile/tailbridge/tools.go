//go:build tools

// This file pins the gomobile/gobind build tool dependency so `go mod tidy`
// keeps it in go.mod. It is excluded from normal builds by the "tools" tag.
package tailbridge

import _ "golang.org/x/mobile/bind"
