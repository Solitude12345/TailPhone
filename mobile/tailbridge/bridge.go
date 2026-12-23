package tailbridge

// bridge.go is the gomobile-friendly facade of the Go module. Every exported
// function takes and returns only strings, ints, bools, errors and the simple
// Signer interface, so gobind can expose them to Kotlin/Java and Flutter can
// consume the resulting AAR without seeing Go structs. Handles are opaque
// strings; payloads are JSON.
//
// The Go types in the other files remain the authoritative API for Go callers.
// Nothing in this file fakes tsnet: StartNode always constructs a real
// *tsnet.Server through NewNode.

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// bridgeEvent is the JSON element returned by PollEvents.
type bridgeEvent struct {
	Type     string          `json:"type"`
	At       int64           `json:"at"`
	Listener string          `json:"listener,omitempty"`
	Conn     string          `json:"conn,omitempty"`
	Data     json.RawMessage `json:"data,omitempty"`
	Error    string          `json:"error,omitempty"`
}

const (
	bridgeEventQueueLimit = 512
	bridgeDefaultPollMax  = 64
	bridgeMaxPollMax      = 256
)

type bridgeNode struct {
	handle   string
	node     *Node
	identity *Identity
	preview  bool
	stateDir string

	evMu    sync.Mutex
	events  []bridgeEvent
	dropped uint64
}

func (bn *bridgeNode) pushEvent(ev bridgeEvent) {
	if ev.At == 0 {
		ev.At = time.Now().UnixMilli()
	}
	bn.evMu.Lock()
	defer bn.evMu.Unlock()
	bn.events = append(bn.events, ev)
	if len(bn.events) > bridgeEventQueueLimit {
		drop := len(bn.events) - bridgeEventQueueLimit
		bn.events = append([]bridgeEvent(nil), bn.events[drop:]...)
		bn.dropped += uint64(drop)
	}
}

func (bn *bridgeNode) popEvents(max int) ([]bridgeEvent, uint64) {
	if max <= 0 {
		max = bridgeDefaultPollMax
	}
	if max > bridgeMaxPollMax {
		max = bridgeMaxPollMax
	}
	bn.evMu.Lock()
	defer bn.evMu.Unlock()
	n := len(bn.events)
	if n > max {
		n = max
	}
	out := make([]bridgeEvent, 0, n)
	if n > 0 {
		out = append(out, bn.events[:n]...)
		bn.events = append([]bridgeEvent(nil), bn.events[n:]...)
	}
	return out, bn.dropped
}

type bridgeListener struct {
	handle   string
	nodeID   string
	host     *ControlHost
	voice    *voiceManager
	screen   *screenServer
	hostID   string
	hostName string
	// hostNodeID is the node id the listener serves (tailnet node id, or the
	// key derived LAN node id).
	hostNodeID string
	// transport is TransportTailnet or TransportLAN; it decides where the
	// pairing code gets its address from.
	transport PeerTransport
	port      int
	ln        net.Listener
	pairing   *PairingRegistry
	cancel    context.CancelFunc
	serveErr  chan error
	closed    atomic.Bool

	// Queue-mode command correlation. Commands are handled by the Android
	// layer through PollEvents/RespondCommand; the handler blocks until the
	// matching RespondCommand arrives so that the Direct v3 response can be
	// sent inside the original request context.
	cmdMu       sync.Mutex
	pendingCmds map[string]chan CommandOutcome
	cmdSeq      uint64
}

type bridgeConn struct {
	handle   string
	nodeID   string
	client   *ControlClient
	cancel   context.CancelFunc
	done     chan struct{}
	closed   atomic.Bool
	closeErr atomic.Value // string

	// waiters correlates SendControlAndWait calls with the host's result/error
	// envelope for the same requestId.
	waiterMu sync.Mutex
	waiters  map[string]chan Envelope
}

func (bl *bridgeListener) nextCommandID() string {
	bl.cmdMu.Lock()
	defer bl.cmdMu.Unlock()
	bl.cmdSeq++
	return fmt.Sprintf("cmd-%d-%d", time.Now().UnixNano(), bl.cmdSeq)
}

func (bl *bridgeListener) registerPendingCommand(commandID string) chan CommandOutcome {
	ch := make(chan CommandOutcome, 1)
	bl.cmdMu.Lock()
	if bl.pendingCmds == nil {
		bl.pendingCmds = make(map[string]chan CommandOutcome)
	}
	bl.pendingCmds[commandID] = ch
	bl.cmdMu.Unlock()
	return ch
}

func (bl *bridgeListener) removePendingCommand(commandID string, ch chan CommandOutcome) {
	bl.cmdMu.Lock()
	if current, ok := bl.pendingCmds[commandID]; ok && current == ch {
		delete(bl.pendingCmds, commandID)
	}
	bl.cmdMu.Unlock()
}

func (bl *bridgeListener) takePendingCommand(commandID string) (chan CommandOutcome, bool) {
	bl.cmdMu.Lock()
	defer bl.cmdMu.Unlock()
	ch, ok := bl.pendingCmds[commandID]
	if ok {
		delete(bl.pendingCmds, commandID)
	}
	return ch, ok
}

func (bc *bridgeConn) registerWaiter(requestID string) chan Envelope {
	ch := make(chan Envelope, 1)
	bc.waiterMu.Lock()
	if bc.waiters == nil {
		bc.waiters = make(map[string]chan Envelope)
	}
	bc.waiters[requestID] = ch
	bc.waiterMu.Unlock()
	return ch
}

func (bc *bridgeConn) removeWaiter(requestID string, ch chan Envelope) {
	bc.waiterMu.Lock()
	if current, ok := bc.waiters[requestID]; ok && current == ch {
		delete(bc.waiters, requestID)
	}
	bc.waiterMu.Unlock()
}

// resolveWaiter delivers a host result/error envelope to a pending
// SendControlAndWait call, if any. It never blocks.
func (bc *bridgeConn) resolveWaiter(env Envelope) {
	requestID := env.RequestID
	if env.Op == OpError {
		var args ErrorArgs
		if json.Unmarshal(env.Args, &args) == nil {
			requestID = args.RequestID
		}
	}
	if requestID == "" {
		return
	}
	bc.waiterMu.Lock()
	ch, ok := bc.waiters[requestID]
	if ok {
		delete(bc.waiters, requestID)
	}
	bc.waiterMu.Unlock()
	if !ok {
		return
	}
	select {
	case ch <- env:
	default:
	}
}

type bridgeService struct {
	mu        sync.Mutex
	nextID    uint64
	nodes     map[string]*bridgeNode
	listeners map[string]*bridgeListener
	conns     map[string]*bridgeConn
}

