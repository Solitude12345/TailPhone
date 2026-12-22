package tailbridge

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	// DefaultChallengeTTL is how long a hello challenge stays valid.
	DefaultChallengeTTL = 30 * time.Second
	// DefaultPairingTTL is the lifetime of a one-time QR pairing token. The
	// design asks for a 2 minute pairing code.
	DefaultPairingTTL = 2 * time.Minute
	// MaxAuthValidity bounds expiresAt-issuedAt of auth transcripts.
	MaxAuthValidity = 2 * time.Minute
	// ClockSkewAllowance is the tolerated clock difference for auth
	// transcripts. It is deliberately small because both phones run NTP.
	ClockSkewAllowance = 30 * time.Second
	// DefaultReplayTTL is how long a used (clientId, clientNonce) is remembered.
	DefaultReplayTTL = 10 * time.Minute

	authDomain = "tailphone-direct-v3/auth"
	pairDomain = "tailphone-direct-v3/pair"
	idDomain   = "tailphone-direct-v3/client-id"

	pairingStatusPending  = "pending"
	pairingStatusApproved = "approved"
	pairingStatusRejected = "rejected"
)

// Signer abstracts the device's Ed25519 private key. Production on Android
// must implement this interface on top of Android Keystore so the private key
// never enters Go memory, Dart, logs or backups. PublicKey must return the
// 32-byte raw Ed25519 public key; Sign must return the 64-byte signature of
// message (no pre-hashing).
type Signer interface {
	PublicKey() ([]byte, error)
	Sign(message []byte) ([]byte, error)
}

// SoftwareSigner is an in-memory Ed25519 signer for tests, desktop preview
// and the cmd/tailbridged diagnostic tool ONLY. It is not suitable for
// production devices because the private key lives in process memory and,
// when persisted by preview code, in a plain file. The private key has no
// exported accessor and is redacted from fmt output.
type SoftwareSigner struct {
	priv ed25519.PrivateKey
}

// NewSoftwareSigner generates a new random Ed25519 key in software.
func NewSoftwareSigner() (*SoftwareSigner, error) {
	_, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate software ed25519 key: %w", err)
	}
	return &SoftwareSigner{priv: priv}, nil
}

// NewSoftwareSignerFromSeed rebuilds a software signer from a 32-byte Ed25519
// seed. It exists so preview/test code can persist an identity across runs.
func NewSoftwareSignerFromSeed(seed []byte) (*SoftwareSigner, error) {
	if len(seed) != ed25519.SeedSize {
		return nil, fmt.Errorf("ed25519 seed must be %d bytes", ed25519.SeedSize)
	}
	return &SoftwareSigner{priv: ed25519.NewKeyFromSeed(append([]byte(nil), seed...))}, nil
}

// PublicKey returns a copy of the 32-byte public key.
func (s *SoftwareSigner) PublicKey() ([]byte, error) {
	if s == nil || len(s.priv) != ed25519.PrivateKeySize {
		return nil, errors.New("software signer is not initialized")
	}
	pub := s.priv.Public().(ed25519.PublicKey)
	return append([]byte(nil), pub...), nil
}

// Sign signs message with the in-memory private key.
func (s *SoftwareSigner) Sign(message []byte) ([]byte, error) {
	if s == nil || len(s.priv) != ed25519.PrivateKeySize {
		return nil, errors.New("software signer is not initialized")
	}
	if len(message) == 0 {
		return nil, errors.New("refusing to sign an empty message")
	}
	return ed25519.Sign(s.priv, message), nil
}

// String redacts the private key so accidental logging never leaks it.
func (s *SoftwareSigner) String() string {
	pub, err := s.PublicKey()
	if err != nil {
		return "SoftwareSigner(<uninitialized>)"
	}
	return "SoftwareSigner(preview-only, public=" + base64.StdEncoding.EncodeToString(pub) + ")"
}

// GoString also redacts the private key for %#v formatting.
func (s *SoftwareSigner) GoString() string { return s.String() }

// writeLP writes a big-endian uint32 length-prefixed byte string.
func writeLP(w io.Writer, s string) {
	var l [4]byte
	binary.BigEndian.PutUint32(l[:], uint32(len(s)))
	_, _ = w.Write(l[:])
	_, _ = io.WriteString(w, s)
}

func writeLPBytes(w io.Writer, b []byte) {
	var l [4]byte
	binary.BigEndian.PutUint32(l[:], uint32(len(b)))
	_, _ = w.Write(l[:])
	_, _ = w.Write(b)
}

// ClientIDFromPublicKey derives the stable client id from an Ed25519 public
// key: the first 16 bytes of SHA-256("tailphone-direct-v3/client-id" || pk),
// hex encoded (32 characters). The id is therefore intrinsically bound to the
// key and cannot be chosen freely by a client.
func ClientIDFromPublicKey(pub []byte) string {
	if len(pub) != ed25519.PublicKeySize {
		return ""
	}
	h := sha256.New()
	h.Write([]byte(idDomain))
	h.Write([]byte{0})
	h.Write(pub)
	sum := h.Sum(nil)
	return hex.EncodeToString(sum[:16])
}

