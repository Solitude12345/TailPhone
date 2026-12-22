package tailbridge

// Host-side voice media engine.
//
// The host runs a TURN server on its own tsnet IPv4 address (UDP 3478, relay
// ports 42100-42115) so a controller that only has a system-level Tailnet (and
// therefore can only use relay ICE) can allocate a relay on the host. The host
// WebRTC answerer itself runs Pion on the same tsnet address: one UDP mux on
// port 42200 carries every host candidate, so no loopback or LAN sockets are
// needed.
//
// Audio path:
//
//	TelephonyCore 16k PCM16LE 640B/20ms -> hostVoicePushPCM -> downlink queue
//	  -> 16k->8k (pair average) -> G.711 mu-law 160B -> PCMU RTP (PT 0)
//	controller PCMU RTP -> G.711 mu-law decode -> 8k->16k (repeat) -> 640B
//	  -> uplink queue -> hostVoicePullPCM -> TelephonyCore.acceptPcm

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/bits"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/pion/ice/v4"
	"github.com/pion/logging"
	"github.com/pion/rtp"
	"github.com/pion/turn/v5"
	"github.com/pion/webrtc/v4"
)

const (
	// Host TURN listener and relay pool on the host's tsnet IPv4.
	voiceTURNPort        = 3478
	voiceRelayPortMin    = 42100
	voiceRelayPortMax    = 42115
	voiceMaxRelayAllocs  = 8
	voiceTURNRealm       = "tailphone"
	voiceTURNUserPrefix  = "tpvoice-"
	voiceAllocationLife  = 5 * time.Minute
	voiceUDPMuxPort      = 42200
	voiceMaxPendingCands = 32

	// Audio framing. A frame is always 20ms.
	voiceFrameDuration = 20 * time.Millisecond
	voicePCM16kFrame   = 640 // 320 samples of 16k mono PCM16LE
	voicePCMUFrame     = 160 // 160 samples of 8k G.711 mu-law
	voiceSamples8k     = 160
	voiceMaxDownlink   = 10
	voiceMaxUplink     = 25
	voiceRTPClockRate  = 8000
	voiceSilenceByte   = 0xFF
	voiceDefaultSSRC   = 0x54503631 // "TP61"
)

var (
	errVoiceClosed       = errors.New("tailbridge: host voice is closed")
	errVoiceAllocLimit   = errors.New("tailbridge: host TURN relay quota reached")
	errVoiceTCPDisabled  = errors.New("tailbridge: host TURN only relays UDP")
	errVoiceNoRelayPort  = errors.New("tailbridge: host TURN relay port pool is exhausted")
	errVoiceInvalidFrame = errors.New("tailbridge: PCM frame must be exactly 640 bytes of 16k mono PCM16LE")
)

// ---------------------------------------------------------------------------
// G.711 mu-law codec
// ---------------------------------------------------------------------------

// linearToMuLaw encodes one 16-bit linear PCM sample to G.711 mu-law. This is
// the classic Sun reference mapping; silence (0) encodes to 0xFF.
func linearToMuLaw(sample int16) byte {
	const (
		bias = 0x84
		clip = 32635
	)
	sign := byte(0)
	v := int(sample)
	if v < 0 {
		v = -v
		sign = 0x80
	}
	if v > clip {
		v = clip
	}
	v += bias
	// exponent = index of the highest set bit of (v >> 7).
	exponent := 0
	if shifted := v >> 7; shifted > 0 {
		exponent = bits.Len(uint(shifted)) - 1
	}
	if exponent > 7 {
		exponent = 7
	}
	mantissa := (v >> (exponent + 3)) & 0x0F
	return ^(sign | byte(exponent<<4) | byte(mantissa))
}

// muLawToLinear decodes one G.711 mu-law byte to 16-bit linear PCM.
func muLawToLinear(encoded byte) int16 {
	const bias = 0x84
	u := ^encoded
	t := ((int(u & 0x0F)) << 3) + bias
	t <<= (u & 0x70) >> 4
	if u&0x80 != 0 {
		return int16(bias - t)
	}
	return int16(t - bias)
}

// downlinkPCMToPCMU converts one 20ms 16k mono PCM16LE frame (640 bytes) to a
// 20ms 8k PCMU payload (160 bytes): pair-average downsample, then mu-law.
func downlinkPCMToPCMU(pcm []byte) ([]byte, error) {
	if len(pcm) != voicePCM16kFrame {
		return nil, errVoiceInvalidFrame
	}
	out := make([]byte, voicePCMUFrame)
	for i := 0; i < voicePCMUFrame; i++ {
		a := int32(int16(binary.LittleEndian.Uint16(pcm[4*i:])))
		b := int32(int16(binary.LittleEndian.Uint16(pcm[4*i+2:])))
		out[i] = linearToMuLaw(int16((a + b) / 2))
	}
	return out, nil
}

// uplinkPCMUToPCM converts one PCMU payload to 16k mono PCM16LE by decoding
// each mu-law sample and repeating it (8k -> 16k upsample).
func uplinkPCMUToPCM(pcmu []byte) []byte {
	out := make([]byte, 0, len(pcmu)*4)
	for _, b := range pcmu {
		s := uint16(muLawToLinear(b))
		lo, hi := byte(s), byte(s>>8)
		out = append(out, lo, hi, lo, hi)
	}
	return out
}

func voiceSilencePayload() []byte {
	p := make([]byte, voicePCMUFrame)
	for i := range p {
		p[i] = voiceSilenceByte
	}
	return p
}

// ---------------------------------------------------------------------------
// Small bounded frame queue (drop oldest on overflow)
// ---------------------------------------------------------------------------

type pcmFrameQueue struct {
	mu      sync.Mutex
	buf     [][]byte
	head    int
	count   int
	limit   int
	dropped uint64
	pushed  uint64
	popped  uint64
}

func newPCMFrameQueue(limit int) *pcmFrameQueue {
	if limit < 1 {
		limit = 1
	}
	return &pcmFrameQueue{buf: make([][]byte, limit), limit: limit}
}

// push appends a copy of frame; when the queue is full the oldest frame is
// discarded so latency stays bounded. The caller's slice is never retained.
func (q *pcmFrameQueue) push(frame []byte) {
	if len(frame) == 0 {
		return
	}
	cp := make([]byte, len(frame))
	copy(cp, frame)
	q.mu.Lock()
	if q.count == q.limit {
		q.buf[q.head] = nil
		q.head = (q.head + 1) % q.limit
		q.count--
		q.dropped++
	}
	q.buf[(q.head+q.count)%q.limit] = cp
	q.count++
	q.pushed++
	q.mu.Unlock()
}

func (q *pcmFrameQueue) pop() ([]byte, bool) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if q.count == 0 {
		return nil, false
	}
	frame := q.buf[q.head]
	q.buf[q.head] = nil
	q.head = (q.head + 1) % q.limit
	q.count--
	q.popped++
	return frame, true
}

