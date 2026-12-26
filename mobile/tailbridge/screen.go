package tailbridge

// Host-side remote screen control.
//
// The host runs a dedicated, ticket-authenticated WebSocket endpoint on its
// tsnet node (:8444 by default, never an OS port) that carries the remote
// control media plane:
//
//	host -> controller : 24-byte TPF1 header + JPEG (binary), JSON control text
//	controller -> host : JSON touch/key/text/ping/stop messages
//
// The endpoint is separate from the Direct v3 control plane (:8443) on purpose:
// frames are high volume and must never share the control queue. A ticket is
// minted over the authenticated control channel (op remote_ticket), is bound to
// one paired client, expires after 20s and can be consumed once.
//
// Remote control is disabled on LAN listeners (there is no tailnet identity to
// bind a ticket to) and a listen failure only disables the feature: it must
// never take the control listener down with it.

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
)

const (
	// screenPort is the host's remote screen WebSocket port inside the tsnet
	// netstack. It is not an OS port.
	screenPort = 8444
	// screenWSPath is the only accepted HTTP path on the screen listener.
	screenWSPath = "/screen/v1"
	// screenSubprotocol is the WebSocket subprotocol both sides must agree on.
	screenSubprotocol = "tailphone.screen.v1"
	// screenTicketTTL bounds how long a minted ticket stays usable.
	screenTicketTTL = 20 * time.Second
	// screenMaxTickets caps the number of unused tickets per host.
	screenMaxTickets = 8

	// screenFrameHeaderBytes is the fixed TPF1 header size.
	screenFrameHeaderBytes = 24
	// screenMaxFrameBytes bounds one JPEG payload.
	screenMaxFrameBytes = 512 * 1024
	// screenMaxDimension bounds a frame's reported width/height.
	screenMaxDimension = 32768
	// screenCodecJPEG is the only codec id defined by TPF1.
	screenCodecJPEG = 1
	// screenMaxFps is the advertised capture rate of the MVP.
	screenMaxFps = 4
	// screenWriteTimeout bounds a single WebSocket write. Tailnet paths through
	// system VPNs / DERP can have multi-second RTT and jitter; a 2s deadline
	// turned ordinary packet loss into a full remote-screen disconnect.
	screenWriteTimeout = 15 * time.Second

	// screenMaxUpstreamBytes bounds one controller -> host text message.
	screenMaxUpstreamBytes = 16 * 1024
	// screenInputQueueLimit is the controller input backlog cap.
	screenInputQueueLimit = 64
	// screenMaxTextBytes bounds one injected text run.
	screenMaxTextBytes = 1024
	// screenMaxPollInputs bounds one HostScreenPoll batch.
	screenMaxPollInputs = 256

	// screenIdleTimeout closes a session with no upstream traffic and no
	// published frame.
	screenIdleTimeout = 120 * time.Second
	// screenIdleCheckInterval is how often the idle deadline is evaluated.
	screenIdleCheckInterval = time.Second
)

// H.264 loopback video channel.
//
// The privileged instrumentation process encodes H.264 and serves it on
// 127.0.0.1:<videoPort>. The app process dials that loopback socket and forwards
// every VIDEO packet to the session's controller as a WebSocket binary frame
// whose content is the packet minus its 4 byte size prefix.
const (
	// screenVideoHost is the only address the video client dials.
	screenVideoHost = "127.0.0.1"

	// screenVideoHandshakeBytes is the fixed handshake size: four big endian
	// int32 deviceWidth, deviceHeight, videoWidth, videoHeight.
	screenVideoHandshakeBytes = 16
	// screenVideoTokenBytes is the fixed loopback token size. The host app
	// passes it as a hexadecimal string; it is written raw before the server
	// answers with the handshake.
	screenVideoTokenBytes = 16
	// screenVideoPacketHeaderBytes is the fixed per packet prefix:
	// type(1) flag(1) ptsUs(8). The leading 4 byte size is stripped before the
	// packet is forwarded as a WebSocket binary frame.
	screenVideoPacketHeaderBytes = 10
	// screenVideoMaxPacketBytes bounds one loopback packet; an oversized packet
	// header disconnects the client.
	screenVideoMaxPacketBytes = 4 << 20
	// screenVideoTypeVideo is the only packet type the client forwards.
	screenVideoTypeVideo = 1

	// screenVideoDialTimeout bounds the loopback dial.
	screenVideoDialTimeout = 2 * time.Second
	// screenVideoHandshakeTimeout bounds the token write and the handshake read
	// of one attach attempt.
	screenVideoHandshakeTimeout = 2 * time.Second
	// screenVideoHandshakeWait bounds how long session setup waits for the
	// handshake before publishing a meta frame without H.264 fields (the
	// controller then falls back to JPEG).
	screenVideoHandshakeWait = 2 * time.Second
	// screenVideoMetaWait bounds how long the video client waits for the meta
	// text frame to be flushed before forwarding the first binary frame.
	screenVideoMetaWait = 5 * time.Second
	// screenVideoStopWait bounds teardown waiting for the video goroutine.
	screenVideoStopWait = 2 * time.Second

	// screenCodecH264 is the meta codec id that selects the H.264 path.
	screenCodecH264 = "h264"
	// screenVideoMaxFps and screenVideoBitrate are advertised in the H.264 meta.
	screenVideoMaxFps  = 60
	screenVideoBitrate = 8 << 20
)

// screenFrameMagic is the TPF1 header prefix.
var screenFrameMagic = [4]byte{'T', 'P', 'F', '1'}

// ---------------------------------------------------------------------------
// Frame encoding
// ---------------------------------------------------------------------------

// encodeScreenFrame builds one TPF1 frame. All integers are big endian:
// 0..3 magic, 4..7 width, 8..11 height, 12..13 rotation, 14 codec, 15 flags,
// 16..19 seq, 20..23 tsMs, 24.. JPEG.
func encodeScreenFrame(jpeg []byte, width, height, rotation int, seq uint32, tsMs int64, flags byte) []byte {
	out := make([]byte, screenFrameHeaderBytes+len(jpeg))
	copy(out[0:4], screenFrameMagic[:])
	binary.BigEndian.PutUint32(out[4:8], uint32(width))
	binary.BigEndian.PutUint32(out[8:12], uint32(height))
	binary.BigEndian.PutUint16(out[12:14], uint16(rotation))
	out[14] = screenCodecJPEG
	out[15] = flags
	binary.BigEndian.PutUint32(out[16:20], seq)
	binary.BigEndian.PutUint32(out[20:24], uint32(tsMs))
	copy(out[screenFrameHeaderBytes:], jpeg)
	return out
}

// ---------------------------------------------------------------------------
// Loopback video handshake
// ---------------------------------------------------------------------------

// screenVideoHandshake is the decoded 16 byte loopback handshake.
type screenVideoHandshake struct {
	DeviceWidth  int
	DeviceHeight int
	VideoWidth   int
	VideoHeight  int
}

// parseScreenVideoHandshake decodes the fixed 16 byte handshake. ok is false
// when the buffer is short or any dimension is zero, negative or out of range.
func parseScreenVideoHandshake(raw []byte) (screenVideoHandshake, bool) {
	if len(raw) < screenVideoHandshakeBytes {
		return screenVideoHandshake{}, false
	}
	hs := screenVideoHandshake{
		DeviceWidth:  int(int32(binary.BigEndian.Uint32(raw[0:4]))),
		DeviceHeight: int(int32(binary.BigEndian.Uint32(raw[4:8]))),
		VideoWidth:   int(int32(binary.BigEndian.Uint32(raw[8:12]))),
		VideoHeight:  int(int32(binary.BigEndian.Uint32(raw[12:16]))),
	}
	for _, v := range []int{hs.DeviceWidth, hs.DeviceHeight, hs.VideoWidth, hs.VideoHeight} {
		if v < 1 || v > screenMaxDimension {
			return screenVideoHandshake{}, false
		}
	}
	return hs, true
}

// decodeScreenVideoToken decodes the 16 byte loopback token from its
// hexadecimal form. An empty, non-hex or wrong-length token is rejected before
// any socket is opened.
func decodeScreenVideoToken(token string) ([]byte, error) {
	s := strings.TrimSpace(token)
	if s == "" {
		return nil, fieldErr("token", "token must not be empty")
	}
	raw, err := hex.DecodeString(s)
	if err != nil {
		return nil, fieldErr("token", "token must be hexadecimal")
	}
	if len(raw) != screenVideoTokenBytes {
		return nil, fieldErr("token", "token must decode to %d bytes", screenVideoTokenBytes)
	}
	return raw, nil
}