func sha256Hex(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// DecodePublicKey decodes a standard-base64 raw 32-byte Ed25519 public key.
func DecodePublicKey(b64 string) (ed25519.PublicKey, error) {
	if len(b64) != 44 {
		return nil, errors.New("public key must be 44 base64 characters")
	}
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		return nil, errors.New("public key is not valid base64")
	}
	if len(raw) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("public key must be %d bytes", ed25519.PublicKeySize)
	}
	return ed25519.PublicKey(raw), nil
}

// DecodeSignature decodes a standard-base64 64-byte Ed25519 signature.
func DecodeSignature(b64 string) ([]byte, error) {
	if len(b64) != 88 {
		return nil, errors.New("signature must be 88 base64 characters")
	}
	raw, err := base64.StdEncoding.DecodeString(b64)
	if err != nil {
		return nil, errors.New("signature is not valid base64")
	}
	if len(raw) != ed25519.SignatureSize {
		return nil, fmt.Errorf("signature must be %d bytes", ed25519.SignatureSize)
	}
	return raw, nil
}

// Identity pairs a Signer with its public key and derived client id. It never
// exposes the private key.
type Identity struct {
	signer    Signer
	publicKey ed25519.PublicKey
	clientID  string
}

// NewIdentity validates signer and derives the device identity.
func NewIdentity(signer Signer) (*Identity, error) {
	if signer == nil {
		return nil, errors.New("signer is required")
	}
	pub, err := signer.PublicKey()
	if err != nil {
		return nil, fmt.Errorf("read signer public key: %w", err)
	}
	if len(pub) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("signer public key must be %d bytes, got %d", ed25519.PublicKeySize, len(pub))
	}
	key := append(ed25519.PublicKey(nil), pub...)
	return &Identity{signer: signer, publicKey: key, clientID: ClientIDFromPublicKey(key)}, nil
}

// ClientID returns the derived device client id.
func (id *Identity) ClientID() string { return id.clientID }

// PublicKey returns a copy of the raw public key.
func (id *Identity) PublicKey() []byte { return append([]byte(nil), id.publicKey...) }

// PublicKeyBase64 returns the canonical base64 public key.
func (id *Identity) PublicKeyBase64() string { return base64.StdEncoding.EncodeToString(id.publicKey) }

// Sign signs message with the injected signer and checks the result shape.
func (id *Identity) Sign(message []byte) ([]byte, error) {
	if id == nil || id.signer == nil {
		return nil, errors.New("identity is nil")
	}
	sig, err := id.signer.Sign(message)
	if err != nil {
		return nil, fmt.Errorf("signer failed: %w", err)
	}
	if len(sig) != ed25519.SignatureSize {
		return nil, fmt.Errorf("signer returned %d-byte signature, want %d", len(sig), ed25519.SignatureSize)
	}
	if !ed25519.Verify(id.publicKey, message, sig) {
		return nil, errors.New("signer returned a signature that does not verify with its public key")
	}
	return sig, nil
}

// SignAuth signs an auth transcript and returns the base64 signature.
func (id *Identity) SignAuth(t AuthTranscript) (string, error) {
	sig, err := id.Sign(t.CanonicalBytes())
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(sig), nil
}

// SignPair signs a pairing transcript and returns the base64 signature.
func (id *Identity) SignPair(t PairTranscript) (string, error) {
	sig, err := id.Sign(t.CanonicalBytes())
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(sig), nil
}

// AuthTranscript is the exact statement a client signs to authenticate a
// control connection. It binds protocol version, business hostId, both tailnet
// node identities, the client's key id, the control session id, the host's
// one-time challenge, a client nonce and the validity window.
type AuthTranscript struct {
	HostID           string
	HostNodeID       string
	ClientID         string
	ClientNodeID     string
	PublicKey        []byte
	ControlSessionID string
	Challenge        string
	ClientNonce      string
	IssuedAt         int64
	ExpiresAt        int64
}

// CanonicalBytes returns the unambiguous domain-separated byte string that is
// signed. Every variable-length field is length-prefixed.
func (t AuthTranscript) CanonicalBytes() []byte {
	var buf bytes.Buffer
	writeLP(&buf, authDomain)
	writeLP(&buf, fmt.Sprintf("%d", ProtocolVersion))
	writeLP(&buf, t.HostID)
	writeLP(&buf, t.HostNodeID)
	writeLP(&buf, t.ClientID)
	writeLP(&buf, t.ClientNodeID)
	writeLPBytes(&buf, t.PublicKey)
	writeLP(&buf, t.ControlSessionID)
	writeLP(&buf, t.Challenge)
	writeLP(&buf, t.ClientNonce)
	writeLP(&buf, fmt.Sprintf("%d", t.IssuedAt))
	writeLP(&buf, fmt.Sprintf("%d", t.ExpiresAt))
	return buf.Bytes()
}

// PairTranscript is the statement a client signs when redeeming a QR pairing
// token. The raw token is never signed or logged; only its SHA-256 hash is
// bound into the transcript.
type PairTranscript struct {
	HostID           string
	HostNodeID       string
	PairingTokenHash string
	DeviceName       string
	PublicKey        []byte
	ClientNodeID     string
	Challenge        string
	ClientNonce      string
	IssuedAt         int64
	ExpiresAt        int64
}

