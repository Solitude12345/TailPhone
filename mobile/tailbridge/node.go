package tailbridge

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"tailscale.com/client/tailscale/apitype"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

// NodeState is the high level lifecycle state exposed to the app. It
// deliberately distinguishes "not logged in", "waiting for device approval"
// and "online".
type NodeState string

const (
	// NodeStateLoggedOut means no Tailnet login exists yet (NeedsLogin/Stopped/NoState).
	NodeStateLoggedOut NodeState = "logged_out"
	// NodeStateAwaitingApproval means the node is logged in but an admin must
	// approve the device (NeedsMachineAuth).
	NodeStateAwaitingApproval NodeState = "awaiting_approval"
	// NodeStateStarting means the backend is coming up.
	NodeStateStarting NodeState = "starting"
	// NodeStateOnline means the backend is Running and has a tailnet address.
	NodeStateOnline NodeState = "online"
	// NodeStateClosed means Close was called.
	NodeStateClosed NodeState = "closed"
	// NodeStateError means the backend reported an unexpected state.
	NodeStateError NodeState = "error"
)

// PeerIdentity is the actual remote node identity returned by WhoIs. It is
// never taken from message content.
type PeerIdentity struct {
	NodeID  string `json:"nodeId"`
	NodeKey string `json:"nodeKey,omitempty"`
}

// NodeBackend abstracts the tsnet.Server operations used by Node so tests and
// the no-login preview can substitute a fake. The production path is always
// newTSNetBackend (real tailscale.com/tsnet.Server).
type NodeBackend interface {
	Start() error
	Status(ctx context.Context) (*ipnstate.Status, error)
	StartLoginInteractive(ctx context.Context) error
	Listen(network, addr string) (net.Listener, error)
	ListenPacket(network, addr string) (net.PacketConn, error)
	Dial(ctx context.Context, network, addr string) (net.Conn, error)
	WhoIs(ctx context.Context, remoteAddr string) (PeerIdentity, error)
	Logout(ctx context.Context) error
	RefreshNetwork() error
	TailscaleIPs() (ipv4, ipv6 netip.Addr)
	Close() error
}

// NodeConfig configures the single tsnet node owned by the app process.
type NodeConfig struct {
	// StateDir is the app-private directory for tailnet state and identity.
	// It must not be part of Android auto backup.
	StateDir string
	// Hostname is the tailnet machine name (RFC 1123 label).
	Hostname string
	// AuthKey is optional. When empty, login goes through the interactive
	// browser flow and the node reports NeedsLogin with an auth URL. When set,
	// the node enrolls unattended with the user's own key; it is never shipped
	// inside the APK and only travels from the settings screen to tsnet.
	AuthKey string
	// ChallengeTTL optionally overrides DefaultChallengeTTL (5s..2min).
	ChallengeTTL time.Duration
}

var hostnameRe = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)
var urlRedactRe = regexp.MustCompile(`https?://[^\s"'<>]+`)

// ValidateNodeConfig checks StateDir and Hostname before any state is created.
func ValidateNodeConfig(cfg NodeConfig) error {
	if strings.TrimSpace(cfg.StateDir) == "" {
		return errors.New("stateDir is required")
	}
	if strings.ContainsRune(cfg.StateDir, 0) {
		return errors.New("stateDir contains NUL")
	}
	if !hostnameRe.MatchString(cfg.Hostname) {
		return fmt.Errorf("hostname %q must be a lowercase RFC 1123 label of 1..63 chars", cfg.Hostname)
	}
	if cfg.ChallengeTTL != 0 && (cfg.ChallengeTTL < 5*time.Second || cfg.ChallengeTTL > 2*time.Minute) {
		return fmt.Errorf("challengeTTL %v out of range 5s..2min", cfg.ChallengeTTL)
	}
	return nil
}

// redactURLs removes URLs (login/auth URLs contain single-use secrets) from
// diagnostic text.
func redactURLs(s string) string {
	return urlRedactRe.ReplaceAllString(s, "[redacted-url]")
}

type tsnetBackend struct {
	srv *tsnet.Server
	log func(string)
}