// probeScreenVideo dials the loopback video server, sends the token and reads
// the 16 byte handshake. code is a short reason code for diagnostics and for
// the JPEG fallback message. On success the connection is left without a
// deadline and is owned by the caller.
func probeScreenVideo(port int, token []byte) (net.Conn, screenVideoHandshake, string, error) {
	dialCtx, cancel := context.WithTimeout(context.Background(), screenVideoDialTimeout)
	defer cancel()
	dialer := net.Dialer{Timeout: screenVideoDialTimeout}
	conn, err := dialer.DialContext(dialCtx, "tcp", net.JoinHostPort(screenVideoHost, strconv.Itoa(port)))
	if err != nil {
		return nil, screenVideoHandshake{}, "dial_failed", fmt.Errorf("dial %s:%d: %w", screenVideoHost, port, err)
	}
	if err := conn.SetWriteDeadline(time.Now().Add(screenVideoHandshakeTimeout)); err != nil {
		_ = conn.Close()
		return nil, screenVideoHandshake{}, "token_write_failed", err
	}
	if _, err := conn.Write(token); err != nil {
		_ = conn.Close()
		return nil, screenVideoHandshake{}, "token_write_failed", fmt.Errorf("write token: %w", err)
	}
	if err := conn.SetReadDeadline(time.Now().Add(screenVideoHandshakeTimeout)); err != nil {
		_ = conn.Close()
		return nil, screenVideoHandshake{}, "handshake_failed", err
	}
	var raw [screenVideoHandshakeBytes]byte
	if _, err := io.ReadFull(conn, raw[:]); err != nil {
		_ = conn.Close()
		return nil, screenVideoHandshake{}, "handshake_failed", fmt.Errorf("read handshake: %w", err)
	}
	hs, ok := parseScreenVideoHandshake(raw[:])
	if !ok {
		_ = conn.Close()
		return nil, screenVideoHandshake{}, "handshake_invalid", fmt.Errorf("invalid video dimensions")
	}
	_ = conn.SetDeadline(time.Time{})
	return conn, hs, "", nil
}

// ---------------------------------------------------------------------------
// Latest-frame slot (cap 1: a new frame always replaces the pending one)
// ---------------------------------------------------------------------------

type screenFrameSlot struct {
	mu      sync.Mutex
	frame   []byte
	dropped uint64
	notify  chan struct{}
}

func newScreenFrameSlot() *screenFrameSlot {
	return &screenFrameSlot{notify: make(chan struct{}, 1)}
}

// put stores frame, replacing any pending frame. It never blocks and reports
// whether it replaced (dropped) a pending frame.
func (q *screenFrameSlot) put(frame []byte) bool {
	q.mu.Lock()
	dropped := q.frame != nil
	if dropped {
		q.dropped++
	}
	q.frame = frame
	q.mu.Unlock()
	select {
	case q.notify <- struct{}{}:
	default:
	}
	return dropped
}

// take removes and returns the pending frame, or nil.
func (q *screenFrameSlot) take() []byte {
	q.mu.Lock()
	frame := q.frame
	q.frame = nil
	q.mu.Unlock()
	return frame
}

func (q *screenFrameSlot) droppedFrames() uint64 {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.dropped
}

// ---------------------------------------------------------------------------
// Controller input queue (cap 64, consecutive moves of one pointer coalesce)
// ---------------------------------------------------------------------------

type screenInput struct {
	raw       json.RawMessage
	coalesce  bool
	pointerID int
}

type screenInputQueue struct {
	mu      sync.Mutex
	items   []screenInput
	limit   int
	dropped uint64
}

func newScreenInputQueue(limit int) *screenInputQueue {
	if limit < 1 {
		limit = 1
	}
	return &screenInputQueue{limit: limit}
}

// push appends one validated upstream message. A touch move coalesces with an
// immediately preceding move of the same pointer; down/up/cancel never
// coalesce. When the queue is full the oldest input is dropped so a slow host
// cannot replay stale gestures.
func (q *screenInputQueue) push(raw json.RawMessage, coalesce bool, pointerID int) {
	cp := append(json.RawMessage(nil), raw...)
	q.mu.Lock()
	defer q.mu.Unlock()
	if coalesce && len(q.items) > 0 {
		tail := q.items[len(q.items)-1]
		if tail.coalesce && tail.pointerID == pointerID {
			q.items[len(q.items)-1] = screenInput{raw: cp, coalesce: true, pointerID: pointerID}
			return
		}
	}
	if len(q.items) >= q.limit {
		q.items = q.items[1:]
		q.dropped++
	}
	q.items = append(q.items, screenInput{raw: cp, coalesce: coalesce, pointerID: pointerID})
}

// pop removes and returns up to max raw messages.
func (q *screenInputQueue) pop(max int) []json.RawMessage {
	if max < 1 {
		max = 1
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.items) == 0 {
		return []json.RawMessage{}
	}
	if max > len(q.items) {
		max = len(q.items)
	}
	out := make([]json.RawMessage, 0, max)
	for _, it := range q.items[:max] {
		out = append(out, it.raw)
	}
	q.items = append([]screenInput(nil), q.items[max:]...)
	return out
}

func (q *screenInputQueue) len() int {
	q.mu.Lock()
	defer q.mu.Unlock()
	return len(q.items)
}

func (q *screenInputQueue) droppedInputs() uint64 {
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.dropped
}

// ---------------------------------------------------------------------------
// Wire messages (host -> controller text)
// ---------------------------------------------------------------------------

type screenMetaMessage struct {
	T        string `json:"t"`
	V        int    `json:"v"`
	Session  string `json:"session"`
	Width    int    `json:"width"`
	Height   int    `json:"height"`
	Rotation int    `json:"rotation"`
	Locked   bool   `json:"locked"`
	MaxFps   int    `json:"maxFps"`

	// H.264 fields are present only while a loopback video channel is attached.
	// A controller that sees no codec field falls back to the JPEG path.
	Codec        string `json:"codec,omitempty"`
	VideoWidth   int    `json:"videoWidth,omitempty"`
	VideoHeight  int    `json:"videoHeight,omitempty"`
	DeviceWidth  int    `json:"deviceWidth,omitempty"`
	DeviceHeight int    `json:"deviceHeight,omitempty"`
	Bitrate      int    `json:"bitrate,omitempty"`
}

type screenStateMessage struct {
	T      string `json:"t"`
	Locked bool   `json:"locked"`
}

type screenPongMessage struct {
	T  string `json:"t"`
	Ts int64  `json:"ts"`
}

type screenErrorMessage struct {
	T       string `json:"t"`
	Code    string `json:"code"`
	Message string `json:"message"`
}

type screenByeMessage struct {
	T      string `json:"t"`
	Reason string `json:"reason"`
}

// screenVideoMessage tells the controller to leave the H.264 path. It is sent
// when the loopback client fails after a successful attach, so the controller
// switches back to the JPEG frames the host app keeps publishing.
type screenVideoMessage struct {
	T      string `json:"t"`
	Codec  string `json:"codec"`
	Reason string `json:"reason,omitempty"`
}

// screenPollResult is the HostScreenPoll JSON document.
type screenPollResult struct {
	Active bool              `json:"active"`
	Locked bool              `json:"locked"`
	Inputs []json.RawMessage `json:"inputs"`
	// Keyframe is set once per controller keyframe request and is consumed by
	// the poll, so the host app asks its encoder for a sync frame exactly once.
	Keyframe bool `json:"keyframe,omitempty"`
	// VideoFailed is set once when the H.264 loopback client failed mid-session
	// and is consumed by the poll, so the host app resumes JPEG capture exactly
	// once.
	VideoFailed bool `json:"videoFailed,omitempty"`
}

// ---------------------------------------------------------------------------
// Upstream (controller -> host) message parsing
// ---------------------------------------------------------------------------

type screenTouchArgs struct {
	T        string   `json:"t"`
	Action   string   `json:"action"`
	ID       *int     `json:"id,omitempty"`
	X        *float64 `json:"x,omitempty"`
	Y        *float64 `json:"y,omitempty"`
	Pressure *float64 `json:"pressure,omitempty"`
}

type screenKeyArgs struct {
	T   string `json:"t"`
	Key string `json:"key"`
}

type screenTextArgs struct {
	T    string `json:"t"`
	Text string `json:"text"`
}

type screenPingArgs struct {
	T  string `json:"t"`
	Ts *int64 `json:"ts,omitempty"`
}

type screenStopArgs struct {
	T string `json:"t"`
}

type screenKeyframeArgs struct {
	T string `json:"t"`
}

// screenUpstreamKind is the outcome of parsing one controller message.
type screenUpstreamKind int

const (
	screenUpstreamInput screenUpstreamKind = iota
	screenUpstreamPing
	screenUpstreamStop
	screenUpstreamKeyframe
)

// screenUpstreamResult carries the validated message plus its coalescing key.
type screenUpstreamResult struct {
	kind      screenUpstreamKind
	raw       json.RawMessage
	coalesce  bool
	pointerID int
	pingTs    int64
}