// CanonicalBytes returns the domain-separated length-prefixed encoding.
func (t PairTranscript) CanonicalBytes() []byte {
	var buf bytes.Buffer
	writeLP(&buf, pairDomain)
	writeLP(&buf, fmt.Sprintf("%d", ProtocolVersion))
	writeLP(&buf, t.HostID)
	writeLP(&buf, t.HostNodeID)
	writeLP(&buf, t.PairingTokenHash)
	writeLP(&buf, t.DeviceName)
	writeLPBytes(&buf, t.PublicKey)
	writeLP(&buf, t.ClientNodeID)
	writeLP(&buf, t.Challenge)
	writeLP(&buf, t.ClientNonce)
	writeLP(&buf, fmt.Sprintf("%d", t.IssuedAt))
	writeLP(&buf, fmt.Sprintf("%d", t.ExpiresAt))
	return buf.Bytes()
}

// Challenge is a host-issued one-time nonce bound to a single connection.
type Challenge struct {
	Value     string
	IssuedAt  time.Time
	ExpiresAt time.Time
}

// GenerateChallenge creates a 256-bit random challenge valid for ttl
// (clamped to 5s..2min; zero means DefaultChallengeTTL).
func GenerateChallenge(ttl time.Duration, now time.Time) (Challenge, error) {
	if ttl == 0 {
		ttl = DefaultChallengeTTL
	}
	if ttl < 5*time.Second || ttl > 2*time.Minute {
		return Challenge{}, fmt.Errorf("challenge ttl %v out of range 5s..2min", ttl)
	}
	if now.IsZero() {
		now = time.Now()
	}
	var raw [32]byte
	if _, err := io.ReadFull(rand.Reader, raw[:]); err != nil {
		return Challenge{}, fmt.Errorf("generate challenge: %w", err)
	}
	return Challenge{
		Value:     base64.RawURLEncoding.EncodeToString(raw[:]),
		IssuedAt:  now,
		ExpiresAt: now.Add(ttl),
	}, nil
}

// ValidAt reports whether the challenge has not expired at now.
func (c Challenge) ValidAt(now time.Time) bool {
	return !now.After(c.ExpiresAt) && !now.Before(c.IssuedAt.Add(-ClockSkewAllowance))
}