var defaultBridge = &bridgeService{
	nodes:     make(map[string]*bridgeNode),
	listeners: make(map[string]*bridgeListener),
	conns:     make(map[string]*bridgeConn),
}

func (s *bridgeService) newHandleLocked(prefix string) string {
	s.nextID++
	return fmt.Sprintf("%s-%d", prefix, s.nextID)
}

func (s *bridgeService) nodeForHandleLocked(handle string) *bridgeNode {
	if bn, ok := s.nodes[handle]; ok {
		return bn
	}
	if bl, ok := s.listeners[handle]; ok {
		return s.nodes[bl.nodeID]
	}
	if bc, ok := s.conns[handle]; ok {
		return s.nodes[bc.nodeID]
	}
	return nil
}

// decodeBridgeConfig decodes a JSON object config. Empty input means {}.
func decodeBridgeConfig(configJSON string, dst any) error {
	trimmed := strings.TrimSpace(configJSON)
	if trimmed == "" {
		trimmed = "{}"
	}
	if err := unmarshalStrict([]byte(trimmed), dst); err != nil {
		return err
	}
	return nil
}

func newBridgeIDContext() (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), 15*time.Second)
}

// ---------------------------------------------------------------------------
// Node lifecycle
// ---------------------------------------------------------------------------

// StartNode creates and starts the app's single tsnet node with the built-in
// PREVIEW software identity (seed stored in stateDir, for tests / desktop
// preview only). On Android production use StartNodeWithAuthKey or the
// gomobile facade so the private key never enters Go memory.
func StartNode(stateDir, nodeName string) (string, error) {
	return defaultBridge.startNode(stateDir, nodeName, nil)
}

// StartNodeWithAuthKey is StartNode with a user-supplied auth key, so the node
// can enroll without the browser round trip. The key comes from the user's own
// tailnet and is never embedded in the APK.
func StartNodeWithAuthKey(stateDir, nodeName, authKey string) (string, error) {
	return defaultBridge.startNodeWithAuthKey(stateDir, nodeName, authKey, nil)
}

// StartNodeWithSeed creates and starts the tsnet node with an externally
// supplied Ed25519 seed (base64, exactly 32 bytes). The Android layer keeps the
// seed encrypted under a hardware-backed Keystore key and hands the plaintext
// over only for the lifetime of this call, so this path never writes the
// device private key to disk. An empty seedBase64 keeps the legacy preview
// behaviour (seed file inside stateDir).
func StartNodeWithSeed(stateDir, nodeName, seedBase64 string) (string, error) {
	return defaultBridge.startNodeWithSeed(stateDir, nodeName, "", seedBase64)
}

// StartNodeWithSeedAndAuthKey is StartNodeWithSeed plus unattended enrollment
// with the user's own auth key.
func StartNodeWithSeedAndAuthKey(stateDir, nodeName, seedBase64, authKey string) (string, error) {
	return defaultBridge.startNodeWithSeed(stateDir, nodeName, authKey, seedBase64)
}

func (s *bridgeService) startNodeWithSeed(stateDir, nodeName, authKey, seedBase64 string) (string, error) {
	cfg := NodeConfig{StateDir: stateDir, Hostname: nodeName, AuthKey: authKey}
	if err := ValidateNodeConfig(cfg); err != nil {
		return "", err
	}
	signer, err := signerFromSeedBase64(seedBase64)
	if err != nil {
		return "", err
	}
	return s.startNodeFromConfig(cfg, signer)
}

// CreateLocalIdentityWithSeed registers a lightweight node handle that holds
// only the device identity. It never starts tsnet, listens, dials, or contacts
// the Tailscale control plane. LAN-only and system-Tailnet controllers need
// exactly this: their identity signs the pairing handshake, while the OS (or
// the LAN) carries the actual TCP traffic. Starting a full unjoined tsnet
// node here would retry interactive login forever and waste battery/data.
func CreateLocalIdentityWithSeed(stateDir, nodeName, seedBase64 string) (string, error) {
	cfg := NodeConfig{StateDir: stateDir, Hostname: nodeName}
	if err := ValidateNodeConfig(cfg); err != nil {
		return "", err
	}
	absDir, err := filepath.Abs(stateDir)
	if err != nil {
		return "", err
	}
	if err := ensurePrivateDir(absDir); err != nil {
		return "", err
	}
	signer, err := signerFromSeedBase64(seedBase64)
	if err != nil {
		return "", err
	}
	var identity *Identity
	preview := false
	if signer == nil {
		id, err := loadOrCreatePreviewIdentity(absDir)
		if err != nil {
			return "", err
		}
		identity = id
		preview = true
	} else {
		id, err := NewIdentity(signer)
		if err != nil {
			return "", err
		}
		identity = id
	}
	bn := &bridgeNode{identity: identity, preview: preview, stateDir: absDir}
	s := defaultBridge
	s.mu.Lock()
	handle := s.newHandleLocked("node")
	bn.handle = handle
	s.nodes[handle] = bn
	s.mu.Unlock()
	return handle, nil
}

// signerFromSeedBase64 decodes a 32-byte Ed25519 seed into a software signer.
// An empty value returns a nil Signer, which keeps the legacy on-disk preview
// identity so old callers keep working. The decoded seed is wiped after the
// signer has copied it.
func signerFromSeedBase64(seedBase64 string) (Signer, error) {
	trimmed := strings.TrimSpace(seedBase64)
	if trimmed == "" {
		return nil, nil
	}
	raw, err := base64.StdEncoding.DecodeString(trimmed)
	if err != nil {
		return nil, protoErr(ErrCodeInvalidField, "identity seed is not valid base64")
	}
	defer func() {
		for i := range raw {
			raw[i] = 0
		}
	}()
	if len(raw) != 32 {
		return nil, protoErr(ErrCodeInvalidField, "identity seed must be exactly 32 bytes")
	}
	signer, err := NewSoftwareSignerFromSeed(raw)
	if err != nil {
		return nil, err
	}
	return signer, nil
}

func (s *bridgeService) startNodeWithAuthKey(stateDir, nodeName, authKey string, external Signer) (string, error) {
	cfg := NodeConfig{StateDir: stateDir, Hostname: nodeName, AuthKey: authKey}
	if err := ValidateNodeConfig(cfg); err != nil {
		return "", err
	}
	return s.startNodeFromConfig(cfg, external)
}

func (s *bridgeService) startNode(stateDir, nodeName string, external Signer) (string, error) {
	cfg := NodeConfig{StateDir: stateDir, Hostname: nodeName}
	if err := ValidateNodeConfig(cfg); err != nil {
		return "", err
	}
	return s.startNodeFromConfig(cfg, external)
}