var screenValidKeys = map[string]bool{
	"back": true, "home": true, "recents": true, "enter": true,
	"del": true, "volume_up": true, "volume_down": true,
}

var screenValidTouchActions = map[string]bool{
	"down": true, "move": true, "up": true, "cancel": true,
}

// parseScreenUpstream strictly validates one controller message. Unknown
// types, unknown fields, out of range values and oversized text are rejected.
func parseScreenUpstream(data []byte) (screenUpstreamResult, error) {
	var probe struct {
		T string `json:"t"`
	}
	// The probe only reads the discriminator: each concrete type below is then
	// decoded strictly, so unknown fields are still rejected per type.
	if err := json.Unmarshal(data, &probe); err != nil {
		return screenUpstreamResult{}, err
	}
	switch probe.T {
	case "touch":
		var a screenTouchArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		if !screenValidTouchActions[a.Action] {
			return screenUpstreamResult{}, fieldErr("action", "action must be down, move, up or cancel")
		}
		id := 0
		if a.ID != nil {
			id = *a.ID
		}
		if id < 0 || id > 9 {
			return screenUpstreamResult{}, fieldErr("id", "id must be 0..9")
		}
		if a.X == nil || a.Y == nil {
			return screenUpstreamResult{}, fieldErr("x", "x and y are required for touch")
		}
		if *a.X < 0 || *a.X > 1 || *a.Y < 0 || *a.Y > 1 {
			return screenUpstreamResult{}, fieldErr("x", "x and y must be within 0..1")
		}
		if a.Pressure != nil && (*a.Pressure < 0 || *a.Pressure > 1) {
			return screenUpstreamResult{}, fieldErr("pressure", "pressure must be within 0..1")
		}
		return screenUpstreamResult{
			kind:      screenUpstreamInput,
			raw:       append(json.RawMessage(nil), data...),
			coalesce:  a.Action == "move",
			pointerID: id,
		}, nil
	case "key":
		var a screenKeyArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		if !screenValidKeys[a.Key] {
			return screenUpstreamResult{}, fieldErr("key", "unknown key %q", a.Key)
		}
		return screenUpstreamResult{kind: screenUpstreamInput, raw: append(json.RawMessage(nil), data...), pointerID: -1}, nil
	case "text":
		var a screenTextArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		if len(a.Text) > screenMaxTextBytes {
			return screenUpstreamResult{}, fieldErr("text", "text must be at most %d bytes", screenMaxTextBytes)
		}
		if !plainText(a.Text, true) {
			return screenUpstreamResult{}, fieldErr("text", "text must be printable")
		}
		return screenUpstreamResult{kind: screenUpstreamInput, raw: append(json.RawMessage(nil), data...), pointerID: -1}, nil
	case "ping":
		var a screenPingArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		ts := int64(0)
		if a.Ts != nil {
			ts = *a.Ts
		}
		return screenUpstreamResult{kind: screenUpstreamPing, pingTs: ts}, nil
	case "stop":
		var a screenStopArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		return screenUpstreamResult{kind: screenUpstreamStop}, nil
	case "keyframe":
		var a screenKeyframeArgs
		if err := unmarshalStrict(data, &a); err != nil {
			return screenUpstreamResult{}, err
		}
		return screenUpstreamResult{kind: screenUpstreamKeyframe}, nil
	default:
		return screenUpstreamResult{}, fieldErr("t", "unknown message type %q", probe.T)
	}
}

// ---------------------------------------------------------------------------
// Ticket store
// ---------------------------------------------------------------------------

type screenTicket struct {
	value            string
	clientID         string
	controlSessionID string
	issuedAt         time.Time
	expiresAt        time.Time
	used             bool
}

// ---------------------------------------------------------------------------
// Session
// ---------------------------------------------------------------------------

type screenSession struct {
	srv              *screenServer
	conn             *websocket.Conn
	id               uint64
	clientID         string
	controlSessionID string
	remoteAddr       string

	frames *screenFrameSlot
	inputs *screenInputQueue

	// videoFrames carries H.264 packets (loopback payload minus the 4 byte
	// size) to the single writer goroutine. It uses the same latest-only
	// policy as frames so a slow controller never accumulates a backlog.
	videoFrames *screenFrameSlot

	seq          atomic.Uint32
	lastActivity atomic.Int64

	metaMu                  sync.Mutex
	width, height, rotation int
	videoHS                 screenVideoHandshake
	videoHSOK               bool

	textCh chan []byte
	done   chan struct{}
	ctx    context.Context
	cancel context.CancelFunc

	// metaGate is closed by the writer once the next queued text frame (the
	// session meta) reached the wire, so the video client can never emit a
	// binary frame before the controller knows the codec.
	metaGateMu sync.Mutex
	metaGate   chan struct{}
	metaQueued atomic.Bool

	videoMu   sync.Mutex
	video     *screenVideoClient
	videoDone chan struct{}

	keyframePending atomic.Bool
	videoMetaSent   atomic.Bool

	finalMu sync.Mutex
	final   []byte

	shutdownOnce sync.Once
	reason       atomic.Value // string
	writerDone   chan struct{}
}

func newScreenSession(srv *screenServer, conn *websocket.Conn, id uint64, clientID, controlSessionID, remoteAddr string) *screenSession {
	ctx, cancel := context.WithCancel(context.Background())
	s := &screenSession{
		srv:              srv,
		conn:             conn,
		id:               id,
		clientID:         clientID,
		controlSessionID: controlSessionID,
		remoteAddr:       remoteAddr,
		frames:           newScreenFrameSlot(),
		videoFrames:      newScreenFrameSlot(),
		inputs:           newScreenInputQueue(screenInputQueueLimit),
		textCh:           make(chan []byte, 8),
		done:             make(chan struct{}),
		ctx:              ctx,
		cancel:           cancel,
		metaGate:         make(chan struct{}),
		writerDone:       make(chan struct{}),
	}
	s.lastActivity.Store(time.Now().UnixNano())
	return s
}

func (s *screenSession) nextSeq() uint32 { return s.seq.Add(1) }

func (s *screenSession) touch() { s.lastActivity.Store(time.Now().UnixNano()) }

func (s *screenSession) shutdownReason() string {
	if v, ok := s.reason.Load().(string); ok && v != "" {
		return v
	}
	return "closed"
}

// shutdown ends the session exactly once. It unblocks the read loop but leaves
// the connection open so the writer can flush the bye message first.
func (s *screenSession) shutdown(reason string) {
	if reason == "" {
		reason = "closed"
	}
	s.shutdownOnce.Do(func() {
		s.reason.Store(reason)
		close(s.done)
		s.cancel()
	})
	// The video client is bound to the session lifetime: stopping it is
	// idempotent and non-blocking (it cancels the dial and closes the socket).
	s.stopVideo()
}

func (s *screenSession) sendText(v any) {
	raw, err := json.Marshal(v)
	if err != nil {
		return
	}
	select {
	case s.textCh <- raw:
	default:
		select {
		case <-s.textCh:
		default:
		}
		select {
		case s.textCh <- raw:
		default:
		}
	}
}

func (s *screenSession) metaMessage() screenMetaMessage {
	s.metaMu.Lock()
	width, height, rotation := s.width, s.height, s.rotation
	hs, hasHS := s.videoHS, s.videoHSOK
	s.metaMu.Unlock()
	session := s.controlSessionID
	if session == "" {
		session = fmt.Sprintf("screen-%d", s.id)
	}
	m := screenMetaMessage{
		T:        "meta",
		V:        1,
		Session:  session,
		Width:    width,
		Height:   height,
		Rotation: rotation,
		Locked:   s.srv.locked.Load(),
		MaxFps:   screenMaxFps,
	}
	if _, attached := s.srv.videoAttachPort(); attached {
		m.Codec = screenCodecH264
		m.MaxFps = screenVideoMaxFps
		m.Bitrate = screenVideoBitrate
		if hasHS {
			m.VideoWidth = hs.VideoWidth
			m.VideoHeight = hs.VideoHeight
			m.DeviceWidth = hs.DeviceWidth
			m.DeviceHeight = hs.DeviceHeight
			s.videoMetaSent.Store(true)
		}
	}
	return m
}

func (s *screenSession) sendMeta() {
	s.metaQueued.Store(true)
	s.sendText(s.metaMessage())
}

// beginMetaFlush returns a channel that closes once the next text frame of the
// session reaches the wire. The video client arms it before the meta is queued.
func (s *screenSession) beginMetaFlush() chan struct{} {
	s.metaGateMu.Lock()
	defer s.metaGateMu.Unlock()
	if s.metaGate == nil {
		s.metaGate = make(chan struct{})
	}
	return s.metaGate
}

// markMetaFlushed closes the armed meta gate. It is idempotent.
func (s *screenSession) markMetaFlushed() {
	s.metaGateMu.Lock()
	if s.metaGate != nil {
		close(s.metaGate)
		s.metaGate = nil
	}
	s.metaGateMu.Unlock()
}

