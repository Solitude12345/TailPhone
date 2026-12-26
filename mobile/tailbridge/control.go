package tailbridge

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
)

const (
	// ControlPath is the HTTP path of the Direct v3 control WebSocket.
	ControlPath = "/direct/v3/control"
	// ControlSubprotocol is the required WebSocket subprotocol.
	ControlSubprotocol = "tailphone.direct.v3"
	// DefaultControlPort is the default Host control listener port on the tailnet.
	DefaultControlPort = 8443
)

// PeerResolver resolves the actual identity of a remote tailnet address (the
// remote address of an accepted connection, or the host address being dialed).
// The production implementation is backed by tsnet LocalClient.WhoIs.
type PeerResolver interface {
	ResolvePeer(ctx context.Context, remoteAddr string) (PeerIdentity, error)
}

// PeerResolverFunc adapts a function to PeerResolver.
type PeerResolverFunc func(ctx context.Context, remoteAddr string) (PeerIdentity, error)

// ResolvePeer implements PeerResolver.
func (f PeerResolverFunc) ResolvePeer(ctx context.Context, remoteAddr string) (PeerIdentity, error) {
	return f(ctx, remoteAddr)
}

// PeerTransport names where the authoritative identity of a control peer comes
// from. The Direct v3 handshake, pairing, replay protection and idempotency are
// transport agnostic; only the identity source differs between a tailnet
// connection and a direct LAN one.
type PeerTransport string

const (
	// TransportTailnet is a tsnet connection. The peer node id is reported by
	// the local tailnet backend (WhoIs) and is independent of anything the peer
	// claims inside the handshake.
	TransportTailnet PeerTransport = "tailnet"
	// TransportLAN is a plain TCP connection on the local network. The
	// transport carries no address identity at all, so authorization rests on
	// the paired Ed25519 device key and the signed one-time challenge.
	TransportLAN PeerTransport = "lan"
	// TransportSystemTailnet is a plain TCP connection that reaches the host's
	// tsnet listener through a *system level* tailnet (for example a tailnet
	// embedded in a VPN/proxy app). The controller has no tsnet node of its own
	// and cannot be resolved by WhoIs, so identity is established the same way
	// as TransportLAN: one-time pairing token + device key signatures, with the
	// host pinned by its public key.
	TransportSystemTailnet PeerTransport = "system-tailnet"
)

// PeerVerification is the authoritative view of a connecting peer produced by a
// PeerVerifier.
type PeerVerification struct {
	Transport PeerTransport
	// NodeID is the node id the transport vouches for. It is empty for
	// TransportLAN, where no such identity exists.
	NodeID string
}

// PeerVerifier resolves the authoritative identity of a remote control peer.
// It is the only place where the host (and the client, for the dialed target)
// learns who the peer really is, so a new transport plugs in here without
// touching authentication, pairing or the command layer.
//
// Implementations must not trust anything carried inside the handshake: the
// tailnet implementation asks tsnet WhoIs for the remote address, and the LAN
// implementation honestly reports that the transport offers no identity.
type PeerVerifier interface {
	VerifyPeer(ctx context.Context, remoteAddr string) (PeerVerification, error)
}

// PeerVerifierFunc adapts a function to PeerVerifier.
type PeerVerifierFunc func(ctx context.Context, remoteAddr string) (PeerVerification, error)

// VerifyPeer implements PeerVerifier.
func (f PeerVerifierFunc) VerifyPeer(ctx context.Context, remoteAddr string) (PeerVerification, error) {
	return f(ctx, remoteAddr)
}

// tsnetVerifier is the tailnet peer verifier: it asks the local tailnet backend
// (tsnet LocalClient.WhoIs, through a PeerResolver) which node owns the remote
// address.
type tsnetVerifier struct{ resolver PeerResolver }

// VerifyPeer implements PeerVerifier.
func (v tsnetVerifier) VerifyPeer(ctx context.Context, remoteAddr string) (PeerVerification, error) {
	if v.resolver == nil {
		return PeerVerification{}, protoErr(ErrCodeInternal, "tailnet peer verifier has no resolver")
	}
	peer, err := v.resolver.ResolvePeer(ctx, remoteAddr)
	if err != nil {
		return PeerVerification{}, err
	}
	if peer.NodeID == "" {
		return PeerVerification{}, protoErr(ErrCodePeerUnverified, "remote node identity could not be verified")
	}
	return PeerVerification{Transport: TransportTailnet, NodeID: peer.NodeID}, nil
}

// lanVerifier is the peer verifier for direct LAN control connections. The
// plain TCP transport has no address identity, so it reports TransportLAN with
// no node id and the authorization falls back to the paired device key plus the
// signed challenge.
type lanVerifier struct{}

// VerifyPeer implements PeerVerifier.
func (lanVerifier) VerifyPeer(context.Context, string) (PeerVerification, error) {
	return PeerVerification{Transport: TransportLAN}, nil
}

// LANPeerVerifier is the peer identity source for direct LAN control
// connections. Use it for both the host (ControlHostConfig.Verifier) and the
// client (ControlClientConfig.Verifier) side of a LAN-only deployment.
var LANPeerVerifier PeerVerifier = lanVerifier{}

// ControlDialer opens the TCP connection underlying the WebSocket. The tailnet
// path uses the tsnet node's Dial; a LAN path uses net.Dialer.
type ControlDialer interface {
	DialContext(ctx context.Context, network, addr string) (net.Conn, error)
}

// CommandRequest is handed to the host application for a validated inbound
// client operation. Envelope.Args is already strictly validated.
type CommandRequest struct {
	// CommandID correlates a queued command with its later RespondCommand.
	// It is a bridge-local id, not part of the wire envelope: read operations
	// have no requestId, and adding one to the envelope is forbidden by the
	// protocol. For side-effect operations it equals Envelope.RequestID.
	CommandID string      `json:"commandId,omitempty"`
	Session   SessionInfo `json:"session"`
	Envelope  Envelope    `json:"envelope"`
	Duplicate bool        `json:"duplicate"`
}

// CommandOutcome is the application's answer for a command. State must be
// ResultStateSucceeded, ResultStateFailed or ResultStateUnknown.
type CommandOutcome struct {
	State     string          `json:"state"`
	Data      json.RawMessage `json:"data,omitempty"`
	Code      ErrorCode       `json:"code,omitempty"`
	Message   string          `json:"message,omitempty"`
	Retryable bool            `json:"retryable,omitempty"`
}

// OutcomeOK builds a succeeded outcome with optional JSON data.
func OutcomeOK(data any) CommandOutcome {
	out := CommandOutcome{State: ResultStateSucceeded}
	if data != nil {
		raw, err := json.Marshal(data)
		if err != nil {
			return CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "marshal outcome data failed"}
		}
		out.Data = raw
	}
	return out
}

// OutcomeFailed builds a definite failure outcome.
func OutcomeFailed(code ErrorCode, message string) CommandOutcome {
	if code == "" {
		code = ErrCodeCommandFailed
	}
	return CommandOutcome{State: ResultStateFailed, Code: code, Message: message}
}

// OutcomeUnknown builds an outcome for a command that may have reached the
// telephony stack but whose result is not confirmed. The request will not be
// re-executed automatically.
func OutcomeUnknown(message string) CommandOutcome {
	return CommandOutcome{State: ResultStateUnknown, Code: ErrCodeResultUnknown, Message: message}
}

// commandHandler executes domain operations on the host. It is invoked on the
// connection's read goroutine; slow work such as STK profile switching must
// be dispatched to the application's own serialized executor so other
// connections and ICE handling are not blocked. Handlers may call
// ControlHost.SendToClient / SendToSession / PublishEvent.
type commandHandler interface {
	HandleCommand(ctx context.Context, req CommandRequest) (CommandOutcome, error)
}

// CommandHandlerFunc adapts a function to commandHandler.
type CommandHandlerFunc func(ctx context.Context, req CommandRequest) (CommandOutcome, error)

// HandleCommand implements commandHandler.
func (f CommandHandlerFunc) HandleCommand(ctx context.Context, req CommandRequest) (CommandOutcome, error) {
	return f(ctx, req)
}

// snapshotProvider returns the host's current business state as a JSON object
// (calls, SMS, profiles, ...). It must not include credentials or secrets.
type snapshotProvider interface {
	Snapshot(ctx context.Context) (json.RawMessage, error)
}

// SnapshotProviderFunc adapts a function to snapshotProvider.
type SnapshotProviderFunc func(ctx context.Context) (json.RawMessage, error)

// Snapshot implements snapshotProvider.
func (f SnapshotProviderFunc) Snapshot(ctx context.Context) (json.RawMessage, error) {
	return f(ctx)
}

// screenTicketMinter mints one-time remote-control tickets for an
// authenticated controller. The host screen server implements it; when the
// screen server is disabled (or absent) remote_ticket fails with
// HANDLER_UNAVAILABLE.
type screenTicketMinter interface {
	// mintTicket creates a fresh one-time ticket bound to clientID. It never
	// returns a usable ticket when screenEnabled is false.
	mintTicket(clientID, controlSessionID string) RemoteTicketData
	// screenEnabled reports whether the screen WebSocket listener is running.
	screenEnabled() bool
}

// SessionInfo is the authenticated controller identity attached to commands.
type SessionInfo struct {
	ClientID         string       `json:"clientId"`
	DeviceName       string       `json:"deviceName"`
	NodeID           string       `json:"nodeId"`
	ControlSessionID string       `json:"controlSessionId"`
	Permissions      []Permission `json:"permissions"`
	RemoteAddr       string       `json:"remoteAddr,omitempty"`
	ConnectedAt      int64        `json:"connectedAt"`
}

func (s SessionInfo) hasPerm(p Permission) bool { return HasPermission(s.Permissions, p) }

// ControlHostConfig configures a Host control listener.
type ControlHostConfig struct {
	HostID     string
	HostNodeID string
	HostName   string
	Identity   *Identity
	// Verifier is the authoritative peer identity source. When nil it is built
	// from Resolver, which keeps the tailnet (WhoIs) behaviour. Set it to
	// LANPeerVerifier for a direct LAN listener.
	Verifier PeerVerifier
	// Resolver is the tailnet-only shorthand for Verifier: it is wrapped into a
	// tailnet peer verifier. Ignored when Verifier is set.
	Resolver PeerResolver
	Clients  pairedClientStore
	// Pairing enables QR pairing when non-nil. Its hostID/hostNodeID must match.
	Pairing *PairingRegistry
	// Commands handles domain operations and media signaling. When nil, such
	// operations fail with HANDLER_UNAVAILABLE.
	Commands commandHandler
	// Snapshots supplies the state carried in snapshot messages. nil means {}.
	Snapshots snapshotProvider
	// ScreenTickets mints one-time tickets for the host's remote screen
	// listener. nil means remote_ticket fails with HANDLER_UNAVAILABLE.
	ScreenTickets screenTicketMinter
	// Idempotency, Calls and Media default to fresh instances when nil; the
	// bridge injects shared instances so diagnostics and revoke can see them.
	Idempotency *IdempotencyStore
	Calls       *CallRegistry
	Media       *MediaGuard

	MaxUnauthenticated int
	MaxConnections     int
	AuthTimeout        time.Duration
	ChallengeTTL       time.Duration
	WriteTimeout       time.Duration
	CommandTimeout     time.Duration
	EventLogLimit      int
	RatePerSecond      float64
	RateBurst          float64
}