func (q *pcmFrameQueue) popN(n int) [][]byte {
	if n <= 0 {
		return nil
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	if n > q.count {
		n = q.count
	}
	out := make([][]byte, 0, n)
	for i := 0; i < n; i++ {
		out = append(out, q.buf[q.head])
		q.buf[q.head] = nil
		q.head = (q.head + 1) % q.limit
		q.count--
		q.popped++
	}
	return out
}

type pcmQueueStats struct {
	Depth   int    `json:"depth"`
	Pushed  uint64 `json:"pushed"`
	Popped  uint64 `json:"popped"`
	Dropped uint64 `json:"dropped"`
}

func (q *pcmFrameQueue) stats() pcmQueueStats {
	q.mu.Lock()
	defer q.mu.Unlock()
	return pcmQueueStats{Depth: q.count, Pushed: q.pushed, Popped: q.popped, Dropped: q.dropped}
}

// ---------------------------------------------------------------------------
// Host TURN (lazy, one per listener)
// ---------------------------------------------------------------------------

type voiceIceConfig struct {
	URL      string `json:"url"`
	Username string `json:"username"`
	Password string `json:"password"`
}

// voicePeerIPAllowed is the TURN PermissionHandler: relay only towards the
// tailnet CGNAT range (100.64.0.0/10) and loopback.
func voicePeerIPAllowed(peerIP net.IP) bool {
	if peerIP == nil {
		return false
	}
	if ip4 := peerIP.To4(); ip4 != nil {
		if ip4[0] == 127 {
			return true
		}
		return ip4[0] == 100 && ip4[1] >= 64 && ip4[1] <= 127
	}
	return peerIP.IsLoopback()
}

type voiceRelayAllocator struct {
	mgr  *voiceManager
	ip4  netip.Addr
	user string
}

func (g *voiceRelayAllocator) Validate() error {
	if g == nil || g.mgr == nil || g.mgr.bn == nil || g.mgr.bn.node == nil {
		return errors.New("tailbridge: voice relay allocator is not initialised")
	}
	if !g.ip4.Is4() {
		return errors.New("tailbridge: voice relay allocator has no IPv4 address")
	}
	return nil
}

// AllocatePacketConn binds the next free port from 42100..42115 on the host's
// tsnet IPv4 and advertises it as the relayed address.
func (g *voiceRelayAllocator) AllocatePacketConn(conf turn.AllocateListenerConfig) (net.PacketConn, net.Addr, error) {
	m := g.mgr
	m.turnAllocRequested.Add(1)
	if conf.Network != "udp4" && conf.Network != "udp" {
		m.turnAllocRejected.Add(1)
		return nil, nil, errVoiceTCPDisabled
	}
	if conf.UserID != g.user {
		m.turnAllocRejected.Add(1)
		return nil, nil, errors.New("tailbridge: TURN user is not this host")
	}
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		m.turnAllocRejected.Add(1)
		return nil, nil, errVoiceClosed
	}
	minPort, maxPort := m.relayPortRange()
	poolSize := maxPort - minPort + 1
	var candidates []int
	if conf.RequestedPort != 0 {
		if conf.RequestedPort < minPort || conf.RequestedPort > maxPort {
			m.mu.Unlock()
			m.turnAllocRejected.Add(1)
			return nil, nil, fmt.Errorf("tailbridge: requested relay port %d is outside the pool", conf.RequestedPort)
		}
		if _, used := m.relayAllocs[conf.RequestedPort]; !used {
			candidates = []int{conf.RequestedPort}
		}
	} else {
		start := m.relayNext
		if start < minPort || start > maxPort {
			start = minPort
		}
		for i := 0; i < poolSize; i++ {
			p := minPort + ((start-minPort)+i)%poolSize
			if _, used := m.relayAllocs[p]; !used {
				candidates = append(candidates, p)
			}
		}
	}
	m.mu.Unlock()

	if len(candidates) == 0 {
		m.turnAllocRejected.Add(1)
		m.turnQuotaRejected.Add(1)
		return nil, nil, errVoiceNoRelayPort
	}
	var lastErr error
	for _, port := range candidates {
		m.mu.Lock()
		if m.closed {
			m.mu.Unlock()
			m.turnAllocRejected.Add(1)
			return nil, nil, errVoiceClosed
		}
		if _, used := m.relayAllocs[port]; used {
			m.mu.Unlock()
			continue
		}
		if len(m.relayAllocs) >= voiceMaxRelayAllocs {
			m.mu.Unlock()
			m.turnAllocRejected.Add(1)
			m.turnQuotaRejected.Add(1)
			return nil, nil, errVoiceAllocLimit
		}
		placeholder := &voiceRelayConn{mgr: m, port: port}
		m.relayAllocs[port] = placeholder
		m.relayNext = port + 1
		if m.relayNext > maxPort {
			m.relayNext = minPort
		}
		m.mu.Unlock()

		raw, err := m.bn.node.listenPacketOnPort(port)
		if err != nil {
			m.mu.Lock()
			if m.relayAllocs[port] == placeholder {
				delete(m.relayAllocs, port)
			}
			m.mu.Unlock()
			lastErr = err
			continue
		}
		m.mu.Lock()
		if m.closed || m.relayAllocs[port] != placeholder {
			m.mu.Unlock()
			_ = raw.Close()
			m.turnAllocRejected.Add(1)
			return nil, nil, errVoiceClosed
		}
		placeholder.conn = raw
		active := len(m.relayAllocs)
		m.mu.Unlock()
		m.turnAllocCreated.Add(1)
		for {
			peak := m.turnPeakAllocs.Load()
			if int64(active) <= peak || m.turnPeakAllocs.CompareAndSwap(peak, int64(active)) {
				break
			}
		}
		return placeholder, &net.UDPAddr{IP: net.IP(g.ip4.AsSlice()), Port: port}, nil
	}
	m.turnAllocRejected.Add(1)
	if lastErr != nil {
		return nil, nil, fmt.Errorf("tailbridge: bind relay socket: %w", lastErr)
	}
	return nil, nil, errVoiceNoRelayPort
}

func (g *voiceRelayAllocator) AllocateListener(turn.AllocateListenerConfig) (net.Listener, net.Addr, error) {
	g.mgr.turnAllocRejected.Add(1)
	return nil, nil, errVoiceTCPDisabled
}

func (g *voiceRelayAllocator) AllocateConn(turn.AllocateConnConfig) (net.Conn, error) {
	g.mgr.turnAllocRejected.Add(1)
	return nil, errVoiceTCPDisabled
}

// voiceRelayConn is the relay socket handed to Pion. Closing it returns the
// port to the pool.
type voiceRelayConn struct {
	mgr       *voiceManager
	port      int
	conn      net.PacketConn
	closeOnce sync.Once
	closeErr  error
}