func (s *screenSession) writeMessage(typ websocket.MessageType, payload []byte) error {
	wctx, cancel := context.WithTimeout(context.Background(), screenWriteTimeout)
	defer cancel()
	return s.conn.Write(wctx, typ, payload)
}

func (s *screenSession) writeLoop() {
	defer close(s.writerDone)
	for {
		select {
		case <-s.done:
			s.flushFinal()
			s.flushBye()
			return
		case <-s.frames.notify:
			frame := s.frames.take()
			if len(frame) == 0 {
				continue
			}
			if err := s.writeMessage(websocket.MessageBinary, frame); err != nil {
				s.shutdown("write_error")
				s.flushFinal()
				s.flushBye()
				return
			}
		case msg := <-s.textCh:
			err := s.writeMessage(websocket.MessageText, msg)
			s.markMetaFlushed()
			if err != nil {
				s.shutdown("write_error")
				s.flushFinal()
				s.flushBye()
				return
			}
		case <-s.videoFrames.notify:
			frame := s.videoFrames.take()
			if len(frame) == 0 {
				continue
			}
			if err := s.writeMessage(websocket.MessageBinary, frame); err != nil {
				s.shutdown("write_error")
				s.flushFinal()
				s.flushBye()
				return
			}
		}
	}
}

// flushFinal delivers the last advisory message (a protocol error) before the
// bye, so a rejected input is always explained to the controller.
func (s *screenSession) flushFinal() {
	s.finalMu.Lock()
	final := s.final
	s.final = nil
	s.finalMu.Unlock()
	if len(final) == 0 {
		return
	}
	_ = s.writeMessage(websocket.MessageText, final)
}

// flushBye is the last write of a session. It always runs on the writer
// goroutine so no two goroutines write to the connection concurrently.
func (s *screenSession) flushBye() {
	raw, err := json.Marshal(screenByeMessage{T: "bye", Reason: s.shutdownReason()})
	if err != nil {
		return
	}
	_ = s.writeMessage(websocket.MessageText, raw)
}

func (s *screenSession) idleLoop() {
	ticker := time.NewTicker(screenIdleCheckInterval)
	defer ticker.Stop()
	timeout := screenIdleTimeout
	for {
		select {
		case <-s.done:
			return
		case <-ticker.C:
			last := time.Unix(0, s.lastActivity.Load())
			if time.Since(last) > timeout {
				s.shutdown("idle_timeout")
				return
			}
		}
	}
}

// protocolError reports a rejected upstream message and ends the session. The
// policy is deliberately uniform: one bad message closes the screen channel.
func (s *screenSession) protocolError(code, message string) {
	if raw, err := json.Marshal(screenErrorMessage{T: "error", Code: code, Message: message}); err == nil {
		s.finalMu.Lock()
		s.final = raw
		s.finalMu.Unlock()
	}
	s.shutdown("protocol_error")
}

func (s *screenSession) readLoop() {
	// A reader that stops on its own (client close, transport error) must still
	// end the session; shutdown is idempotent so an earlier reason wins.
	defer s.shutdown("client_closed")
	s.conn.SetReadLimit(int64(screenMaxUpstreamBytes))
	for {
		// The read context is deliberately non-cancellable: coder/websocket
		// closes the whole connection when a Read context is cancelled, which
		// would drop the bye message. Teardown instead closes the connection
		// after the writer flushed.
		typ, data, err := s.conn.Read(context.Background())
		if err != nil {
			return
		}
		s.touch()
		if typ != websocket.MessageText {
			s.protocolError("invalid_input", "only text frames are accepted")
			return
		}
		res, err := parseScreenUpstream(data)
		if err != nil {
			s.protocolError("invalid_input", err.Error())
			return
		}
		switch res.kind {
		case screenUpstreamPing:
			ts := res.pingTs
			if ts == 0 {
				ts = time.Now().UnixMilli()
			}
			s.sendText(screenPongMessage{T: "pong", Ts: ts})
		case screenUpstreamStop:
			s.shutdown("client_stop")
			return
		case screenUpstreamKeyframe:
			// The controller asked for a sync frame. The host app learns about
			// it through HostScreenPoll (keyframe=true) and drives its encoder.
			s.requestKeyFrame()
		default:
			s.inputs.push(res.raw, res.coalesce, res.pointerID)
		}
	}
}

// requestKeyFrame records a pending keyframe request for the next poll.
func (s *screenSession) requestKeyFrame() { s.keyframePending.Store(true) }

// ---------------------------------------------------------------------------
// Server
// ---------------------------------------------------------------------------

// screenServer owns the per-listener remote screen endpoint.
type screenServer struct {
	bl *bridgeListener
	bn *bridgeNode

	// clients optionally injects the paired-client store; nil means the store
	// of the listener's control host.
	clients pairedClientStore

	mu            sync.Mutex
	ln            net.Listener
	enabled       bool
	started       bool
	startErr      string
	closed        bool
	session       *screenSession
	pending       bool
	nextSessionID uint64
	tickets       map[string]*screenTicket
	acceptDone    chan struct{}
	connWg        sync.WaitGroup

	// videoMu guards the H.264 loopback attachment and its diagnostics. It is
	// separate from mu so the video client never contends on the ticket lock.
	videoMu sync.Mutex
	video   screenVideoState

	// videoBindMu serializes attachment changes with session binding, so one
	// verified loopback connection is handed to exactly one video client.
	videoBindMu sync.Mutex

	// videoFailed arms the one-shot poll flag for a mid-session video failure.
	videoFailed atomic.Bool

	locked atomic.Bool
	ready  atomic.Bool
}

func newScreenServer(bl *bridgeListener, bn *bridgeNode) *screenServer {
	return &screenServer{
		bl:         bl,
		bn:         bn,
		tickets:    make(map[string]*screenTicket),
		acceptDone: make(chan struct{}),
	}
}

func (s *screenServer) now() time.Time {
	return time.Now()
}

// screenEnabled reports whether the screen WebSocket listener is running.
func (s *screenServer) screenEnabled() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.enabled && !s.closed
}

// start brings up the screen listener. A failure only disables remote screen:
// the Direct v3 control plane on :8443 is never affected.
func (s *screenServer) start() {
	s.mu.Lock()
	if s.started || s.closed {
		s.mu.Unlock()
		return
	}
	s.started = true
	if s.bl != nil && s.bl.transport == TransportLAN {
		s.startErr = "remote screen is disabled on LAN listeners"
		s.mu.Unlock()
		return
	}
	s.mu.Unlock()

	if s.bn == nil || s.bn.node == nil {
		s.mu.Lock()
		s.startErr = "no tsnet node for the screen listener"
		s.mu.Unlock()
		return
	}
	ln, err := s.bn.node.Listen("tcp4", ":"+strconv.Itoa(screenPort))
	if err != nil {
		s.mu.Lock()
		s.startErr = err.Error()
		s.mu.Unlock()
		return
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		_ = ln.Close()
		return
	}
	s.ln = ln
	s.enabled = true
	s.mu.Unlock()
	go s.acceptLoop(ln)
}

func (s *screenServer) acceptLoop(ln net.Listener) {
	defer close(s.acceptDone)
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		s.connWg.Add(1)
		go func(c net.Conn) {
			defer s.connWg.Done()
			s.serveConn(c)
		}(c)
	}
}

// close stops the listener and the active session. It is idempotent.
func (s *screenServer) close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	s.enabled = false
	ln := s.ln
	sess := s.session
	s.mu.Unlock()
	if sess != nil {
		sess.shutdown("host_closed")
	}
	s.detachVideo()
	if ln != nil {
		_ = ln.Close()
	}
	if s.started {
		select {
		case <-s.acceptDone:
		case <-time.After(2 * time.Second):
		}
	}
}

// listenPort is the port advertised in a minted ticket.
func (s *screenServer) listenPort() int {
	s.mu.Lock()
	ln := s.ln
	s.mu.Unlock()
	if ln != nil {
		if _, port, err := net.SplitHostPort(ln.Addr().String()); err == nil {
			if n, err := strconv.Atoi(port); err == nil && n > 0 {
				return n
			}
		}
	}
	return screenPort
}