// prepareTsnetLogDirs makes sure tsnet's logpolicy has a writable directory for
// its log state.
//
// On Android os.UserCacheDir() fails (the process has neither HOME nor
// XDG_CACHE_HOME), the working directory is "/", and Go's fallback temp dir
// /tmp does not exist. logpolicy.LogsDir() therefore reaches its last resort,
// os.MkdirTemp fails, and it panics with "no safe place found to store log
// state" *inside* tsnet.Server.Start(), which aborts the whole app process.
//
// logpolicy honours TS_LOGS_DIR when it points at an existing directory, so we
// point it at an app-private subdirectory of the node state dir. TMPDIR is set
// as well so other stdlib temp usage has somewhere to go.
func prepareTsnetLogDirs(root string) {
	logsDir := filepath.Join(root, "logs")
	if err := ensurePrivateDir(logsDir); err == nil {
		_ = os.Setenv("TS_LOGS_DIR", logsDir)
	}
	if os.Getenv("TMPDIR") == "" {
		tmpDir := filepath.Join(root, "tmp")
		if err := ensurePrivateDir(tmpDir); err == nil {
			_ = os.Setenv("TMPDIR", tmpDir)
		}
	}
}

func newTSNetBackend(cfg NodeConfig, logf func(string)) (NodeBackend, error) {
	if err := ValidateNodeConfig(cfg); err != nil {
		return nil, err
	}
	root, err := filepath.Abs(cfg.StateDir)
	if err != nil {
		return nil, fmt.Errorf("resolve stateDir: %w", err)
	}
	if err := ensurePrivateDir(root); err != nil {
		return nil, err
	}
	tsDir := filepath.Join(root, "tsnet")
	if err := ensurePrivateDir(tsDir); err != nil {
		return nil, err
	}
	EnsureResolver()
	// 必须在 tsnet.Server.Start() 之前设置，否则 Android 上 logpolicy 会 panic。
	prepareTsnetLogDirs(root)
	srv := &tsnet.Server{
		Dir:      tsDir,
		Hostname: cfg.Hostname,
		// 用户自己的 auth key（可选）。为空时走交互登录并返回 AuthURL。
		AuthKey: cfg.AuthKey,
		// Android 无 /etc/resolv.conf，必须先装显式解析器，否则控制面/DERP 域名解析失败。
		// （tsnet 内部所有出站域名都走 net.DefaultResolver。）
		UserLogf: func(format string, args ...any) {
			if logf != nil {
				logf("[tsnet-user] " + redactURLs(fmt.Sprintf(format, args...)))
			}
		},
		// 诊断期把 tsnet 内部日志转到 stderr（Android logcat 可见），命令里不含密钥。
		Logf: func(format string, args ...any) {
			if logf != nil {
				logf("[tsnet] " + redactURLs(fmt.Sprintf(format, args...)))
			}
		},
		RunWebClient: false,
		Ephemeral:    false,
	}
	return &tsnetBackend{srv: srv, log: logf}, nil
}

func (b *tsnetBackend) Start() error {
	if err := b.srv.Start(); err != nil {
		return fmt.Errorf("tsnet start: %w", err)
	}
	return nil
}

func (b *tsnetBackend) Status(ctx context.Context) (*ipnstate.Status, error) {
	lc, err := b.srv.LocalClient()
	if err != nil {
		return nil, fmt.Errorf("tsnet local client: %w", err)
	}
	st, err := lc.Status(ctx)
	if err != nil {
		return nil, fmt.Errorf("tsnet status: %w", err)
	}
	return st, nil
}

func (b *tsnetBackend) StartLoginInteractive(ctx context.Context) error {
	lc, err := b.srv.LocalClient()
	if err != nil {
		return fmt.Errorf("tsnet local client: %w", err)
	}
	if err := lc.StartLoginInteractive(ctx); err != nil {
		return fmt.Errorf("tsnet start interactive login: %w", err)
	}
	return nil
}

func (b *tsnetBackend) Listen(network, addr string) (net.Listener, error) {
	return b.srv.Listen(network, addr)
}