func (c *voiceRelayConn) ReadFrom(p []byte) (int, net.Addr, error) {
	if c.conn == nil {
		return 0, nil, net.ErrClosed
	}
	return c.conn.ReadFrom(p)
}

func (c *voiceRelayConn) WriteTo(p []byte, addr net.Addr) (int, error) {
	if c.conn == nil {
		return 0, net.ErrClosed
	}
	return c.conn.WriteTo(p, addr)
}

func (c *voiceRelayConn) Close() error {
	c.closeOnce.Do(func() {
		c.mgr.mu.Lock()
		if cur, ok := c.mgr.relayAllocs[c.port]; ok && cur == c {
			delete(c.mgr.relayAllocs, c.port)
		}
		c.mgr.mu.Unlock()
		c.mgr.turnAllocClosed.Add(1)
		if c.conn != nil {
			c.closeErr = c.conn.Close()
		}
	})
	return c.closeErr
}

func (c *voiceRelayConn) LocalAddr() net.Addr {
	if c.conn != nil {
		return c.conn.LocalAddr()
	}
	return nil
}

func (c *voiceRelayConn) SetDeadline(t time.Time) error {
	if c.conn == nil {
		return net.ErrClosed
	}
	return c.conn.SetDeadline(t)
}

func (c *voiceRelayConn) SetReadDeadline(t time.Time) error {
	if c.conn == nil {
		return net.ErrClosed
	}
	return c.conn.SetReadDeadline(t)
}

func (c *voiceRelayConn) SetWriteDeadline(t time.Time) error {
	if c.conn == nil {
		return net.ErrClosed
	}
	return c.conn.SetWriteDeadline(t)
}

// voiceMuxPacketConn forces the local address Pion sees to be the host's
// tsnet IPv4:42200 even when the netstack PacketConn returns a different
// net.Addr implementation.
type voiceMuxPacketConn struct {
	net.PacketConn
	local net.Addr
}

func (c *voiceMuxPacketConn) LocalAddr() net.Addr { return c.local }

func voiceLoggerFactory() logging.LoggerFactory {
	return &logging.DefaultLoggerFactory{
		Writer:          io.Discard,
		DefaultLogLevel: logging.LogLevelError,
		ScopeLevels:     map[string]logging.LogLevel{},
	}
}

// ---------------------------------------------------------------------------
// voiceManager: per listener TURN + active voices
// ---------------------------------------------------------------------------

// voiceManager owns the host TURN server and all voice sessions of one
// bridgeListener. It is created when the listener starts and closed when the
// listener closes.
type voiceManager struct {
	listener *bridgeListener
	bn       *bridgeNode
	host     *ControlHost
	handle   string
	hostID   string

	// includeLoopback advertises loopback ICE candidates in addition to the
	// tsnet address.
	includeLoopback bool

	// opMu serialises structural operations (offer, release, close).
	opMu sync.Mutex

	mu         sync.Mutex
	closed     bool
	voices     map[string]*hostVoice
	activeID   string
	turnServer *turn.Server
	turnConn   net.PacketConn
	turnURL    string
	turnUser   string
	turnPass   string
	turnKey    []byte
	turnStart  time.Time

	relayAllocs map[int]*voiceRelayConn
	relayNext   int

	// TURN diagnostics (no credentials).
	turnAuthOK         atomic.Uint64
	turnAuthRejected   atomic.Uint64
	turnAllocRequested atomic.Uint64
	turnAllocCreated   atomic.Uint64
	turnAllocRejected  atomic.Uint64
	turnAllocClosed    atomic.Uint64
	turnQuotaRejected  atomic.Uint64
	turnPeakAllocs     atomic.Int64
	turnPermGranted    atomic.Uint64
	turnPermDenied     atomic.Uint64
}

func newVoiceManager(bl *bridgeListener, bn *bridgeNode, host *ControlHost) *voiceManager {
	handle := ""
	hostID := ""
	if bl != nil {
		handle = bl.handle
	}
	if host != nil {
		hostID = host.cfg.HostID
	}
	return &voiceManager{
		listener:    bl,
		bn:          bn,
		host:        host,
		handle:      handle,
		hostID:      hostID,
		voices:      make(map[string]*hostVoice),
		relayAllocs: make(map[int]*voiceRelayConn),
		relayNext:   voiceRelayPortMin,
	}
}

func (m *voiceManager) turnPort() int {
	return voiceTURNPort
}

func (m *voiceManager) muxPort() int {
	return voiceUDPMuxPort
}

func (m *voiceManager) relayPortRange() (int, int) {
	return voiceRelayPortMin, voiceRelayPortMax
}

// sendToSession routes media signaling (answer_sdp and host candidates) to the
// controller that owns sessionID. Production uses ControlHost.SendToSession,
// which validates the envelope and finds the session owner.
func (m *voiceManager) sendToSession(sessionID string, env Envelope) error {
	if m.host == nil {
		return errors.New("tailbridge: voice has no control host to send signaling")
	}
	return m.host.SendToSession(sessionID, env)
}