// ControlDiagnostics is the JSON friendly counter snapshot for a host or client.
type ControlDiagnostics struct {
	Role                string   `json:"role"`
	HostID              string   `json:"hostId"`
	AcceptedConnections uint64   `json:"acceptedConnections,omitempty"`
	RejectedConnections uint64   `json:"rejectedConnections,omitempty"`
	AuthSuccess         uint64   `json:"authSuccess,omitempty"`
	AuthFailures        uint64   `json:"authFailures,omitempty"`
	AuthTimeoutCloses   uint64   `json:"authTimeoutCloses,omitempty"`
	ReplacedConnections uint64   `json:"replacedConnections,omitempty"`
	MessagesReceived    uint64   `json:"messagesReceived,omitempty"`
	MessagesSent        uint64   `json:"messagesSent,omitempty"`
	BytesReceived       uint64   `json:"bytesReceived,omitempty"`
	BytesSent           uint64   `json:"bytesSent,omitempty"`
	RejectedMessages    uint64   `json:"rejectedMessages,omitempty"`
	RateLimited         uint64   `json:"rateLimited,omitempty"`
	SlowClientDrops     uint64   `json:"slowClientDrops,omitempty"`
	EventsPublished     uint64   `json:"eventsPublished,omitempty"`
	CommandsExecuted    uint64   `json:"commandsExecuted,omitempty"`
	DuplicateRequests   uint64   `json:"duplicateRequests,omitempty"`
	PairRequests        uint64   `json:"pairRequests,omitempty"`
	PairApproved        uint64   `json:"pairApproved,omitempty"`
	Revocations         uint64   `json:"revocations,omitempty"`
	ReplayRejections    uint64   `json:"replayRejections,omitempty"`
	MessagesQueued      uint64   `json:"messagesQueued,omitempty"`
	QueueOverflows      uint64   `json:"queueOverflows,omitempty"`
	UnauthenticatedNow  int      `json:"unauthenticatedNow,omitempty"`
	AuthenticatedNow    int      `json:"authenticatedNow,omitempty"`
	ActiveControllers   []string `json:"activeControllers,omitempty"`
	EventLogCursor      uint64   `json:"eventLogCursor,omitempty"`
	EventLogLen         int      `json:"eventLogLen,omitempty"`
	Closed              bool     `json:"closed,omitempty"`
}

type hostCounters struct {
	acceptedConnections atomic.Uint64
	rejectedConnections atomic.Uint64
	authSuccess         atomic.Uint64
	authFailures        atomic.Uint64
	authTimeoutCloses   atomic.Uint64
	replacedConnections atomic.Uint64
	messagesReceived    atomic.Uint64
	messagesSent        atomic.Uint64
	bytesReceived       atomic.Uint64
	bytesSent           atomic.Uint64
	rejectedMessages    atomic.Uint64
	rateLimited         atomic.Uint64
	slowClientDrops     atomic.Uint64
	eventsPublished     atomic.Uint64
	commandsExecuted    atomic.Uint64
	duplicateRequests   atomic.Uint64
	pairRequests        atomic.Uint64
	pairApproved        atomic.Uint64
	revocations         atomic.Uint64
	replayRejections    atomic.Uint64
}

type outMsg struct {
	data        []byte
	closeAfter  bool
	closeCode   websocket.StatusCode
	closeReason string
}

type hostConn struct {
	id         uint64
	host       *ControlHost
	ws         *websocket.Conn
	remoteAddr string
	ctx        context.Context
	cancel     context.CancelFunc
	writeCh    chan outMsg
	writerDone chan struct{}
	closeOnce  sync.Once

	// The fields below are guarded by host.mu.
	connectedAt   time.Time
	authenticated bool
	closing       bool
	session       SessionInfo
	challenge     Challenge
	authTimer     *time.Timer
	rateLast      time.Time
	rateTokens    float64
}

// ControlHost serves authenticated Direct v3 control sessions for one hostId.
// Each host has its own connection table, event log, replay cache and limits.
type ControlHost struct {
	cfg       ControlHostConfig
	log       *EventLog
	idem      *IdempotencyStore
	calls     *CallRegistry
	media     *MediaGuard
	replays   *ReplayCache
	ctx       context.Context
	cancel    context.CancelFunc
	startedAt time.Time
	counters  hostCounters

	mu           sync.Mutex
	conns        map[uint64]*hostConn
	byClient     map[string]*hostConn
	sessionOwner map[string]string // media sessionId -> clientID
	listeners    []net.Listener
	pending      int
	unauth       int
	nextConnID   uint64
	closed       bool
	wg           sync.WaitGroup
	closeOnce    sync.Once
	metricsMu    sync.Mutex
}

// NewControlHost validates cfg, applies defaults and creates a host.
func NewControlHost(cfg ControlHostConfig) (*ControlHost, error) {
	if !IsValidHostID(cfg.HostID) {
		return nil, fmt.Errorf("invalid hostId %q", cfg.HostID)
	}
	if !IsValidNodeID(cfg.HostNodeID) {
		return nil, fmt.Errorf("invalid hostNodeId %q", cfg.HostNodeID)
	}
	if cfg.HostName == "" {
		cfg.HostName = "TailPhone Host"
	}
	if err := validateDeviceName("hostName", cfg.HostName); err != nil {
		return nil, err
	}
	if cfg.Identity == nil {
		return nil, errors.New("host identity is required")
	}
	if cfg.Verifier == nil {
		if cfg.Resolver == nil {
			return nil, errors.New("peer verifier (or tailnet resolver) is required")
		}
		cfg.Verifier = tsnetVerifier{resolver: cfg.Resolver}
	}
	if cfg.Clients == nil {
		return nil, errors.New("paired client store is required")
	}
	if cfg.Pairing != nil {
		cfg.Pairing.mu.Lock()
		ph, pn := cfg.Pairing.hostID, cfg.Pairing.hostNodeID
		cfg.Pairing.mu.Unlock()
		if ph != cfg.HostID || pn != cfg.HostNodeID {
			return nil, errors.New("pairing registry hostId/hostNodeId does not match host config")
		}
	}
	if cfg.MaxUnauthenticated <= 0 {
		cfg.MaxUnauthenticated = 8
	}
	if cfg.MaxConnections <= 0 {
		cfg.MaxConnections = 128
	}
	if cfg.AuthTimeout <= 0 {
		cfg.AuthTimeout = 15 * time.Second
	}
	if cfg.ChallengeTTL == 0 {
		cfg.ChallengeTTL = DefaultChallengeTTL
	}
	if cfg.ChallengeTTL < 5*time.Second || cfg.ChallengeTTL > 2*time.Minute {
		return nil, fmt.Errorf("challengeTtl %v out of range 5s..2min", cfg.ChallengeTTL)
	}
	if cfg.WriteTimeout <= 0 {
		cfg.WriteTimeout = 10 * time.Second
	}
	if cfg.CommandTimeout <= 0 {
		cfg.CommandTimeout = 15 * time.Second
	}
	if cfg.EventLogLimit <= 0 {
		cfg.EventLogLimit = MaxEventLogEntries
	}
	if cfg.RatePerSecond <= 0 {
		cfg.RatePerSecond = 200
	}
	if cfg.RateBurst <= 0 {
		cfg.RateBurst = 400
	}
	if cfg.Idempotency == nil {
		cfg.Idempotency = newIdempotencyStore(nil)
	}
	if cfg.Calls == nil {
		cfg.Calls = NewCallRegistry()
	}
	if cfg.Media == nil {
		cfg.Media = NewMediaGuard()
	}
	ctx, cancel := context.WithCancel(context.Background())
	h := &ControlHost{
		cfg:          cfg,
		log:          NewEventLog(cfg.EventLogLimit),
		idem:         cfg.Idempotency,
		calls:        cfg.Calls,
		media:        cfg.Media,
		replays:      NewReplayCache(DefaultReplayTTL),
		ctx:          ctx,
		cancel:       cancel,
		startedAt:    time.Now(),
		conns:        make(map[uint64]*hostConn),
		byClient:     make(map[string]*hostConn),
		sessionOwner: make(map[string]string),
	}
	return h, nil
}

// HostID returns the business host id served by h.
func (h *ControlHost) HostID() string { return h.cfg.HostID }

// Idempotency exposes the ledger used for side-effect commands.
func (h *ControlHost) Idempotency() *IdempotencyStore { return h.idem }

// Calls exposes the cellular call guard.
func (h *ControlHost) Calls() *CallRegistry { return h.calls }

// Media exposes the media session guard.
func (h *ControlHost) Media() *MediaGuard { return h.media }

// Serve accepts connections from ln until ln is closed, ctx is done, or Close
// is called. It returns nil on normal shutdown.
func (h *ControlHost) Serve(ctx context.Context, ln net.Listener) error {
	if ln == nil {
		return errors.New("listener is required")
	}
	h.metricsMu.Lock()
	h.mu.Lock()
	if h.closed {
		h.mu.Unlock()
		h.metricsMu.Unlock()
		return protoErr(ErrCodeSessionClosed, "host is closed")
	}
	h.listeners = append(h.listeners, ln)
	h.mu.Unlock()
	h.metricsMu.Unlock()

	stopWatch := make(chan struct{})
	go func() {
		select {
		case <-ctx.Done():
			_ = h.Close()
		case <-h.ctx.Done():
		case <-stopWatch:
		}
	}()
	defer close(stopWatch)

	var tempDelay time.Duration
	for {
		c, err := ln.Accept()
		if err != nil {
			h.mu.Lock()
			closed := h.closed
			h.mu.Unlock()
			if closed || errors.Is(err, net.ErrClosed) || ctx.Err() != nil {
				return nil
			}
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				if tempDelay == 0 {
					tempDelay = 5 * time.Millisecond
				} else if tempDelay *= 2; tempDelay > time.Second {
					tempDelay = time.Second
				}
				time.Sleep(tempDelay)
				continue
			}
			if strings.Contains(err.Error(), "closed") {
				return nil
			}
			return fmt.Errorf("control accept: %w", err)
		}
		h.wg.Add(1)
		go func(c net.Conn) {
			defer h.wg.Done()
			h.serveRawConn(c)
		}(c)
	}
}

// singleConnListener feeds one accepted net.Conn to http.Server.Serve so
// coder/websocket.Accept can perform the HTTP upgrade on a tsnet conn.
type singleConnListener struct {
	mu     sync.Mutex
	conn   net.Conn
	taken  bool
	closed chan struct{}
	once   sync.Once
}

func newSingleConnListener(c net.Conn) *singleConnListener {
	return &singleConnListener{conn: c, closed: make(chan struct{})}
}

func (l *singleConnListener) Accept() (net.Conn, error) {
	l.mu.Lock()
	if !l.taken {
		l.taken = true
		c := l.conn
		l.mu.Unlock()
		return c, nil
	}
	l.mu.Unlock()
	<-l.closed
	return nil, net.ErrClosed
}

func (l *singleConnListener) Close() error {
	l.once.Do(func() { close(l.closed) })
	return nil
}

func (l *singleConnListener) Addr() net.Addr { return l.conn.LocalAddr() }

// admit reserves a connection slot before the WebSocket upgrade. It enforces
// per-host limits on unauthenticated and total connections.
func (h *ControlHost) admit() bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.closed {
		h.counters.rejectedConnections.Add(1)
		return false
	}
	if len(h.conns)+h.pending >= h.cfg.MaxConnections {
		h.counters.rejectedConnections.Add(1)
		return false
	}
	if h.unauth+h.pending >= h.cfg.MaxUnauthenticated {
		h.counters.rejectedConnections.Add(1)
		return false
	}
	h.pending++
	h.counters.acceptedConnections.Add(1)
	return true
}