// startNodeFromConfig is the shared body of startNode / startNodeWithAuthKey.
func (s *bridgeService) startNodeFromConfig(cfg NodeConfig, external Signer) (string, error) {
	stateDir, nodeName := cfg.StateDir, cfg.Hostname
	absDir, err := filepath.Abs(stateDir)
	if err != nil {
		return "", err
	}
	if err := ensurePrivateDir(absDir); err != nil {
		return "", err
	}
	var identity *Identity
	preview := false
	if external == nil {
		id, err := loadOrCreatePreviewIdentity(absDir)
		if err != nil {
			return "", err
		}
		identity = id
		preview = true
	} else {
		id, err := NewIdentity(external)
		if err != nil {
			return "", err
		}
		identity = id
	}
	// 注意：必须把 cfg 的其余字段一起传下去；AuthKey 只在首次创建节点时生效，
	// 丢掉它会让用户填的 auth key 失效。
	cfg.StateDir = absDir
	cfg.Hostname = nodeName
	fmt.Fprintf(os.Stderr, "[tpgo] startNode dir=%s name=%s authKey=%v\n", absDir, nodeName, cfg.AuthKey != "")
	node, err := NewNode(cfg)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[tpgo] NewNode err=%v\n", err)
		return "", err
	}
	ctx, cancel := newBridgeIDContext()
	defer cancel()
	if err := node.Start(ctx); err != nil {
		fmt.Fprintf(os.Stderr, "[tpgo] node.Start err=%v\n", err)
		_ = node.Close()
		return "", err
	}
	fmt.Fprintf(os.Stderr, "[tpgo] node.Start ok\n")
	bn := &bridgeNode{node: node, identity: identity, preview: preview, stateDir: absDir}
	s.mu.Lock()
	handle := s.newHandleLocked("node")
	bn.handle = handle
	s.nodes[handle] = bn
	s.mu.Unlock()
	return handle, nil
}