// ensureTURN lazily starts the host TURN server and returns the ICE config
// (fresh credentials fixed for the whole hosting). It is safe to call
// repeatedly; the same config is returned until the manager closes.
func (m *voiceManager) ensureTURN() (voiceIceConfig, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return voiceIceConfig{}, errVoiceClosed
	}
	if m.turnServer != nil && m.turnURL != "" {
		return voiceIceConfig{URL: m.turnURL, Username: m.turnUser, Password: m.turnPass}, nil
	}
	if m.bn == nil || m.bn.node == nil || m.bn.node.backend == nil {
		return voiceIceConfig{}, errors.New("tailbridge: host voice has no tsnet node")
	}
	ip4, err := m.bn.node.LocalIPv4(context.Background())
	if err != nil {
		return voiceIceConfig{}, fmt.Errorf("host TURN needs a tailnet IPv4: %w", err)
	}
	if !ip4.Is4() {
		return voiceIceConfig{}, errors.New("tailbridge: host TURN requires an IPv4 tailnet address")
	}
	var userRaw [12]byte
	if _, err := io.ReadFull(rand.Reader, userRaw[:]); err != nil {
		return voiceIceConfig{}, fmt.Errorf("generate host TURN username: %w", err)
	}
	var passRaw [24]byte
	if _, err := io.ReadFull(rand.Reader, passRaw[:]); err != nil {
		return voiceIceConfig{}, fmt.Errorf("generate host TURN password: %w", err)
	}
	username := voiceTURNUserPrefix + hex.EncodeToString(userRaw[:])
	password := base64.RawURLEncoding.EncodeToString(passRaw[:])
	authKey := turn.GenerateAuthKey(username, voiceTURNRealm, password)

	port := m.turnPort()
	addr := net.JoinHostPort(ip4.String(), strconv.Itoa(port))
	listener, err := m.bn.node.backend.ListenPacket("udp4", addr)
	if err != nil {
		return voiceIceConfig{}, fmt.Errorf("listen host TURN on %s: %w", addr, err)
	}
	alloc := &voiceRelayAllocator{mgr: m, ip4: ip4, user: username}
	loggerFactory := voiceLoggerFactory()
	srv, err := turn.NewServer(turn.ServerConfig{
		Realm:              voiceTURNRealm,
		AllocationLifetime: voiceAllocationLife,
		LoggerFactory:      loggerFactory,
		AuthHandler: func(ra *turn.RequestAttributes) (string, []byte, bool) {
			if ra == nil || ra.Username != username || (ra.Realm != "" && ra.Realm != voiceTURNRealm) {
				m.turnAuthRejected.Add(1)
				return "", nil, false
			}
			m.turnAuthOK.Add(1)
			return username, authKey, true
		},
		QuotaHandler: func(userID, realm string, srcAddr net.Addr) bool {
			if userID != username || (realm != "" && realm != voiceTURNRealm) {
				m.turnQuotaRejected.Add(1)
				return false
			}
			m.mu.Lock()
			over := len(m.relayAllocs) >= voiceMaxRelayAllocs
			m.mu.Unlock()
			if over {
				m.turnQuotaRejected.Add(1)
			}
			return !over
		},
		PacketConnConfigs: []turn.PacketConnConfig{{
			PacketConn:            listener,
			RelayAddressGenerator: alloc,
			PermissionHandler: func(clientAddr net.Addr, peerIP net.IP) bool {
				ok := voicePeerIPAllowed(peerIP)
				if ok {
					m.turnPermGranted.Add(1)
				} else {
					m.turnPermDenied.Add(1)
				}
				return ok
			},
		}},
	})
	if err != nil {
		_ = listener.Close()
		return voiceIceConfig{}, fmt.Errorf("start host TURN server: %w", err)
	}
	m.turnServer = srv
	m.turnConn = listener
	m.turnUser = username
	m.turnPass = password
	m.turnKey = authKey
	m.turnURL = "turn:" + net.JoinHostPort(ip4.String(), strconv.Itoa(port)) + "?transport=udp"
	m.turnStart = time.Now()
	return voiceIceConfig{URL: m.turnURL, Username: username, Password: password}, nil
}

// takeVoiceLocked removes sessionID from the map and returns it. Caller holds
// m.mu.
func (m *voiceManager) takeVoiceLocked(sessionID string) *hostVoice {
	v := m.voices[sessionID]
	if v != nil {
		delete(m.voices, sessionID)
	}
	if m.activeID == sessionID {
		m.activeID = ""
	}
	return v
}

func (m *voiceManager) removeVoice(v *hostVoice) {
	if v == nil {
		return
	}
	m.mu.Lock()
	if m.voices[v.sessionID] == v {
		delete(m.voices, v.sessionID)
	}
	if m.activeID == v.sessionID {
		m.activeID = ""
	}
	m.mu.Unlock()
}

// offer builds a fresh answerer for sessionID/generation. Any previous voice
// for the same session (an older generation or a renegotiation) is closed
// first so the UDP mux port is free again.
func (m *voiceManager) offer(sessionID string, generation int, offerSDP string) error {
	if strings.TrimSpace(sessionID) == "" {
		return fieldErr("sessionId", "sessionId is required for a voice offer")
	}
	if generation <= 0 {
		return fieldErr("generation", "generation must be positive for a voice offer")
	}
	if !strings.HasPrefix(offerSDP, "v=0") {
		return fieldErr("sdp", "offer SDP must start with v=0")
	}
	m.opMu.Lock()
	defer m.opMu.Unlock()
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return errVoiceClosed
	}
	old := m.takeVoiceLocked(sessionID)
	m.mu.Unlock()
	if old != nil {
		old.close()
	}
	v, err := m.newVoice(sessionID, generation)
	if err != nil {
		// The ICE UDP mux owns a single exclusive port per listener, so a leftover
		// session whose release never arrived (for example a call that ended while
		// the app was paused) would make this bind fail. Reclaim ports only from
		// sessions that are already dead; a live session keeps its call.
		if dead := m.takeDeadVoices(); len(dead) > 0 {
			for _, stale := range dead {
				stale.close()
			}
			v, err = m.newVoice(sessionID, generation)
		}
		if err != nil {
			return err
		}
	}
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		v.close()
		return errVoiceClosed
	}
	m.voices[sessionID] = v
	m.activeID = sessionID
	m.mu.Unlock()
	if err := v.start(offerSDP); err != nil {
		v.recordError(err)
		m.removeVoice(v)
		v.close()
		return err
	}
	v.startWriter()
	return nil
}

func (m *voiceManager) release(sessionID string) error {
	if strings.TrimSpace(sessionID) == "" {
		return fieldErr("sessionId", "sessionId is required")
	}
	m.opMu.Lock()
	defer m.opMu.Unlock()
	m.mu.Lock()
	v := m.takeVoiceLocked(sessionID)
	m.mu.Unlock()
	if v != nil {
		v.close()
	}
	return nil
}

func (m *voiceManager) releaseAll() {
	m.opMu.Lock()
	defer m.opMu.Unlock()
	m.releaseAllLocked()
}

func (m *voiceManager) releaseAllLocked() {
	m.mu.Lock()
	list := make([]*hostVoice, 0, len(m.voices))
	for id, v := range m.voices {
		list = append(list, v)
		delete(m.voices, id)
	}
	m.activeID = ""
	m.mu.Unlock()
	for _, v := range list {
		v.close()
	}
}

// voiceIsDead reports whether a session's peer connection can no longer carry audio,
// so its exclusive mux port may be reclaimed for a new call. "disconnected" is
// deliberately excluded: ICE can recover from it.
func voiceIsDead(state, iceState string) bool {
	switch state {
	case webrtc.PeerConnectionStateFailed.String(), webrtc.PeerConnectionStateClosed.String():
		return true
	}
	switch iceState {
	case webrtc.ICEConnectionStateFailed.String(), webrtc.ICEConnectionStateClosed.String():
		return true
	}
	return false
}

// takeDeadVoices removes and returns sessions whose peer connection is already
// dead. Used to reclaim the single ICE UDP mux port when a previous session was
// never released. Live sessions are never returned.
func (m *voiceManager) takeDeadVoices() []*hostVoice {
	m.mu.Lock()
	defer m.mu.Unlock()
	var dead []*hostVoice
	for id, v := range m.voices {
		v.mu.Lock()
		isDead := v.closed || voiceIsDead(v.state, v.iceState)
		v.mu.Unlock()
		if !isDead {
			continue
		}
		dead = append(dead, v)
		delete(m.voices, id)
		if m.activeID == id {
			m.activeID = ""
		}
	}
	return dead
}