// mintTicket creates a fresh one-time ticket bound to clientID. A new ticket
// replaces the client's previous unused ticket; at most maxTickets unused
// tickets are retained per host. The value is never logged.
func (s *screenServer) mintTicket(clientID, controlSessionID string) RemoteTicketData {
	if clientID == "" {
		return RemoteTicketData{}
	}
	port := s.listenPort()
	var raw [32]byte
	if _, err := io.ReadFull(rand.Reader, raw[:]); err != nil {
		return RemoteTicketData{}
	}
	value := base64.RawURLEncoding.EncodeToString(raw[:])
	now := s.now()
	expiresAt := now.Add(screenTicketTTL)
	max := screenMaxTickets

	s.mu.Lock()
	if s.tickets == nil {
		s.tickets = make(map[string]*screenTicket)
	}
	for k, t := range s.tickets {
		if t.clientID == clientID && !t.used {
			delete(s.tickets, k)
			continue
		}
		if t.used || !now.Before(t.expiresAt) {
			delete(s.tickets, k)
		}
	}
	for len(s.tickets) >= max {
		var oldest *screenTicket
		for _, t := range s.tickets {
			if oldest == nil || t.issuedAt.Before(oldest.issuedAt) {
				oldest = t
			}
		}
		if oldest == nil {
			break
		}
		delete(s.tickets, oldest.value)
	}
	s.tickets[value] = &screenTicket{
		value:            value,
		clientID:         clientID,
		controlSessionID: controlSessionID,
		issuedAt:         now,
		expiresAt:        expiresAt,
	}
	s.mu.Unlock()

	return RemoteTicketData{
		Ticket:    value,
		Port:      port,
		Path:      screenWSPath,
		ExpiresAt: expiresAt.UnixMilli(),
	}
}

// admitTicket performs the full upgrade admission: ticket, client binding and
// the single-session rule, atomically. It returns an HTTP status and reason on
// rejection.
//
// peerClientID is the client id resolved from the peer's tailnet identity. It
// is empty when the transport cannot provide one (the system-tailnet transport
// authorizes controllers by device key, exactly like the control plane); in
// that case the ticket's own client binding is the whole authorization. On the
// real tailnet transport the caller rejects an unresolvable peer before this
// point, so a non-empty mismatch here always means a stolen ticket.
func (s *screenServer) admitTicket(value, peerClientID string) (string, string, int, string) {
	now := s.now()
	s.mu.Lock()
	defer s.mu.Unlock()
	t := s.tickets[value]
	if t == nil {
		return "", "", http.StatusUnauthorized, "invalid ticket"
	}
	if t.used {
		return "", "", http.StatusUnauthorized, "ticket already used"
	}
	if !now.Before(t.expiresAt) {
		return "", "", http.StatusUnauthorized, "ticket expired"
	}
	if peerClientID != "" && peerClientID != t.clientID {
		return "", "", http.StatusForbidden, "ticket was issued to a different client"
	}
	if s.pending || (s.session != nil && s.session.clientID != t.clientID) {
		return "", "", http.StatusConflict, "screen_busy"
	}
	t.used = true
	s.pending = true
	return t.clientID, t.controlSessionID, 0, ""
}

func (s *screenServer) releasePending() {
	s.mu.Lock()
	s.pending = false
	s.mu.Unlock()
}

func (s *screenServer) installSession(sess *screenSession) *screenSession {
	s.mu.Lock()
	old := s.session
	s.session = sess
	s.pending = false
	s.mu.Unlock()
	return old
}

func (s *screenServer) removeSession(sess *screenSession) {
	s.mu.Lock()
	if s.session == sess {
		s.session = nil
	}
	s.mu.Unlock()
}

func (s *screenServer) activeSession() *screenSession {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.session
}

// stop ends the active session with reason.
func (s *screenServer) stop(reason string) {
	sess := s.activeSession()
	if sess == nil {
		return
	}
	sess.shutdown(screenReason(reason))
}

// stopForClient ends the active session only when clientID owns it.
func (s *screenServer) stopForClient(clientID, reason string) {
	sess := s.activeSession()
	if sess == nil || sess.clientID != clientID {
		return
	}
	sess.shutdown(screenReason(reason))
}

// screenReason keeps a bye reason short, printable and machine readable.
func screenReason(reason string) string {
	reason = strings.TrimSpace(reason)
	if reason == "" {
		return "host_stop"
	}
	if len(reason) > 64 {
		reason = reason[:64]
	}
	for i := 0; i < len(reason); i++ {
		c := reason[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.' {
			continue
		}
		return "host_stop"
	}
	return reason
}

// ---------------------------------------------------------------------------
// HTTP / WebSocket upgrade
// ---------------------------------------------------------------------------

func (s *screenServer) serveConn(raw net.Conn) {
	defer raw.Close()
	_ = raw.SetDeadline(time.Now().Add(20 * time.Second))
	l := newSingleConnListener(raw)
	srv := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			s.handleHTTP(w, r, raw, l)
		}),
		ReadHeaderTimeout: 10 * time.Second,
	}
	srv.SetKeepAlivesEnabled(false)
	srv.ConnState = func(c net.Conn, st http.ConnState) {
		if st == http.StateClosed {
			_ = l.Close()
		}
	}
	_ = srv.Serve(l)
	_ = srv.Close()
}

func (s *screenServer) handleHTTP(w http.ResponseWriter, r *http.Request, raw net.Conn, l *singleConnListener) {
	if r.URL.Path != screenWSPath {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	if !screenOffersSubprotocol(r) {
		http.Error(w, "subprotocol "+screenSubprotocol+" required", http.StatusForbidden)
		return
	}
	ticket := screenBearerToken(r.Header.Get("Authorization"))
	if ticket == "" {
		http.Error(w, "unauthorized", http.StatusUnauthorized)
		return
	}
	// The real tailnet transport resolves the peer to a paired client and
	// requires the ticket to be bound to it. The system-tailnet transport has
	// no trustworthy WhoIs (see startListener), so there the ticket alone
	// authorizes the connection.
	peerClientID := ""
	if s.requiresPeerIdentity() {
		peerClientID = s.peerClientID(raw.RemoteAddr().String())
		if peerClientID == "" {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
	}
	clientID, controlSessionID, status, reason := s.admitTicket(ticket, peerClientID)
	if status != 0 {
		http.Error(w, reason, status)
		return
	}
	ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		Subprotocols: []string{screenSubprotocol},
		// Authorization is the bearer ticket plus the tailnet peer identity,
		// not cookies or browser origins.
		InsecureSkipVerify: true,
		CompressionMode:    websocket.CompressionDisabled,
	})
	if err != nil {
		s.releasePending()
		return
	}
	if ws.Subprotocol() != screenSubprotocol {
		s.releasePending()
		_ = ws.Close(websocket.StatusPolicyViolation, "subprotocol required")
		return
	}
	defer l.Close()
	_ = raw.SetDeadline(time.Time{})
	s.runSession(ws, clientID, controlSessionID, r.RemoteAddr)
}

// runSession owns one accepted screen connection until it ends.
func (s *screenServer) runSession(ws *websocket.Conn, clientID, controlSessionID, remoteAddr string) {
	s.mu.Lock()
	s.nextSessionID++
	id := s.nextSessionID
	s.mu.Unlock()
	sess := newScreenSession(s, ws, id, clientID, controlSessionID, remoteAddr)
	old := s.installSession(sess)
	if old != nil {
		old.shutdown("replaced")
	}
	go sess.writeLoop()
	go sess.idleLoop()
	go sess.readLoop()
	// Bring up the H.264 video path before the first meta frame: the controller
	// decides between the native video view and the JPEG fallback from it.
	if vc := s.bindSessionVideo(sess); vc != nil {
		vc.awaitHandshake(screenVideoHandshakeWait)
	}
	sess.sendMeta()
	// Wait for any shutdown trigger, let the writer flush bye/error, then close
	// the WebSocket so the reader unblocks.
	<-sess.done
	sess.stopVideo()
	<-sess.writerDone
	sess.waitVideo(screenVideoStopWait)
	// The session is over as soon as the bye is flushed: release the slot
	// before the (bounded) close handshake so a new controller is not blocked
	// by a peer that never answers the close frame.
	s.removeSession(sess)
	_ = ws.Close(websocket.StatusNormalClosure, "closed")
}

func screenOffersSubprotocol(r *http.Request) bool {
	for _, part := range strings.Split(r.Header.Get("Sec-WebSocket-Protocol"), ",") {
		if strings.TrimSpace(part) == screenSubprotocol {
			return true
		}
	}
	return false
}

func screenBearerToken(header string) string {
	const prefix = "bearer "
	h := strings.TrimSpace(header)
	if len(h) <= len(prefix) || !strings.EqualFold(h[:len(prefix)], prefix) {
		return ""
	}
	token := strings.TrimSpace(h[len(prefix):])
	if !screenTicketRe.MatchString(token) {
		return ""
	}
	return token
}