func (h *ControlHost) admitFailed() {
	h.mu.Lock()
	if h.pending > 0 {
		h.pending--
	}
	h.mu.Unlock()
}

func (h *ControlHost) serveRawConn(raw net.Conn) {
	defer raw.Close()
	_ = raw.SetDeadline(time.Now().Add(30 * time.Second))
	l := newSingleConnListener(raw)
	srv := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path != ControlPath {
				http.Error(w, "not found", http.StatusNotFound)
				return
			}
			if r.Method != http.MethodGet {
				http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
				return
			}
			if !h.admit() {
				http.Error(w, "control connection limit reached", http.StatusServiceUnavailable)
				return
			}
			owned := false
			defer func() {
				if !owned {
					h.admitFailed()
				}
			}()
			ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{
				Subprotocols: []string{ControlSubprotocol},
				// Authorization is WhoIs + Ed25519 over the tailnet, not
				// cookies or browser origins. Non-browser clients do not send
				// an Origin header, so browser origin checks do not apply.
				InsecureSkipVerify: true,
				// 只压缩大消息（短信历史、长正文等）；小包/心跳不压缩，避免 CPU 与膨胀开销。
				CompressionMode:      websocket.CompressionNoContextTakeover,
				CompressionThreshold: 1024,
			})
			if err != nil {
				return
			}
			if ws.Subprotocol() != ControlSubprotocol {
				_ = ws.Close(websocket.StatusPolicyViolation, "subprotocol required")
				return
			}
			// The connection is hijacked now; keep the listener open until the
			// WebSocket session ends.
			defer l.Close()
			owned = true
			_ = raw.SetDeadline(time.Time{})
			h.handleWS(ws, raw.RemoteAddr().String())
		}),
		ReadHeaderTimeout: 10 * time.Second,
	}
	// Rejected HTTP requests (503/404/405) must be flushed and the connection
	// closed before Serve returns, otherwise closing the socket would turn the
	// rejection into a bare EOF for the peer.
	srv.SetKeepAlivesEnabled(false)
	srv.ConnState = func(c net.Conn, st http.ConnState) {
		if st == http.StateClosed {
			_ = l.Close()
		}
	}
	_ = srv.Serve(l)
	_ = srv.Close()
}

func (h *ControlHost) handleWS(ws *websocket.Conn, remoteAddr string) {
	ws.SetReadLimit(int64(MaxMessageBytes) + 1)
	now := time.Now()
	chal, err := GenerateChallenge(h.cfg.ChallengeTTL, now)
	if err != nil {
		_ = ws.Close(websocket.StatusInternalError, "challenge generation failed")
		h.mu.Lock()
		if h.pending > 0 {
			h.pending--
		}
		h.mu.Unlock()
		return
	}
	connCtx, connCancel := context.WithCancel(h.ctx)
	hc := &hostConn{
		host:        h,
		ws:          ws,
		remoteAddr:  remoteAddr,
		ctx:         connCtx,
		cancel:      connCancel,
		writeCh:     make(chan outMsg, 64),
		writerDone:  make(chan struct{}),
		connectedAt: now,
		challenge:   chal,
		rateLast:    now,
		rateTokens:  h.cfg.RateBurst,
	}
	h.mu.Lock()
	if h.closed {
		if h.pending > 0 {
			h.pending--
		}
		h.mu.Unlock()
		connCancel()
		_ = ws.Close(websocket.StatusGoingAway, "host closing")
		return
	}
	h.nextConnID++
	hc.id = h.nextConnID
	if h.pending > 0 {
		h.pending--
	}
	h.unauth++
	h.conns[hc.id] = hc
	h.mu.Unlock()

	defer func() {
		hc.stopAuthTimer()
		h.mu.Lock()
		graceful := hc.closing
		h.mu.Unlock()
		if graceful {
			// A close error message was queued: give the writer a moment to
			// flush it and perform the WebSocket close handshake.
			select {
			case <-hc.writerDone:
			case <-time.After(2 * time.Second):
				hc.cancel()
				_ = ws.CloseNow()
				<-hc.writerDone
			}
		} else {
			hc.cancel()
			_ = ws.CloseNow()
			select {
			case <-hc.writerDone:
			case <-time.After(2 * time.Second):
			}
		}
		h.removeConn(hc)
	}()

	go hc.writeLoop()

	// Send hello immediately: challenge, host node id and pinned host key.
	hello := HelloArgs{
		Role:               "host",
		Protocol:           ProtocolVersion,
		HostNodeID:         h.cfg.HostNodeID,
		HostName:           h.cfg.HostName,
		HostPublicKey:      h.cfg.Identity.PublicKeyBase64(),
		Challenge:          chal.Value,
		ChallengeExpiresAt: chal.ExpiresAt.UnixMilli(),
		Pairing:            h.cfg.Pairing != nil,
	}
	helloEnv, err := BuildEnvelope(h.cfg.HostID, OpHello, hello)
	if err != nil {
		hc.shutdownWithError(ErrCodeInternal, "cannot build hello", websocket.StatusInternalError)
		return
	}
	rawHello, err := EncodeEnvelope(helloEnv)
	if err != nil || !hc.enqueue(rawHello) {
		return
	}
	h.mu.Lock()
	hc.authTimer = time.AfterFunc(h.cfg.AuthTimeout, func() {
		h.mu.Lock()
		stillUnauth := !hc.authenticated && !hc.closing
		if stillUnauth {
			hc.closing = true
		}
		h.mu.Unlock()
		if stillUnauth {
			h.counters.authTimeoutCloses.Add(1)
			hc.failWithError(ErrCodeAuthExpired, "authentication timed out", websocket.StatusPolicyViolation)
		}
	})
	h.mu.Unlock()

	for {
		typ, data, err := ws.Read(hc.ctx)
		if err != nil {
			return
		}
		start := time.Now()
		if typ != websocket.MessageText {
			h.counters.rejectedMessages.Add(1)
			hc.failWithError(ErrCodeInvalidMessage, "only text frames are accepted", websocket.StatusInvalidFramePayloadData)
			return
		}
		if len(data) > MaxMessageBytes {
			h.counters.rejectedMessages.Add(1)
			hc.failWithError(ErrCodeMessageTooLarge, "message exceeds maximum size", websocket.StatusMessageTooBig)
			return
		}
		h.counters.messagesReceived.Add(1)
		h.counters.bytesReceived.Add(uint64(len(data)))
		if !hc.allowMessage(start) {
			h.counters.rateLimited.Add(1)
			hc.failWithError(ErrCodeRateLimited, "message rate limit exceeded", websocket.StatusPolicyViolation)
			return
		}
		if fatal := hc.handleMessage(data); fatal {
			return
		}
	}
}

func (hc *hostConn) allowMessage(now time.Time) bool {
	h := hc.host
	elapsed := now.Sub(hc.rateLast).Seconds()
	if elapsed < 0 {
		elapsed = 0
	}
	hc.rateTokens += elapsed * h.cfg.RatePerSecond
	if hc.rateTokens > h.cfg.RateBurst {
		hc.rateTokens = h.cfg.RateBurst
	}
	hc.rateLast = now
	if hc.rateTokens < 1 {
		return false
	}
	hc.rateTokens--
	return true
}

func (hc *hostConn) writeLoop() {
	defer close(hc.writerDone)
	h := hc.host
	for {
		select {
		case <-hc.ctx.Done():
			_ = hc.ws.Close(websocket.StatusGoingAway, "closing")
			return
		case m := <-hc.writeCh:
			wctx, cancel := context.WithTimeout(hc.ctx, h.cfg.WriteTimeout)
			err := hc.ws.Write(wctx, websocket.MessageText, m.data)
			cancel()
			if err != nil {
				hc.cancel()
				_ = hc.ws.CloseNow()
				return
			}
			h.counters.messagesSent.Add(1)
			h.counters.bytesSent.Add(uint64(len(m.data)))
			if m.closeAfter {
				_ = hc.ws.Close(m.closeCode, m.closeReason)
				hc.cancel()
				return
			}
		}
	}
}

func (hc *hostConn) enqueue(data []byte) bool {
	select {
	case <-hc.ctx.Done():
		return false
	default:
	}
	select {
	case hc.writeCh <- outMsg{data: data}:
		return true
	default:
		hc.host.counters.slowClientDrops.Add(1)
		hc.cancel()
		_ = hc.ws.CloseNow()
		return false
	}
}

func (hc *hostConn) enqueueClose(data []byte, code websocket.StatusCode, reason string) {
	select {
	case <-hc.ctx.Done():
		return
	default:
	}
	select {
	case hc.writeCh <- outMsg{data: data, closeAfter: true, closeCode: code, closeReason: reason}:
		time.AfterFunc(1500*time.Millisecond, hc.cancel)
	default:
		hc.host.counters.slowClientDrops.Add(1)
		hc.cancel()
		_ = hc.ws.CloseNow()
	}
}

func (hc *hostConn) stopAuthTimer() {
	h := hc.host
	h.mu.Lock()
	t := hc.authTimer
	hc.authTimer = nil
	h.mu.Unlock()
	if t != nil {
		t.Stop()
	}
}

func (h *ControlHost) removeConn(hc *hostConn) {
	h.mu.Lock()
	_, present := h.conns[hc.id]
	if present {
		delete(h.conns, hc.id)
		if hc.authenticated {
			if cur, ok := h.byClient[hc.session.ClientID]; ok && cur == hc {
				delete(h.byClient, hc.session.ClientID)
			}
		} else if h.unauth > 0 {
			h.unauth--
		}
	}
	h.mu.Unlock()
}

func (h *ControlHost) authenticatedCountLocked() int {
	n := 0
	for _, hc := range h.conns {
		if hc.authenticated && !hc.closing {
			n++
		}
	}
	return n
}

// shutdownWithError sends an error and closes the WebSocket with code/reason.
func (hc *hostConn) shutdownWithError(code ErrorCode, message string, wsCode websocket.StatusCode) {
	hc.host.mu.Lock()
	hc.closing = true
	hc.host.mu.Unlock()
	args := ErrorArgs{Code: code, Message: sanitizeForLog(message, 200)}
	env, err := BuildEnvelope(hc.host.cfg.HostID, OpError, args)
	if err == nil {
		if raw, encErr := EncodeEnvelope(env); encErr == nil {
			hc.enqueueClose(raw, wsCode, string(code))
			return
		}
	}
	hc.cancel()
	_ = hc.ws.CloseNow()
}

func (hc *hostConn) failWithError(code ErrorCode, message string, wsCode websocket.StatusCode) {
	hc.host.mu.Lock()
	hc.closing = true
	hc.host.mu.Unlock()
	hc.shutdownWithError(code, message, wsCode)
}

func (hc *hostConn) sendError(code ErrorCode, message, requestID string, retryable bool) {
	args := ErrorArgs{Code: code, Message: sanitizeForLog(message, 200), Retryable: retryable, RequestID: requestID}
	env, err := BuildEnvelope(hc.host.cfg.HostID, OpError, args)
	if err != nil {
		return
	}
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return
	}
	hc.enqueue(raw)
}

func (hc *hostConn) isAuthenticated() bool {
	h := hc.host
	h.mu.Lock()
	defer h.mu.Unlock()
	return hc.authenticated
}

func (hc *hostConn) sessionSnapshot() SessionInfo {
	h := hc.host
	h.mu.Lock()
	defer h.mu.Unlock()
	s := hc.session
	s.Permissions = append([]Permission(nil), hc.session.Permissions...)
	return s
}

func (hc *hostConn) hasPermission(p Permission) bool {
	return hc.sessionSnapshot().hasPerm(p)
}