// ConstantTimeEqualString compares two strings without leaking where they
// differ through timing.
func ConstantTimeEqualString(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

// AuthExpectation is the host-side context an auth message is checked against.
type AuthExpectation struct {
	HostID     string
	HostNodeID string
	Paired     PairedClient
	// Transport selects which identity bindings are enforced. The zero value
	// behaves as TransportTailnet so existing callers keep the strict WhoIs
	// binding.
	Transport          PeerTransport
	PeerNodeID         string // actual remote node id resolved by WhoIs (tailnet only)
	Challenge          string // challenge issued on this connection
	ChallengeExpiresAt time.Time
	Now                time.Time
}

// transport returns the effective transport of the expectation.
func (e AuthExpectation) transport() PeerTransport {
	if e.Transport == TransportLAN {
		return TransportLAN
	}
	return TransportTailnet
}

// VerifyAuthRequest verifies a client's auth message against the paired
// device record, the challenge issued on this connection and the node id that
// WhoIs reported for the actual remote address. It returns *ProtocolError.
func VerifyAuthRequest(req AuthArgs, expect AuthExpectation) error {
	now := expect.Now
	if now.IsZero() {
		now = time.Now()
	}
	pub, err := DecodePublicKey(req.PublicKey)
	if err != nil {
		return fieldErr("publicKey", "invalid publicKey: %v", err)
	}
	sig, err := DecodeSignature(req.Signature)
	if err != nil {
		return fieldErr("signature", "invalid signature: %v", err)
	}
	if !ConstantTimeEqualString(ClientIDFromPublicKey(pub), req.ClientID) {
		return protoErr(ErrCodeAuthFailed, "clientId does not match public key")
	}
	pairedPub, err := DecodePublicKey(expect.Paired.PublicKey)
	if err != nil || !bytes.Equal(pub, pairedPub) || !ConstantTimeEqualString(req.ClientID, expect.Paired.ClientID) {
		return protoErr(ErrCodeAuthFailed, "public key does not match the paired device")
	}
	// Node id bindings. The tailnet transport vouches for the peer's node id via
	// WhoIs, so the claimed node id must match both the paired record and the
	// resolved peer. The LAN transport carries no address identity: the paired
	// Ed25519 key and the signed challenge are the whole authorization, and the
	// claimed node id is descriptive only. Enforcing it there would also make a
	// device paired over the tailnet unusable on a LAN link.
	if expect.transport() != TransportLAN {
		if req.ClientNodeID != expect.Paired.NodeID || expect.PeerNodeID == "" || req.ClientNodeID != expect.PeerNodeID {
			return protoErr(ErrCodePeerMismatch, "client node %q does not match paired node %q / actual peer node %q", req.ClientNodeID, expect.Paired.NodeID, expect.PeerNodeID)
		}
	}
	if !ConstantTimeEqualString(req.Challenge, expect.Challenge) {
		return protoErr(ErrCodeAuthFailed, "challenge mismatch")
	}
	if now.After(expect.ChallengeExpiresAt) {
		return protoErr(ErrCodeAuthExpired, "challenge has expired")
	}
	issued := time.UnixMilli(req.IssuedAt)
	expires := time.UnixMilli(req.ExpiresAt)
	if issued.After(now.Add(ClockSkewAllowance)) {
		return protoErr(ErrCodeAuthFailed, "auth issuedAt is in the future")
	}
	if issued.Before(now.Add(-MaxAuthValidity - ClockSkewAllowance)) {
		return protoErr(ErrCodeAuthExpired, "auth issuedAt is too old")
	}
	if !expires.After(now) {
		return protoErr(ErrCodeAuthExpired, "auth transcript has expired")
	}
	if expires.Sub(issued) > MaxAuthValidity {
		return protoErr(ErrCodeAuthFailed, "auth validity window exceeds %v", MaxAuthValidity)
	}
	t := AuthTranscript{
		HostID:           expect.HostID,
		HostNodeID:       expect.HostNodeID,
		ClientID:         req.ClientID,
		ClientNodeID:     req.ClientNodeID,
		PublicKey:        pub,
		ControlSessionID: req.ControlSessionID,
		Challenge:        req.Challenge,
		ClientNonce:      req.ClientNonce,
		IssuedAt:         req.IssuedAt,
		ExpiresAt:        req.ExpiresAt,
	}
	if !ed25519.Verify(pub, t.CanonicalBytes(), sig) {
		return protoErr(ErrCodeAuthFailed, "signature verification failed")
	}
	return nil
}

// VerifyPairSignature checks a pairing request's signature and timestamps
// against the host context and the current connection challenge.
func VerifyPairSignature(req PairRequest, hostID, hostNodeID, challenge string, challengeExpiresAt, now time.Time) (ed25519.PublicKey, string, error) {
	if now.IsZero() {
		now = time.Now()
	}
	pub, err := DecodePublicKey(req.PublicKey)
	if err != nil {
		return nil, "", fieldErr("publicKey", "invalid publicKey: %v", err)
	}
	sig, err := DecodeSignature(req.Signature)
	if err != nil {
		return nil, "", fieldErr("signature", "invalid signature: %v", err)
	}
	if !ConstantTimeEqualString(req.Challenge, challenge) {
		return nil, "", protoErr(ErrCodePairingInvalid, "challenge mismatch")
	}
	if now.After(challengeExpiresAt) {
		return nil, "", protoErr(ErrCodeAuthExpired, "challenge has expired")
	}
	issued := time.UnixMilli(req.IssuedAt)
	expires := time.UnixMilli(req.ExpiresAt)
	if issued.After(now.Add(ClockSkewAllowance)) || issued.Before(now.Add(-10*time.Minute)) {
		return nil, "", protoErr(ErrCodePairingInvalid, "pairing issuedAt outside the allowed window")
	}
	if !expires.After(now) {
		return nil, "", protoErr(ErrCodePairingExpired, "pairing transcript has expired")
	}
	if expires.Sub(issued) > 10*time.Minute {
		return nil, "", protoErr(ErrCodePairingInvalid, "pairing validity window too long")
	}
	clientID := ClientIDFromPublicKey(pub)
	t := PairTranscript{
		HostID:           hostID,
		HostNodeID:       hostNodeID,
		PairingTokenHash: sha256Hex(req.PairingToken),
		DeviceName:       req.DeviceName,
		PublicKey:        pub,
		ClientNodeID:     req.ClientNodeID,
		Challenge:        req.Challenge,
		ClientNonce:      req.ClientNonce,
		IssuedAt:         req.IssuedAt,
		ExpiresAt:        req.ExpiresAt,
	}
	if !ed25519.Verify(pub, t.CanonicalBytes(), sig) {
		return nil, "", protoErr(ErrCodePairingInvalid, "pair signature verification failed")
	}
	return pub, clientID, nil
}

// HelloExpectation is what a client expects from the host's hello message.
// ExpectedHostNodeID and ExpectedHostPublicKey come from the QR pairing code
// (or the saved host record); the node id is additionally cross-checked
// against WhoIs of the target address.
type HelloExpectation struct {
	HostID                string
	ExpectedHostNodeID    string
	ExpectedHostPublicKey string
	Now                   time.Time
}

// VerifyHostHello checks a host hello against the client's pinned host
// identity. It does not perform a signature check: the host is authenticated
// by the tailnet node identity (WhoIs) and the pinned host public key.
func VerifyHostHello(env Envelope, hello HelloArgs, expect HelloExpectation) error {
	now := expect.Now
	if now.IsZero() {
		now = time.Now()
	}
	if env.HostID != expect.HostID || env.Op != OpHello {
		return protoErr(ErrCodePeerMismatch, "hello hostId %q does not match expected %q", env.HostID, expect.HostID)
	}
	if hello.Role != "host" || hello.Protocol != ProtocolVersion {
		return protoErr(ErrCodeAuthFailed, "unexpected hello role or protocol")
	}
	if hello.HostNodeID != expect.ExpectedHostNodeID {
		return protoErr(ErrCodePeerMismatch, "host node id %q does not match pinned %q", hello.HostNodeID, expect.ExpectedHostNodeID)
	}
	gotPub, err := DecodePublicKey(hello.HostPublicKey)
	if err != nil {
		return fieldErr("hostPublicKey", "invalid hostPublicKey: %v", err)
	}
	wantPub, err := DecodePublicKey(expect.ExpectedHostPublicKey)
	if err != nil || !bytes.Equal(gotPub, wantPub) {
		return protoErr(ErrCodePeerMismatch, "host public key does not match pinned key")
	}
	expiresAt := time.UnixMilli(hello.ChallengeExpiresAt)
	if !expiresAt.After(now) {
		return protoErr(ErrCodeAuthExpired, "host challenge has already expired")
	}
	if expiresAt.After(now.Add(2*DefaultChallengeTTL + ClockSkewAllowance)) {
		return protoErr(ErrCodeAuthFailed, "host challenge expiry is too far in the future")
	}
	return nil
}

// ReplayCache remembers used client nonces until their transcript expiry so a
// signed auth message cannot be accepted twice.
type ReplayCache struct {
	mu   sync.Mutex
	seen map[string]time.Time
	max  int
	ttl  time.Duration
	now  func() time.Time
}

// NewReplayCache creates a bounded cache. ttl <= 0 uses DefaultReplayTTL.
func NewReplayCache(ttl time.Duration) *ReplayCache {
	if ttl <= 0 {
		ttl = DefaultReplayTTL
	}
	return &ReplayCache{seen: make(map[string]time.Time), max: 16384, ttl: ttl, now: time.Now}
}

// CheckAndStore records (clientID, nonce) and returns REPLAY_DETECTED if it
// was already present. expiresAt extends the retention to at least ttl.
func (c *ReplayCache) CheckAndStore(clientID, nonce string, expiresAt time.Time) error {
	if clientID == "" || nonce == "" {
		return protoErr(ErrCodeAuthFailed, "missing replay key")
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	now := c.now()
	keepUntil := now.Add(c.ttl)
	if expiresAt.After(keepUntil) {
		keepUntil = expiresAt
	}
	key := clientID + "\x00" + nonce
	if exp, ok := c.seen[key]; ok && exp.After(now) {
		return protoErr(ErrCodeReplayDetected, "client nonce was already used")
	}
	if len(c.seen) >= c.max {
		for k, exp := range c.seen {
			if !exp.After(now) {
				delete(c.seen, k)
			}
		}
		if len(c.seen) >= c.max {
			return protoErr(ErrCodeRateLimited, "replay cache is full")
		}
	}
	c.seen[key] = keepUntil
	return nil
}

// Len returns the number of remembered nonces (diagnostics/tests).
func (c *ReplayCache) Len() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.seen)
}