// loadOrCreatePreviewIdentity reads or creates stateDir/preview-identity.seed
// (32-byte Ed25519 seed, 0600). Preview only: production uses Keystore.
func loadOrCreatePreviewIdentity(stateDir string) (*Identity, error) {
	path := filepath.Join(stateDir, "preview-identity.seed")
	if data, err := os.ReadFile(path); err == nil {
		if len(data) != 32 {
			return nil, errors.New("preview identity seed file is corrupt (expected 32 bytes)")
		}
		signer, err := NewSoftwareSignerFromSeed(data)
		if err != nil {
			return nil, err
		}
		return NewIdentity(signer)
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, fmt.Errorf("read preview identity: %w", err)
	}
	signer, err := NewSoftwareSigner()
	if err != nil {
		return nil, err
	}
	seed := append([]byte(nil), signer.priv.Seed()...)
	tmp, err := os.CreateTemp(stateDir, ".preview-seed-*.tmp")
	if err != nil {
		return nil, err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if err := tmp.Chmod(0o600); err != nil && !isWindows() {
		tmp.Close()
		return nil, err
	}
	if _, err := tmp.Write(seed); err != nil {
		tmp.Close()
		return nil, err
	}
	if err := tmp.Close(); err != nil {
		return nil, err
	}
	if err := os.Rename(tmpName, path); err != nil {
		return nil, err
	}
	return NewIdentity(signer)
}

func (s *bridgeService) lookupNode(handle string) (*bridgeNode, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	bn, ok := s.nodes[handle]
	if !ok {
		return nil, protoErr(ErrCodeSessionNotFound, "unknown node handle %q", handle)
	}
	return bn, nil
}

// NodeStatus returns a NodeStatusSnapshot JSON for the node handle.
func NodeStatus(handle string) (string, error) {
	bn, err := defaultBridge.lookupNode(handle)
	if err != nil {
		return "", err
	}
	ctx, cancel := newBridgeIDContext()
	defer cancel()
	snap, err := bn.node.Refresh(ctx)
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(snap)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// JoinNetwork starts (or continues) the official interactive Tailnet login and
// returns a status JSON with authUrl once the control plane issued it. The URL
// comes from node status, never from logs; show it only in the app browser.
func JoinNetwork(handle string) (string, error) {
	fmt.Fprintf(os.Stderr, "[tpgo] JoinNetwork enter handle=%s\n", handle)
	bn, err := defaultBridge.lookupNode(handle)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[tpgo] JoinNetwork lookup err=%v\n", err)
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	fmt.Fprintf(os.Stderr, "[tpgo] JoinNetwork calling node.JoinNetwork\n")
	snap, err := bn.node.JoinNetwork(ctx)
	if err != nil {
		fmt.Fprintf(os.Stderr, "[tpgo] JoinNetwork err=%v\n", err)
		return "", err
	}
	fmt.Fprintf(os.Stderr, "[tpgo] JoinNetwork ok state=%s authUrl=%v\n", snap.State, snap.AuthURL != "")
	raw, err := json.Marshal(snap)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// RefreshNodeNetwork re-enumerates host network interfaces in tsnet's network
// monitor after an Android ConnectivityManager callback.
func RefreshNodeNetwork(handle string) error {
	bn, err := defaultBridge.lookupNode(handle)
	if err != nil {
		return err
	}
	return bn.node.RefreshNetwork()
}

// LogoutNode logs the node out of the tailnet (local state is kept until the
// app clears its private state directory) and returns the refreshed status.
func LogoutNode(handle string) (string, error) {
	bn, err := defaultBridge.lookupNode(handle)
	if err != nil {
		return "", err
	}
	ctx, cancel := newBridgeIDContext()
	defer cancel()
	if err := bn.node.Logout(ctx); err != nil {
		return "", err
	}
	snap, err := bn.node.Refresh(ctx)
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(snap)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// CloseNode stops everything owned by the node (media adapters, control
// connections, control listeners) and closes the tsnet node.
func CloseNode(handle string) error {
	s := defaultBridge
	s.mu.Lock()
	bn, ok := s.nodes[handle]
	if !ok {
		s.mu.Unlock()
		return protoErr(ErrCodeSessionNotFound, "unknown node handle %q", handle)
	}
	var listeners []*bridgeListener
	for h, bl := range s.listeners {
		if bl.nodeID == handle {
			listeners = append(listeners, bl)
			delete(s.listeners, h)
		}
	}
	var conns []*bridgeConn
	for h, bc := range s.conns {
		if bc.nodeID == handle {
			conns = append(conns, bc)
			delete(s.conns, h)
		}
	}
	delete(s.nodes, handle)
	s.mu.Unlock()

	var firstErr error
	keep := func(err error) {
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	for _, bc := range conns {
		keep(closeBridgeConn(bc))
	}
	for _, bl := range listeners {
		keep(closeBridgeListener(bl))
	}
	if bn.node != nil {
		keep(bn.node.Close())
	}
	return firstErr
}

// ---------------------------------------------------------------------------
// Host control listener
// ---------------------------------------------------------------------------

type controlListenerConfig struct {
	HostID   string `json:"hostId"`
	Port     int    `json:"port"`
	HostName string `json:"hostName"`
	// HostNodeID optionally pins the host node id. It is required for a LAN
	// listener that must keep a node id different from the key derived one
	// (normally it is derived with LANNodeID); the tailnet listener always uses
	// the node id reported by tsnet and ignores this field.
	HostNodeID string `json:"hostNodeId"`
	// BindAddress is the local address a LAN listener binds. Empty means every
	// interface on the configured port. Ignored by the tailnet listener.
	BindAddress        string `json:"bindAddress"`
	PairingEnabled     *bool  `json:"pairingEnabled"`
	PairingTTLSeconds  int    `json:"pairingTtlSeconds"`
	MaxUnauthenticated int    `json:"maxUnauthenticated"`
	MaxConnections     int    `json:"maxConnections"`
	AuthTimeoutSeconds int    `json:"authTimeoutSeconds"`
	EventLogLimit      int    `json:"eventLogLimit"`
}

// StartControlListener starts a Direct v3 Host control listener on the node's
// tailnet interface (default TCP port 8443). Host commands are queued as
// "command" events for PollEvents and reported as unknown until the app
// resolves them with RespondCommand. Returns a listener handle.
func StartControlListener(nodeHandle, configJSON string) (string, error) {
	return defaultBridge.startListener(nodeHandle, configJSON, TransportTailnet)
}

// StartSystemTailnetListener starts a Direct v3 Host control listener on the
// tsnet node but authorizes peers the LAN way (device key + pairing token)
// instead of WhoIs. It is for controllers that reach the host through a
// system-level tailnet (e.g. a tailnet embedded in a VPN/proxy app) and thus
// have no tsnet node identity of their own. The listener is still only
// reachable from inside the tailnet; configJSON takes the same fields as
// StartControlListener.
func StartSystemTailnetListener(nodeHandle, configJSON string) (string, error) {
	return defaultBridge.startListener(nodeHandle, configJSON, TransportSystemTailnet)
}

// StartLanListener starts a Direct v3 Host control listener on a plain TCP
// socket instead of the tailnet interface, for LAN-only deployments. configJSON
// takes the same fields as StartControlListener plus {bindAddress, hostNodeId}.
//
// Unlike the tailnet listener it never refreshes the node and never asks tsnet
// to listen, so it works on a device that never joined a tailnet; the node
// handle is still used for the device identity and the private state directory
// that holds the paired client store. The host node id is derived from the host
// public key with LANNodeID unless configJSON sets hostNodeId.
//
// Peer authorization on this listener comes from the paired Ed25519 device key
// and the signed challenge (LANPeerVerifier): there is no WhoIs lookup, because
// a plain TCP connection carries no identity.
func StartLanListener(nodeHandle, configJSON string) (string, error) {
	return defaultBridge.startListener(nodeHandle, configJSON, TransportLAN)
}

func (s *bridgeService) startListener(nodeHandle, configJSON string, transport PeerTransport) (string, error) {
	bn, err := s.lookupNode(nodeHandle)
	if err != nil {
		return "", err
	}
	var cfg controlListenerConfig
	if err := decodeBridgeConfig(configJSON, &cfg); err != nil {
		return "", err
	}
	if !IsValidHostID(cfg.HostID) {
		return "", fieldErr("hostId", "invalid hostId %q", cfg.HostID)
	}
	if cfg.Port == 0 {
		cfg.Port = DefaultControlPort
	}
	if cfg.Port < 1 || cfg.Port > 65535 {
		return "", fieldErr("port", "port must be 1..65535")
	}
	if cfg.HostName == "" {
		cfg.HostName = "TailPhone Host"
	}
	pairingEnabled := true
	if cfg.PairingEnabled != nil {
		pairingEnabled = *cfg.PairingEnabled
	}
	if cfg.PairingTTLSeconds == 0 {
		cfg.PairingTTLSeconds = int(DefaultPairingTTL / time.Second)
	}
	if cfg.AuthTimeoutSeconds == 0 {
		cfg.AuthTimeoutSeconds = 15
	}

	var hostNodeID string
	var verifier PeerVerifier
	var ln net.Listener
	if transport == TransportLAN {
		hostNodeID = cfg.HostNodeID
		if hostNodeID == "" {
			hostNodeID, err = LANNodeID(bn.identity.PublicKeyBase64())
			if err != nil {
				return "", err
			}
		}
		if !IsValidNodeID(hostNodeID) {
			return "", fieldErr("hostNodeId", "invalid hostNodeId %q", hostNodeID)
		}
		bind := strings.TrimSpace(cfg.BindAddress)
		if bind == "" {
			bind = ":" + strconv.Itoa(cfg.Port)
		}
		ln, err = net.Listen("tcp4", bind)
		if err != nil {
			return "", fmt.Errorf("listen control on lan: %w", err)
		}
		verifier = LANPeerVerifier
	} else if transport == TransportSystemTailnet {
		// 预留系统级 tailnet（例如 Clash 内嵌的 Tailscale）直连：
		// 监听仍然挂在 tsnet 节点上（主控从 tailnet 侧可达 100.x:port），但**不做 WhoIs** ——
		// 主控没有本 App 的 tsnet 节点私钥，WhoIs 给出的会是系统 tailnet 的节点身份。
		// 鉴权与 LAN 模式完全一致：一次性配对码 + 设备公钥签名，主机公钥由二维码固定。
		hostNodeID = cfg.HostNodeID
		if hostNodeID == "" {
			hostNodeID, err = LANNodeID(bn.identity.PublicKeyBase64())
			if err != nil {
				return "", err
			}
		}
		if !IsValidNodeID(hostNodeID) {
			return "", fieldErr("hostNodeId", "invalid hostNodeId %q", hostNodeID)
		}
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		snap, err := bn.node.Refresh(ctx)
		if err != nil {
			return "", err
		}
		if snap.State != NodeStateOnline || snap.IPv4 == "" {
			return "", protoErr(ErrCodePeerUnverified, "node must be online with a tailnet IPv4 before serving control (state %s)", snap.State)
		}
		ln, err = bn.node.Listen("tcp4", ":"+strconv.Itoa(cfg.Port))
		if err != nil {
			return "", fmt.Errorf("listen control on system tailnet: %w", err)
		}
		verifier = LANPeerVerifier
	} else {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		snap, err := bn.node.Refresh(ctx)
		if err != nil {
			return "", err
		}
		if snap.State != NodeStateOnline || snap.NodeID == "" || snap.IPv4 == "" {
			return "", protoErr(ErrCodePeerUnverified, "node must be online with a tailnet IPv4 before serving control (state %s)", snap.State)
		}
		hostNodeID = snap.NodeID
		ln, err = bn.node.Listen("tcp4", ":"+strconv.Itoa(cfg.Port))
		if err != nil {
			return "", fmt.Errorf("listen control on tailnet: %w", err)
		}
		verifier = tsnetVerifier{resolver: bn.node}
	}

	store, err := NewFileClientStore(filepath.Join(bn.stateDir, "paired-clients.json"))
	if err != nil {
		_ = ln.Close()
		return "", err
	}
	var pairing *PairingRegistry
	if pairingEnabled {
		pairing, err = NewPairingRegistry(cfg.HostID, hostNodeID, time.Duration(cfg.PairingTTLSeconds)*time.Second)
		if err != nil {
			_ = ln.Close()
			return "", err
		}
	}

	s.mu.Lock()
	handle := s.newHandleLocked("listener")
	s.mu.Unlock()
	bl := &bridgeListener{
		handle: handle, nodeID: nodeHandle, hostID: cfg.HostID, hostName: cfg.HostName,
		hostNodeID: hostNodeID, transport: transport, port: cfg.Port, ln: ln,
		pairing: pairing, serveErr: make(chan error, 1),
		pendingCmds: make(map[string]chan CommandOutcome),
	}

	handler := CommandHandlerFunc(func(hctx context.Context, req CommandRequest) (CommandOutcome, error) {
		// Forward the command to the app event queue and block until the app
		// answers with RespondCommand. The answer is then returned to
		// ControlHost so the normal read response / side-effect result path
		// (including idempotency) runs with the real outcome.
		//
		// Read commands cannot carry a wire requestId, so they get a private
		// bridge-local CommandID. Side-effect commands reuse their requestId.
		if req.Envelope.RequestID != "" && IsSideEffectOp(req.Envelope.Op) {
			req.CommandID = req.Envelope.RequestID
		} else {
			req.CommandID = bl.nextCommandID()
		}
		waiter := bl.registerPendingCommand(req.CommandID)
		reqRaw, err := json.Marshal(req)
		if err != nil {
			bl.removePendingCommand(req.CommandID, waiter)
			return OutcomeFailed(ErrCodeInternal, "marshal command request failed"), nil
		}
		bn.pushEvent(bridgeEvent{Type: "command", Listener: handle, Data: reqRaw})
		select {
		case out := <-waiter:
			return out, nil
		case <-hctx.Done():
			bl.removePendingCommand(req.CommandID, waiter)
			return OutcomeUnknown("host command timed out waiting for app response"), nil
		}
	})

	hostCfg := ControlHostConfig{
		HostID: cfg.HostID, HostNodeID: hostNodeID, HostName: cfg.HostName,
		Identity: bn.identity, Verifier: verifier, Clients: store, Pairing: pairing,
		Commands: handler,
		Snapshots: SnapshotProviderFunc(func(sctx context.Context) (json.RawMessage, error) {
			return json.RawMessage(`{}`), nil
		}),
		MaxUnauthenticated: cfg.MaxUnauthenticated,
		MaxConnections:     cfg.MaxConnections,
		AuthTimeout:        time.Duration(cfg.AuthTimeoutSeconds) * time.Second,
		EventLogLimit:      cfg.EventLogLimit,
	}
	// The remote screen listener is independent of the control listener: a
	// listen failure disables remote control without touching :8443.
	bl.screen = newScreenServer(bl, bn)
	hostCfg.ScreenTickets = bl.screen
	host, err := NewControlHost(hostCfg)
	if err != nil {
		_ = ln.Close()
		return "", err
	}
	serveCtx, serveCancel := context.WithCancel(context.Background())
	bl.host = host
	bl.voice = newVoiceManager(bl, bn, host)
	bl.cancel = serveCancel
	bl.screen.start()
	s.mu.Lock()
	if _, stillThere := s.nodes[nodeHandle]; !stillThere {
		s.mu.Unlock()
		serveCancel()
		bl.screen.close()
		_ = host.Close()
		_ = ln.Close()
		return "", protoErr(ErrCodeSessionClosed, "node was closed while starting the listener")
	}
	s.listeners[handle] = bl
	s.mu.Unlock()
	go func() {
		bl.serveErr <- host.Serve(serveCtx, ln)
	}()
	return handle, nil
}

func closeBridgeListener(bl *bridgeListener) error {
	if !bl.closed.CompareAndSwap(false, true) {
		return nil
	}
	if bl.cancel != nil {
		bl.cancel()
	}
	// Tear the media down before the control host and node go away so the
	// tsnet TURN listener, relay sockets, UDP mux and peer connections are all
	// closed with the listener. voice.close is idempotent.
	if bl.voice != nil {
		bl.voice.close()
	}
	// The remote screen WebSocket and its session go down with the listener.
	if bl.screen != nil {
		bl.screen.close()
	}
	var err error
	if bl.host != nil {
		err = bl.host.Close()
	}
	if bl.ln != nil {
		_ = bl.ln.Close()
	}
	select {
	case <-bl.serveErr:
	case <-time.After(4 * time.Second):
	}
	return err
}

func (s *bridgeService) lookupListener(handle string) (*bridgeListener, *bridgeNode, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	bl, ok := s.listeners[handle]
	if !ok {
		return nil, nil, protoErr(ErrCodeSessionNotFound, "unknown control listener handle %q", handle)
	}
	return bl, s.nodes[bl.nodeID], nil
}

// CloseControlListener stops a Host control listener and disconnects its
// controllers. Paired devices stay paired.
func CloseControlListener(handle string) error {
	s := defaultBridge
	s.mu.Lock()
	bl, ok := s.listeners[handle]
	if ok {
		delete(s.listeners, handle)
	}
	s.mu.Unlock()
	if !ok {
		return protoErr(ErrCodeSessionNotFound, "unknown control listener handle %q", handle)
	}
	return closeBridgeListener(bl)
}

// CreatePairingCode issues a one-time pairing token (2 minute default TTL) and
// returns the QR payload JSON:
// {v, hostId, hostNodeId, hostPublicKey, hostName, address, pairingToken, expiresAt}.
// Render it as a QR code only; never log the pairingToken.
func CreatePairingCode(listenerHandle string) (string, error) {
	bl, bn, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return "", err
	}
	if bl.pairing == nil {
		return "", protoErr(ErrCodeOpNotAllowed, "pairing is disabled on this listener")
	}
	offer, err := bl.pairing.Issue()
	if err != nil {
		return "", err
	}
	// The address in the QR code is where the controller must dial, so it
	// depends on the transport: the tailnet IPv4 of the node, or this device's
	// LAN IPv4.
	address := ""
	hostNodeID := bl.hostNodeID
	if bl.transport == TransportLAN {
		ip := LANIPv4()
		if ip == "" {
			return "", protoErr(ErrCodePeerUnverified, "device has no LAN IPv4 address for pairing")
		}
		address = LANAddress(ip, bl.port)
	} else {
		ctx, cancel := newBridgeIDContext()
		defer cancel()
		snap, err := bn.node.Refresh(ctx)
		if err != nil {
			return "", err
		}
		if snap.IPv4 == "" || snap.NodeID == "" {
			return "", protoErr(ErrCodePeerUnverified, "node has no tailnet address for pairing")
		}
		if bl.transport != TransportSystemTailnet {
			// 系统 tailnet 复用沿用 LAN 的设备公钥派生 nodeId（因无 WhoIs 可对齐）。
			hostNodeID = snap.NodeID
		}
		address = net.JoinHostPort(snap.IPv4, strconv.Itoa(bl.port))
	}
	qr := struct {
		V             int    `json:"v"`
		HostID        string `json:"hostId"`
		HostNodeID    string `json:"hostNodeId"`
		HostPublicKey string `json:"hostPublicKey"`
		HostName      string `json:"hostName"`
		Address       string `json:"address"`
		Transport     string `json:"transport"`
		PairingToken  string `json:"pairingToken"`
		ExpiresAt     int64  `json:"expiresAt"`
	}{
		V: ProtocolVersion, HostID: bl.hostID, HostNodeID: hostNodeID,
		HostPublicKey: bn.identity.PublicKeyBase64(), HostName: bl.hostName,
		Address: address, Transport: string(bl.transport),
		PairingToken: offer.Token, ExpiresAt: offer.ExpiresAt,
	}
	raw, err := json.Marshal(qr)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// ListPendingPairings returns JSON array of devices waiting for host user
// confirmation: [{clientId, deviceName, nodeId, publicKey, requestedAt}].
func ListPendingPairings(listenerHandle string) (string, error) {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return "", err
	}
	if bl.pairing == nil {
		return "[]", nil
	}
	pending := bl.pairing.Pending()
	if pending == nil {
		pending = []PairRequestInfo{}
	}
	raw, err := json.Marshal(pending)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// ApprovePairing confirms a pending pairing request with the given permissions
// (JSON array such as ["sms.read","call.control"]). The client then completes
// pairing and authenticates.
func ApprovePairing(listenerHandle, pairingToken, permissionsJSON string) error {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return err
	}
	if bl.pairing == nil {
		return protoErr(ErrCodeOpNotAllowed, "pairing is disabled on this listener")
	}
	var perms []Permission
	if err := json.Unmarshal([]byte(permissionsJSON), &perms); err != nil {
		return fieldErr("permissions", "permissions must be a JSON string array")
	}
	return bl.pairing.Approve(pairingToken, perms)
}

// RejectPairing refuses a pairing request.
func RejectPairing(listenerHandle, pairingToken string) error {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return err
	}
	if bl.pairing == nil {
		return protoErr(ErrCodeOpNotAllowed, "pairing is disabled on this listener")
	}
	return bl.pairing.Reject(pairingToken)
}

// ListPairedClients returns the authorized controllers of the listener's host.
func ListPairedClients(listenerHandle string) (string, error) {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return "", err
	}
	bl.host.mu.Lock()
	store := bl.host.cfg.Clients
	bl.host.mu.Unlock()
	list, err := store.List()
	if err != nil {
		return "", err
	}
	if list == nil {
		list = []PairedClient{}
	}
	raw, err := json.Marshal(list)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// RevokePairedClient removes a device's authorization, disconnects its live
// control session with DEVICE_REVOKED and closes its media sessions.
func RevokePairedClient(listenerHandle, clientID string) error {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return err
	}
	if bl.screen != nil {
		bl.screen.stopForClient(clientID, "revoked")
	}
	return bl.host.RevokeClient(clientID)
}

// SetPairedClientPermissions replaces the permission set of an already paired
// controller and applies it immediately to that client's live control
// connection. permissionsJSON is either a JSON string array
// (["sms.read","screen.control"]) or a comma separated list
// ("sms.read,sms.send,screen.control"); both forms are accepted. Removing
// screen.control also tears down that client's active remote screen session.
func SetPairedClientPermissions(listenerHandle, clientID, permissionsJSON string) error {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return err
	}
	return bl.setPairedClientPermissions(clientID, permissionsJSON)
}

func (bl *bridgeListener) setPairedClientPermissions(clientID, permissionsJSON string) error {
	if !IsValidClientID(clientID) {
		return fieldErr("clientId", "invalid clientId %q", clientID)
	}
	perms, err := parsePermissions(permissionsJSON)
	if err != nil {
		return err
	}
	if bl.host == nil {
		return protoErr(ErrCodeHandlerUnavailable, "listener has no control host")
	}
	bl.host.mu.Lock()
	store := bl.host.cfg.Clients
	bl.host.mu.Unlock()
	if store == nil {
		return protoErr(ErrCodeHandlerUnavailable, "listener has no paired client store")
	}
	client, ok, err := store.Get(clientID)
	if err != nil {
		return err
	}
	if !ok {
		return protoErr(ErrCodeSessionNotFound, "NOT_FOUND: paired client %q is not paired with this host", clientID)
	}
	client.Permissions = perms
	if err := store.Put(client); err != nil {
		return err
	}
	bl.host.updateSessionPermissions(clientID, perms)
	if !HasPermission(perms, PermScreenControl) && bl.screen != nil {
		bl.screen.stopForClient(clientID, "permission_revoked")
	}
	return nil
}

// parsePermissions accepts a JSON string array or a comma separated list and
// validates every name against the defined capability set.
func parsePermissions(raw string) ([]Permission, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return nil, fieldErr("permissions", "permissions must not be empty")
	}
	var perms []Permission
	if strings.HasPrefix(s, "[") {
		if err := json.Unmarshal([]byte(s), &perms); err != nil {
			return nil, fieldErr("permissions", "permissions must be a JSON string array or a comma separated list")
		}
	} else {
		for _, part := range strings.Split(s, ",") {
			p := strings.TrimSpace(part)
			p = strings.Trim(p, `"`)
			if p == "" {
				continue
			}
			perms = append(perms, Permission(p))
		}
	}
	if len(perms) == 0 {
		return nil, fieldErr("permissions", "at least one permission is required")
	}
	seen := make(map[Permission]struct{}, len(perms))
	for _, p := range perms {
		if !ValidPermission(p) {
			return nil, fieldErr("permissions", "unknown permission %q", p)
		}
		if _, dup := seen[p]; dup {
			return nil, fieldErr("permissions", "duplicate permission %q", p)
		}
		seen[p] = struct{}{}
	}
	return perms, nil
}