// handleMessage processes one validated-size text frame. It returns true when
// the connection must be torn down.
func (hc *hostConn) handleMessage(data []byte) bool {
	h := hc.host
	env, err := ValidateInbound(data, RoleHost)
	if err != nil {
		h.counters.rejectedMessages.Add(1)
		code := ErrorCodeOf(err)
		msg := "invalid message"
		var pe *ProtocolError
		if errors.As(err, &pe) {
			msg = pe.Message
			if pe.Field != "" {
				msg = pe.Field + ": " + msg
			}
		}
		authenticated := hc.isAuthenticated()
		if authenticated {
			hc.sendError(code, msg, "", code == ErrCodeRateLimited || code == ErrCodeRequestInFlight)
			return false
		}
		hc.failWithError(code, msg, websocket.StatusPolicyViolation)
		return true
	}
	if env.HostID != h.cfg.HostID {
		h.counters.rejectedMessages.Add(1)
		hc.failWithError(ErrCodeHostIDMismatch, "message hostId does not match this host", websocket.StatusPolicyViolation)
		return true
	}

	switch env.Op {
	case OpPing:
		var args NonceArgs
		_ = json.Unmarshal(env.Args, &args)
		return !hc.replyPong(args.Nonce)
	case OpPong, OpError:
		return false
	}

	authenticated := hc.isAuthenticated()
	if !authenticated {
		switch env.Op {
		case OpAuth:
			return hc.handleAuth(env)
		case OpPair:
			return hc.handlePair(env)
		default:
			h.counters.rejectedMessages.Add(1)
			hc.failWithError(ErrCodeUnauthenticated, fmt.Sprintf("op %q requires authentication", env.Op), websocket.StatusPolicyViolation)
			return true
		}
	}

	switch env.Op {
	case OpAuth:
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeAlreadyAuthenticated, "connection is already authenticated", "", false)
		return false
	case OpPair:
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeOpNotAllowed, "pair is only allowed before authentication", "", false)
		return false
	case OpResult:
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeOpNotAllowed, "result is only sent by host", "", false)
		return false
	case OpResume:
		hc.handleResume(env)
		return false
	case OpSnapshot:
		hc.sendSnapshot("request")
		return false
	case OpRemoteTicket:
		// remote_ticket is answered by the host itself (it mints the ticket),
		// so it never reaches the application command handler. The live
		// paired-client store is re-read here: the session permissions were
		// cached at authentication time and the host's permission switch must
		// take effect immediately.
		hc.handleRemoteTicket()
		return false
	}

	spec, ok := opTable[env.Op]
	if !ok {
		hc.sendError(ErrCodeUnknownOp, "unknown op", "", false)
		return false
	}
	session := hc.sessionSnapshot()
	if spec.permission != "" && !session.hasPerm(spec.permission) {
		h.counters.rejectedMessages.Add(1)
		reqID := env.RequestID
		hc.sendError(ErrCodeUnauthorized, fmt.Sprintf("permission %q is required for op %q", spec.permission, env.Op), reqID, false)
		return false
	}
	switch spec.class {
	case OpClassSideEffect:
		hc.handleSideEffect(env, session)
	case OpClassMedia:
		hc.handleMedia(env, session)
	case OpClassRead:
		hc.handleRead(env, session)
	default:
		hc.sendError(ErrCodeOpNotAllowed, "op is not accepted by host", env.RequestID, false)
	}
	return false
}

func (hc *hostConn) replyPong(nonce string) bool {
	env, err := BuildEnvelope(hc.host.cfg.HostID, OpPong, NonceArgs{Nonce: nonce})
	if err != nil {
		return false
	}
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return false
	}
	return hc.enqueue(raw)
}

// handleRemoteTicket answers a remote_ticket read request on the requesting
// connection only. Authorization is re-evaluated against the live paired
// client record so revoking screen.control takes effect without a reconnect.
// The minted ticket is never broadcast, logged or persisted.
func (hc *hostConn) handleRemoteTicket() {
	h := hc.host
	session := hc.sessionSnapshot()
	if session.ClientID == "" {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeUnauthenticated, "remote_ticket requires an authenticated controller", "", false)
		return
	}
	if h.cfg.Clients == nil {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeHandlerUnavailable, "host has no paired client store", "", false)
		return
	}
	paired, ok, err := h.cfg.Clients.Get(session.ClientID)
	if err != nil {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeInternal, "paired client lookup failed", "", false)
		return
	}
	if !ok {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeDeviceNotPaired, "device is not paired with this host", "", false)
		return
	}
	if !HasPermission(paired.Permissions, PermScreenControl) {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeUnauthorized, fmt.Sprintf("permission %q is required for op %q", PermScreenControl, OpRemoteTicket), "", false)
		return
	}
	minter := h.cfg.ScreenTickets
	if minter == nil || !minter.screenEnabled() {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeHandlerUnavailable, "remote screen is unavailable on this listener", "", false)
		return
	}
	data := minter.mintTicket(session.ClientID, session.ControlSessionID)
	if err := data.validate(); err != nil {
		h.counters.rejectedMessages.Add(1)
		hc.sendError(ErrCodeInternal, "minted remote ticket is invalid", "", false)
		return
	}
	raw, err := json.Marshal(data)
	if err != nil {
		hc.sendError(ErrCodeInternal, "remote ticket could not be encoded", "", false)
		return
	}
	// Same read-response path as status/profiles: validate as a host->client
	// message and deliver it on this connection only.
	resp := Envelope{V: ProtocolVersion, HostID: h.cfg.HostID, Op: OpRemoteTicket, Args: raw}
	encoded, err := EncodeEnvelope(resp)
	if err != nil {
		hc.sendError(ErrCodeInternal, "remote ticket response could not be encoded", "", false)
		return
	}
	if _, err := ValidateInbound(encoded, RoleClient); err != nil {
		hc.sendError(ErrCodeInternal, "remote ticket response failed validation", "", false)
		return
	}
	hc.enqueue(encoded)
}

// handleAuth verifies the client's signed transcript. It returns true when the
// connection must be torn down: an auth failure sends an error and closes the
// connection. On success the authenticated connection continues and it returns
// false.
func (hc *hostConn) handleAuth(env Envelope) bool {
	h := hc.host
	hc.stopAuthTimer()
	h.mu.Lock()
	chal := hc.challenge
	hc.challenge = Challenge{} // one-time: consumed by this attempt
	h.mu.Unlock()

	fail := func(code ErrorCode, msg string) bool {
		h.counters.authFailures.Add(1)
		hc.failWithError(code, msg, websocket.StatusPolicyViolation)
		return true
	}
	var args AuthArgs
	if err := json.Unmarshal(env.Args, &args); err != nil {
		return fail(ErrCodeInvalidMessage, "invalid auth args")
	}
	now := time.Now()
	if !chal.ValidAt(now) || chal.Value == "" {
		return fail(ErrCodeAuthExpired, "challenge expired or already used")
	}
	if !ConstantTimeEqualString(args.Challenge, chal.Value) {
		return fail(ErrCodeAuthFailed, "challenge mismatch")
	}
	paired, ok, err := h.cfg.Clients.Get(args.ClientID)
	if err != nil {
		return fail(ErrCodeInternal, "paired client lookup failed")
	}
	if !ok {
		return fail(ErrCodeDeviceNotPaired, "device is not paired with this host")
	}
	resolveCtx, cancel := context.WithTimeout(hc.ctx, 5*time.Second)
	verification, err := h.cfg.Verifier.VerifyPeer(resolveCtx, hc.remoteAddr)
	cancel()
	if err != nil {
		// A resolver failure and an empty node id are the same verdict for the
		// peer: its identity could not be established.
		code := ErrorCodeOf(err)
		if code == ErrCodeInternal {
			code = ErrCodePeerUnverified
		}
		return fail(code, "remote node identity could not be verified")
	}
	if verification.Transport != TransportLAN && verification.NodeID == "" {
		return fail(ErrCodePeerUnverified, "remote node identity could not be verified")
	}
	expect := AuthExpectation{
		HostID:             h.cfg.HostID,
		HostNodeID:         h.cfg.HostNodeID,
		Paired:             paired,
		Transport:          verification.Transport,
		PeerNodeID:         verification.NodeID,
		Challenge:          chal.Value,
		ChallengeExpiresAt: chal.ExpiresAt,
		Now:                now,
	}
	if err := VerifyAuthRequest(args, expect); err != nil {
		code := ErrorCodeOf(err)
		if code == ErrCodePeerMismatch {
			return fail(ErrCodePeerMismatch, "remote node does not match the paired device")
		}
		return fail(code, err.Error())
	}
	if err := h.replays.CheckAndStore(args.ClientID, args.ClientNonce, time.UnixMilli(args.ExpiresAt)); err != nil {
		code := ErrorCodeOf(err)
		if code == ErrCodeReplayDetected {
			h.counters.replayRejections.Add(1)
		}
		return fail(code, "auth nonce replay rejected")
	}
	session := SessionInfo{
		ClientID:         paired.ClientID,
		DeviceName:       paired.DeviceName,
		NodeID:           paired.NodeID,
		ControlSessionID: args.ControlSessionID,
		Permissions:      append([]Permission(nil), paired.Permissions...),
		RemoteAddr:       hc.remoteAddr,
		ConnectedAt:      now.UnixMilli(),
	}
	var replaced *hostConn
	h.mu.Lock()
	if h.closed || hc.closing {
		h.mu.Unlock()
		return true
	}
	hc.authenticated = true
	hc.session = session
	hc.closing = false
	if h.unauth > 0 {
		h.unauth--
	}
	if old, ok := h.byClient[session.ClientID]; ok && old != hc {
		replaced = old
		h.counters.replacedConnections.Add(1)
	}
	h.byClient[session.ClientID] = hc
	h.counters.authSuccess.Add(1)
	h.mu.Unlock()

	if replaced != nil {
		replaced.failWithError(ErrCodeAlreadyAuthenticated, "replaced by a newer authenticated connection", websocket.StatusPolicyViolation)
	}
	hc.sendSnapshot("auth")
	return false
}