// ---------------------------------------------------------------------------
// Pairing
// ---------------------------------------------------------------------------

// PairedClient is an authorized controller device. PublicKey is the Android
// Keystore backed Ed25519 device key registered during pairing.
type PairedClient struct {
	ClientID    string       `json:"clientId"`
	PublicKey   string       `json:"publicKey"`
	NodeID      string       `json:"nodeId"`
	DeviceName  string       `json:"deviceName"`
	Permissions []Permission `json:"permissions"`
	PairedAt    int64        `json:"pairedAt"`
}

// Validate checks all fields of a paired client record.
func (p PairedClient) Validate() error {
	if !IsValidClientID(p.ClientID) {
		return protoErr(ErrCodeInvalidField, "invalid clientId %q", p.ClientID)
	}
	pub, err := DecodePublicKey(p.PublicKey)
	if err != nil {
		return protoErr(ErrCodeInvalidField, "invalid publicKey: %v", err)
	}
	if ClientIDFromPublicKey(pub) != p.ClientID {
		return protoErr(ErrCodeInvalidField, "clientId does not match publicKey")
	}
	if !IsValidNodeID(p.NodeID) {
		return protoErr(ErrCodeInvalidField, "invalid nodeId %q", p.NodeID)
	}
	if err := validateDeviceName("deviceName", p.DeviceName); err != nil {
		return err
	}
	if len(p.Permissions) == 0 {
		return protoErr(ErrCodeInvalidField, "at least one permission is required")
	}
	seen := make(map[Permission]struct{}, len(p.Permissions))
	for _, perm := range p.Permissions {
		if !ValidPermission(perm) {
			return protoErr(ErrCodeInvalidField, "unknown permission %q", perm)
		}
		if _, dup := seen[perm]; dup {
			return protoErr(ErrCodeInvalidField, "duplicate permission %q", perm)
		}
		seen[perm] = struct{}{}
	}
	return nil
}

func clonePairedClient(p PairedClient) PairedClient {
	p.Permissions = append([]Permission(nil), p.Permissions...)
	return p
}

// pairedClientStore persists authorized controllers. Implementations must be
// safe for concurrent use.
type pairedClientStore interface {
	Get(clientID string) (PairedClient, bool, error)
	Put(client PairedClient) error
	Revoke(clientID string) error
	List() ([]PairedClient, error)
}