// close stops every voice and the TURN server. It is idempotent.
func (m *voiceManager) close() {
	m.opMu.Lock()
	defer m.opMu.Unlock()
	m.mu.Lock()
	if m.closed {
		m.mu.Unlock()
		return
	}
	m.closed = true
	m.mu.Unlock()
	m.releaseAllLocked()
	m.mu.Lock()
	srv := m.turnServer
	conn := m.turnConn
	m.turnServer = nil
	m.turnConn = nil
	m.turnURL = ""
	m.turnUser = ""
	m.turnPass = ""
	m.turnKey = nil
	m.mu.Unlock()
	if srv != nil {
		_ = srv.Close()
	} else if conn != nil {
		_ = conn.Close()
	}
	// Pion normally closes relay sockets with their allocations; close any
	// socket it left behind and return every port to the pool.
	m.mu.Lock()
	left := make([]*voiceRelayConn, 0, len(m.relayAllocs))
	for port, rc := range m.relayAllocs {
		left = append(left, rc)
		delete(m.relayAllocs, port)
	}
	m.mu.Unlock()
	for _, rc := range left {
		_ = rc.Close()
	}
}

// activeVoice returns the voice that downlink/uplink PCM should flow to.
func (m *voiceManager) activeVoice() *hostVoice {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.closed {
		return nil
	}
	v := m.voices[m.activeID]
	if v == nil || v.isClosed() {
		return nil
	}
	return v
}

func (m *voiceManager) pushPCM(frame []byte) error {
	v := m.activeVoice()
	if v == nil {
		// No voice yet: the app may still be feeding TelephonyCore audio.
		// Dropping is the documented behaviour.
		return nil
	}
	v.pushDownlink(frame)
	return nil
}

func (m *voiceManager) pullPCM(maxFrames int) string {
	v := m.activeVoice()
	if v == nil || maxFrames <= 0 {
		return ""
	}
	if maxFrames > voiceMaxUplink {
		maxFrames = voiceMaxUplink
	}
	frames := v.up.popN(maxFrames)
	if len(frames) == 0 {
		return ""
	}
	var sb strings.Builder
	for i, f := range frames {
		if i > 0 {
			sb.WriteByte('\n')
		}
		sb.WriteString(base64.StdEncoding.EncodeToString(f))
	}
	return sb.String()
}

// ---------------------------------------------------------------------------
// hostVoice: one WebRTC answerer
// ---------------------------------------------------------------------------

type hostVoice struct {
	mgr        *voiceManager
	sessionID  string
	generation int

	pc      *webrtc.PeerConnection
	track   *webrtc.TrackLocalStaticRTP
	mux     *ice.UDPMuxDefault
	muxConn net.PacketConn

	down *pcmFrameQueue
	up   *pcmFrameQueue

	mu                sync.Mutex
	state             string
	iceState          string
	signalReady       bool
	pendingCandidates []CandidateArgs
	lastError         string
	closed            bool

	done       chan struct{}
	closeOnce  sync.Once
	writerOnce sync.Once

	ssrc uint32
	seq  uint16
	ts   uint32

	candidatesSent    atomic.Uint64
	downlinkFramesIn  atomic.Uint64
	downlinkFramesOut atomic.Uint64
	packetsSent       atomic.Uint64
	packetsReceived   atomic.Uint64
	packetsSkipped    atomic.Uint64
	bytesSent         atomic.Uint64
	bytesReceived     atomic.Uint64
	uplinkFrames      atomic.Uint64
	writeErrors       atomic.Uint64
	remoteTracks      atomic.Uint64
	// ICE candidate accounting. The host is the TURN relay, so it is expected to
	// gather host candidates and no relay candidates; the controller is the side
	// pinned to relay-only. A relay candidate here would mean the host is also
	// acting as a TURN client (it has no ICE servers configured, so it is not).
	relayCandidates atomic.Uint64
	hostCandidates  atomic.Uint64
}

func (m *voiceManager) newVoice(sessionID string, generation int) (*hostVoice, error) {
	ip4, err := m.bn.node.LocalIPv4(context.Background())
	if err != nil {
		return nil, fmt.Errorf("voice needs a tailnet IPv4: %w", err)
	}
	if !ip4.Is4() {
		return nil, errors.New("tailbridge: host voice requires an IPv4 tailnet address")
	}
	muxPort := m.muxPort()
	addr := net.JoinHostPort(ip4.String(), strconv.Itoa(muxPort))
	rawConn, err := m.bn.node.backend.ListenPacket("udp4", addr)
	if err != nil {
		return nil, fmt.Errorf("bind voice UDP mux on %s: %w", addr, err)
	}
	wrapped := &voiceMuxPacketConn{PacketConn: rawConn, local: &net.UDPAddr{IP: net.IP(ip4.AsSlice()), Port: muxPort}}
	loggerFactory := voiceLoggerFactory()
	mux := ice.NewUDPMuxDefault(ice.UDPMuxParams{
		UDPConn: wrapped,
		Logger:  loggerFactory.NewLogger("tailphone-voice-ice"),
	})
	se := webrtc.SettingEngine{LoggerFactory: loggerFactory}
	se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
	se.SetICEUDPMux(mux)
	se.SetICEMulticastDNSMode(ice.MulticastDNSModeDisabled)
	if m.includeLoopback {
		se.SetIncludeLoopbackCandidate(true)
	}
	me := &webrtc.MediaEngine{}
	if err := me.RegisterCodec(webrtc.RTPCodecParameters{
		RTPCodecCapability: webrtc.RTPCodecCapability{
			MimeType:  webrtc.MimeTypePCMU,
			ClockRate: voiceRTPClockRate,
			Channels:  1,
		},
		PayloadType: 0,
	}, webrtc.RTPCodecTypeAudio); err != nil {
		_ = mux.Close()
		return nil, fmt.Errorf("register PCMU codec: %w", err)
	}
	api := webrtc.NewAPI(webrtc.WithMediaEngine(me), webrtc.WithSettingEngine(se))
	// The relay-only policy lives on the CONTROLLER (media_session.dart sets
	// iceTransportPolicy: 'relay'), and that is what makes media traverse this
	// host's TURN relay: the controller offers relay candidates only, so the
	// only pair ICE can ever nominate is relay (controller, allocated on this
	// host's TURN) <-> host (this peer's own tsnet candidate).
	//
	// The host deliberately does NOT pin itself to relay. It could not: relay
	// candidates come only from a configured ICE server, and this host's TURN
	// listens on the tsnet address (100.64/10), which the Go process cannot dial
	// through the OS stack - and the relayed sockets live inside the tsnet
	// netstack, so the media path would be unreachable even with a working TURN
	// client. Pinning relay here without a Pion vnet over tsnet would gather
	// zero candidates and break voice completely, for no gain: the TURN server
	// is this same host, the link is already WireGuard end-to-end encrypted, and
	// the controller already knows this address (it dials the control plane on
	// it). ICEPolicy in the status document reports where the policy really is.
	pc, err := api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		_ = mux.Close()
		return nil, fmt.Errorf("create voice peer connection: %w", err)
	}
	ssrc := voiceRandomUint32()
	if ssrc == 0 {
		ssrc = voiceDefaultSSRC
	}
	v := &hostVoice{
		mgr:        m,
		sessionID:  sessionID,
		generation: generation,
		pc:         pc,
		mux:        mux,
		muxConn:    wrapped,
		down:       newPCMFrameQueue(voiceMaxDownlink),
		up:         newPCMFrameQueue(voiceMaxUplink),
		state:      webrtc.PeerConnectionStateNew.String(),
		iceState:   webrtc.ICEConnectionStateNew.String(),
		done:       make(chan struct{}),
		ssrc:       ssrc,
		seq:        uint16(voiceRandomUint32()),
		ts:         voiceRandomUint32(),
	}
	return v, nil
}