func (hc *hostConn) handlePair(env Envelope) bool {
	h := hc.host
	if h.cfg.Pairing == nil {
		h.counters.rejectedMessages.Add(1)
		hc.failWithError(ErrCodeOpNotAllowed, "pairing is not enabled on this host", websocket.StatusPolicyViolation)
		return true
	}
	h.counters.pairRequests.Add(1)
	var req PairRequest
	if err := json.Unmarshal(env.Args, &req); err != nil {
		hc.failWithError(ErrCodeInvalidMessage, "invalid pair args", websocket.StatusPolicyViolation)
		return true
	}
	h.mu.Lock()
	chal := hc.challenge
	h.mu.Unlock()
	if chal.Value == "" || !chal.ValidAt(time.Now()) {
		hc.failWithError(ErrCodeAuthExpired, "challenge expired", websocket.StatusPolicyViolation)
		return true
	}
	if !ConstantTimeEqualString(req.Challenge, chal.Value) {
		hc.failWithError(ErrCodePairingInvalid, "challenge mismatch", websocket.StatusPolicyViolation)
		return true
	}
	resolveCtx, cancel := context.WithTimeout(hc.ctx, 5*time.Second)
	verification, err := h.cfg.Verifier.VerifyPeer(resolveCtx, hc.remoteAddr)
	cancel()
	if err != nil {
		hc.failWithError(ErrCodePeerUnverified, "remote node identity could not be verified", websocket.StatusPolicyViolation)
		return true
	}
	// Verify the signature first, then require the claimed clientNodeId to be
	// the actual node WhoIs reported for the remote address. The LAN transport
	// reports no node identity, so there the pairing token and the signature are
	// the whole authorization.
	if _, _, err := VerifyPairSignature(req, h.cfg.HostID, h.cfg.HostNodeID, chal.Value, chal.ExpiresAt, time.Now()); err != nil {
		code := ErrorCodeOf(err)
		msg := err.Error()
		var pe *ProtocolError
		if errors.As(err, &pe) {
			msg = pe.Message
		}
		hc.failWithError(code, msg, websocket.StatusPolicyViolation)
		return true
	}
	if verification.Transport != TransportLAN && verification.NodeID != req.ClientNodeID {
		hc.failWithError(ErrCodePeerMismatch, "client node does not match the actual remote node", websocket.StatusPolicyViolation)
		return true
	}
	decision, err := h.cfg.Pairing.VerifyPairRequest(req, chal.Value, chal.ExpiresAt)
	if err != nil {
		code := ErrorCodeOf(err)
		msg := err.Error()
		var pe *ProtocolError
		if errors.As(err, &pe) {
			msg = pe.Message
		}
		hc.sendError(code, msg, "", false)
		return false
	}
	if decision.Status == pairingStatusApproved {
		if err := h.cfg.Clients.Put(decision.Client); err != nil {
			hc.failWithError(ErrCodeInternal, "failed to persist paired device", websocket.StatusInternalError)
			return true
		}
		h.counters.pairApproved.Add(1)
	}
	res := PairResult{Status: decision.Status, ClientID: decision.Client.ClientID}
	out, err := BuildEnvelope(h.cfg.HostID, OpPair, res)
	if err != nil {
		return false
	}
	raw, err := EncodeEnvelope(out)
	if err != nil {
		return false
	}
	hc.enqueue(raw)
	return false
}

func (hc *hostConn) handleResume(env Envelope) {
	h := hc.host
	var req ResumeRequest
	_ = json.Unmarshal(env.Args, &req)
	events, ok := h.log.Since(req.Cursor)
	status := "resumed"
	replayed := len(events)
	if !ok {
		status = "snapshot_required"
		replayed = 0
	}
	ack := ResumeAck{Status: status, Cursor: h.log.Cursor(), Replayed: replayed}
	ackEnv, err := BuildEnvelope(h.cfg.HostID, OpResume, ack)
	if err != nil {
		return
	}
	if raw, err := EncodeEnvelope(ackEnv); err == nil {
		hc.enqueue(raw)
	}
	if !ok {
		hc.sendSnapshot("resume_expired")
		return
	}
	for _, ev := range events {
		raw, err := EncodeEnvelope(ev)
		if err != nil {
			continue
		}
		if !hc.enqueue(raw) {
			return
		}
	}
}

func (h *ControlHost) snapshotLockedState(ctx context.Context) (json.RawMessage, error) {
	state := json.RawMessage(`{}`)
	if h.cfg.Snapshots == nil {
		return state, nil
	}
	snapCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	raw, err := h.cfg.Snapshots.Snapshot(snapCtx)
	if err != nil {
		return nil, err
	}
	if len(raw) == 0 || len(raw) > MaxSnapshotStateBytes || !json.Valid(raw) || bytesTrimFirst(raw) != '{' {
		return nil, errors.New("snapshot provider returned invalid state")
	}
	return append(json.RawMessage(nil), raw...), nil
}

func bytesTrimFirst(b []byte) byte {
	for _, c := range b {
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
			continue
		}
		return c
	}
	return 0
}

func (hc *hostConn) sendSnapshot(reason string) {
	h := hc.host
	state, err := h.snapshotLockedState(hc.ctx)
	if err != nil {
		hc.sendError(ErrCodeInternal, "snapshot unavailable", "", true)
		return
	}
	// Read the cursor after the state so events appended later are included in
	// state and not replayed; events after this cursor arrive live.
	data := SnapshotData{Cursor: h.log.Cursor(), State: state, Reason: reason}
	env, err := BuildEnvelope(h.cfg.HostID, OpSnapshot, data)
	if err != nil {
		return
	}
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return
	}
	if _, err := ValidateInbound(raw, RoleClient); err != nil {
		hc.sendError(ErrCodeInternal, "snapshot failed validation", "", false)
		return
	}
	hc.enqueue(raw)
}

func (hc *hostConn) sendResult(requestID string, outcome RequestOutcome, duplicate bool) {
	res := ResultData{
		State:     string(outcome.State),
		Duplicate: duplicate,
		Data:      outcome.Data,
		Code:      outcome.Code,
		Message:   outcome.Message,
		Retryable: outcome.Retryable,
	}
	env, err := BuildEnvelope(hc.host.cfg.HostID, OpResult, res)
	if err != nil {
		return
	}
	env.RequestID = requestID
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return
	}
	if _, err := ValidateInbound(raw, RoleClient); err != nil {
		// Fall back to an error that always validates.
		hc.sendError(ErrCodeInternal, "command outcome failed validation", requestID, false)
		return
	}
	hc.enqueue(raw)
}

func (h *ControlHost) validateOutcome(out CommandOutcome) CommandOutcome {
	switch out.State {
	case ResultStateSucceeded, ResultStateFailed, ResultStateUnknown:
	default:
		return CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "handler returned invalid state"}
	}
	if len(out.Data) > MaxResultDataBytes {
		return CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "handler returned oversized data"}
	}
	if len(out.Data) > 0 && !json.Valid(out.Data) {
		return CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "handler returned invalid JSON"}
	}
	if out.Code != "" && !out.Code.Valid() {
		return CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "handler returned unknown error code"}
	}
	if len(out.Message) > 256 || !plainText(out.Message, true) {
		out.Message = sanitizeForLog(out.Message, 200)
	}
	return out
}

func (h *ControlHost) invokeCommand(hc *hostConn, env Envelope, session SessionInfo, duplicate bool) (out CommandOutcome) {
	handler := h.cfg.Commands
	if handler == nil {
		return CommandOutcome{State: ResultStateFailed, Code: ErrCodeHandlerUnavailable, Message: "host has no command handler"}
	}
	req := CommandRequest{Session: session, Envelope: cloneEnvelope(env), Duplicate: duplicate}
	defer func() {
		if r := recover(); r != nil {
			out = CommandOutcome{State: ResultStateFailed, Code: ErrCodeInternal, Message: "command handler panicked"}
		}
	}()
	ctx, cancel := context.WithTimeout(hc.ctx, h.cfg.CommandTimeout)
	defer cancel()
	out, err := handler.HandleCommand(ctx, req)
	if err != nil {
		return CommandOutcome{State: ResultStateFailed, Code: ErrorCodeOf(err), Message: sanitizeForLog(err.Error(), 200)}
	}
	return h.validateOutcome(out)
}

func (hc *hostConn) handleSideEffect(env Envelope, session SessionInfo) {
	h := hc.host
	rec, duplicate, err := h.idem.Begin(h.cfg.HostID, env)
	if err != nil {
		code := ErrorCodeOf(err)
		msg := err.Error()
		var pe *ProtocolError
		if errors.As(err, &pe) {
			msg = pe.Message
		}
		retryable := code == ErrCodeRequestInFlight
		h.counters.rejectedMessages.Add(1)
		hc.sendError(code, msg, env.RequestID, retryable)
		return
	}
	if duplicate {
		h.counters.duplicateRequests.Add(1)
		// Never re-execute. Replay the stored outcome; unknown stays unknown.
		hc.sendResult(env.RequestID, rec.Outcome, true)
		return
	}
	// A new request: call-scoped commands must target an active call.
	if env.CallID != "" {
		if callErr := h.calls.CheckCall(h.cfg.HostID, env.CallID); callErr != nil {
			code := ErrorCodeOf(callErr)
			msg := callErr.Error()
			outcome := RequestOutcome{State: RequestStateFailed, Code: code, Message: sanitizeForLog(msg, 200)}
			_ = h.idem.Complete(h.cfg.HostID, env.RequestID, outcome)
			hc.sendResult(env.RequestID, outcome, false)
			return
		}
	}
	h.counters.commandsExecuted.Add(1)
	out := h.invokeCommand(hc, env, session, false)
	outcome := RequestOutcome{
		State:     RequestState(out.State),
		Data:      append(json.RawMessage(nil), out.Data...),
		Code:      out.Code,
		Message:   out.Message,
		Retryable: out.Retryable,
	}
	if err := h.idem.Complete(h.cfg.HostID, env.RequestID, outcome); err != nil {
		outcome = RequestOutcome{State: RequestStateUnknown, Code: ErrCodeInternal, Message: "command outcome could not be persisted"}
	}
	hc.sendResult(env.RequestID, outcome, false)
}

func (hc *hostConn) handleRead(env Envelope, session SessionInfo) {
	h := hc.host
	if h.cfg.Commands == nil {
		hc.sendError(ErrCodeHandlerUnavailable, "host has no command handler", "", false)
		return
	}
	h.counters.commandsExecuted.Add(1)
	out := h.invokeCommand(hc, env, session, false)
	if out.State != ResultStateSucceeded {
		code := out.Code
		if code == "" {
			code = ErrCodeCommandFailed
		}
		hc.sendError(code, out.Message, "", out.Retryable)
		return
	}
	if len(out.Data) == 0 {
		hc.sendError(ErrCodeInternal, "handler returned no query data", "", false)
		return
	}
	resp := Envelope{V: ProtocolVersion, HostID: h.cfg.HostID, Op: env.Op, Args: append(json.RawMessage(nil), out.Data...)}
	raw, err := EncodeEnvelope(resp)
	if err != nil {
		hc.sendError(ErrCodeInternal, "query response could not be encoded", "", false)
		return
	}
	if _, err := ValidateInbound(raw, RoleClient); err != nil {
		hc.sendError(ErrCodeInternal, "query response failed validation", "", false)
		return
	}
	hc.enqueue(raw)
}