// MemoryClientStore is a thread-safe in-memory pairedClientStore for tests and
// preview. Production hosts should provide a persistent store.
type MemoryClientStore struct {
	mu      sync.RWMutex
	clients map[string]PairedClient
	max     int
}

// NewMemoryClientStore creates an empty store.
func NewMemoryClientStore() *MemoryClientStore {
	return &MemoryClientStore{clients: make(map[string]PairedClient), max: MaxPairedClients}
}

// Get returns the paired client.
func (s *MemoryClientStore) Get(clientID string) (PairedClient, bool, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	c, ok := s.clients[clientID]
	return clonePairedClient(c), ok, nil
}

// Put inserts or replaces an authorized client.
func (s *MemoryClientStore) Put(client PairedClient) error {
	if err := client.Validate(); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, exists := s.clients[client.ClientID]; !exists && len(s.clients) >= s.max {
		return protoErr(ErrCodeStoreFull, "paired client store is full")
	}
	s.clients[client.ClientID] = clonePairedClient(client)
	return nil
}

// Revoke removes a client. Revoking an unknown id succeeds.
func (s *MemoryClientStore) Revoke(clientID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.clients, clientID)
	return nil
}

// List returns all paired clients sorted by ClientID.
func (s *MemoryClientStore) List() ([]PairedClient, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]PairedClient, 0, len(s.clients))
	for _, c := range s.clients {
		out = append(out, clonePairedClient(c))
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ClientID < out[j].ClientID })
	return out, nil
}

// FileClientStore persists paired clients as a JSON file with 0600
// permissions (used by the bridge so pairing survives restarts).
type FileClientStore struct {
	mu      sync.Mutex
	path    string
	clients map[string]PairedClient
	max     int
}

// migrateLegacyPermissions upgrades paired clients created by app versions
// whose permission picker had no status.read / profile.read scopes. Those
// clients were approved with sms.read and could never sync device status or
// SIM profiles. The two added permissions are read-only; no write scope is
// granted implicitly. Records that already contain either new scope are left
// untouched, so an explicit user downgrade is not undone.
func migrateLegacyPermissions(c *PairedClient) bool {
	has := make(map[Permission]bool, len(c.Permissions))
	for _, p := range c.Permissions {
		has[p] = true
	}
	if !has[PermSMSRead] || has[PermStatusRead] || has[PermProfileRead] {
		return false
	}
	c.Permissions = append(c.Permissions, PermStatusRead, PermProfileRead)
	return true
}

// NewFileClientStore loads (or initializes) the store at path.
func NewFileClientStore(path string) (*FileClientStore, error) {
	if path == "" {
		return nil, errors.New("store path is required")
	}
	s := &FileClientStore{path: path, clients: make(map[string]PairedClient), max: MaxPairedClients}
	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return s, nil
		}
		return nil, fmt.Errorf("read paired clients: %w", err)
	}
	if len(bytes.TrimSpace(data)) > 0 {
		var list []PairedClient
		if err := json.Unmarshal(data, &list); err != nil {
			return nil, fmt.Errorf("parse paired clients: %w", err)
		}
		migrated := false
		for i := range list {
			c := list[i]
			if migrateLegacyPermissions(&c) {
				migrated = true
			}
			if err := c.Validate(); err != nil {
				return nil, fmt.Errorf("invalid paired client record: %w", err)
			}
			s.clients[c.ClientID] = clonePairedClient(c)
		}
		if migrated {
			if err := s.saveLocked(); err != nil {
				return nil, fmt.Errorf("persist migrated paired clients: %w", err)
			}
		}
	}
	return s, nil
}

// Get returns the paired client.
func (s *FileClientStore) Get(clientID string) (PairedClient, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c, ok := s.clients[clientID]
	return clonePairedClient(c), ok, nil
}

// Put inserts or replaces an authorized client and persists the file.
func (s *FileClientStore) Put(client PairedClient) error {
	if err := client.Validate(); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	old, exists := s.clients[client.ClientID]
	if !exists && len(s.clients) >= s.max {
		return protoErr(ErrCodeStoreFull, "paired client store is full")
	}
	s.clients[client.ClientID] = clonePairedClient(client)
	if err := s.saveLocked(); err != nil {
		if exists {
			s.clients[client.ClientID] = old
		} else {
			delete(s.clients, client.ClientID)
		}
		return err
	}
	return nil
}

// Revoke removes a client and persists the file.
func (s *FileClientStore) Revoke(clientID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	old, exists := s.clients[clientID]
	if !exists {
		return nil
	}
	delete(s.clients, clientID)
	if err := s.saveLocked(); err != nil {
		s.clients[clientID] = old
		return err
	}
	return nil
}

// List returns all paired clients sorted by ClientID.
func (s *FileClientStore) List() ([]PairedClient, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]PairedClient, 0, len(s.clients))
	for _, c := range s.clients {
		out = append(out, clonePairedClient(c))
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ClientID < out[j].ClientID })
	return out, nil
}

