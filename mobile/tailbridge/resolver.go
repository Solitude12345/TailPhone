package tailbridge

import (
	"context"
	"net"
	"sync"
	"time"
)

// Android 上没有 /etc/resolv.conf，Go 的默认解析器会退回到 [::1]:53 并失败，
// 导致 tsnet 无法解析控制面与 DERP 域名（log.tailscale.com、controlplane.tailscale.com…）。
//
// 这里给 Go 的默认解析器装一个显式上游：优先使用调用方指定的 DNS，否则按常见公共 DNS
// 依次尝试；全程 PreferGo，避免依赖 cgo/libc 的 Android 私有解析路径。
var (
	dnsOnce     sync.Once
	dnsServers  = []string{"223.5.5.5:53", "8.8.8.8:53", "1.1.1.1:53"}
	dnsDeadline = 5 * time.Second
)

// EnsureResolver 保证默认解析器可用；重复调用安全。
func EnsureResolver() {
	dnsOnce.Do(func() {
		net.DefaultResolver = &net.Resolver{
			PreferGo: true,
			Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
				var lastErr error
				for _, server := range dnsServers {
					dialer := net.Dialer{Timeout: dnsDeadline}
					conn, err := dialer.DialContext(ctx, "udp", server)
					if err == nil {
						return conn, nil
					}
					lastErr = err
				}
				if lastErr == nil {
					lastErr = &net.DNSError{Err: "no dns server configured", IsTimeout: true}
				}
				return nil, lastErr
			},
		}
	})
}