func (b *tsnetBackend) ListenPacket(network, addr string) (net.PacketConn, error) {
	return b.srv.ListenPacket(network, addr)
}

func (b *tsnetBackend) Dial(ctx context.Context, network, addr string) (net.Conn, error) {
	return b.srv.Dial(ctx, network, addr)
}

func (b *tsnetBackend) WhoIs(ctx context.Context, remoteAddr string) (PeerIdentity, error) {
	lc, err := b.srv.LocalClient()
	if err != nil {
		return PeerIdentity{}, fmt.Errorf("tsnet local client: %w", err)
	}
	resp, err := lc.WhoIs(ctx, remoteAddr)
	if err != nil {
		return PeerIdentity{}, fmt.Errorf("tsnet whois: %w", err)
	}
	return peerIdentityFromWhoIs(resp), nil
}

// peerIdentityFromWhoIs converts a WhoIs response into PeerIdentity. It is
// split out so the mapping can be unit tested without a running tailnet.
func peerIdentityFromWhoIs(resp *apitype.WhoIsResponse) PeerIdentity {
	if resp == nil || resp.Node == nil {
		return PeerIdentity{}
	}
	return PeerIdentity{
		NodeID:  string(resp.Node.StableID),
		NodeKey: resp.Node.Key.String(),
	}
}

func (b *tsnetBackend) Logout(ctx context.Context) error {
	lc, err := b.srv.LocalClient()
	if err != nil {
		return fmt.Errorf("tsnet local client: %w", err)
	}
	if err := lc.Logout(ctx); err != nil {
		return fmt.Errorf("tsnet logout: %w", err)
	}
	return nil
}

func (b *tsnetBackend) RefreshNetwork() error {
	sys := b.srv.Sys()
	if sys == nil {
		return errors.New("tsnet is not started")
	}
	mon, ok := sys.NetMon.GetOK()
	if !ok || mon == nil {
		return errors.New("tsnet network monitor is unavailable")
	}
	// Poll asks netmon to re-enumerate interfaces immediately and inject a
	// change event if the interface set changed.
	mon.Poll()
	return nil
}

func (b *tsnetBackend) TailscaleIPs() (netip.Addr, netip.Addr) {
	return b.srv.TailscaleIPs()
}

func (b *tsnetBackend) Close() error {
	return b.srv.Close()
}

const maxNodeLogLines = 64

// Node owns the single tailnet node of this app process. All methods are safe
// for concurrent use.
type Node struct {
	mu sync.Mutex
	// logMu guards logs only. recordLog is called synchronously from tsnet
	// (UserLogf/Logf) while Start holds mu; reusing mu there deadlocks.
	logMu       sync.Mutex
	cfg         NodeConfig
	backend     NodeBackend
	realTSNet   bool
	started     bool
	alive       bool // backend may hold runtime resources and must be closed
	closed      bool
	last        NodeStatusSnapshot
	logs        []string
	startedAt   time.Time
	lastRefresh time.Time
}

// NewNode validates cfg and builds the production tsnet backed Node. The
// backend is started lazily by Start (or by Listen/Dial).
func NewNode(cfg NodeConfig) (*Node, error) {
	n := &Node{cfg: cfg}
	backend, err := newTSNetBackend(cfg, n.recordLog)
	if err != nil {
		return nil, err
	}
	n.backend = backend
	n.realTSNet = true
	n.last.State = NodeStateLoggedOut
	n.last.Hostname = cfg.Hostname
	return n, nil
}

func (n *Node) recordLog(line string) {
	line = sanitizeForLog(redactURLs(line), 240)
	if line == "" {
		return
	}
	fmt.Fprintf(os.Stderr, "[tpgo] %s\n", line)
	n.logMu.Lock()
	defer n.logMu.Unlock()
	n.logs = append(n.logs, line)
	if len(n.logs) > maxNodeLogLines {
		n.logs = append([]string(nil), n.logs[len(n.logs)-maxNodeLogLines:]...)
	}
}