func (s *FileClientStore) saveLocked() error {
	out := make([]PairedClient, 0, len(s.clients))
	for _, c := range s.clients {
		out = append(out, clonePairedClient(c))
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ClientID < out[j].ClientID })
	data, err := json.MarshalIndent(out, "", "  ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(s.path)
	tmp, err := os.CreateTemp(dir, ".paired-*.tmp")
	if err != nil {
		return fmt.Errorf("create temp store file: %w", err)
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if err := tmp.Chmod(0o600); err != nil && !isWindows() {
		tmp.Close()
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpName, s.path); err != nil {
		return fmt.Errorf("replace paired client store: %w", err)
	}
	return nil
}

// PairRequestInfo describes a device waiting for the host user to confirm the
// pairing code shown on screen.
type PairRequestInfo struct {
	ClientID    string `json:"clientId"`
	DeviceName  string `json:"deviceName"`
	NodeID      string `json:"nodeId"`
	PublicKey   string `json:"publicKey"`
	RequestedAt int64  `json:"requestedAt"`
}

// PairingOffer is returned once when a token is issued; the raw token is only
// meant to be rendered into the QR code and never logged.
type PairingOffer struct {
	Token     string `json:"pairingToken"`
	ExpiresAt int64  `json:"expiresAt"`
}

// PairDecision is the result of evaluating a pair request.
type PairDecision struct {
	Status string
	Client PairedClient
}

type pairingTokenState struct {
	expiresAt   time.Time
	approved    bool
	rejected    bool
	consumed    bool
	permissions []Permission
	pending     *PairRequestInfo
	issuedAt    time.Time
}

// PairingRegistry issues and redeems one-time QR pairing tokens for a host.
// A pair request first registers the pending device (status pending). The host
// UI lists it with Pending(), shows the device name to the user and calls
// Approve(token, permissions) after confirmation. The client then repeats the
// pair request (same token, same key) and receives status approved with the
// newly registered PairedClient.
type PairingRegistry struct {
	mu         sync.Mutex
	hostID     string
	hostNodeID string
	ttl        time.Duration
	tokens     map[string]*pairingTokenState // key: sha256(raw token)
	order      []string
	maxTokens  int
	now        func() time.Time
}

// NewPairingRegistry creates a registry for hostID / hostNodeID. ttl zero
// means DefaultPairingTTL; ttl is clamped to 10s..10min.
func NewPairingRegistry(hostID, hostNodeID string, ttl time.Duration) (*PairingRegistry, error) {
	if !IsValidHostID(hostID) {
		return nil, fmt.Errorf("invalid hostId %q", hostID)
	}
	if !IsValidNodeID(hostNodeID) {
		return nil, fmt.Errorf("invalid hostNodeID %q", hostNodeID)
	}
	if ttl == 0 {
		ttl = DefaultPairingTTL
	}
	if ttl < 10*time.Second || ttl > 10*time.Minute {
		return nil, fmt.Errorf("pairing ttl %v out of range 10s..10min", ttl)
	}
	return &PairingRegistry{
		hostID: hostID, hostNodeID: hostNodeID, ttl: ttl,
		tokens: make(map[string]*pairingTokenState), maxTokens: 8, now: time.Now,
	}, nil
}

// Issue creates a new one-time pairing token valid for the registry TTL.
func (r *PairingRegistry) Issue() (PairingOffer, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	r.pruneLocked(now)
	if len(r.tokens) >= r.maxTokens {
		return PairingOffer{}, protoErr(ErrCodeRateLimited, "too many active pairing tokens")
	}
	var raw [24]byte
	if _, err := io.ReadFull(rand.Reader, raw[:]); err != nil {
		return PairingOffer{}, protoErr(ErrCodeInternal, "generate pairing token: %v", err)
	}
	token := base64.RawURLEncoding.EncodeToString(raw[:])
	hash := sha256Hex(token)
	st := &pairingTokenState{expiresAt: now.Add(r.ttl), issuedAt: now}
	r.tokens[hash] = st
	r.order = append(r.order, hash)
	return PairingOffer{Token: token, ExpiresAt: st.expiresAt.UnixMilli()}, nil
}

func (r *PairingRegistry) pruneLocked(now time.Time) {
	kept := r.order[:0]
	for _, h := range r.order {
		st, ok := r.tokens[h]
		if !ok || (!st.consumed && now.After(st.expiresAt)) || st.consumed {
			delete(r.tokens, h)
			continue
		}
		kept = append(kept, h)
	}
	r.order = kept
}

// Approve confirms a pending pairing token with the permissions the host user
// granted.
func (r *PairingRegistry) Approve(token string, perms []Permission) error {
	if !pairingTokRe.MatchString(token) {
		return protoErr(ErrCodePairingInvalid, "invalid pairing token")
	}
	if len(perms) == 0 {
		return protoErr(ErrCodeInvalidField, "at least one permission is required to approve a pairing")
	}
	seen := make(map[Permission]struct{}, len(perms))
	clean := make([]Permission, 0, len(perms))
	for _, p := range perms {
		if !ValidPermission(p) {
			return protoErr(ErrCodeInvalidField, "unknown permission %q", p)
		}
		if _, dup := seen[p]; dup {
			continue
		}
		seen[p] = struct{}{}
		clean = append(clean, p)
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	st, ok := r.tokens[sha256Hex(token)]
	if !ok || st.consumed {
		return protoErr(ErrCodePairingInvalid, "unknown or already used pairing token")
	}
	if now.After(st.expiresAt) {
		return protoErr(ErrCodePairingExpired, "pairing token has expired")
	}
	if st.rejected {
		return protoErr(ErrCodePairingRejected, "pairing request was rejected")
	}
	if st.pending == nil {
		return protoErr(ErrCodePairingPending, "no device has requested pairing with this token yet")
	}
	st.approved = true
	st.permissions = clean
	return nil
}

// Reject refuses a pairing request so the device cannot retry with the same
// token.
func (r *PairingRegistry) Reject(token string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	st, ok := r.tokens[sha256Hex(token)]
	if !ok || st.consumed {
		return protoErr(ErrCodePairingInvalid, "unknown or already used pairing token")
	}
	st.rejected = true
	st.approved = false
	return nil
}

// Pending lists devices that requested pairing and await user confirmation.
func (r *PairingRegistry) Pending() []PairRequestInfo {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	var out []PairRequestInfo
	for _, h := range r.order {
		st, ok := r.tokens[h]
		if !ok || st.pending == nil || st.approved || st.rejected || st.consumed || now.After(st.expiresAt) {
			continue
		}
		out = append(out, *st.pending)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].RequestedAt != out[j].RequestedAt {
			return out[i].RequestedAt < out[j].RequestedAt
		}
		return out[i].ClientID < out[j].ClientID
	})
	return out
}