// RespondCommand answers a command that the host forwarded as a "command"
// event (StartControlListener without a native handler). commandID is the
// CommandRequest.CommandID (or, for legacy side-effect callers, its requestId).
// The queued handler waiting on that id is unblocked and its result becomes the
// Direct v3 read response / side-effect ResultData. A late answer after the
// handler timed out falls back to resolving the idempotency ledger, as before.
// outcomeJSON: {"state":"succeeded|failed|unknown","data":...,"code":"...","message":"...","retryable":false}.
func RespondCommand(listenerHandle, commandID, outcomeJSON string) error {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return err
	}
	var in struct {
		State     string          `json:"state"`
		Data      json.RawMessage `json:"data"`
		Code      ErrorCode       `json:"code"`
		Message   string          `json:"message"`
		Retryable bool            `json:"retryable"`
	}
	if err := decodeBridgeConfig(outcomeJSON, &in); err != nil {
		return err
	}
	switch in.State {
	case ResultStateSucceeded, ResultStateFailed, ResultStateUnknown:
	default:
		return fieldErr("state", "outcome state must be succeeded, failed or unknown")
	}
	if ch, ok := bl.takePendingCommand(commandID); ok {
		select {
		case ch <- CommandOutcome{State: in.State, Data: in.Data, Code: in.Code, Message: in.Message, Retryable: in.Retryable}:
		default:
		}
		return nil
	}
	outcome := RequestOutcome{State: RequestState(in.State), Data: in.Data, Code: in.Code, Message: in.Message, Retryable: in.Retryable}
	return bl.host.Idempotency().Complete(bl.hostID, commandID, outcome)
}

