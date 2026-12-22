# Vendored `github.com/wlynxg/anet` (v0.0.5) — Android linker patch

`tailbridge` pins `go.mod` to this local copy via:

```text
replace github.com/wlynxg/anet => ./third_party/anet
```

## Why

`anet v0.0.5` (the latest release, pulled in transitively by
`github.com/pion/transport/v5/stdnet` → `github.com/pion/turn/v5`) uses:

```go
//go:linkname zoneCache net.zoneCache
//go:linkname zoneCacheX golang.org/x/net/internal/socket.zoneCache
```

in its `android`-only file `interface_android.go`. Go 1.24's linker rejects
references to those standard-library symbols, so `gomobile bind` for
`android/arm64` failed with:

```text
link: github.com/wlynxg/anet: invalid reference to net.zoneCache
```

Windows/amd64 builds do not compile the Android-only file and are unaffected.

## Patch

Only `interface_android.go` differs from upstream v0.0.5: the two
`//go:linkname` directives were removed and `zoneCache` / `zoneCacheX` became
local `ipv6ZoneCache` values. They are still updated by `Interfaces()` and
`InterfaceByName()` but no longer write into the standard library's private
caches. Consequence: on Android, IPv6 scoped-zone name resolution may refresh
lazily instead of eagerly. The Direct media path uses Tailnet IPv4 and
loopback IPv4 and does not depend on that cache.

All other files, including `LICENSE` (MIT), are unmodified upstream v0.0.5.