// VerifyPairRequest checks signature, challenge, timestamps and token state.
// The returned decision is either pending or approved. On approval the token
// is consumed and the PairedClient to persist is returned in decision.Client.
func (r *PairingRegistry) VerifyPairRequest(req PairRequest, challenge string, challengeExpiresAt time.Time) (PairDecision, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	pub, clientID, err := VerifyPairSignature(req, r.hostID, r.hostNodeID, challenge, challengeExpiresAt, now)
	if err != nil {
		return PairDecision{}, err
	}
	st, ok := r.tokens[sha256Hex(req.PairingToken)]
	if !ok || st.consumed {
		return PairDecision{}, protoErr(ErrCodePairingInvalid, "unknown or already used pairing token")
	}
	if now.After(st.expiresAt) {
		return PairDecision{}, protoErr(ErrCodePairingExpired, "pairing token has expired")
	}
	if st.rejected {
		return PairDecision{}, protoErr(ErrCodePairingRejected, "pairing request was rejected")
	}
	if st.pending != nil && st.pending.ClientID != clientID {
		return PairDecision{}, protoErr(ErrCodePairingInvalid, "pairing token already bound to another device")
	}
	if st.pending == nil {
		st.pending = &PairRequestInfo{
			ClientID:    clientID,
			DeviceName:  req.DeviceName,
			NodeID:      req.ClientNodeID,
			PublicKey:   base64.StdEncoding.EncodeToString(pub),
			RequestedAt: now.UnixMilli(),
		}
	}
	client := PairedClient{
		ClientID:    clientID,
		PublicKey:   base64.StdEncoding.EncodeToString(pub),
		NodeID:      req.ClientNodeID,
		DeviceName:  req.DeviceName,
		Permissions: append([]Permission(nil), st.permissions...),
		PairedAt:    now.UnixMilli(),
	}
	if !st.approved {
		return PairDecision{Status: pairingStatusPending, Client: PairedClient{ClientID: clientID, DeviceName: req.DeviceName, NodeID: req.ClientNodeID, PublicKey: client.PublicKey}}, nil
	}
	if err := client.Validate(); err != nil {
		return PairDecision{}, err
	}
	st.consumed = true
	st.pending = nil
	delete(r.tokens, sha256Hex(req.PairingToken))
	return PairDecision{Status: pairingStatusApproved, Client: client}, nil
}

// isWindows reports the host OS; used only to skip POSIX-only chmod checks.
func isWindows() bool {
	return os.PathSeparator == '\\'
}

// ensurePrivateDir creates dir with 0700 permissions and verifies it is not
// world/group accessible on POSIX systems.
func ensurePrivateDir(dir string) error {
	if dir == "" {
		return errors.New("directory is required")
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create private dir: %w", err)
	}
	info, err := os.Stat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() {
		return fmt.Errorf("%s is not a directory", dir)
	}
	if !isWindows() {
		if err := os.Chmod(dir, 0o700); err != nil {
			return fmt.Errorf("chmod private dir: %w", err)
		}
		info, err = os.Stat(dir)
		if err != nil {
			return err
		}
		if info.Mode().Perm()&0o077 != 0 {
			return fmt.Errorf("state dir %s has insecure permissions %o", dir, info.Mode().Perm())
		}
	}
	return nil
}

// sanitizeForLog strips control characters and truncates s for diagnostics
// output. It is never used for auth material.
func sanitizeForLog(s string, max int) string {
	var b strings.Builder
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			continue
		}
		b.WriteRune(r)
		if b.Len() >= max {
			break
		}
	}
	return b.String()
}