type hostEventInput struct {
	Op     Op              `json:"op"`
	CallID string          `json:"callId,omitempty"`
	Args   json.RawMessage `json:"args"`
}

// PublishHostEvent publishes one sequenced host-to-client event (call_state,
// sms_received, sms_status, profile_update). The Android host layer maps its
// telephony events to the Direct v3 typed args and calls this. Call state
// events also keep the host's CallRegistry in sync, so a later answer_call /
// hangup for the same callId passes the active-call guard.
func PublishHostEvent(listenerHandle, eventJSON string) (string, error) {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return "", err
	}
	var in hostEventInput
	if err := unmarshalStrict([]byte(strings.TrimSpace(eventJSON)), &in); err != nil {
		return "", err
	}
	if !IsEventOp(in.Op) {
		return "", protoErr(ErrCodeOpNotAllowed, "op %q is not a host event", in.Op)
	}
	if len(in.Args) == 0 {
		in.Args = json.RawMessage(`{}`)
	}
	env := Envelope{V: ProtocolVersion, HostID: bl.hostID, Op: in.Op, Args: in.Args, CallID: in.CallID}
	if in.Op == OpCallState {
		var args CallStateArgs
		if err := json.Unmarshal(in.Args, &args); err != nil {
			return "", fieldErr("args", "invalid call_state args: %v", err)
		}
		switch args.State {
		case CallStateRinging, CallStateDialing, CallStateActive, CallStateHeld:
			if err := bl.host.Calls().OpenCall(bl.hostID, in.CallID); err != nil {
				return "", err
			}
		case CallStateEnded:
			if err := bl.host.Calls().EndCall(bl.hostID, in.CallID); err != nil && ErrorCodeOf(err) != ErrCodeCallNotFound {
				return "", err
			}
		}
	}
	stored, err := bl.host.Publish(env)
	if err != nil {
		return "", err
	}
	raw, err := EncodeEnvelope(stored)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// ---------------------------------------------------------------------------