// RecentLogs returns sanitized diagnostic lines (URLs redacted).
func (n *Node) RecentLogs() []string {
	return n.logSnapshot()
}

func (n *Node) logSnapshot() []string {
	n.logMu.Lock()
	defer n.logMu.Unlock()
	return append([]string(nil), n.logs...)
}

// Config returns the node configuration (without any secret material).
func (n *Node) Config() NodeConfig { return n.cfg }

// ChallengeTTL returns the configured challenge lifetime or its default.
func (n *Node) ChallengeTTL() time.Duration {
	if n.cfg.ChallengeTTL > 0 {
		return n.cfg.ChallengeTTL
	}
	return DefaultChallengeTTL
}

// Start brings up the tailnet backend without blocking for login. It returns
// immediately after the backend is created; use Refresh/JoinNetwork to observe
// login state and the authorization URL.
func (n *Node) Start(ctx context.Context) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return protoErr(ErrCodeSessionClosed, "node is closed")
	}
	if n.started {
		return nil
	}
	if err := n.backend.Start(); err != nil {
		n.last.State = NodeStateError
		return err
	}
	n.started = true
	n.alive = true
	n.startedAt = time.Now()
	return nil
}

// markBackendAlive records that a backend call may have started the
// underlying runtime (tsnet starts lazily on LocalClient/Listen/Dial), so
// Close must release it.
func (n *Node) markBackendAlive() {
	if !n.realTSNet {
		return
	}
	n.mu.Lock()
	n.alive = true
	n.mu.Unlock()
}

// NodeStatusSnapshot is the JSON friendly status returned by bridge NodeStatus.
type NodeStatusSnapshot struct {
	State        NodeState `json:"state"`
	BackendState string    `json:"backendState,omitempty"`
	AuthURL      string    `json:"authUrl,omitempty"`
	NodeID       string    `json:"nodeId,omitempty"`
	Hostname     string    `json:"hostname,omitempty"`
	IPv4         string    `json:"ipv4,omitempty"`
	IPv6         string    `json:"ipv6,omitempty"`
	Online       bool      `json:"online"`
	HasNodeKey   bool      `json:"hasNodeKey"`
	Health       []string  `json:"health,omitempty"`
	UpdatedAt    int64     `json:"updatedAt"`
	RealTSNet    bool      `json:"realTsnet"`
	RecentLogs   []string  `json:"recentLogs,omitempty"`
}

// ClassifyNodeState maps a raw tailscale backend state to NodeState.
func ClassifyNodeState(backendState string) NodeState {
	switch backendState {
	case "Running":
		return NodeStateOnline
	case "NeedsMachineAuth":
		return NodeStateAwaitingApproval
	case "NeedsLogin", "NoState", "Stopped", "":
		return NodeStateLoggedOut
	case "Starting":
		return NodeStateStarting
	default:
		return NodeStateError
	}
}

func snapshotFromStatus(st *ipnstate.Status, hostname string, real bool, logs []string) NodeStatusSnapshot {
	snap := NodeStatusSnapshot{
		Hostname:   hostname,
		RealTSNet:  real,
		Health:     append([]string(nil), st.Health...),
		RecentLogs: logs,
		UpdatedAt:  time.Now().UnixMilli(),
	}
	snap.BackendState = st.BackendState
	snap.AuthURL = st.AuthURL
	snap.State = ClassifyNodeState(st.BackendState)
	if st.Self != nil {
		snap.NodeID = string(st.Self.ID)
		snap.HasNodeKey = !st.Self.PublicKey.IsZero()
		if st.Self.HostName != "" {
			snap.Hostname = st.Self.HostName
		}
		for _, ip := range st.Self.TailscaleIPs {
			if ip.Is4() && snap.IPv4 == "" {
				snap.IPv4 = ip.String()
			}
			if ip.Is6() && snap.IPv6 == "" {
				snap.IPv6 = ip.String()
			}
		}
	}
	for _, ip := range st.TailscaleIPs {
		if ip.Is4() && snap.IPv4 == "" {
			snap.IPv4 = ip.String()
		}
		if ip.Is6() && snap.IPv6 == "" {
			snap.IPv6 = ip.String()
		}
	}
	snap.Online = snap.State == NodeStateOnline && snap.IPv4 != ""
	return snap
}