func voiceRandomUint32() uint32 {
	var b [4]byte
	if _, err := io.ReadFull(rand.Reader, b[:]); err != nil {
		return uint32(time.Now().UnixNano())
	}
	return binary.BigEndian.Uint32(b[:])
}

func (v *hostVoice) isClosed() bool {
	v.mu.Lock()
	defer v.mu.Unlock()
	return v.closed
}

func (v *hostVoice) recordError(err error) {
	if err == nil {
		return
	}
	msg := err.Error()
	if len(msg) > 240 {
		msg = msg[:240]
	}
	v.mu.Lock()
	v.lastError = msg
	v.mu.Unlock()
}

// start runs the answerer half of the offer/answer exchange and sends the
// answer_sdp through the Direct v3 control session. Candidate events are
// buffered until the answer has been queued so the controller never sees a
// host candidate before the remote description.
func (v *hostVoice) start(offerSDP string) error {
	pc := v.pc
	pc.OnConnectionStateChange(func(s webrtc.PeerConnectionState) {
		v.mu.Lock()
		v.state = s.String()
		v.mu.Unlock()
	})
	pc.OnICEConnectionStateChange(func(s webrtc.ICEConnectionState) {
		v.mu.Lock()
		v.iceState = s.String()
		v.mu.Unlock()
	})
	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil {
			return
		}
		init := c.ToJSON()
		if init.Candidate == "" {
			return
		}
		if strings.Contains(init.Candidate, "typ relay") {
			v.relayCandidates.Add(1)
		} else {
			v.hostCandidates.Add(1)
		}
		args := CandidateArgs{Candidate: init.Candidate}
		if init.SDPMid != nil {
			args.SDPMid = *init.SDPMid
		}
		if init.SDPMLineIndex != nil {
			args.SDPMLineIndex = int(*init.SDPMLineIndex)
		}
		if init.UsernameFragment != nil {
			args.UsernameFragment = *init.UsernameFragment
		}
		v.mu.Lock()
		if v.closed {
			v.mu.Unlock()
			return
		}
		if !v.signalReady {
			if len(v.pendingCandidates) < voiceMaxPendingCands {
				v.pendingCandidates = append(v.pendingCandidates, args)
			}
			v.mu.Unlock()
			return
		}
		v.mu.Unlock()
		v.sendCandidate(args)
	})
	pc.OnTrack(func(track *webrtc.TrackRemote, receiver *webrtc.RTPReceiver) {
		if track == nil {
			return
		}
		if track.Kind() != webrtc.RTPCodecTypeAudio {
			return
		}
		v.remoteTracks.Add(1)
		if receiver != nil {
			go func() {
				for {
					if _, _, err := receiver.ReadRTCP(); err != nil {
						return
					}
				}
			}()
		}
		v.readRemoteTrack(track)
	})

	if err := pc.SetRemoteDescription(webrtc.SessionDescription{Type: webrtc.SDPTypeOffer, SDP: offerSDP}); err != nil {
		return fmt.Errorf("voice set remote offer: %w", err)
	}
	track, err := webrtc.NewTrackLocalStaticRTP(webrtc.RTPCodecCapability{
		MimeType:  webrtc.MimeTypePCMU,
		ClockRate: voiceRTPClockRate,
		Channels:  1,
	}, "tailphone-audio", "tailphone-voice")
	if err != nil {
		return fmt.Errorf("voice create PCMU track: %w", err)
	}
	v.track = track
	if _, err := pc.AddTrack(track); err != nil {
		return fmt.Errorf("voice add PCMU track: %w", err)
	}
	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		return fmt.Errorf("voice create answer: %w", err)
	}
	if err := pc.SetLocalDescription(answer); err != nil {
		return fmt.Errorf("voice set local answer: %w", err)
	}
	env, err := BuildEnvelope(v.mgr.hostID, OpAnswerSDP, SDPArgs{SDP: answer.SDP})
	if err != nil {
		return fmt.Errorf("voice build answer_sdp: %w", err)
	}
	env.SessionID = v.sessionID
	env.Generation = v.generation
	if err := v.mgr.sendToSession(v.sessionID, env); err != nil {
		return fmt.Errorf("send voice answer_sdp: %w", err)
	}
	v.mu.Lock()
	v.signalReady = true
	pending := v.pendingCandidates
	v.pendingCandidates = nil
	v.mu.Unlock()
	for _, c := range pending {
		v.sendCandidate(c)
	}
	return nil
}

func (v *hostVoice) sendCandidate(args CandidateArgs) {
	env, err := BuildEnvelope(v.mgr.hostID, OpCandidate, args)
	if err != nil {
		v.recordError(err)
		return
	}
	env.SessionID = v.sessionID
	env.Generation = v.generation
	if err := v.mgr.sendToSession(v.sessionID, env); err != nil {
		v.recordError(err)
		return
	}
	v.candidatesSent.Add(1)
}

// addCandidate feeds one remote trickle candidate into Pion.
func (v *hostVoice) addCandidate(args CandidateArgs) error {
	v.mu.Lock()
	closed := v.closed
	v.mu.Unlock()
	if closed {
		return errVoiceClosed
	}
	init := webrtc.ICECandidateInit{Candidate: args.Candidate}
	if args.SDPMid != "" {
		mid := args.SDPMid
		init.SDPMid = &mid
	}
	index := uint16(args.SDPMLineIndex)
	init.SDPMLineIndex = &index
	if args.UsernameFragment != "" {
		uf := args.UsernameFragment
		init.UsernameFragment = &uf
	}
	if err := v.pc.AddICECandidate(init); err != nil {
		v.recordError(err)
		return fmt.Errorf("voice add remote candidate: %w", err)
	}
	return nil
}

func (v *hostVoice) pushDownlink(pcm []byte) {
	if len(pcm) != voicePCM16kFrame {
		return
	}
	if v.isClosed() {
		return
	}
	v.downlinkFramesIn.Add(1)
	v.down.push(pcm)
}

// startWriter launches the 20ms PCMU RTP sender. It sends silence when the
// downlink queue is empty so the RTP stream stays alive.
func (v *hostVoice) startWriter() {
	v.writerOnce.Do(func() {
		go v.writeLoop()
	})
}