// Client control connection
// ---------------------------------------------------------------------------

type connectControlConfig struct {
	HostID                  string `json:"hostId"`
	Address                 string `json:"address"`
	ExpectedHostNodeID      string `json:"expectedHostNodeId"`
	ExpectedHostPublicKey   string `json:"expectedHostPublicKey"`
	DeviceName              string `json:"deviceName"`
	PairingToken            string `json:"pairingToken"`
	HandshakeTimeoutSeconds int    `json:"handshakeTimeoutSeconds"`
	// LANOnly connects over plain TCP without involving the tailnet node. The
	// local client node id is then derived from the device public key with
	// LANNodeID.
	LANOnly bool `json:"lanOnly"`
}

// ConnectControl connects the local node (as controller) to a Host control
// listener over the tailnet. configJSON:
// {hostId, address:"<host tailnet ip>:8443", expectedHostNodeId,
//
//	expectedHostPublicKey, deviceName?, pairingToken?, handshakeTimeoutSeconds?}.
//
// On success returns a connection handle; inbound messages are delivered via
// PollEvents as {"type":"control","conn":...,"data":<envelope>}.
func ConnectControl(nodeHandle, configJSON string) (string, error) {
	s := defaultBridge
	bn, err := s.lookupNode(nodeHandle)
	if err != nil {
		return "", err
	}
	var cfg connectControlConfig
	if err := decodeBridgeConfig(configJSON, &cfg); err != nil {
		return "", err
	}
	if !cfg.LANOnly && bn.node == nil {
		return "", protoErr(ErrCodePeerUnverified, "local node is identity-only; join Tailnet before using the built-in tsnet transport")
	}
	if cfg.DeviceName == "" {
		cfg.DeviceName = "TailPhone Client"
	}
	ctx, cancel := newBridgeIDContext()
	defer cancel()
	var clientNodeID string
	var dialer ControlDialer
	var verifier PeerVerifier
	if cfg.LANOnly {
		clientNodeID, err = LANNodeID(bn.identity.PublicKeyBase64())
		if err != nil {
			return "", err
		}
		dialer = &net.Dialer{Timeout: 10 * time.Second}
		verifier = LANPeerVerifier
	} else {
		snap, err := bn.node.Refresh(ctx)
		if err != nil {
			return "", err
		}
		if snap.State != NodeStateOnline || snap.NodeID == "" {
			return "", protoErr(ErrCodePeerUnverified, "local node must be online before connecting (state %s)", snap.State)
		}
		clientNodeID = snap.NodeID
		dialer = bn.node
		verifier = tsnetVerifier{resolver: bn.node}
	}
	hs := time.Duration(cfg.HandshakeTimeoutSeconds) * time.Second
	ccfg := ControlClientConfig{
		HostID: cfg.HostID, Address: cfg.Address, Identity: bn.identity, DeviceName: cfg.DeviceName,
		ClientNodeID: clientNodeID, ExpectedHostNodeID: cfg.ExpectedHostNodeID,
		ExpectedHostPublicKey: cfg.ExpectedHostPublicKey, Dialer: dialer, Verifier: verifier,
		PairingToken: cfg.PairingToken, HandshakeTimeout: hs,
	}
	client, err := ConnectControlClient(ctx, ccfg)
	if err != nil {
		return "", err
	}
	connCtx, connCancel := context.WithCancel(context.Background())
	bc := &bridgeConn{
		nodeID: nodeHandle, client: client, cancel: connCancel, done: make(chan struct{}),
		waiters: make(map[string]chan Envelope),
	}
	s.mu.Lock()
	if _, stillThere := s.nodes[nodeHandle]; !stillThere {
		s.mu.Unlock()
		connCancel()
		_ = client.Close()
		return "", protoErr(ErrCodeSessionClosed, "node was closed while connecting")
	}
	handle := s.newHandleLocked("conn")
	bc.handle = handle
	s.conns[handle] = bc
	s.mu.Unlock()
	go pumpBridgeConn(connCtx, bn, bc)
	return handle, nil
}