func (hc *hostConn) handleMedia(env Envelope, session SessionInfo) {
	h := hc.host
	hostID := h.cfg.HostID
	clientID := session.ClientID
	sendProto := func(err error) {
		code := ErrorCodeOf(err)
		msg := err.Error()
		var pe *ProtocolError
		if errors.As(err, &pe) {
			msg = pe.Message
		}
		h.counters.rejectedMessages.Add(1)
		hc.sendError(code, msg, "", false)
	}
	// Guard transitions happen before dispatching to the application. If the
	// application rejects a reserve, the reservation is cancelled again.
	switch env.Op {
	case OpReserve:
		if err := h.media.ReserveSession(hostID, clientID, env.SessionID); err != nil {
			sendProto(err)
			return
		}
		h.mu.Lock()
		h.sessionOwner[env.SessionID] = clientID
		h.mu.Unlock()
		if h.cfg.Commands == nil {
			_ = h.media.CancelReservation(hostID, clientID, env.SessionID)
			h.unbindSession(env.SessionID, clientID)
			hc.sendError(ErrCodeHandlerUnavailable, "host has no command handler", "", false)
			return
		}
		h.counters.commandsExecuted.Add(1)
		out := h.invokeCommand(hc, env, session, false)
		if out.State == ResultStateFailed || out.State == ResultStateUnknown {
			_ = h.media.CancelReservation(hostID, clientID, env.SessionID)
			h.unbindSession(env.SessionID, clientID)
			code := out.Code
			if code == "" {
				code = ErrCodeCommandFailed
			}
			hc.sendError(code, out.Message, "", out.Retryable)
		}
	case OpOffer:
		if err := h.media.OfferGeneration(hostID, clientID, env.SessionID, env.Generation); err != nil {
			sendProto(err)
			return
		}
		h.mu.Lock()
		h.sessionOwner[env.SessionID] = clientID
		h.mu.Unlock()
		if h.cfg.Commands == nil {
			hc.sendError(ErrCodeHandlerUnavailable, "host has no command handler", "", false)
			return
		}
		h.counters.commandsExecuted.Add(1)
		out := h.invokeCommand(hc, env, session, false)
		if out.State == ResultStateFailed {
			code := out.Code
			if code == "" {
				code = ErrCodeCommandFailed
			}
			hc.sendError(code, out.Message, "", out.Retryable)
		}
	case OpCandidate, OpMediaReady, OpMediaStats:
		if err := h.media.CheckGeneration(hostID, clientID, env.SessionID, env.Generation); err != nil {
			sendProto(err)
			return
		}
		if h.cfg.Commands == nil {
			hc.sendError(ErrCodeHandlerUnavailable, "host has no command handler", "", false)
			return
		}
		h.counters.commandsExecuted.Add(1)
		out := h.invokeCommand(hc, env, session, false)
		if out.State == ResultStateFailed {
			code := out.Code
			if code == "" {
				code = ErrCodeCommandFailed
			}
			hc.sendError(code, out.Message, "", out.Retryable)
		}
	case OpRelease:
		if err := h.media.ReleaseSession(hostID, clientID, env.SessionID, env.Generation); err != nil {
			sendProto(err)
			return
		}
		h.unbindSession(env.SessionID, clientID)
		if h.cfg.Commands == nil {
			return
		}
		h.counters.commandsExecuted.Add(1)
		out := h.invokeCommand(hc, env, session, false)
		if out.State == ResultStateFailed {
			code := out.Code
			if code == "" {
				code = ErrCodeCommandFailed
			}
			hc.sendError(code, out.Message, "", out.Retryable)
		}
	default:
		hc.sendError(ErrCodeOpNotAllowed, "unsupported media op", "", false)
	}
}

func (h *ControlHost) unbindSession(sessionID, clientID string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if owner, ok := h.sessionOwner[sessionID]; ok && owner == clientID {
		delete(h.sessionOwner, sessionID)
	}
}

// Publish validates a host->client event envelope (which may carry callId and
// other routing fields), assigns the next sequence number, retains it for
// resume and broadcasts it to every authenticated controller of this host.
func (h *ControlHost) Publish(env Envelope) (Envelope, error) {
	if !IsEventOp(env.Op) {
		return Envelope{}, protoErr(ErrCodeOpNotAllowed, "op %q is not a sequenced host event", env.Op)
	}
	if env.HostID == "" {
		env.HostID = h.cfg.HostID
	}
	if env.HostID != h.cfg.HostID {
		return Envelope{}, protoErr(ErrCodeHostIDMismatch, "envelope hostId does not match this host")
	}
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if env.Seq != 0 {
		return Envelope{}, fieldErr("seq", "seq is assigned by Publish")
	}
	// Validate the typed args as a host->client message (seq is added below).
	env.Seq = 1
	if err := env.ValidateFor(RoleClient); err != nil {
		return Envelope{}, err
	}
	env.Seq = 0
	stored, err := h.log.Append(env)
	if err != nil {
		return Envelope{}, err
	}
	raw, err := EncodeEnvelope(stored)
	if err != nil {
		return Envelope{}, err
	}
	h.counters.eventsPublished.Add(1)
	h.broadcast(raw)
	return stored, nil
}

func (h *ControlHost) broadcast(raw []byte) {
	h.mu.Lock()
	conns := make([]*hostConn, 0, len(h.byClient))
	for _, hc := range h.byClient {
		if hc.authenticated && !hc.closing {
			conns = append(conns, hc)
		}
	}
	h.mu.Unlock()
	for _, hc := range conns {
		hc.enqueue(raw)
	}
}

// SendToClient validates env as a host->client message and queues it on the
// authenticated connection of clientID. It never blocks on a slow client.
func (h *ControlHost) SendToClient(clientID string, env Envelope) error {
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if env.HostID == "" {
		env.HostID = h.cfg.HostID
	}
	if env.HostID != h.cfg.HostID {
		return protoErr(ErrCodeHostIDMismatch, "envelope hostId does not match this host")
	}
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return err
	}
	if _, err := ValidateInbound(raw, RoleClient); err != nil {
		return err
	}
	h.mu.Lock()
	hc, ok := h.byClient[clientID]
	closed := h.closed
	h.mu.Unlock()
	if closed {
		return protoErr(ErrCodeSessionClosed, "host is closed")
	}
	if !ok || hc == nil {
		return protoErr(ErrCodeSessionNotFound, "client %q is not connected", clientID)
	}
	if !hc.enqueue(raw) {
		return protoErr(ErrCodeRateLimited, "client send queue is full; connection is being closed")
	}
	return nil
}

// SendToSession routes env to the controller that owns sessionID. This is used
// for per-session media messages such as answer_sdp and candidates.
func (h *ControlHost) SendToSession(sessionID string, env Envelope) error {
	if env.SessionID != sessionID {
		return fieldErr("sessionId", "envelope sessionId %q does not match target session %q", env.SessionID, sessionID)
	}
	h.mu.Lock()
	clientID, ok := h.sessionOwner[sessionID]
	h.mu.Unlock()
	if !ok {
		return protoErr(ErrCodeSessionNotFound, "session %q is not bound to a controller", sessionID)
	}
	return h.SendToClient(clientID, env)
}

// SessionOwner returns the client currently bound to a media session.
func (h *ControlHost) SessionOwner(sessionID string) (string, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	c, ok := h.sessionOwner[sessionID]
	if !ok {
		return "", protoErr(ErrCodeSessionNotFound, "session %q is not bound to a controller", sessionID)
	}
	return c, nil
}

// ActiveSessions returns the authenticated controller sessions, sorted by
// client id.
func (h *ControlHost) ActiveSessions() []SessionInfo {
	h.mu.Lock()
	defer h.mu.Unlock()
	out := make([]SessionInfo, 0, len(h.byClient))
	for _, hc := range h.byClient {
		if !hc.authenticated || hc.closing {
			continue
		}
		s := hc.session
		s.Permissions = append([]Permission(nil), hc.session.Permissions...)
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ClientID < out[j].ClientID })
	return out
}

// updateSessionPermissions replaces the cached permission set of the live
// control connection owned by clientID, if any. The paired-client record is
// the source of truth; this only makes an already authenticated session see a
// permission change without waiting for a reconnect.
func (h *ControlHost) updateSessionPermissions(clientID string, permissions []Permission) {
	if clientID == "" {
		return
	}
	h.mu.Lock()
	hc := h.byClient[clientID]
	if hc != nil {
		hc.session.Permissions = append([]Permission(nil), permissions...)
	}
	h.mu.Unlock()
}

// RevokeClient removes the paired device, disconnects its live connection with
// DEVICE_REVOKED and closes every media session it owns. The device cannot
// reconnect until it pairs again.
func (h *ControlHost) RevokeClient(clientID string) error {
	if !IsValidClientID(clientID) {
		return fieldErr("clientId", "invalid clientId %q", clientID)
	}
	if err := h.cfg.Clients.Revoke(clientID); err != nil {
		return err
	}
	closedSessions := h.media.CloseSessionsForClient(h.cfg.HostID, clientID)
	h.mu.Lock()
	for _, sid := range closedSessions {
		if owner, ok := h.sessionOwner[sid]; ok && owner == clientID {
			delete(h.sessionOwner, sid)
		}
	}
	hc := h.byClient[clientID]
	delete(h.byClient, clientID)
	h.mu.Unlock()
	h.counters.revocations.Add(1)
	if hc != nil {
		hc.failWithError(ErrCodeDeviceRevoked, "device authorization was revoked", websocket.StatusPolicyViolation)
	}
	return nil
}

// Diagnostics returns a snapshot of host counters.
func (h *ControlHost) Diagnostics() ControlDiagnostics {
	h.mu.Lock()
	authNow := h.authenticatedCountLocked()
	unauthNow := h.unauth + h.pending
	ids := make([]string, 0, len(h.byClient))
	for id := range h.byClient {
		ids = append(ids, id)
	}
	closed := h.closed
	h.mu.Unlock()
	sort.Strings(ids)
	c := &h.counters
	return ControlDiagnostics{
		Role:                "host",
		HostID:              h.cfg.HostID,
		AcceptedConnections: c.acceptedConnections.Load(),
		RejectedConnections: c.rejectedConnections.Load(),
		AuthSuccess:         c.authSuccess.Load(),
		AuthFailures:        c.authFailures.Load(),
		AuthTimeoutCloses:   c.authTimeoutCloses.Load(),
		ReplacedConnections: c.replacedConnections.Load(),
		MessagesReceived:    c.messagesReceived.Load(),
		MessagesSent:        c.messagesSent.Load(),
		BytesReceived:       c.bytesReceived.Load(),
		BytesSent:           c.bytesSent.Load(),
		RejectedMessages:    c.rejectedMessages.Load(),
		RateLimited:         c.rateLimited.Load(),
		SlowClientDrops:     c.slowClientDrops.Load(),
		EventsPublished:     c.eventsPublished.Load(),
		CommandsExecuted:    c.commandsExecuted.Load(),
		DuplicateRequests:   c.duplicateRequests.Load(),
		PairRequests:        c.pairRequests.Load(),
		PairApproved:        c.pairApproved.Load(),
		Revocations:         c.revocations.Load(),
		ReplayRejections:    c.replayRejections.Load(),
		UnauthenticatedNow:  unauthNow,
		AuthenticatedNow:    authNow,
		ActiveControllers:   ids,
		EventLogCursor:      h.log.Cursor(),
		EventLogLen:         h.log.Len(),
		Closed:              closed,
	}
}

// Close stops the host: it closes listeners, cancels every connection and
// waits for handler goroutines. It is idempotent.
func (h *ControlHost) Close() error {
	h.closeOnce.Do(func() {
		h.mu.Lock()
		h.closed = true
		listeners := append([]net.Listener(nil), h.listeners...)
		conns := make([]*hostConn, 0, len(h.conns))
		for _, hc := range h.conns {
			conns = append(conns, hc)
		}
		h.mu.Unlock()
		h.cancel()
		for _, ln := range listeners {
			_ = ln.Close()
		}
		for _, hc := range conns {
			hc.stopAuthTimer()
			hc.cancel()
			_ = hc.ws.CloseNow()
		}
		done := make(chan struct{})
		go func() {
			h.wg.Wait()
			close(done)
		}()
		select {
		case <-done:
		case <-time.After(4 * time.Second):
		}
	})
	return nil
}

// ---------------------------------------------------------------------------
// ControlClient
// ---------------------------------------------------------------------------

// ControlClientConfig configures a client control connection to one Host.
type ControlClientConfig struct {
	HostID                string
	Address               string // host.tailnet.ip:8443 (no ws:// scheme)
	Identity              *Identity
	DeviceName            string
	ClientNodeID          string // local tailnet node stable id
	ExpectedHostNodeID    string // pinned from the QR / saved host record
	ExpectedHostPublicKey string // pinned host application public key
	Dialer                ControlDialer
	// Verifier establishes who the dialed target really is. When nil it is
	// built from Resolver (tailnet WhoIs). Set it to LANPeerVerifier for a
	// direct LAN connection, where the pinned host public key in hello is the
	// only anchor.
	Verifier PeerVerifier
	// Resolver is the tailnet-only shorthand for Verifier.
	Resolver PeerResolver
	// PairingToken, when non-empty, makes Connect redeem this one-time QR
	// pairing token (waiting for the host user to approve) before auth.
	PairingToken     string
	HandshakeTimeout time.Duration
}