// Refresh queries the backend status and updates the cached snapshot.
func (n *Node) Refresh(ctx context.Context) (NodeStatusSnapshot, error) {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return NodeStatusSnapshot{State: NodeStateClosed, UpdatedAt: time.Now().UnixMilli()}, protoErr(ErrCodeSessionClosed, "node is closed")
	}
	st, err := n.backend.Status(ctx)
	if err != nil {
		n.mu.Lock()
		n.last.State = NodeStateError
		n.last.UpdatedAt = time.Now().UnixMilli()
		snap := n.last
		n.mu.Unlock()
		return snap, err
	}
	logs := n.logSnapshot()
	n.mu.Lock()
	snap := snapshotFromStatus(st, n.cfg.Hostname, n.realTSNet, logs)
	n.last = snap
	if n.realTSNet {
		// LocalClient.Status started the tsnet runtime if it was not running.
		n.alive = true
	}
	n.lastRefresh = time.Now()
	n.mu.Unlock()
	return snap, nil
}

// Status returns the latest refreshed node status.
func (n *Node) Status(ctx context.Context) (NodeStatusSnapshot, error) {
	return n.Refresh(ctx)
}

// JoinNetwork ensures an interactive login is in progress and returns a
// status snapshot containing the AuthURL once the control plane issued one.
// The URL is read from node status (never from public logs) and must only be
// shown in the app's own browser flow.
func (n *Node) JoinNetwork(ctx context.Context) (NodeStatusSnapshot, error) {
	snap, err := n.Refresh(ctx)
	if err != nil {
		return snap, err
	}
	if snap.State == NodeStateOnline || snap.State == NodeStateAwaitingApproval {
		return snap, nil
	}
	// 注意：StartLoginInteractive 会带上 regen=true，强制生成新的 node key，控制面会把
	// 这个节点当成全新设备并要求重新授权。所以「重连已入网节点」绝不能走这条路径：
	// 启动时恢复节点请用 getTailnetStatus（只 ensureNode + 读状态），不要用 joinNetwork。
	if snap.AuthURL == "" {
		if err := n.backend.StartLoginInteractive(ctx); err != nil {
			return snap, err
		}
	}
	deadline := time.Now().Add(6 * time.Second)
	for {
		snap, err = n.Refresh(ctx)
		if err != nil {
			return snap, err
		}
		if snap.AuthURL != "" || snap.State == NodeStateOnline || snap.State == NodeStateAwaitingApproval {
			return snap, nil
		}
		if time.Now().After(deadline) {
			return snap, nil
		}
		select {
		case <-ctx.Done():
			return snap, ctx.Err()
		case <-time.After(150 * time.Millisecond):
		}
	}
}

// RefreshNetwork tells tsnet's network monitor to re-enumerate interfaces
// after a ConnectivityManager network change callback.
func (n *Node) RefreshNetwork() error {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return protoErr(ErrCodeSessionClosed, "node is closed")
	}
	return n.backend.RefreshNetwork()
}

// Logout logs the node out of the tailnet. Local state remains until the app
// explicitly clears its private state directory.
func (n *Node) Logout(ctx context.Context) error {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return protoErr(ErrCodeSessionClosed, "node is closed")
	}
	if err := n.backend.Logout(ctx); err != nil {
		return err
	}
	n.markBackendAlive()
	_, _ = n.Refresh(ctx)
	return nil
}

// LocalIPv4 returns the node's assigned Tailnet IPv4 address.
func (n *Node) LocalIPv4(ctx context.Context) (netip.Addr, error) {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return netip.Addr{}, protoErr(ErrCodeSessionClosed, "node is closed")
	}
	if ip4, _ := n.backend.TailscaleIPs(); ip4.IsValid() && ip4.Is4() {
		return ip4, nil
	}
	snap, err := n.Refresh(ctx)
	if err != nil {
		return netip.Addr{}, err
	}
	if snap.IPv4 == "" {
		return netip.Addr{}, protoErr(ErrCodePeerUnverified, "node has no tailnet IPv4 yet (state %s)", snap.State)
	}
	ip, err := netip.ParseAddr(snap.IPv4)
	if err != nil || !ip.Is4() {
		return netip.Addr{}, protoErr(ErrCodePeerUnverified, "invalid tailnet IPv4 %q", snap.IPv4)
	}
	return ip, nil
}