func (v *hostVoice) writeLoop() {
	ticker := time.NewTicker(voiceFrameDuration)
	defer ticker.Stop()
	silence := voiceSilencePayload()
	for {
		select {
		case <-v.done:
			return
		case <-ticker.C:
			payload := silence
			if frame, ok := v.down.pop(); ok {
				if p, err := downlinkPCMToPCMU(frame); err == nil {
					payload = p
				} else {
					v.recordError(err)
				}
			}
			if v.isClosed() {
				return
			}
			pkt := v.nextRTPPacket(payload)
			if v.track == nil {
				continue
			}
			if err := v.track.WriteRTP(pkt); err != nil {
				v.writeErrors.Add(1)
				v.recordError(err)
				continue
			}
			v.downlinkFramesOut.Add(1)
			v.packetsSent.Add(1)
			v.bytesSent.Add(uint64(len(payload)))
		}
	}
}

// nextRTPPacket builds the next PCMU packet of the downlink stream: PT 0,
// fixed SSRC, sequence number increments by one and timestamp by 160 (20ms at
// 8kHz) per packet. Only the writer goroutine calls it while the voice is live.
func (v *hostVoice) nextRTPPacket(payload []byte) *rtp.Packet {
	pkt := &rtp.Packet{
		Header: rtp.Header{
			Version:        2,
			PayloadType:    0,
			SequenceNumber: v.seq,
			Timestamp:      v.ts,
			SSRC:           v.ssrc,
		},
		Payload: payload,
	}
	v.seq++
	v.ts += voiceSamples8k
	return pkt
}

// readRemoteTrack reads the controller's PCMU RTP and feeds the uplink queue.
func (v *hostVoice) readRemoteTrack(track *webrtc.TrackRemote) {
	// Residual bytes let us emit exact 640-byte 16k frames even if a remote
	// packet carries a payload that is not 160 bytes.
	var residual []byte
	for {
		pkt, _, err := track.ReadRTP()
		if err != nil {
			return
		}
		if pkt == nil || len(pkt.Payload) == 0 {
			continue
		}
		if pkt.PayloadType != 0 {
			v.packetsSkipped.Add(1)
			continue
		}
		v.packetsReceived.Add(1)
		v.bytesReceived.Add(uint64(len(pkt.Payload)))
		pcm := uplinkPCMUToPCM(pkt.Payload)
		residual = append(residual, pcm...)
		for len(residual) >= voicePCM16kFrame {
			frame := make([]byte, voicePCM16kFrame)
			copy(frame, residual[:voicePCM16kFrame])
			residual = residual[voicePCM16kFrame:]
			v.up.push(frame)
			v.uplinkFrames.Add(1)
		}
		if len(residual) == 0 {
			residual = nil
		}
	}
}

func (v *hostVoice) close() {
	v.closeOnce.Do(func() {
		v.mu.Lock()
		v.closed = true
		v.mu.Unlock()
		close(v.done)
		if v.pc != nil {
			_ = v.pc.Close()
		}
		if v.mux != nil {
			_ = v.mux.Close() // also closes the wrapped UDP mux conn
		} else if v.muxConn != nil {
			_ = v.muxConn.Close()
		}
	})
}

// ---------------------------------------------------------------------------
// Diagnostics
// ---------------------------------------------------------------------------

type voiceBytesStatus struct {
	Sent     uint64 `json:"sent"`
	Received uint64 `json:"received"`
}

type voiceSessionStatus struct {
	SessionID         string           `json:"session"`
	Generation        int              `json:"generation"`
	State             string           `json:"state"`
	ICE               string           `json:"ice"`
	Bytes             voiceBytesStatus `json:"bytes"`
	PacketsSent       uint64           `json:"packetsSent"`
	PacketsReceived   uint64           `json:"packetsReceived"`
	PacketsSkipped    uint64           `json:"packetsSkipped"`
	CandidatesSent    uint64           `json:"candidatesSent"`
	DownlinkFramesIn  uint64           `json:"downlinkFramesIn"`
	DownlinkFramesOut uint64           `json:"downlinkFramesOut"`
	Downlink          pcmQueueStats    `json:"downlink"`
	Uplink            pcmQueueStats    `json:"uplink"`
	UplinkFrames      uint64           `json:"uplinkFrames"`
	WriteErrors       uint64           `json:"writeErrors"`
	RemoteTracks      uint64           `json:"remoteTracks"`
	// ICECandidates splits the candidates the host gathered by type. The host is
	// the TURN server, so it is expected to gather host candidates and no relay
	// candidates; a relay candidate here would mean the host is also using a
	// TURN client.
	ICECandidates      uint64 `json:"iceCandidates"`
	ICERelayCandidates uint64 `json:"iceRelayCandidates"`
	ICEHostCandidates  uint64 `json:"iceHostCandidates"`
	SSRC               uint32 `json:"ssrc"`
	PendingCandidates  int    `json:"pendingCandidates"`
	LastError          string `json:"lastError,omitempty"`
}

type hostVoiceStatus struct {
	Listener string `json:"listener"`
	// Top-level state/ice/bytes/session describe the most recent voice (or
	// "idle" when none), for easy diagnostics.
	State      string `json:"state"`
	ICE        string `json:"ice"`
	Session    string `json:"session"`
	Generation int    `json:"generation,omitempty"`
	// ICEPolicy records which side enforces relay-only ICE. It is always
	// "controller-relay": the controller offers relay candidates only, so media
	// always traverses this host's TURN. The host itself gathers host
	// candidates because it *is* the relay, which is why ICEHostCandidates is
	// expected to be non-zero here.
	ICEPolicy string `json:"icePolicy"`
	// Aggregate ICE candidate counters over all live voice sessions, for
	// diagnosing a call that never connects.
	ICERelayCandidates uint64               `json:"iceRelayCandidates"`
	ICEHostCandidates  uint64               `json:"iceHostCandidates"`
	Bytes              voiceBytesStatus     `json:"bytes"`
	Active             int                  `json:"activeVoices"`
	Voices             []voiceSessionStatus `json:"voices"`

	TURNRunning       bool   `json:"turnRunning"`
	TURNURL           string `json:"turnUrl,omitempty"`
	TURNAuthOK        uint64 `json:"turnAuthOk"`
	TURNAuthRejected  uint64 `json:"turnAuthRejected"`
	TURNRelaysActive  int    `json:"turnRelaysActive"`
	TURNRelaysPeak    int64  `json:"turnRelaysPeak"`
	TURNRelaysMade    uint64 `json:"turnRelaysMade"`
	TURNRelaysClosed  uint64 `json:"turnRelaysClosed"`
	TURNQuotaRejected uint64 `json:"turnQuotaRejected"`
	TURNPermOK        uint64 `json:"turnPermissionsGranted"`
	TURNPermDenied    uint64 `json:"turnPermissionsDenied"`
}