// ControlClient is a Direct v3 controller connection. It is safe for
// concurrent Send / NextEvent / Close calls.
type ControlClient struct {
	cfg              ControlClientConfig
	identity         *Identity
	ws               *websocket.Conn
	ctx              context.Context
	cancel           context.CancelFunc
	controlSessionID string
	hostNodeID       string
	hostName         string

	writeMu sync.Mutex

	mu       sync.Mutex
	cursor   uint64
	snapshot json.RawMessage
	queue    []Envelope
	notify   chan struct{}
	closed   bool
	closeErr error
	readDone chan struct{}
	counters ControlDiagnostics
}

// ControlClientQueueLimit bounds queued inbound messages awaiting NextEvent.
const ControlClientQueueLimit = 1024

// ConnectControlClient dials the host, verifies its identity, optionally pairs
// and authenticates, and returns once the initial snapshot was received.
func ConnectControlClient(ctx context.Context, cfg ControlClientConfig) (*ControlClient, error) {
	if !IsValidHostID(cfg.HostID) {
		return nil, fmt.Errorf("invalid hostId %q", cfg.HostID)
	}
	if cfg.Identity == nil {
		return nil, errors.New("client identity is required")
	}
	if err := validateDeviceName("deviceName", cfg.DeviceName); err != nil {
		return nil, err
	}
	if !IsValidNodeID(cfg.ClientNodeID) {
		return nil, fmt.Errorf("invalid clientNodeId %q", cfg.ClientNodeID)
	}
	if !IsValidNodeID(cfg.ExpectedHostNodeID) {
		return nil, errors.New("expectedHostNodeId is required (from pairing QR)")
	}
	if _, err := DecodePublicKey(cfg.ExpectedHostPublicKey); err != nil {
		return nil, fmt.Errorf("expectedHostPublicKey: %w", err)
	}
	host, port, err := net.SplitHostPort(cfg.Address)
	if err != nil || host == "" || port == "" {
		return nil, fmt.Errorf("address must be host:port, got %q", cfg.Address)
	}
	if cfg.Dialer == nil {
		return nil, errors.New("dialer is required")
	}
	if cfg.Verifier == nil {
		if cfg.Resolver == nil {
			return nil, errors.New("peer verifier (or tailnet resolver) is required")
		}
		cfg.Verifier = tsnetVerifier{resolver: cfg.Resolver}
	}
	if cfg.HandshakeTimeout <= 0 {
		cfg.HandshakeTimeout = 12 * time.Second
	}
	if cfg.PairingToken != "" && !pairingTokRe.MatchString(cfg.PairingToken) {
		return nil, errors.New("invalid pairing token encoding")
	}
	var rnd [12]byte
	if _, err := rand.Read(rnd[:]); err != nil {
		return nil, fmt.Errorf("generate control session id: %w", err)
	}
	controlSessionID := "ctl-" + base64.RawURLEncoding.EncodeToString(rnd[:])

	// Verify the target's actual tailnet node before sending anything.
	verifyTarget := func() error {
		rctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		verification, err := cfg.Verifier.VerifyPeer(rctx, cfg.Address)
		if err != nil {
			return protoErr(ErrCodePeerUnverified, "target node identity could not be verified")
		}
		if verification.Transport == TransportLAN {
			// A direct LAN link carries no node identity. The host is pinned by
			// ExpectedHostNodeID and ExpectedHostPublicKey in hello instead.
			return nil
		}
		if verification.NodeID == "" {
			return protoErr(ErrCodePeerUnverified, "target node identity could not be verified")
		}
		if verification.NodeID != cfg.ExpectedHostNodeID {
			return protoErr(ErrCodePeerMismatch, "target node %q does not match pinned node %q", verification.NodeID, cfg.ExpectedHostNodeID)
		}
		return nil
	}
	if err := verifyTarget(); err != nil {
		return nil, err
	}

	dialer := cfg.Dialer
	httpTransport := &http.Transport{
		DialContext: func(dctx context.Context, network, _ string) (net.Conn, error) {
			return dialer.DialContext(dctx, "tcp", cfg.Address)
		},
		DisableKeepAlives: true,
		ForceAttemptHTTP2: false,
	}
	defer httpTransport.CloseIdleConnections()
	httpClient := &http.Client{Transport: httpTransport}
	wsURL := (&url.URL{Scheme: "ws", Host: cfg.Address, Path: ControlPath}).String()
	hsCtx, hsCancel := context.WithTimeout(ctx, cfg.HandshakeTimeout)
	defer hsCancel()
	ws, _, err := websocket.Dial(hsCtx, wsURL, &websocket.DialOptions{
		HTTPClient:           httpClient,
		Subprotocols:         []string{ControlSubprotocol},
		CompressionMode:      websocket.CompressionNoContextTakeover,
		CompressionThreshold: 1024,
	})
	if err != nil {
		return nil, protoErr(ErrCodePeerUnverified, "control dial failed: %v", redactURLs(err.Error()))
	}
	ws.SetReadLimit(int64(MaxMessageBytes) + 1)
	if ws.Subprotocol() != ControlSubprotocol {
		_ = ws.Close(websocket.StatusPolicyViolation, "subprotocol mismatch")
		return nil, protoErr(ErrCodePeerMismatch, "host did not negotiate %s", ControlSubprotocol)
	}
	c := &ControlClient{
		cfg:              cfg,
		identity:         cfg.Identity,
		ws:               ws,
		controlSessionID: controlSessionID,
		notify:           make(chan struct{}, 1),
		readDone:         make(chan struct{}),
		snapshot:         json.RawMessage(`{}`),
	}
	ok := false
	defer func() {
		if !ok {
			_ = ws.CloseNow()
		}
	}()

	// 1. Read and verify hello.
	env, err := c.readHandshake(hsCtx)
	if err != nil {
		return nil, err
	}
	if env.Op != OpHello {
		return nil, protoErr(ErrCodePeerMismatch, "expected hello, got %q", env.Op)
	}
	var hello HelloArgs
	if err := json.Unmarshal(env.Args, &hello); err != nil {
		return nil, protoErr(ErrCodeInvalidMessage, "invalid hello args")
	}
	if err := VerifyHostHello(env, hello, HelloExpectation{
		HostID:                cfg.HostID,
		ExpectedHostNodeID:    cfg.ExpectedHostNodeID,
		ExpectedHostPublicKey: cfg.ExpectedHostPublicKey,
	}); err != nil {
		return nil, err
	}
	c.hostNodeID = hello.HostNodeID
	c.hostName = hello.HostName

	// 2. Optional pairing redemption (may wait for host user confirmation).
	if cfg.PairingToken != "" {
		if !hello.Pairing {
			return nil, protoErr(ErrCodeOpNotAllowed, "host is not accepting pairing requests")
		}
		if err := c.redeemPairing(hsCtx, hello); err != nil {
			return nil, err
		}
	}

	// 3. Send auth.
	now := time.Now()
	issued := now.UnixMilli()
	expires := now.Add(90 * time.Second).UnixMilli()
	var nonceRaw [24]byte
	if _, err := rand.Read(nonceRaw[:]); err != nil {
		return nil, protoErr(ErrCodeInternal, "generate client nonce: %v", err)
	}
	clientNonce := base64.RawURLEncoding.EncodeToString(nonceRaw[:])
	transcript := AuthTranscript{
		HostID:           cfg.HostID,
		HostNodeID:       hello.HostNodeID,
		ClientID:         cfg.Identity.ClientID(),
		ClientNodeID:     cfg.ClientNodeID,
		PublicKey:        cfg.Identity.PublicKey(),
		ControlSessionID: controlSessionID,
		Challenge:        hello.Challenge,
		ClientNonce:      clientNonce,
		IssuedAt:         issued,
		ExpiresAt:        expires,
	}
	sig, err := cfg.Identity.SignAuth(transcript)
	if err != nil {
		return nil, protoErr(ErrCodeAuthFailed, "sign auth transcript: %v", err)
	}
	authArgs := AuthArgs{
		ClientID:         cfg.Identity.ClientID(),
		PublicKey:        cfg.Identity.PublicKeyBase64(),
		ClientNodeID:     cfg.ClientNodeID,
		Challenge:        hello.Challenge,
		ClientNonce:      clientNonce,
		ControlSessionID: controlSessionID,
		IssuedAt:         issued,
		ExpiresAt:        expires,
		Signature:        sig,
	}
	authEnv, err := BuildEnvelope(cfg.HostID, OpAuth, authArgs)
	if err != nil {
		return nil, err
	}
	if err := c.writeEnvelope(hsCtx, authEnv); err != nil {
		return nil, err
	}
	c.counters.Role = "client"
	c.counters.HostID = cfg.HostID

	// 4. Wait for the initial snapshot. Errors are terminal here.
	var initialSnapshot Envelope
	for {
		msg, err := c.readHandshake(hsCtx)
		if err != nil {
			return nil, err
		}
		switch msg.Op {
		case OpPing:
			var p NonceArgs
			if json.Unmarshal(msg.Args, &p) == nil {
				_ = c.quickPong(hsCtx, p.Nonce)
			}
		case OpSnapshot:
			var snap SnapshotData
			if err := json.Unmarshal(msg.Args, &snap); err != nil {
				return nil, protoErr(ErrCodeInvalidMessage, "invalid snapshot args")
			}
			c.cursor = snap.Cursor
			c.snapshot = append(json.RawMessage(nil), snap.State...)
			initialSnapshot = msg
			ok = true
			goto connected
		case OpError:
			var ea ErrorArgs
			_ = json.Unmarshal(msg.Args, &ea)
			if ea.Code == "" {
				ea.Code = ErrCodeCommandFailed
			}
			return nil, &ProtocolError{Code: ea.Code, Message: ea.Message}
		default:
			// Ignore unrelated host chatter while authenticating.
		}
	}
connected:
	// Detach from the handshake context; the session lives until Close.
	c.ctx, c.cancel = context.WithCancel(context.Background())
	c.counters.AcceptedConnections = 1
	// Deliver the handshake snapshot as the first queued event so consumers of
	// NextEvent (including the gomobile bridge) observe the full session start.
	c.queue = append(c.queue, initialSnapshot)
	select {
	case c.notify <- struct{}{}:
	default:
	}
	go c.readLoop()
	return c, nil
}

// readHandshake reads one raw message during the handshake phase.
func (c *ControlClient) readHandshake(ctx context.Context) (Envelope, error) {
	for {
		typ, data, err := c.ws.Read(ctx)
		if err != nil {
			return Envelope{}, protoErr(ErrCodePeerUnverified, "control read failed: %v", redactURLs(err.Error()))
		}
		if typ != websocket.MessageText {
			return Envelope{}, protoErr(ErrCodeInvalidMessage, "host sent a non-text frame")
		}
		if len(data) > MaxMessageBytes {
			return Envelope{}, protoErr(ErrCodeMessageTooLarge, "host message exceeds maximum size")
		}
		env, err := ValidateInbound(data, RoleClient)
		if err != nil {
			return Envelope{}, err
		}
		if env.HostID != c.cfg.HostID {
			return Envelope{}, protoErr(ErrCodeHostIDMismatch, "host sent hostId %q, expected %q", env.HostID, c.cfg.HostID)
		}
		return env, nil
	}
}

func (c *ControlClient) quickPong(ctx context.Context, nonce string) error {
	env, err := BuildEnvelope(c.cfg.HostID, OpPong, NonceArgs{Nonce: nonce})
	if err != nil {
		return err
	}
	return c.writeEnvelope(ctx, env)
}