// peerClientID resolves the connecting peer to a paired client id. A tailnet
// peer is mapped through WhoIs + the paired client store; the ticket is bound
// to exactly that client.
func (s *screenServer) peerClientID(remoteAddr string) string {
	if s.bn == nil || s.bn.node == nil {
		return ""
	}
	store := s.clientStore()
	if store == nil {
		return ""
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	peer, err := s.bn.node.WhoIs(ctx, remoteAddr)
	if err != nil || peer.NodeID == "" {
		return ""
	}
	list, err := store.List()
	if err != nil {
		return ""
	}
	for _, c := range list {
		if c.NodeID == peer.NodeID {
			return c.ClientID
		}
	}
	return ""
}

// requiresPeerIdentity reports whether the transport can bind a ticket to the
// connecting peer. The system-tailnet transport deliberately has no WhoIs (its
// controllers carry a system-level tailnet identity), so it authorizes by the
// one-time ticket alone, mirroring the control plane's device-key model.
func (s *screenServer) requiresPeerIdentity() bool {
	if s.bl == nil {
		return false
	}
	return s.bl.transport != TransportSystemTailnet
}

func (s *screenServer) clientStore() pairedClientStore {
	if s.clients != nil {
		return s.clients
	}
	if s.bl != nil && s.bl.host != nil {
		return s.bl.host.cfg.Clients
	}
	return nil
}

// ---------------------------------------------------------------------------
// H.264 loopback video channel
// ---------------------------------------------------------------------------

// screenVideoState is the listener-wide video attachment plus diagnostics. It
// deliberately outlives a single screen session so HostScreenVideoStatus keeps
// reporting after a controller disconnects.
type screenVideoState struct {
	attached bool
	port     int
	// tokenHex is the normalized token of the current attachment. It is never
	// reported by HostScreenVideoStatus.
	tokenHex  string
	connected bool
	clients   int
	packets   uint64
	bytes     uint64
	dropped   uint64
	lastErr   string
	handshake screenVideoHandshake
	sessionID uint64
	// pending is a verified loopback connection waiting for a screen session.
	pending net.Conn
}

// screenVideoStatus is the HostScreenVideoStatus JSON document.
type screenVideoStatus struct {
	Attached        bool   `json:"attached"`
	Port            int    `json:"port,omitempty"`
	Connected       bool   `json:"connected"`
	Clients         int    `json:"clients"`
	SessionID       uint64 `json:"sessionId,omitempty"`
	DeviceWidth     int    `json:"deviceWidth,omitempty"`
	DeviceHeight    int    `json:"deviceHeight,omitempty"`
	VideoWidth      int    `json:"videoWidth,omitempty"`
	VideoHeight     int    `json:"videoHeight,omitempty"`
	Packets         uint64 `json:"packets"`
	Bytes           uint64 `json:"bytes"`
	Dropped         uint64 `json:"dropped"`
	KeyframePending bool   `json:"keyframePending"`
	LastError       string `json:"lastError,omitempty"`
	Error           string `json:"error,omitempty"`
}

// screenVideoClient is the per-session loopback reader. Exactly one instance is
// bound to a live screen session; it adopts the connection attachVideo already
// dialed and handshaked, then forwards VIDEO packets into the session's
// latest-frame slot.
type screenVideoClient struct {
	srv  *screenServer
	sess *screenSession
	port int
	hs   screenVideoHandshake

	ctx    context.Context
	cancel context.CancelFunc
	done   chan struct{}

	hsOnce sync.Once
	hsCh   chan struct{}

	// metaGate is armed before the client goroutine starts, so the session meta
	// that session setup publishes is already covered by it.
	metaGate chan struct{}

	mu      sync.Mutex
	conn    net.Conn
	stopped bool
	hsOK    bool
}

func newScreenVideoClient(srv *screenServer, sess *screenSession, port int, conn net.Conn, hs screenVideoHandshake) *screenVideoClient {
	ctx, cancel := context.WithCancel(sess.ctx)
	return &screenVideoClient{
		srv:      srv,
		sess:     sess,
		port:     port,
		hs:       hs,
		ctx:      ctx,
		cancel:   cancel,
		done:     make(chan struct{}),
		hsCh:     make(chan struct{}),
		metaGate: sess.beginMetaFlush(),
		conn:     conn,
	}
}

// signalHandshake unblocks awaitHandshake exactly once, on success or failure.
func (c *screenVideoClient) signalHandshake() {
	c.hsOnce.Do(func() { close(c.hsCh) })
}

// awaitHandshake waits up to d for the handshake. It reports whether a valid
// handshake was decoded.
func (c *screenVideoClient) awaitHandshake(d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-c.hsCh:
		return c.hsOK
	case <-c.ctx.Done():
		return false
	case <-timer.C:
		return false
	}
}

// stop cancels the client and closes its socket. It never blocks and is
// idempotent, so it is safe on any shutdown path.
func (c *screenVideoClient) stop() {
	c.mu.Lock()
	if c.stopped {
		c.mu.Unlock()
		return
	}
	c.stopped = true
	conn := c.conn
	c.mu.Unlock()
	c.cancel()
	if conn != nil {
		_ = conn.Close()
	}
}

// fail records a terminal client error and hands the controller back to the
// JPEG path. Errors observed while the session is already shutting down are
// expected and are not reported.
func (c *screenVideoClient) fail(code string, err error) {
	c.signalHandshake()
	if c.ctx.Err() != nil {
		return
	}
	c.srv.videoFail(c.sess, code, err.Error())
}

func (c *screenVideoClient) run() {
	c.srv.videoClientEnter(c.sess.id)
	defer func() {
		c.srv.videoClientExit()
		c.sess.clearVideo(c)
		close(c.done)
	}()

	conn := c.conn
	if conn == nil {
		c.fail("dial_failed", fmt.Errorf("no video connection"))
		return
	}
	defer conn.Close()
	// attachVideo already validated the token and read the 16 byte handshake.
	c.hsOK = true
	// Publish the geometry before unblocking session setup: the meta frame is
	// built as soon as awaitHandshake returns.
	c.sess.noteVideoHandshake(c.hs)
	c.srv.videoRecordHandshake(c.sess.id, c.hs)
	c.signalHandshake()

	// A session that started before the attachment already published a meta
	// without H.264 fields: publish an updated one so the controller can switch.
	if c.sess.metaQueued.Load() && !c.sess.videoMetaSent.Load() {
		c.sess.sendMeta()
	}

	// The controller must see the meta text frame (codec + dimensions) before
	// the first binary frame so it can configure its decoder.
	select {
	case <-c.metaGate:
	case <-c.ctx.Done():
		return
	case <-time.After(screenVideoMetaWait):
	}

	for {
		if c.ctx.Err() != nil {
			return
		}
		var hdr [4]byte
		if _, err := io.ReadFull(conn, hdr[:]); err != nil {
			c.fail("read_failed", err)
			return
		}
		size := int64(int32(binary.BigEndian.Uint32(hdr[:])))
		if size > screenVideoMaxPacketBytes {
			c.fail("packet_too_large", fmt.Errorf("packet size %d exceeds %d bytes", size, screenVideoMaxPacketBytes))
			return
		}
		if size < screenVideoPacketHeaderBytes {
			c.fail("packet_too_small", fmt.Errorf("packet size %d is below %d bytes", size, screenVideoPacketHeaderBytes))
			return
		}
		payload := make([]byte, size)
		if _, err := io.ReadFull(conn, payload); err != nil {
			c.fail("read_failed", err)
			return
		}
		if payload[0] != screenVideoTypeVideo {
			// Only VIDEO packets are part of the fixed WebSocket protocol.
			continue
		}
		c.srv.videoRecordPacket(size)
		c.sess.publishVideoPacket(payload)
	}
}

// startVideo binds a video client to the session using the connection that
// attachVideo already dialed and handshaked. It returns the existing client
// when one is already running, or nil when the session is over. An unused
// connection is closed so it can never leak.
func (s *screenSession) startVideo(port int, conn net.Conn, hs screenVideoHandshake) *screenVideoClient {
	s.videoMu.Lock()
	defer s.videoMu.Unlock()
	if s.video != nil {
		if conn != nil {
			_ = conn.Close()
		}
		return s.video
	}
	select {
	case <-s.done:
		if conn != nil {
			_ = conn.Close()
		}
		return nil
	default:
	}
	c := newScreenVideoClient(s.srv, s, port, conn, hs)
	s.video = c
	s.videoDone = c.done
	go c.run()
	return c
}

// stopVideo stops the session's video client. It is idempotent.
func (s *screenSession) stopVideo() {
	s.videoMu.Lock()
	c := s.video
	s.video = nil
	s.videoMu.Unlock()
	if c != nil {
		c.stop()
	}
}

// clearVideo drops the binding once the client goroutine exits on its own
// (loopback error or peer close), so a later attach can start a fresh client.
func (s *screenSession) clearVideo(c *screenVideoClient) {
	s.videoMu.Lock()
	if s.video == c {
		s.video = nil
	}
	s.videoMu.Unlock()
}

// waitVideo waits for the last bound video client to exit.
func (s *screenSession) waitVideo(d time.Duration) bool {
	s.videoMu.Lock()
	done := s.videoDone
	s.videoMu.Unlock()
	if done == nil {
		return true
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-done:
		return true
	case <-timer.C:
		return false
	}
}