func pumpBridgeConn(ctx context.Context, bn *bridgeNode, bc *bridgeConn) {
	defer close(bc.done)
	for {
		env, err := bc.client.NextEvent(ctx)
		if err != nil {
			bc.closed.Store(true)
			bc.closeErr.Store(err.Error())
			bn.pushEvent(bridgeEvent{Type: "closed", Conn: bc.handle, Error: sanitizeForLog(err.Error(), 200)})
			return
		}
		bc.resolveWaiter(env)
		raw, merr := EncodeEnvelope(env)
		if merr != nil {
			continue
		}
		bn.pushEvent(bridgeEvent{Type: "control", Conn: bc.handle, Data: raw})
	}
}

func closeBridgeConn(bc *bridgeConn) error {
	if bc.closed.CompareAndSwap(false, true) {
		if bc.cancel != nil {
			bc.cancel()
		}
		if bc.client != nil {
			_ = bc.client.Close()
		}
		select {
		case <-bc.done:
		case <-time.After(3 * time.Second):
		}
	}
	return nil
}

func newBridgeRequestID() (string, error) {
	var rnd [12]byte
	if _, err := rand.Read(rnd[:]); err != nil {
		return "", protoErr(ErrCodeInternal, "generate requestId: %v", err)
	}
	return "req-" + base64.RawURLEncoding.EncodeToString(rnd[:]), nil
}

// SendControlAndWait sends one Direct v3 message like SendControl. For
// read/event operations it returns {"status":"queued"} immediately. For
// side-effect operations (sms_send, dial, answer_call, hangup, switch_profile)
// it waits for the host's matching result/error envelope (bounded by 25s) and
// returns that raw envelope, so the caller sees the actual outcome instead of
// "queued". The envelope is also still delivered through PollEvents.
func SendControlAndWait(connHandle, messageJSON string) (string, error) {
	s := defaultBridge
	s.mu.Lock()
	bc, ok := s.conns[connHandle]
	s.mu.Unlock()
	if !ok {
		return "", protoErr(ErrCodeSessionNotFound, "unknown control connection handle %q", connHandle)
	}
	if bc.closed.Load() {
		return "", protoErr(ErrCodeSessionClosed, "control connection is closed")
	}
	var env Envelope
	if err := unmarshalStrict([]byte(strings.TrimSpace(messageJSON)), &env); err != nil {
		return "", err
	}
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if env.HostID == "" {
		env.HostID = bc.client.cfg.HostID
	}
	if len(env.Args) == 0 {
		env.Args = json.RawMessage(`{}`)
	}
	waitForResult := IsSideEffectOp(env.Op)
	if waitForResult && env.RequestID == "" {
		id, err := newBridgeRequestID()
		if err != nil {
			return "", err
		}
		env.RequestID = id
	}
	var waiter chan Envelope
	if waitForResult {
		waiter = bc.registerWaiter(env.RequestID)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := bc.client.Send(ctx, env); err != nil {
		if waiter != nil {
			bc.removeWaiter(env.RequestID, waiter)
		}
		return "", err
	}
	if waiter == nil {
		return `{"status":"queued"}`, nil
	}
	timer := time.NewTimer(25 * time.Second)
	defer timer.Stop()
	select {
	case resp := <-waiter:
		raw, err := EncodeEnvelope(resp)
		if err != nil {
			return "", err
		}
		return string(raw), nil
	case <-bc.done:
		bc.removeWaiter(env.RequestID, waiter)
		return "", protoErr(ErrCodeSessionClosed, "control connection closed while waiting for the command result")
	case <-timer.C:
		bc.removeWaiter(env.RequestID, waiter)
		// The command may already have reached the telephony stack. Report an
		// explicit unknown result instead of inviting an automatic retry.
		out, _ := json.Marshal(ResultData{
			State: ResultStateUnknown, Code: ErrCodeResultUnknown,
			Message: "timed out waiting for the host command result; do not retry automatically",
		})
		raw, err := EncodeEnvelope(Envelope{
			V: ProtocolVersion, HostID: env.HostID, RequestID: env.RequestID,
			Op: OpResult, Args: out,
		})
		if err != nil {
			return "", err
		}
		return string(raw), nil
	}
}

// CloseControl closes a client control connection.
func CloseControl(connHandle string) error {
	s := defaultBridge
	s.mu.Lock()
	bc, ok := s.conns[connHandle]
	if ok {
		delete(s.conns, connHandle)
	}
	s.mu.Unlock()
	if !ok {
		return protoErr(ErrCodeSessionNotFound, "unknown control connection handle %q", connHandle)
	}
	return closeBridgeConn(bc)
}

// ---------------------------------------------------------------------------
// Diagnostics and event polling
// ---------------------------------------------------------------------------

// PollEvents drains up to max queued events (default 64, max 256) for the node
// that owns handle (node, listener or connection handle). It returns a
// JSON array; each element is {"type":"control|command|closed","at":...,"conn"?:...,"listener"?:...,"data"?...,"error"?...}.
func PollEvents(handle string, max int) (string, error) {
	s := defaultBridge
	s.mu.Lock()
	bn := s.nodeForHandleLocked(handle)
	s.mu.Unlock()
	if bn == nil {
		return "", protoErr(ErrCodeSessionNotFound, "unknown handle %q", handle)
	}
	events, _ := bn.popEvents(max)
	if events == nil {
		events = []bridgeEvent{}
	}
	raw, err := json.Marshal(events)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}