// redeemPairing sends pair requests binding the QR token until the host user
// approves (status approved) or ctx expires.
func (c *ControlClient) redeemPairing(ctx context.Context, hello HelloArgs) error {
	pub := c.identity.PublicKey()
	tokenHash := sha256Hex(c.cfg.PairingToken)
	for attempt := 0; ; attempt++ {
		now := time.Now()
		issued := now.UnixMilli()
		expires := now.Add(90 * time.Second).UnixMilli()
		var nonceRaw [24]byte
		if _, err := rand.Read(nonceRaw[:]); err != nil {
			return protoErr(ErrCodeInternal, "generate pair nonce: %v", err)
		}
		clientNonce := base64.RawURLEncoding.EncodeToString(nonceRaw[:])
		tr := PairTranscript{
			HostID:           c.cfg.HostID,
			HostNodeID:       hello.HostNodeID,
			PairingTokenHash: tokenHash,
			DeviceName:       c.cfg.DeviceName,
			PublicKey:        pub,
			ClientNodeID:     c.cfg.ClientNodeID,
			Challenge:        hello.Challenge,
			ClientNonce:      clientNonce,
			IssuedAt:         issued,
			ExpiresAt:        expires,
		}
		sig, err := c.identity.SignPair(tr)
		if err != nil {
			return protoErr(ErrCodePairingInvalid, "sign pair transcript: %v", err)
		}
		req := PairRequest{
			PairingToken: c.cfg.PairingToken,
			DeviceName:   c.cfg.DeviceName,
			PublicKey:    c.identity.PublicKeyBase64(),
			ClientNodeID: c.cfg.ClientNodeID,
			Challenge:    hello.Challenge,
			ClientNonce:  clientNonce,
			IssuedAt:     issued,
			ExpiresAt:    expires,
			Signature:    sig,
		}
		env, err := BuildEnvelope(c.cfg.HostID, OpPair, req)
		if err != nil {
			return err
		}
		if err := c.writeEnvelope(ctx, env); err != nil {
			return err
		}
		// Wait for the pair result or an error. Bounded by ctx.
		for {
			msg, err := c.readHandshake(ctx)
			if err != nil {
				return err
			}
			switch msg.Op {
			case OpPing:
				var p NonceArgs
				if json.Unmarshal(msg.Args, &p) == nil {
					_ = c.quickPong(ctx, p.Nonce)
				}
			case OpError:
				var ea ErrorArgs
				_ = json.Unmarshal(msg.Args, &ea)
				if ea.Code == "" {
					ea.Code = ErrCodePairingInvalid
				}
				return &ProtocolError{Code: ea.Code, Message: ea.Message}
			case OpPair:
				var res PairResult
				if err := json.Unmarshal(msg.Args, &res); err != nil {
					return protoErr(ErrCodeInvalidMessage, "invalid pair result")
				}
				if res.ClientID != c.identity.ClientID() {
					return protoErr(ErrCodePeerMismatch, "pair result clientId mismatch")
				}
				switch res.Status {
				case pairingStatusApproved:
					return nil
				case pairingStatusRejected:
					return protoErr(ErrCodePairingRejected, "host rejected the pairing request")
				case pairingStatusPending:
					// Wait briefly for the host user, then retry with a fresh nonce.
				default:
					return protoErr(ErrCodeInvalidMessage, "unknown pairing status %q", res.Status)
				}
			}
			break
		}
		select {
		case <-ctx.Done():
			return protoErr(ErrCodePairingPending, "timed out waiting for the host to approve pairing")
		case <-time.After(350 * time.Millisecond):
		}
	}
}

func (c *ControlClient) writeEnvelope(ctx context.Context, env Envelope) error {
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if env.HostID == "" {
		env.HostID = c.cfg.HostID
	}
	if env.HostID != c.cfg.HostID {
		return protoErr(ErrCodeHostIDMismatch, "envelope hostId %q does not match %q", env.HostID, c.cfg.HostID)
	}
	raw, err := EncodeEnvelope(env)
	if err != nil {
		return err
	}
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	wctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	if err := c.ws.Write(wctx, websocket.MessageText, raw); err != nil {
		return protoErr(ErrCodePeerUnverified, "control write failed: %v", redactURLs(err.Error()))
	}
	c.mu.Lock()
	c.counters.MessagesSent++
	c.counters.BytesSent += uint64(len(raw))
	c.mu.Unlock()
	return nil
}

// Send validates env as a client->host message and writes it. For side-effect
// ops without a requestId a random one is generated for this call only;
// callers that need idempotent retries must set RequestID themselves and reuse
// the same envelope.
func (c *ControlClient) Send(ctx context.Context, env Envelope) error {
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if env.HostID == "" {
		env.HostID = c.cfg.HostID
	}
	if env.HostID != c.cfg.HostID {
		return protoErr(ErrCodeHostIDMismatch, "envelope hostId %q does not match %q", env.HostID, c.cfg.HostID)
	}
	if IsSideEffectOp(env.Op) && env.RequestID == "" {
		var rnd [12]byte
		if _, err := rand.Read(rnd[:]); err != nil {
			return protoErr(ErrCodeInternal, "generate requestId: %v", err)
		}
		env.RequestID = "req-" + base64.RawURLEncoding.EncodeToString(rnd[:])
	}
	if len(env.Args) == 0 {
		env.Args = json.RawMessage(`{}`)
	}
	if err := env.ValidateFor(RoleHost); err != nil {
		return err
	}
	return c.writeEnvelope(ctx, env)
}

// SendOp builds an envelope for op/args and sends it.
func (c *ControlClient) SendOp(ctx context.Context, op Op, args any) (Envelope, error) {
	env, err := BuildEnvelope(c.cfg.HostID, op, args)
	if err != nil {
		return Envelope{}, err
	}
	if err := c.Send(ctx, env); err != nil {
		return Envelope{}, err
	}
	return env, nil
}

func (c *ControlClient) readLoop() {
	defer close(c.readDone)
	for {
		typ, data, err := c.ws.Read(c.ctx)
		if err != nil {
			c.finish(fmt.Errorf("control connection closed: %w", err))
			return
		}
		if typ != websocket.MessageText {
			c.finish(protoErr(ErrCodeInvalidMessage, "host sent a non-text frame"))
			return
		}
		if len(data) > MaxMessageBytes {
			c.finish(protoErr(ErrCodeMessageTooLarge, "host message exceeds maximum size"))
			return
		}
		env, err := ValidateInbound(data, RoleClient)
		if err != nil {
			c.finish(err)
			return
		}
		if env.HostID != c.cfg.HostID {
			c.finish(protoErr(ErrCodeHostIDMismatch, "host sent hostId %q", env.HostID))
			return
		}
		c.mu.Lock()
		c.counters.MessagesReceived++
		c.counters.BytesReceived += uint64(len(data))
		c.mu.Unlock()
		switch env.Op {
		case OpPing:
			var p NonceArgs
			if json.Unmarshal(env.Args, &p) == nil {
				bg, cancel := context.WithTimeout(c.ctx, 5*time.Second)
				_ = c.quickPong(bg, p.Nonce)
				cancel()
			}
			continue
		case OpPong:
			// Deliver pong to the application like any other message.
		case OpSnapshot:
			var snap SnapshotData
			if err := json.Unmarshal(env.Args, &snap); err == nil {
				c.mu.Lock()
				c.cursor = snap.Cursor
				c.snapshot = append(json.RawMessage(nil), snap.State...)
				c.mu.Unlock()
			}
		case OpResume:
			var ack ResumeAck
			if err := json.Unmarshal(env.Args, &ack); err == nil {
				c.mu.Lock()
				if ack.Cursor > c.cursor {
					c.cursor = ack.Cursor
				}
				c.mu.Unlock()
			}
		default:
			if IsEventOp(env.Op) {
				c.mu.Lock()
				if env.Seq > c.cursor {
					c.cursor = env.Seq
				}
				c.mu.Unlock()
			}
		}
		c.mu.Lock()
		if len(c.queue) >= ControlClientQueueLimit {
			c.counters.QueueOverflows++
			c.mu.Unlock()
			c.finish(protoErr(ErrCodeStoreFull, "client event queue overflow; reconnect and resume"))
			_ = c.ws.CloseNow()
			return
		}
		c.queue = append(c.queue, env)
		c.counters.MessagesQueued++
		c.mu.Unlock()
		select {
		case c.notify <- struct{}{}:
		default:
		}
	}
}

func (c *ControlClient) finish(err error) {
	c.mu.Lock()
	if !c.closed {
		c.closed = true
		c.closeErr = err
	}
	// Wake all waiters by closing notify exactly once.
	select {
	case <-c.notify:
	default:
	}
	close(c.notify)
	c.mu.Unlock()
}

// NextEvent returns the next inbound host message (events, results, errors,
// pongs, snapshots, resume acks). It blocks until one is available, the
// connection closes, or ctx is done.
func (c *ControlClient) NextEvent(ctx context.Context) (Envelope, error) {
	for {
		c.mu.Lock()
		if len(c.queue) > 0 {
			env := c.queue[0]
			c.queue = c.queue[1:]
			c.mu.Unlock()
			return env, nil
		}
		if c.closed {
			err := c.closeErr
			c.mu.Unlock()
			if err == nil {
				err = protoErr(ErrCodeSessionClosed, "control connection is closed")
			}
			return Envelope{}, err
		}
		notify := c.notify
		c.mu.Unlock()
		select {
		case <-notify:
		case <-ctx.Done():
			return Envelope{}, ctx.Err()
		}
	}
}

// Snapshot returns the latest snapshot cursor and state.
func (c *ControlClient) Snapshot() (uint64, json.RawMessage) {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.cursor, append(json.RawMessage(nil), c.snapshot...)
}

// Cursor returns the highest event/snapshot cursor seen.
func (c *ControlClient) Cursor() uint64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.cursor
}

// ControlSessionID returns the control session id used in auth transcripts.
func (c *ControlClient) ControlSessionID() string { return c.controlSessionID }

// Err returns the terminal read error after the connection closed, if any.
func (c *ControlClient) Err() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.closeErr
}

// Diagnostics returns client counters.
func (c *ControlClient) Diagnostics() ControlDiagnostics {
	c.mu.Lock()
	defer c.mu.Unlock()
	d := c.counters
	d.Role = "client"
	d.HostID = c.cfg.HostID
	d.Closed = c.closed
	d.MessagesQueued = d.MessagesQueued - uint64(len(c.queue))
	d.ActiveControllers = nil
	return d
}

// Close closes the WebSocket and waits for the read loop to exit. Idempotent.
func (c *ControlClient) Close() error {
	c.mu.Lock()
	already := c.closed
	c.mu.Unlock()
	if c.cancel != nil {
		c.cancel()
	}
	if !already {
		// ws.Close does a graceful close handshake and may block indefinitely on a
		// half-open socket (the exact state after a ping timeout). Bound it and fall
		// back to CloseNow: a forced reconnect must never hang while closing the old
		// control connection, or it would stall the controller's background pump.
		closed := make(chan struct{})
		go func() {
			_ = c.ws.Close(websocket.StatusNormalClosure, "client closing")
			close(closed)
		}()
		select {
		case <-closed:
		case <-time.After(500 * time.Millisecond):
			_ = c.ws.CloseNow()
		}
		select {
		case <-c.readDone:
		case <-time.After(2 * time.Second):
			_ = c.ws.CloseNow()
			<-c.readDone
		}
	}
	return nil
}