// noteVideoHandshake records the negotiated geometry so the meta frame can
// advertise it.
func (s *screenSession) noteVideoHandshake(hs screenVideoHandshake) {
	s.metaMu.Lock()
	s.videoHS = hs
	s.videoHSOK = true
	if hs.VideoWidth > 0 {
		s.width = hs.VideoWidth
	}
	if hs.VideoHeight > 0 {
		s.height = hs.VideoHeight
	}
	s.metaMu.Unlock()
}

// publishVideoPacket queues one H.264 packet for the session writer, keeping
// only the newest pending packet.
func (s *screenSession) publishVideoPacket(payload []byte) {
	if s.videoFrames.put(payload) {
		s.srv.videoRecordDropped(1)
	}
	s.touch()
}

// videoAttachPort returns the attached loopback port.
func (s *screenServer) videoAttachPort() (int, bool) {
	s.videoMu.Lock()
	defer s.videoMu.Unlock()
	if !s.video.attached || s.video.port < 1 {
		return 0, false
	}
	return s.video.port, true
}

// attachVideo dials the loopback server, proves the token and reads the 16 byte
// handshake before recording the attachment, so a missing or rejecting server is
// reported to the host app instead of leaving the controller on a dead H.264
// path. The verified connection is handed to the active session (or kept until
// one starts). Any failure clears the attachment and returns an error.
func (s *screenServer) attachVideo(port int, token string) error {
	if port < 1 || port > 65535 {
		return fieldErr("port", "port must be 1..65535")
	}
	raw, err := decodeScreenVideoToken(token)
	if err != nil {
		return err
	}
	norm := hex.EncodeToString(raw)

	s.mu.Lock()
	closed := s.closed
	s.mu.Unlock()
	if closed {
		return protoErr(ErrCodeHandlerUnavailable, "remote screen is unavailable on this listener")
	}

	// Attaching twice with the same port and token is a no-op: the existing
	// connection was already verified and must not be disturbed.
	s.videoBindMu.Lock()
	s.videoMu.Lock()
	same := s.video.attached && s.video.port == port && s.video.tokenHex == norm
	s.videoMu.Unlock()
	s.videoBindMu.Unlock()
	if same {
		return nil
	}

	conn, hs, code, perr := probeScreenVideo(port, raw)
	if perr != nil {
		s.videoBindMu.Lock()
		s.detachVideoLocked()
		s.videoBindMu.Unlock()
		return protoErr(ErrCodeHandlerUnavailable, "h264 video unavailable: %s: %v", code, perr)
	}

	s.videoBindMu.Lock()
	defer s.videoBindMu.Unlock()
	s.videoMu.Lock()
	old := s.video.pending
	s.video.pending = conn
	s.video.attached = true
	s.video.port = port
	s.video.tokenHex = norm
	s.video.connected = true
	s.video.handshake = hs
	s.video.packets = 0
	s.video.bytes = 0
	s.video.dropped = 0
	s.video.lastErr = ""
	s.videoMu.Unlock()
	if old != nil {
		_ = old.Close()
	}
	s.videoFailed.Store(false)

	if sess := s.activeSession(); sess != nil {
		s.bindPendingVideoLocked(sess)
	}
	return nil
}

// bindSessionVideo adopts the pending verified connection for sess when one
// exists. It returns the started client or nil.
func (s *screenServer) bindSessionVideo(sess *screenSession) *screenVideoClient {
	s.videoBindMu.Lock()
	defer s.videoBindMu.Unlock()
	return s.bindPendingVideoLocked(sess)
}

// bindPendingVideoLocked hands the pending connection to sess. The caller must
// hold videoBindMu.
func (s *screenServer) bindPendingVideoLocked(sess *screenSession) *screenVideoClient {
	s.videoMu.Lock()
	if !s.video.attached || s.video.pending == nil {
		s.videoMu.Unlock()
		return nil
	}
	port := s.video.port
	conn := s.video.pending
	hs := s.video.handshake
	s.video.pending = nil
	s.videoMu.Unlock()
	// A new attachment invalidates the previous meta: the controller must learn
	// the new geometry (rotation changes the encoded size).
	sess.videoMetaSent.Store(false)
	sess.stopVideo()
	return sess.startVideo(port, conn, hs)
}

// detachVideo stops the video client and clears the attachment. It is
// idempotent and safe with no active session.
func (s *screenServer) detachVideo() {
	s.videoBindMu.Lock()
	defer s.videoBindMu.Unlock()
	s.detachVideoLocked()
}

// detachVideoLocked clears the attachment. The caller must hold videoBindMu.
func (s *screenServer) detachVideoLocked() {
	s.videoMu.Lock()
	pending := s.video.pending
	s.video.pending = nil
	s.video.attached = false
	s.video.port = 0
	s.video.tokenHex = ""
	s.video.connected = false
	s.video.handshake = screenVideoHandshake{}
	s.videoMu.Unlock()
	if pending != nil {
		_ = pending.Close()
	}
	if sess := s.activeSession(); sess != nil {
		sess.videoMetaSent.Store(false)
		sess.stopVideo()
	}
}

// videoFail is the mid-session failure path: the loopback channel died after a
// successful attach. It clears the attachment, arms the one-shot poll flag and
// tells the controller to fall back to JPEG.
func (s *screenServer) videoFail(sess *screenSession, code, detail string) {
	s.videoBindMu.Lock()
	s.videoMu.Lock()
	s.video.lastErr = code + ": " + detail
	pending := s.video.pending
	s.video.pending = nil
	s.video.attached = false
	s.video.port = 0
	s.video.tokenHex = ""
	s.video.connected = false
	s.video.handshake = screenVideoHandshake{}
	s.videoMu.Unlock()
	s.videoBindMu.Unlock()
	if pending != nil {
		_ = pending.Close()
	}
	s.videoFailed.Store(true)
	if sess != nil {
		sess.videoMetaSent.Store(false)
		sess.sendText(screenVideoMessage{T: "video", Codec: "jpeg", Reason: code})
	}
}

// requestKeyFrame flags a sync frame request for the host app. Without an
// attached video channel it is a no-op.
func (s *screenServer) requestKeyFrame() error {
	if _, attached := s.videoAttachPort(); !attached {
		return nil
	}
	if sess := s.activeSession(); sess != nil {
		sess.requestKeyFrame()
	}
	return nil
}

func (s *screenServer) videoClientEnter(sessionID uint64) {
	s.videoMu.Lock()
	s.video.clients++
	s.video.sessionID = sessionID
	s.videoMu.Unlock()
}

func (s *screenServer) videoClientExit() {
	s.videoMu.Lock()
	if s.video.clients > 0 {
		s.video.clients--
	}
	s.video.connected = false
	s.videoMu.Unlock()
}

func (s *screenServer) videoRecordHandshake(sessionID uint64, hs screenVideoHandshake) {
	s.videoMu.Lock()
	s.video.connected = true
	s.video.handshake = hs
	s.video.sessionID = sessionID
	s.videoMu.Unlock()
}

func (s *screenServer) videoRecordPacket(size int64) {
	s.videoMu.Lock()
	s.video.packets++
	if size > 0 {
		s.video.bytes += uint64(size)
	}
	s.videoMu.Unlock()
}

func (s *screenServer) videoRecordDropped(n uint64) {
	s.videoMu.Lock()
	s.video.dropped += n
	s.videoMu.Unlock()
}

// videoStatusJSON renders the video diagnostics document.
func (s *screenServer) videoStatusJSON() string {
	s.videoMu.Lock()
	st := screenVideoStatus{
		Attached:     s.video.attached,
		Port:         s.video.port,
		Connected:    s.video.connected,
		Clients:      s.video.clients,
		SessionID:    s.video.sessionID,
		Packets:      s.video.packets,
		Bytes:        s.video.bytes,
		Dropped:      s.video.dropped,
		LastError:    s.video.lastErr,
		DeviceWidth:  s.video.handshake.DeviceWidth,
		DeviceHeight: s.video.handshake.DeviceHeight,
		VideoWidth:   s.video.handshake.VideoWidth,
		VideoHeight:  s.video.handshake.VideoHeight,
	}
	s.videoMu.Unlock()
	if sess := s.activeSession(); sess != nil {
		st.KeyframePending = sess.keyframePending.Load()
	}
	raw, err := json.Marshal(st)
	if err != nil {
		return `{"attached":false,"error":"encode video status"}`
	}
	return string(raw)
}

// ---------------------------------------------------------------------------
// Host-side API used by the bridge bindings
// ---------------------------------------------------------------------------

// setLocked records the host's lock-screen state and notifies the controller.
func (s *screenServer) setLocked(locked bool) {
	s.locked.Store(locked)
	if sess := s.activeSession(); sess != nil {
		sess.sendText(screenStateMessage{T: "state", Locked: locked})
	}
}