func (m *voiceManager) status() hostVoiceStatus {
	turnRunning := false
	turnURL := ""
	m.mu.Lock()
	if m.turnServer != nil {
		turnRunning = true
		turnURL = m.turnURL
	}
	relaysActive := len(m.relayAllocs)
	activeID := m.activeID
	voices := make([]*hostVoice, 0, len(m.voices))
	for _, v := range m.voices {
		voices = append(voices, v)
	}
	m.mu.Unlock()

	st := hostVoiceStatus{
		Listener:          m.handle,
		State:             "idle",
		ICE:               "",
		ICEPolicy:         "controller-relay",
		TURNRunning:       turnRunning,
		TURNURL:           turnURL,
		TURNAuthOK:        m.turnAuthOK.Load(),
		TURNAuthRejected:  m.turnAuthRejected.Load(),
		TURNRelaysActive:  relaysActive,
		TURNRelaysPeak:    m.turnPeakAllocs.Load(),
		TURNRelaysMade:    m.turnAllocCreated.Load(),
		TURNRelaysClosed:  m.turnAllocClosed.Load(),
		TURNQuotaRejected: m.turnQuotaRejected.Load(),
		TURNPermOK:        m.turnPermGranted.Load(),
		TURNPermDenied:    m.turnPermDenied.Load(),
	}
	st.Active = len(voices)
	st.Voices = make([]voiceSessionStatus, 0, len(voices))
	for _, v := range voices {
		v.mu.Lock()
		vs := voiceSessionStatus{
			SessionID:         v.sessionID,
			Generation:        v.generation,
			State:             v.state,
			ICE:               v.iceState,
			PendingCandidates: len(v.pendingCandidates),
			LastError:         v.lastError,
		}
		v.mu.Unlock()
		vs.Bytes = voiceBytesStatus{Sent: v.bytesSent.Load(), Received: v.bytesReceived.Load()}
		vs.PacketsSent = v.packetsSent.Load()
		vs.PacketsReceived = v.packetsReceived.Load()
		vs.PacketsSkipped = v.packetsSkipped.Load()
		vs.CandidatesSent = v.candidatesSent.Load()
		vs.DownlinkFramesIn = v.downlinkFramesIn.Load()
		vs.DownlinkFramesOut = v.downlinkFramesOut.Load()
		vs.Downlink = v.down.stats()
		vs.Uplink = v.up.stats()
		vs.UplinkFrames = v.uplinkFrames.Load()
		vs.WriteErrors = v.writeErrors.Load()
		vs.RemoteTracks = v.remoteTracks.Load()
		vs.ICERelayCandidates = v.relayCandidates.Load()
		vs.ICEHostCandidates = v.hostCandidates.Load()
		vs.ICECandidates = vs.ICERelayCandidates + vs.ICEHostCandidates
		vs.SSRC = v.ssrc
		st.Voices = append(st.Voices, vs)
		st.ICERelayCandidates += vs.ICERelayCandidates
		st.ICEHostCandidates += vs.ICEHostCandidates
		if st.Session == "" || v.sessionID == activeID {
			st.State = vs.State
			st.ICE = vs.ICE
			st.Session = vs.SessionID
			st.Generation = vs.Generation
			st.Bytes = vs.Bytes
		}
	}
	return st
}

// ---------------------------------------------------------------------------
// Public gomobile-facing API (root package)
// ---------------------------------------------------------------------------

func voiceManagerFor(handle string) (*voiceManager, error) {
	bl, _, err := defaultBridge.lookupListener(handle)
	if err != nil {
		return nil, err
	}
	if bl.voice == nil {
		return nil, protoErr(ErrCodeHandlerUnavailable, "voice media is not available on this listener")
	}
	return bl.voice, nil
}

// GetVoiceIceConfig lazily starts the host TURN server on the listener's
// tsnet IPv4 and returns {"url","username","password"}. The credentials are
// fixed for the lifetime of the listener.
func GetVoiceIceConfig(listenerHandle string) (string, error) {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return "", err
	}
	cfg, err := m.ensureTURN()
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(cfg)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// HostVoiceOffer answers an SDP offer from a controller. The answer_sdp and
// trickled host candidates are sent to the session through the control host.
func HostVoiceOffer(listenerHandle, sessionID string, generation int, offerSDP string) error {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return err
	}
	return m.offer(sessionID, generation, offerSDP)
}

// HostVoiceCandidate adds one remote trickle candidate (CandidateArgs JSON).
func HostVoiceCandidate(listenerHandle, sessionID string, generation int, candidateJSON string) error {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return err
	}
	m.mu.Lock()
	v := m.voices[sessionID]
	m.mu.Unlock()
	if v == nil {
		return fieldErr("sessionId", "no voice session %q (offer first)", sessionID)
	}
	if generation > 0 && v.generation != generation {
		return fieldErr("generation", "voice candidate generation %d does not match session generation %d", generation, v.generation)
	}
	var args CandidateArgs
	if err := json.Unmarshal([]byte(candidateJSON), &args); err != nil {
		return fieldErr("candidate", "invalid candidate JSON: %v", err)
	}
	if err := args.validate(); err != nil {
		return err
	}
	return v.addCandidate(args)
}

// HostVoiceRelease closes the WebRTC peer connection and its UDP mux for
// sessionID. It is idempotent.
func HostVoiceRelease(listenerHandle, sessionID string) error {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return err
	}
	return m.release(sessionID)
}

// HostVoiceReleaseAll closes every active voice on the listener but keeps the
// host TURN credentials/config alive for the next call.
func HostVoiceReleaseAll(listenerHandle string) error {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return err
	}
	m.releaseAll()
	return nil
}

// HostVoicePushPCM queues one 640-byte 16k mono PCM16LE downlink frame
// (base64). It is a no-op when no voice session is active.
func HostVoicePushPCM(listenerHandle, pcmBase64 string) error {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return err
	}
	raw, err := base64.StdEncoding.DecodeString(pcmBase64)
	if err != nil {
		raw, err = base64.RawStdEncoding.DecodeString(pcmBase64)
		if err != nil {
			return fieldErr("pcm", "invalid base64 PCM frame")
		}
	}
	if len(raw) != voicePCM16kFrame {
		return errVoiceInvalidFrame
	}
	return m.pushPCM(raw)
}

// HostVoicePullPCM returns up to maxFrames queued uplink frames as base64
// strings separated by newlines. It returns "" when nothing is queued.
func HostVoicePullPCM(listenerHandle string, maxFrames int) (string, error) {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return "", err
	}
	return m.pullPCM(maxFrames), nil
}

// HostVoiceStatus returns a diagnostics JSON document (state/ice/bytes/session
// plus TURN counters). It never includes TURN credentials.
func HostVoiceStatus(listenerHandle string) (string, error) {
	m, err := voiceManagerFor(listenerHandle)
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(m.status())
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// compile-time guarantee that the manager's logger factory satisfies Pion.
var _ logging.LoggerFactory = voiceLoggerFactory()