// NodeID returns the local node's stable Tailscale node id, refreshing status
// when necessary.
func (n *Node) NodeID(ctx context.Context) (string, error) {
	if snap, err := n.Refresh(ctx); err == nil && snap.NodeID != "" {
		return snap.NodeID, nil
	}
	snap, err := n.Refresh(ctx)
	if err != nil {
		return "", err
	}
	if snap.NodeID == "" {
		return "", protoErr(ErrCodePeerUnverified, "node id unavailable (state %s)", snap.State)
	}
	return snap.NodeID, nil
}

// Listen opens a TCP listener on the tailnet interface. A ":port" address
// matches the node's own Tailnet IPs only.
func (n *Node) Listen(network, addr string) (net.Listener, error) {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return nil, protoErr(ErrCodeSessionClosed, "node is closed")
	}
	ln, err := n.backend.Listen(network, addr)
	if err == nil {
		n.markBackendAlive()
	}
	return ln, err
}

// listenPacketOnPort binds a UDP socket on the node's Tailnet IPv4 and port.
// This is the production packet factory for the TURN relay address generator.
func (n *Node) listenPacketOnPort(port int) (net.PacketConn, error) {
	if port < 1 || port > 65535 {
		return nil, fmt.Errorf("invalid relay port %d", port)
	}
	ip4, err := n.LocalIPv4(context.Background())
	if err != nil {
		return nil, err
	}
	pc, err := n.backend.ListenPacket("udp4", net.JoinHostPort(ip4.String(), strconv.Itoa(port)))
	if err == nil {
		n.markBackendAlive()
	}
	return pc, err
}

// Dial opens a connection to a tailnet address through the node's netstack.
func (n *Node) Dial(ctx context.Context, network, addr string) (net.Conn, error) {
	n.mu.Lock()
	closed := n.closed
	n.mu.Unlock()
	if closed {
		return nil, protoErr(ErrCodeSessionClosed, "node is closed")
	}
	conn, err := n.backend.Dial(ctx, network, addr)
	if err == nil {
		n.markBackendAlive()
	}
	return conn, err
}

// WhoIs looks up the actual identity of a remote tailnet address.
func (n *Node) WhoIs(ctx context.Context, remoteAddr string) (PeerIdentity, error) {
	peer, err := n.backend.WhoIs(ctx, remoteAddr)
	if err == nil {
		n.markBackendAlive()
	}
	return peer, err
}

// DialContext makes Node usable as a ControlDialer.
func (n *Node) DialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	return n.Dial(ctx, network, addr)
}

// ResolvePeer makes Node usable as a PeerResolver for ControlHost and
// ControlClient.
func (n *Node) ResolvePeer(ctx context.Context, remoteAddr string) (PeerIdentity, error) {
	return n.WhoIs(ctx, remoteAddr)
}

// Close shuts the node down. It is idempotent.
func (n *Node) Close() error {
	n.mu.Lock()
	if n.closed {
		n.mu.Unlock()
		return nil
	}
	n.closed = true
	n.last.State = NodeStateClosed
	n.last.Online = false
	n.last.UpdatedAt = time.Now().UnixMilli()
	alive := n.alive
	backend := n.backend
	n.mu.Unlock()
	if !alive {
		// tsnet.Server.Close dereferences runtime state that only exists once
		// the server was started, so an unused node simply drops its backend.
		return nil
	}
	if err := backend.Close(); err != nil && !errors.Is(err, net.ErrClosed) && !strings.Contains(err.Error(), "closed") && !strings.Contains(err.Error(), "not running") {
		return err
	}
	return nil
}
