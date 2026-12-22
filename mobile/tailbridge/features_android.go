//go:build android

package tailbridge

// Android 的 untrusted_app 域没有 NETLINK_ROUTE 权限，Go 的 net.Interfaces()
// 会返回 "route ip+net: netlinkrib: permission denied"，tsnet 因此无法启动。
//
// 上游在 feature/androidbin 里提供了接口枚举 fallback（netmon.HookInterfacesFallback），
// 但 condregister 在 Android cgo 构建下不会自动导入它，必须由内嵌方显式引用。
// 这里空导入即可：feature.Register("androidbin") 默认返回 true（除非被
// TS_DISABLE_FEATURE 显式关闭）。
import _ "tailscale.com/feature/androidbin"