// setReady records whether the host is actually capturing the screen.
func (s *screenServer) setReady(ready bool) {
	s.ready.Store(ready)
	if ready {
		if sess := s.activeSession(); sess != nil {
			sess.sendMeta()
		}
	}
}

// publishFrame queues one JPEG frame. With no active session it is a no-op.
func (s *screenServer) publishFrame(jpeg []byte, width, height, rotation int, tsMs int64) error {
	if len(jpeg) == 0 {
		return fieldErr("jpeg", "jpeg must not be empty")
	}
	if len(jpeg) > screenMaxFrameBytes {
		return fieldErr("jpeg", "frame exceeds %d bytes", screenMaxFrameBytes)
	}
	if width < 0 || width > screenMaxDimension || height < 0 || height > screenMaxDimension {
		return fieldErr("width", "width and height must be 0..%d", screenMaxDimension)
	}
	if rotation < 0 || rotation > 359 {
		return fieldErr("rotation", "rotation must be 0..359")
	}
	sess := s.activeSession()
	if sess == nil {
		return nil
	}
	if tsMs <= 0 {
		tsMs = s.now().UnixMilli()
	}
	frame := encodeScreenFrame(jpeg, width, height, rotation, sess.nextSeq(), tsMs, 0)
	sess.metaMu.Lock()
	sess.width, sess.height, sess.rotation = width, height, rotation
	sess.metaMu.Unlock()
	sess.frames.put(frame)
	sess.touch()
	return nil
}

// poll drains queued controller input.
func (s *screenServer) poll(max int) screenPollResult {
	if max < 1 {
		max = 1
	}
	if max > screenMaxPollInputs {
		max = screenMaxPollInputs
	}
	sess := s.activeSession()
	out := screenPollResult{
		Active: sess != nil && s.ready.Load(),
		Locked: s.locked.Load(),
		Inputs: []json.RawMessage{},
	}
	if sess != nil {
		out.Inputs = sess.inputs.pop(max)
		if sess.keyframePending.Swap(false) {
			out.Keyframe = true
		}
	}
	// A mid-session video failure is reported to the host app exactly once so it
	// can resume the JPEG capture loop.
	if s.videoFailed.Swap(false) {
		out.VideoFailed = true
	}
	return out
}

func (s *screenServer) pollJSON(max int) (string, error) {
	raw, err := json.Marshal(s.poll(max))
	if err != nil {
		return "", protoErr(ErrCodeInternal, "encode screen poll: %v", err)
	}
	return string(raw), nil
}

type screenStatus struct {
	Enabled        bool   `json:"enabled"`
	Listening      bool   `json:"listening"`
	Port           int    `json:"port"`
	Path           string `json:"path"`
	Active         bool   `json:"active"`
	Ready          bool   `json:"ready"`
	Locked         bool   `json:"locked"`
	ClientID       string `json:"clientId,omitempty"`
	FramesSent     uint32 `json:"framesSent"`
	FramesDropped  uint64 `json:"framesDropped"`
	InputsQueued   int    `json:"inputsQueued"`
	InputsDropped  uint64 `json:"inputsDropped"`
	TicketsPending int    `json:"ticketsPending"`
	StartError     string `json:"startError,omitempty"`
}

func (s *screenServer) status() screenStatus {
	s.mu.Lock()
	enabled := s.enabled
	closed := s.closed
	var port int
	if s.ln != nil {
		if _, p, err := net.SplitHostPort(s.ln.Addr().String()); err == nil {
			if n, err := strconv.Atoi(p); err == nil && n > 0 {
				port = n
			}
		}
	}
	if port == 0 {
		port = screenPort
	}
	startErr := s.startErr
	sess := s.session
	pendingTickets := 0
	now := s.now()
	for _, t := range s.tickets {
		if !t.used && now.Before(t.expiresAt) {
			pendingTickets++
		}
	}
	s.mu.Unlock()
	if !enabled && !closed && startErr == "" {
		startErr = "not started"
	}
	st := screenStatus{
		Enabled:        enabled,
		Listening:      enabled && !closed,
		Port:           port,
		Path:           screenWSPath,
		Ready:          s.ready.Load(),
		Locked:         s.locked.Load(),
		TicketsPending: pendingTickets,
		StartError:     startErr,
	}
	if sess != nil {
		st.Active = true
		st.ClientID = sess.clientID
		st.FramesSent = sess.seq.Load()
		st.FramesDropped = sess.frames.droppedFrames()
		st.InputsQueued = sess.inputs.len()
		st.InputsDropped = sess.inputs.droppedInputs()
	}
	return st
}

// ---------------------------------------------------------------------------
// Root-package bindings
// ---------------------------------------------------------------------------

// screenServerFor resolves a listener handle to its screen server.
func screenServerFor(listenerHandle string) (*screenServer, error) {
	bl, _, err := defaultBridge.lookupListener(listenerHandle)
	if err != nil {
		return nil, err
	}
	if bl.screen == nil {
		return nil, protoErr(ErrCodeHandlerUnavailable, "remote screen is unavailable on this listener")
	}
	return bl.screen, nil
}

// decodeScreenJPEG accepts the base64 alphabets an Android encoder may emit.
func decodeScreenJPEG(encoded string) ([]byte, error) {
	s := strings.TrimSpace(encoded)
	if s == "" {
		return nil, fieldErr("jpeg", "jpeg must not be empty")
	}
	if raw, err := base64.StdEncoding.DecodeString(s); err == nil {
		return raw, nil
	}
	if raw, err := base64.RawStdEncoding.DecodeString(s); err == nil {
		return raw, nil
	}
	if raw, err := base64.URLEncoding.DecodeString(s); err == nil {
		return raw, nil
	}
	if raw, err := base64.RawURLEncoding.DecodeString(s); err == nil {
		return raw, nil
	}
	return nil, fieldErr("jpeg", "jpeg must be base64 encoded")
}

// HostScreenPoll returns {"active":bool,"locked":bool,"inputs":[...]} and
// drains up to max queued controller input messages.
func HostScreenPoll(listenerHandle string, max int) (string, error) {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return "", err
	}
	return srv.pollJSON(max)
}

// HostScreenPublishFrame queues one base64 JPEG frame. With no active screen
// session it is a no-op.
func HostScreenPublishFrame(listenerHandle, jpegBase64 string, width, height, rotation int, tsMs int64) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	jpeg, err := decodeScreenJPEG(jpegBase64)
	if err != nil {
		return err
	}
	return srv.publishFrame(jpeg, width, height, rotation, tsMs)
}

// HostScreenSetLocked records the host's lock-screen state.
func HostScreenSetLocked(listenerHandle string, locked bool) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	srv.setLocked(locked)
	return nil
}

// HostScreenSetReady records whether the host is capturing the screen.
func HostScreenSetReady(listenerHandle string, ready bool) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	srv.setReady(ready)
	return nil
}

// HostScreenStop ends the active screen session with reason.
func HostScreenStop(listenerHandle, reason string) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	srv.stop(reason)
	return nil
}

// HostScreenStatus returns the remote screen diagnostics JSON.
func HostScreenStatus(listenerHandle string) (string, error) {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return "", err
	}
	raw, err := json.Marshal(srv.status())
	if err != nil {
		return "", protoErr(ErrCodeInternal, "encode screen status: %v", err)
	}
	return string(raw), nil
}

// HostScreenAttachVideo attaches the listener to the privileged process's
// loopback H.264 server on 127.0.0.1:port. It is called by the host app after
// remote_begin reported a videoPort and a hexadecimal videoToken. The dial, the
// token proof and the 16 byte handshake happen synchronously; an error means the
// H.264 channel is unavailable and the controller must stay on the JPEG
// fallback.
func HostScreenAttachVideo(listenerHandle string, port int, token string) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	return srv.attachVideo(port, token)
}

// HostScreenDetachVideo stops the H.264 video client and clears the attachment.
// It is idempotent and safe to call with no session, no attachment or an
// unknown handle.
func HostScreenDetachVideo(listenerHandle string) {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return
	}
	srv.detachVideo()
}

// HostScreenRequestKeyFrame records a sync frame request for the host app,
// surfaced as keyframe=true by the next HostScreenPoll. It is idempotent and
// returns nil when no video channel is attached.
func HostScreenRequestKeyFrame(listenerHandle string) error {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		return err
	}
	return srv.requestKeyFrame()
}

// HostScreenVideoStatus returns the H.264 video diagnostics JSON: attachment,
// connected client, received packets/bytes, dropped frames and the last error.
// It never fails; an unknown handle is reported inside the document.
func HostScreenVideoStatus(listenerHandle string) string {
	srv, err := screenServerFor(listenerHandle)
	if err != nil {
		raw, mErr := json.Marshal(screenVideoStatus{Error: err.Error()})
		if mErr != nil {
			return `{"attached":false,"error":"unavailable"}`
		}
		return string(raw)
	}
	return srv.videoStatusJSON()
}
