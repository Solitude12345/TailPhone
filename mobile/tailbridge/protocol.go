// Package tailbridge implements the Go side of TailPhone Direct:
// tailnet node lifecycle (tsnet), device identity and pairing, the Direct v3
// control protocol over WebSocket, and a Pion TURN server on the host's tsnet
// IPv4 address that relays media datagrams through the tsnet UDP stack.
//
// protocol.go contains the Direct v3 wire types, strict JSON validation,
// identifier rules, error codes, operation classification, and the
// idempotency / call / media-generation guards that Host implementations use
// to make side-effecting telephony commands safe to retry.
package tailbridge

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	// ProtocolVersion is the only Direct protocol version accepted by this
	// module. The original browser/server protocol is unrelated.
	ProtocolVersion = 3

	// MaxMessageBytes bounds a single WebSocket text frame and every JSON
	// envelope. Larger frames are rejected before JSON parsing.
	MaxMessageBytes = 256 * 1024
	// MaxSDPBytes bounds an SDP offer/answer carried in args.sdp.
	MaxSDPBytes = 64 * 1024
	// MaxCandidateBytes bounds a single trickle ICE candidate line.
	MaxCandidateBytes = 1024
	// MaxSnapshotStateBytes bounds args.state of a snapshot message.
	MaxSnapshotStateBytes = 96 * 1024
	// MaxSMSBodyBytes bounds a single SMS body.
	MaxSMSBodyBytes = 4096
	// MaxDeviceNameBytes bounds a human readable device name.
	MaxDeviceNameBytes = 64
	// MaxGeneration is the largest accepted ICE generation.
	MaxGeneration = 1_000_000
	// MaxResultDataBytes bounds args.data of a command result.
	MaxResultDataBytes = 64 * 1024
	// MaxEventLogEntries is the default number of host events retained for
	// cursor based resume. Older events force a fresh snapshot.
	MaxEventLogEntries = 256
	// MaxPairedClients is the default cap for a memory paired-client store.
	MaxPairedClients = 64
)

// ErrorCode is an independent, stable error identifier of Direct v3. Error
// text is for humans and may change; callers must branch on ErrorCode.
type ErrorCode string

const (
	ErrCodeInvalidMessage       ErrorCode = "INVALID_MESSAGE"
	ErrCodeUnsupportedVersion   ErrorCode = "UNSUPPORTED_VERSION"
	ErrCodeUnknownOp            ErrorCode = "UNKNOWN_OP"
	ErrCodeInvalidField         ErrorCode = "INVALID_FIELD"
	ErrCodeMessageTooLarge      ErrorCode = "MESSAGE_TOO_LARGE"
	ErrCodeHostIDMismatch       ErrorCode = "HOST_ID_MISMATCH"
	ErrCodeUnauthenticated      ErrorCode = "UNAUTHENTICATED"
	ErrCodeAlreadyAuthenticated ErrorCode = "ALREADY_AUTHENTICATED"
	ErrCodeAuthFailed           ErrorCode = "AUTH_FAILED"
	ErrCodeAuthExpired          ErrorCode = "AUTH_EXPIRED"
	ErrCodeReplayDetected       ErrorCode = "REPLAY_DETECTED"
	ErrCodePeerUnverified       ErrorCode = "PEER_UNVERIFIED"
	ErrCodePeerMismatch         ErrorCode = "PEER_MISMATCH"
	ErrCodeDeviceNotPaired      ErrorCode = "DEVICE_NOT_PAIRED"
	ErrCodeDeviceRevoked        ErrorCode = "DEVICE_REVOKED"
	ErrCodeOpNotAllowed         ErrorCode = "OP_NOT_ALLOWED"
	ErrCodeUnauthorized         ErrorCode = "UNAUTHORIZED"
	ErrCodeRateLimited          ErrorCode = "RATE_LIMITED"
	ErrCodeConnectionLimit      ErrorCode = "CONNECTION_LIMIT"
	ErrCodeRequestConflict      ErrorCode = "REQUEST_CONFLICT"
	ErrCodeRequestInFlight      ErrorCode = "REQUEST_IN_FLIGHT"
	ErrCodeResultUnknown        ErrorCode = "REQUEST_RESULT_UNKNOWN"
	ErrCodeCallNotFound         ErrorCode = "CALL_NOT_FOUND"
	ErrCodeCallEnded            ErrorCode = "CALL_ENDED"
	ErrCodeSessionNotFound      ErrorCode = "SESSION_NOT_FOUND"
	ErrCodeSessionClosed        ErrorCode = "SESSION_CLOSED"
	ErrCodeSessionConflict      ErrorCode = "SESSION_CONFLICT"
	ErrCodeSessionLimit         ErrorCode = "SESSION_LIMIT"
	ErrCodeGenerationStale      ErrorCode = "GENERATION_STALE"
	ErrCodePairingInvalid       ErrorCode = "PAIRING_INVALID"
	ErrCodePairingExpired       ErrorCode = "PAIRING_EXPIRED"
	ErrCodePairingPending       ErrorCode = "PAIRING_PENDING"
	ErrCodePairingRejected      ErrorCode = "PAIRING_REJECTED"
	ErrCodeHandlerUnavailable   ErrorCode = "HANDLER_UNAVAILABLE"
	ErrCodeCommandFailed        ErrorCode = "COMMAND_FAILED"
	ErrCodeStoreFull            ErrorCode = "STORE_FULL"
	ErrCodeInternal             ErrorCode = "INTERNAL"
)

var allErrorCodes = []ErrorCode{
	ErrCodeInvalidMessage, ErrCodeUnsupportedVersion, ErrCodeUnknownOp, ErrCodeInvalidField,
	ErrCodeMessageTooLarge, ErrCodeHostIDMismatch, ErrCodeUnauthenticated, ErrCodeAlreadyAuthenticated,
	ErrCodeAuthFailed, ErrCodeAuthExpired, ErrCodeReplayDetected, ErrCodePeerUnverified,
	ErrCodePeerMismatch, ErrCodeDeviceNotPaired, ErrCodeDeviceRevoked, ErrCodeOpNotAllowed,
	ErrCodeUnauthorized, ErrCodeRateLimited, ErrCodeConnectionLimit, ErrCodeRequestConflict,
	ErrCodeRequestInFlight, ErrCodeResultUnknown, ErrCodeCallNotFound, ErrCodeCallEnded,
	ErrCodeSessionNotFound, ErrCodeSessionClosed, ErrCodeSessionConflict, ErrCodeSessionLimit,
	ErrCodeGenerationStale, ErrCodePairingInvalid, ErrCodePairingExpired, ErrCodePairingPending,
	ErrCodePairingRejected, ErrCodeHandlerUnavailable, ErrCodeCommandFailed, ErrCodeStoreFull,
	ErrCodeInternal,
}

// Valid reports whether c is one of the defined Direct v3 error codes.
func (c ErrorCode) Valid() bool {
	for _, k := range allErrorCodes {
		if c == k {
			return true
		}
	}
	return false
}

// ProtocolError carries a Direct v3 error code, the offending field (when
// known) and a human readable message. Use ErrorCodeOf to recover the code.
type ProtocolError struct {
	Code    ErrorCode
	Field   string
	Message string
}

func (e *ProtocolError) Error() string {
	if e.Field != "" {
		return fmt.Sprintf("%s (%s): %s", e.Code, e.Field, e.Message)
	}
	return fmt.Sprintf("%s: %s", e.Code, e.Message)
}

// ErrorCodeOf extracts the Direct v3 error code from err. Unclassified errors
// map to ErrCodeInternal.
func ErrorCodeOf(err error) ErrorCode {
	if err == nil {
		return ""
	}
	var pe *ProtocolError
	if errors.As(err, &pe) {
		return pe.Code
	}
	return ErrCodeInternal
}

func protoErr(code ErrorCode, format string, a ...any) *ProtocolError {
	return &ProtocolError{Code: code, Message: fmt.Sprintf(format, a...)}
}

func fieldErr(field, format string, a ...any) *ProtocolError {
	return &ProtocolError{Code: ErrCodeInvalidField, Field: field, Message: fmt.Sprintf(format, a...)}
}

// Permission is an application level capability granted to a paired client.
type Permission string

const (
	PermStatusRead    Permission = "status.read"
	PermProfileRead   Permission = "profile.read"
	PermProfileSwitch Permission = "profile.switch"
	PermSMSRead       Permission = "sms.read"
	PermSMSSend       Permission = "sms.send"
	PermCallControl   Permission = "call.control"
	// PermCallLog allows a paired controller to read the host's system call
	// log (READ_CALL_LOG). Like screen.control it is deliberately not part of
	// any default grant: the user must enable it per paired device.
	PermCallLog     Permission = "call.log"
	PermMedia       Permission = "media"
	PermDiagnostics Permission = "diagnostics"
	// PermScreenControl allows a paired controller to view and drive the
	// host's screen (remote control). It is deliberately not part of any
	// default grant: the user must enable it per paired device.
	PermScreenControl Permission = "screen.control"
)

var allPermissions = []Permission{
	PermStatusRead, PermProfileRead, PermProfileSwitch, PermSMSRead,
	PermSMSSend, PermCallControl, PermCallLog, PermMedia, PermDiagnostics,
	PermScreenControl,
}

// ValidPermission reports whether p is a defined capability name.
func ValidPermission(p Permission) bool {
	for _, k := range allPermissions {
		if p == k {
			return true
		}
	}
	return false
}

// HasPermission reports whether granted contains want.
func HasPermission(granted []Permission, want Permission) bool {
	for _, g := range granted {
		if g == want {
			return true
		}
	}
	return false
}

// EndpointRole identifies which side of the control connection is validating
// a message: the Host receives client requests/commands, the Client receives
// host events/responses.
type EndpointRole string

const (
	RoleHost   EndpointRole = "host"
	RoleClient EndpointRole = "client"
)

// Op names a Direct v3 operation. The same string may be valid in only one
// direction or in both directions with different argument shapes.
type Op string

const (
	OpHello         Op = "hello"
	OpAuth          Op = "auth"
	OpPair          Op = "pair"
	OpResume        Op = "resume"
	OpSnapshot      Op = "snapshot"
	OpPing          Op = "ping"
	OpPong          Op = "pong"
	OpError         Op = "error"
	OpResult        Op = "result"
	OpStatus        Op = "status"
	OpProfiles      Op = "profiles"
	OpProfileUpdate Op = "profile_update"
	OpSwitchProfile Op = "switch_profile"
	OpReserve       Op = "reserve"
	OpOffer         Op = "offer"
	OpAnswerSDP     Op = "answer_sdp"
	OpCandidate     Op = "candidate"
	OpMediaReady    Op = "media_ready"
	OpRelease       Op = "release"
	OpDial          Op = "dial"
	OpAnswerCall    Op = "answer_call"
	OpHangup        Op = "hangup"
	OpCallState     Op = "call_state"
	OpSMSHistory    Op = "sms_history"
	OpSMSSend       Op = "sms_send"
	OpSMSReceived   Op = "sms_received"
	OpSMSStatus     Op = "sms_status"
	// OpCallLog reads the host's system call log (READ_CALL_LOG). It is a
	// read-class query like sms_history but gated by its own permission.
	OpCallLog    Op = "call_log"
	OpMediaStats Op = "media_stats"
	// OpRemoteTicket asks the host for a one-time ticket that authorizes one
	// WebSocket connection to the host's dedicated screen port.
	OpRemoteTicket Op = "remote_ticket"
)

// OpClass groups operations by their risk and routing rules.
type OpClass string

const (
	// OpClassSession covers handshake, pairing, liveness and sync.
	OpClassSession OpClass = "session"
	// OpClassRead covers state queries without side effects.
	OpClassRead OpClass = "read"
	// OpClassSideEffect covers telephony commands that change the outside
	// world and therefore require requestId + idempotency tracking.
	OpClassSideEffect OpClass = "side_effect"
	// OpClassMedia covers WebRTC session reservation, signaling and release.
	OpClassMedia OpClass = "media"
	// OpClassEvent covers host->client sequenced events used for resume.
	OpClassEvent OpClass = "event"
)

type requestIDRule int

const (
	reqNone requestIDRule = iota
	reqOptional
	reqRequired
)

type callIDRule int

const (
	callNone callIDRule = iota
	callRequired
)

type opSpec struct {
	class         OpClass
	clientToHost  bool
	hostToClient  bool
	requestID     requestIDRule
	needSessionID bool
	callID        callIDRule
	needGen       bool
	seq           bool
	permission    Permission
}

var opTable = map[Op]opSpec{
	OpHello:         {class: OpClassSession, hostToClient: true},
	OpAuth:          {class: OpClassSession, clientToHost: true},
	OpPair:          {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpResume:        {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpSnapshot:      {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpPing:          {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpPong:          {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpError:         {class: OpClassSession, clientToHost: true, hostToClient: true},
	OpResult:        {class: OpClassSession, hostToClient: true, requestID: reqRequired},
	OpStatus:        {class: OpClassRead, clientToHost: true, hostToClient: true, permission: PermStatusRead},
	OpProfiles:      {class: OpClassRead, clientToHost: true, hostToClient: true, permission: PermProfileRead},
	OpProfileUpdate: {class: OpClassEvent, hostToClient: true, seq: true},
	OpSwitchProfile: {class: OpClassSideEffect, clientToHost: true, requestID: reqRequired, permission: PermProfileSwitch},
	OpReserve:       {class: OpClassMedia, clientToHost: true, needSessionID: true, permission: PermMedia},
	OpOffer:         {class: OpClassMedia, clientToHost: true, needSessionID: true, needGen: true, permission: PermMedia},
	OpAnswerSDP:     {class: OpClassMedia, hostToClient: true, needSessionID: true, needGen: true},
	OpCandidate:     {class: OpClassMedia, clientToHost: true, hostToClient: true, needSessionID: true, needGen: true, permission: PermMedia},
	OpMediaReady:    {class: OpClassMedia, clientToHost: true, hostToClient: true, needSessionID: true, needGen: true, permission: PermMedia},
	OpRelease:       {class: OpClassMedia, clientToHost: true, hostToClient: true, needSessionID: true, needGen: true, permission: PermMedia},
	OpDial:          {class: OpClassSideEffect, clientToHost: true, requestID: reqRequired, permission: PermCallControl},
	OpAnswerCall:    {class: OpClassSideEffect, clientToHost: true, requestID: reqRequired, callID: callRequired, permission: PermCallControl},
	OpHangup:        {class: OpClassSideEffect, clientToHost: true, requestID: reqRequired, callID: callRequired, permission: PermCallControl},
	OpCallState:     {class: OpClassEvent, hostToClient: true, callID: callRequired, seq: true},
	OpSMSHistory:    {class: OpClassRead, clientToHost: true, hostToClient: true, permission: PermSMSRead},
	OpSMSSend:       {class: OpClassSideEffect, clientToHost: true, requestID: reqRequired, permission: PermSMSSend},
	OpSMSReceived:   {class: OpClassEvent, hostToClient: true, seq: true},
	OpSMSStatus:     {class: OpClassEvent, hostToClient: true, seq: true},
	OpCallLog:       {class: OpClassRead, clientToHost: true, hostToClient: true, permission: PermCallLog},
	OpMediaStats:    {class: OpClassMedia, clientToHost: true, hostToClient: true, needSessionID: true, needGen: true, permission: PermDiagnostics},
	// remote_ticket is a read-class request whose response is the ticket
	// itself. Like status/profiles it flows in both directions so the host
	// can answer on the requesting connection.
	OpRemoteTicket: {class: OpClassRead, clientToHost: true, hostToClient: true, permission: PermScreenControl},
}

// Envelope is the Direct v3 message envelope. Field presence is strict:
// requestId is only allowed on operations that define it, sessionId only on
// media operations, callId only on call operations, generation only on
// generation-bound media operations, and seq only on host events.
type Envelope struct {
	V          int             `json:"v"`
	HostID     string          `json:"hostId,omitempty"`
	RequestID  string          `json:"requestId,omitempty"`
	SessionID  string          `json:"sessionId,omitempty"`
	CallID     string          `json:"callId,omitempty"`
	Generation int             `json:"generation,omitempty"`
	Seq        uint64          `json:"seq,omitempty"`
	Op         Op              `json:"op"`
	Args       json.RawMessage `json:"args"`
}

var (
	hostIDRe       = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
	requestIDRe    = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{7,63}$`)
	opaqueIDRe     = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{7,63}$`)
	profileIDRe    = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,15}$`)
	clientIDRe     = regexp.MustCompile(`^[0-9a-f]{32}$`)
	nodeIDRe       = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._:-]{2,127}$`)
	pingNonceRe    = regexp.MustCompile(`^[A-Za-z0-9._:-]{1,64}$`)
	phoneNumRe     = regexp.MustCompile(`^\+?[0-9]{3,20}$`)
	smsPeerRe      = regexp.MustCompile(`^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$`)
	smsIDRe        = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$`)
	pairingTokRe   = regexp.MustCompile(`^[A-Za-z0-9_-]{22,128}$`)
	screenTicketRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,128}$`)
)

// IsValidHostID reports whether s is a valid hostId: lowercase letters, digits,
// '_' and '-', 1..32 chars, starting with a letter or digit.
func IsValidHostID(s string) bool { return hostIDRe.MatchString(s) }

// IsValidRequestID reports whether s is a valid requestId: 8..64 chars from
// [A-Za-z0-9._-], starting with a letter or digit.
func IsValidRequestID(s string) bool { return requestIDRe.MatchString(s) }

// IsValidSessionID reports whether s is a valid media sessionId (8..64 chars,
// [A-Za-z0-9._-], starting with a letter or digit).
func IsValidSessionID(s string) bool { return opaqueIDRe.MatchString(s) }

// IsValidCallID reports whether s is a valid cellular callId (8..64 chars,
// [A-Za-z0-9._-], starting with a letter or digit).
func IsValidCallID(s string) bool { return opaqueIDRe.MatchString(s) }

// IsValidProfileID reports whether s is a valid SIM profile identifier such as
// "sim1" (lowercase, 1..16 chars).
func IsValidProfileID(s string) bool { return profileIDRe.MatchString(s) }

// IsValidClientID reports whether s has the shape of a derived client id
// (32 lowercase hex characters).
func IsValidClientID(s string) bool { return clientIDRe.MatchString(s) }

// IsValidNodeID reports whether s has the shape of a Tailscale stable node id
// or other node identifier (3..128 chars from [A-Za-z0-9._:-]).
func IsValidNodeID(s string) bool { return nodeIDRe.MatchString(s) }

// IsValidGeneration reports whether gen is within 1..MaxGeneration.
func IsValidGeneration(gen int) bool { return gen >= 1 && gen <= MaxGeneration }

// ValidateInbound decodes and fully validates a raw Direct v3 message as seen
// by receiver. For receiver == RoleHost the message must be a client->host
// message; for receiver == RoleClient it must be host->client.
func ValidateInbound(raw []byte, receiver EndpointRole) (Envelope, error) {
	if receiver != RoleHost && receiver != RoleClient {
		return Envelope{}, protoErr(ErrCodeInternal, "invalid receiver role %q", receiver)
	}
	if len(raw) > MaxMessageBytes {
		return Envelope{}, protoErr(ErrCodeMessageTooLarge, "message is %d bytes, limit is %d", len(raw), MaxMessageBytes)
	}
	env, err := DecodeEnvelope(raw)
	if err != nil {
		return Envelope{}, err
	}
	if err := env.ValidateFor(receiver); err != nil {
		return Envelope{}, err
	}
	return env, nil
}

// DecodeEnvelope performs strict structural decoding of an envelope without
// interpreting args. Unknown fields, duplicate keys, trailing data, missing
// args and non-object args are rejected.
func DecodeEnvelope(raw []byte) (Envelope, error) {
	trimmed := bytes.TrimSpace(raw)
	if len(trimmed) == 0 {
		return Envelope{}, protoErr(ErrCodeInvalidMessage, "empty message")
	}
	if trimmed[0] != '{' {
		return Envelope{}, protoErr(ErrCodeInvalidMessage, "message must be a JSON object")
	}
	var env Envelope
	if err := unmarshalStrict(raw, &env); err != nil {
		return Envelope{}, err
	}
	if len(env.Args) == 0 {
		return Envelope{}, fieldErr("args", "args is required")
	}
	argTrim := bytes.TrimSpace(env.Args)
	if len(argTrim) == 0 || argTrim[0] != '{' {
		return Envelope{}, fieldErr("args", "args must be a JSON object")
	}
	return env, nil
}

// ValidateFor checks envelope level rules for a message received by receiver
// and then strictly decodes and validates the typed arguments.
func (e Envelope) ValidateFor(receiver EndpointRole) error {
	if e.V != ProtocolVersion {
		return protoErr(ErrCodeUnsupportedVersion, "unsupported protocol version %d, want %d", e.V, ProtocolVersion)
	}
	spec, ok := opTable[e.Op]
	if !ok {
		return protoErr(ErrCodeUnknownOp, "unknown op %q", string(e.Op))
	}
	toClient := receiver == RoleClient
	if toClient && !spec.hostToClient {
		return protoErr(ErrCodeOpNotAllowed, "op %q is not allowed from host to client", e.Op)
	}
	if !toClient && !spec.clientToHost {
		return protoErr(ErrCodeOpNotAllowed, "op %q is not allowed from client to host", e.Op)
	}
	if !IsValidHostID(e.HostID) {
		return fieldErr("hostId", "invalid hostId %q", e.HostID)
	}
	switch spec.requestID {
	case reqRequired:
		if e.RequestID == "" {
			return fieldErr("requestId", "requestId is required for op %q", e.Op)
		}
		if !IsValidRequestID(e.RequestID) {
			return fieldErr("requestId", "invalid requestId %q", e.RequestID)
		}
	case reqOptional:
		if e.RequestID != "" && !IsValidRequestID(e.RequestID) {
			return fieldErr("requestId", "invalid requestId %q", e.RequestID)
		}
	default:
		if e.RequestID != "" {
			return fieldErr("requestId", "requestId is not allowed for op %q", e.Op)
		}
	}
	if spec.needSessionID {
		if !IsValidSessionID(e.SessionID) {
			return fieldErr("sessionId", "invalid or missing sessionId %q for op %q", e.SessionID, e.Op)
		}
	} else if e.SessionID != "" {
		return fieldErr("sessionId", "sessionId is not allowed for op %q", e.Op)
	}
	if spec.callID == callRequired {
		if !IsValidCallID(e.CallID) {
			return fieldErr("callId", "invalid or missing callId %q for op %q", e.CallID, e.Op)
		}
	} else if e.CallID != "" {
		return fieldErr("callId", "callId is not allowed for op %q", e.Op)
	}
	if spec.needGen {
		if !IsValidGeneration(e.Generation) {
			return fieldErr("generation", "generation must be in 1..%d for op %q", MaxGeneration, e.Op)
		}
	} else if e.Generation != 0 {
		return fieldErr("generation", "generation is not allowed for op %q", e.Op)
	}
	if toClient && spec.seq {
		if e.Seq == 0 {
			return fieldErr("seq", "seq is required on host event %q", e.Op)
		}
	} else if e.Seq != 0 {
		return fieldErr("seq", "seq is not allowed for op %q from %s", e.Op, receiver)
	}
	return e.validateArgs(toClient)
}

func (e Envelope) validateArgs(toClient bool) error {
	decode := func(dst any) error {
		if err := unmarshalStrict(e.Args, dst); err != nil {
			return err
		}
		if v, ok := dst.(interface{ validate() error }); ok {
			return v.validate()
		}
		return nil
	}
	if !toClient {
		// client -> host
		switch e.Op {
		case OpAuth:
			var a AuthArgs
			return decode(&a)
		case OpPair:
			var a PairRequest
			return decode(&a)
		case OpResume:
			var a ResumeRequest
			return decode(&a)
		case OpSnapshot:
			var a SnapshotRequest
			return decode(&a)
		case OpPing, OpPong:
			var a NonceArgs
			return decode(&a)
		case OpError:
			var a ErrorArgs
			return decode(&a)
		case OpResult:
			return protoErr(ErrCodeOpNotAllowed, "result is only sent by host")
		case OpStatus:
			var a StatusRequest
			return decode(&a)
		case OpProfiles:
			var a ProfilesRequest
			return decode(&a)
		case OpSwitchProfile:
			var a SwitchProfileArgs
			return decode(&a)
		case OpReserve:
			var a ReserveArgs
			return decode(&a)
		case OpOffer:
			var a SDPArgs
			return decode(&a)
		case OpAnswerSDP:
			return protoErr(ErrCodeOpNotAllowed, "answer_sdp is only sent by host")
		case OpCandidate:
			var a CandidateArgs
			return decode(&a)
		case OpMediaReady:
			var a MediaReadyArgs
			return decode(&a)
		case OpRelease:
			var a ReleaseArgs
			return decode(&a)
		case OpDial:
			var a DialArgs
			return decode(&a)
		case OpAnswerCall, OpHangup:
			var a CallActionArgs
			return decode(&a)
		case OpSMSHistory:
			var a SMSHistoryRequest
			return decode(&a)
		case OpCallLog:
			var a CallLogRequest
			return decode(&a)
		case OpSMSSend:
			var a SMSSendArgs
			return decode(&a)
		case OpMediaStats:
			var a MediaStatsArgs
			return decode(&a)
		case OpRemoteTicket:
			var a RemoteTicketArgs
			return decode(&a)
		}
		return protoErr(ErrCodeOpNotAllowed, "op %q is not accepted by host", e.Op)
	}
	// host -> client
	switch e.Op {
	case OpHello:
		var a HelloArgs
		return decode(&a)
	case OpPair:
		var a PairResult
		return decode(&a)
	case OpResume:
		var a ResumeAck
		return decode(&a)
	case OpSnapshot:
		var a SnapshotData
		return decode(&a)
	case OpPing, OpPong:
		var a NonceArgs
		return decode(&a)
	case OpError:
		var a ErrorArgs
		return decode(&a)
	case OpResult:
		var a ResultData
		return decode(&a)
	case OpStatus:
		var a StatusData
		return decode(&a)
	case OpProfiles:
		var a ProfilesData
		return decode(&a)
	case OpProfileUpdate:
		var a ProfileUpdateArgs
		return decode(&a)
	case OpAnswerSDP:
		var a SDPArgs
		return decode(&a)
	case OpCandidate:
		var a CandidateArgs
		return decode(&a)
	case OpMediaReady:
		var a MediaReadyArgs
		return decode(&a)
	case OpRelease:
		var a ReleaseArgs
		return decode(&a)
	case OpCallState:
		var a CallStateArgs
		return decode(&a)
	case OpSMSHistory:
		var a SMSHistoryData
		return decode(&a)
	case OpCallLog:
		var a CallLogData
		return decode(&a)
	case OpSMSReceived:
		var a SMSReceivedArgs
		return decode(&a)
	case OpSMSStatus:
		var a SMSStatusArgs
		return decode(&a)
	case OpMediaStats:
		var a MediaStatsArgs
		return decode(&a)
	case OpRemoteTicket:
		var a RemoteTicketData
		return decode(&a)
	}
	return protoErr(ErrCodeOpNotAllowed, "op %q is not sent by host", e.Op)
}

// BuildEnvelope constructs a Direct v3 envelope for op with args marshalled as
// JSON. The caller fills RequestID/SessionID/CallID/Generation as needed and
// must validate or encode before sending.
func BuildEnvelope(hostID string, op Op, args any) (Envelope, error) {
	if args == nil {
		args = struct{}{}
	}
	raw, err := json.Marshal(args)
	if err != nil {
		return Envelope{}, protoErr(ErrCodeInternal, "marshal args for %q: %v", op, err)
	}
	return Envelope{V: ProtocolVersion, HostID: hostID, Op: op, Args: raw}, nil
}

// EncodeEnvelope serializes env, defaulting v to 3 and missing args to {}.
func EncodeEnvelope(env Envelope) ([]byte, error) {
	if env.V == 0 {
		env.V = ProtocolVersion
	}
	if len(env.Args) == 0 {
		env.Args = json.RawMessage(`{}`)
	}
	data, err := json.Marshal(env)
	if err != nil {
		return nil, protoErr(ErrCodeInternal, "encode envelope: %v", err)
	}
	if len(data) > MaxMessageBytes {
		return nil, protoErr(ErrCodeMessageTooLarge, "encoded message is %d bytes, limit is %d", len(data), MaxMessageBytes)
	}
	return data, nil
}

// cloneEnvelope deep-copies the Args slice so queued/logged envelopes cannot
// be mutated by callers.
func cloneEnvelope(env Envelope) Envelope {
	env.Args = append(json.RawMessage(nil), env.Args...)
	return env
}

// IsSideEffectOp reports whether op changes outside state (telephony, SMS,
// SIM switching) and must carry requestId and pass the idempotency ledger.
func IsSideEffectOp(op Op) bool {
	spec, ok := opTable[op]
	return ok && spec.class == OpClassSideEffect
}

// IsEventOp reports whether op is a host->client sequenced event that is
// retained in the resume log.
func IsEventOp(op Op) bool {
	spec, ok := opTable[op]
	return ok && spec.seq
}

// ---------------------------------------------------------------------------
// Strict JSON helpers
// ---------------------------------------------------------------------------

// checkDuplicateKeys walks the token stream of data and rejects objects that
// repeat a key. encoding/json silently keeps the last duplicate, which is
// ambiguous for signed/validated control messages, so we reject it up front.
func checkDuplicateKeys(data []byte) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	if err := walkJSONValue(dec, 0); err != nil {
		return err
	}
	if _, err := dec.Token(); err != io.EOF {
		if err == nil {
			return protoErr(ErrCodeInvalidMessage, "trailing data after JSON value")
		}
		return protoErr(ErrCodeInvalidMessage, "malformed json: %v", err)
	}
	return nil
}

const maxJSONDepth = 32

func walkJSONValue(dec *json.Decoder, depth int) error {
	if depth > maxJSONDepth {
		return protoErr(ErrCodeInvalidMessage, "json nesting too deep")
	}
	tok, err := dec.Token()
	if err != nil {
		return protoErr(ErrCodeInvalidMessage, "malformed json: %v", err)
	}
	delim, ok := tok.(json.Delim)
	if !ok {
		return nil
	}
	switch delim {
	case '{':
		seen := make(map[string]struct{})
		for dec.More() {
			keyTok, err := dec.Token()
			if err != nil {
				return protoErr(ErrCodeInvalidMessage, "malformed json: %v", err)
			}
			key, ok := keyTok.(string)
			if !ok {
				return protoErr(ErrCodeInvalidMessage, "object key is not a string")
			}
			if _, dup := seen[key]; dup {
				return fieldErr(key, "duplicate field %q", key)
			}
			seen[key] = struct{}{}
			if err := walkJSONValue(dec, depth+1); err != nil {
				return err
			}
		}
		end, err := dec.Token()
		if err != nil || end != json.Delim('}') {
			return protoErr(ErrCodeInvalidMessage, "malformed json object")
		}
	case '[':
		for dec.More() {
			if err := walkJSONValue(dec, depth+1); err != nil {
				return err
			}
		}
		end, err := dec.Token()
		if err != nil || end != json.Delim(']') {
			return protoErr(ErrCodeInvalidMessage, "malformed json array")
		}
	default:
		return protoErr(ErrCodeInvalidMessage, "unexpected json delimiter %q", delim)
	}
	return nil
}

// unmarshalStrict decodes exactly one JSON value into dst with unknown fields
// and duplicate keys rejected. It is used for envelopes and every args object.
func unmarshalStrict(data []byte, dst any) error {
	if !utf8.Valid(data) {
		return protoErr(ErrCodeInvalidMessage, "message is not valid utf-8")
	}
	trimmed := bytes.TrimSpace(data)
	if len(trimmed) == 0 {
		return protoErr(ErrCodeInvalidMessage, "empty json")
	}
	if trimmed[0] != '{' {
		return fieldErr("args", "expected a JSON object")
	}
	if err := checkDuplicateKeys(trimmed); err != nil {
		return err
	}
	dec := json.NewDecoder(bytes.NewReader(trimmed))
	dec.DisallowUnknownFields()
	if err := dec.Decode(dst); err != nil {
		const unknownPrefix = "json: unknown field "
		if strings.HasPrefix(err.Error(), unknownPrefix) {
			name := strings.Trim(strings.TrimPrefix(err.Error(), unknownPrefix), `"`)
			return fieldErr(name, "unknown field %q", name)
		}
		if strings.HasPrefix(err.Error(), "json: cannot unmarshal") {
			return protoErr(ErrCodeInvalidMessage, "invalid field type: %v", err)
		}
		return protoErr(ErrCodeInvalidMessage, "malformed json: %v", err)
	}
	if _, err := dec.Token(); err != io.EOF {
		return protoErr(ErrCodeInvalidMessage, "trailing data after JSON value")
	}
	return nil
}

// ---------------------------------------------------------------------------
// Typed argument structures
// ---------------------------------------------------------------------------

// NonceArgs is shared by ping and pong.
type NonceArgs struct {
	Nonce string `json:"nonce"`
}

func (a NonceArgs) validate() error {
	if !pingNonceRe.MatchString(a.Nonce) {
		return fieldErr("nonce", "nonce must be 1..64 chars of [A-Za-z0-9._:-]")
	}
	return nil
}

// HelloArgs is sent by the host immediately after the WebSocket connects. It
// carries the one-time challenge the client must sign in auth.
type HelloArgs struct {
	Role               string `json:"role"`
	Protocol           int    `json:"protocol"`
	HostNodeID         string `json:"hostNodeId"`
	HostName           string `json:"hostName"`
	HostPublicKey      string `json:"hostPublicKey"`
	Challenge          string `json:"challenge"`
	ChallengeExpiresAt int64  `json:"challengeExpiresAt"`
	Pairing            bool   `json:"pairing"`
}

func (a HelloArgs) validate() error {
	if a.Role != "host" {
		return fieldErr("role", "role must be \"host\"")
	}
	if a.Protocol != ProtocolVersion {
		return protoErr(ErrCodeUnsupportedVersion, "host protocol %d, want %d", a.Protocol, ProtocolVersion)
	}
	if !IsValidNodeID(a.HostNodeID) {
		return fieldErr("hostNodeId", "invalid hostNodeId %q", a.HostNodeID)
	}
	if err := validateDeviceName("hostName", a.HostName); err != nil {
		return err
	}
	if _, err := DecodePublicKey(a.HostPublicKey); err != nil {
		return fieldErr("hostPublicKey", "invalid hostPublicKey: %v", err)
	}
	if !pairingTokRe.MatchString(a.Challenge) {
		return fieldErr("challenge", "invalid challenge encoding")
	}
	if a.ChallengeExpiresAt <= 0 {
		return fieldErr("challengeExpiresAt", "challengeExpiresAt must be a unix millisecond timestamp")
	}
	return nil
}

// AuthArgs is the client's answer to hello. Signature is an Ed25519 signature
// over AuthTranscript.CanonicalBytes() made with the paired device key.
type AuthArgs struct {
	ClientID         string `json:"clientId"`
	PublicKey        string `json:"publicKey"`
	ClientNodeID     string `json:"clientNodeId"`
	Challenge        string `json:"challenge"`
	ClientNonce      string `json:"clientNonce"`
	ControlSessionID string `json:"controlSessionId"`
	IssuedAt         int64  `json:"issuedAt"`
	ExpiresAt        int64  `json:"expiresAt"`
	Signature        string `json:"signature"`
}

func (a AuthArgs) validate() error {
	if !IsValidClientID(a.ClientID) {
		return fieldErr("clientId", "invalid clientId %q", a.ClientID)
	}
	if _, err := DecodePublicKey(a.PublicKey); err != nil {
		return fieldErr("publicKey", "invalid publicKey: %v", err)
	}
	if !IsValidNodeID(a.ClientNodeID) {
		return fieldErr("clientNodeId", "invalid clientNodeId %q", a.ClientNodeID)
	}
	if !pairingTokRe.MatchString(a.Challenge) {
		return fieldErr("challenge", "invalid challenge encoding")
	}
	if !pairingTokRe.MatchString(a.ClientNonce) {
		return fieldErr("clientNonce", "invalid clientNonce encoding")
	}
	if !IsValidSessionID(a.ControlSessionID) {
		return fieldErr("controlSessionId", "invalid controlSessionId %q", a.ControlSessionID)
	}
	if err := validateTimestamps("issuedAt", a.IssuedAt, "expiresAt", a.ExpiresAt); err != nil {
		return err
	}
	if _, err := DecodeSignature(a.Signature); err != nil {
		return fieldErr("signature", "invalid signature: %v", err)
	}
	return nil
}

// PairRequest is sent by a client that scanned the host's QR pairing code.
type PairRequest struct {
	PairingToken string `json:"pairingToken"`
	DeviceName   string `json:"deviceName"`
	PublicKey    string `json:"publicKey"`
	ClientNodeID string `json:"clientNodeId"`
	Challenge    string `json:"challenge"`
	ClientNonce  string `json:"clientNonce"`
	IssuedAt     int64  `json:"issuedAt"`
	ExpiresAt    int64  `json:"expiresAt"`
	Signature    string `json:"signature"`
}

func (a PairRequest) validate() error {
	if !pairingTokRe.MatchString(a.PairingToken) {
		return fieldErr("pairingToken", "invalid pairingToken encoding")
	}
	if err := validateDeviceName("deviceName", a.DeviceName); err != nil {
		return err
	}
	if _, err := DecodePublicKey(a.PublicKey); err != nil {
		return fieldErr("publicKey", "invalid publicKey: %v", err)
	}
	if !IsValidNodeID(a.ClientNodeID) {
		return fieldErr("clientNodeId", "invalid clientNodeId %q", a.ClientNodeID)
	}
	if !pairingTokRe.MatchString(a.Challenge) {
		return fieldErr("challenge", "invalid challenge encoding")
	}
	if !pairingTokRe.MatchString(a.ClientNonce) {
		return fieldErr("clientNonce", "invalid clientNonce encoding")
	}
	if err := validateTimestamps("issuedAt", a.IssuedAt, "expiresAt", a.ExpiresAt); err != nil {
		return err
	}
	if _, err := DecodeSignature(a.Signature); err != nil {
		return fieldErr("signature", "invalid signature: %v", err)
	}
	return nil
}

// PairResult is the host's answer to a pair request.
type PairResult struct {
	Status   string `json:"status"`
	ClientID string `json:"clientId"`
}

func (a PairResult) validate() error {
	switch a.Status {
	case "pending", "approved", "rejected":
	default:
		return fieldErr("status", "status must be pending, approved or rejected")
	}
	if !IsValidClientID(a.ClientID) {
		return fieldErr("clientId", "invalid clientId %q", a.ClientID)
	}
	return nil
}

// ResumeRequest asks the host to replay events after Cursor.
type ResumeRequest struct {
	Cursor uint64 `json:"cursor"`
}

func (a ResumeRequest) validate() error { return nil }

// ResumeAck tells the client whether the cursor was replayable.
type ResumeAck struct {
	Status   string `json:"status"`
	Cursor   uint64 `json:"cursor"`
	Replayed int    `json:"replayed"`
}

func (a ResumeAck) validate() error {
	switch a.Status {
	case "resumed", "snapshot_required":
	default:
		return fieldErr("status", "status must be resumed or snapshot_required")
	}
	if a.Replayed < 0 || a.Replayed > MaxEventLogEntries {
		return fieldErr("replayed", "replayed out of range")
	}
	return nil
}

// SnapshotRequest asks the host for a fresh full snapshot.
type SnapshotRequest struct{}

func (a SnapshotRequest) validate() error { return nil }

// SnapshotData is a full host state snapshot at Cursor.
type SnapshotData struct {
	Cursor uint64          `json:"cursor"`
	State  json.RawMessage `json:"state"`
	Reason string          `json:"reason"`
}

func (a SnapshotData) validate() error {
	if len(a.State) == 0 || len(a.State) > MaxSnapshotStateBytes {
		return fieldErr("state", "state must be 1..%d bytes", MaxSnapshotStateBytes)
	}
	if !utf8.Valid(a.State) {
		return fieldErr("state", "state must be valid utf-8 JSON")
	}
	if t := bytes.TrimSpace(a.State); len(t) == 0 || t[0] != '{' {
		return fieldErr("state", "state must be a JSON object")
	}
	if !json.Valid(a.State) {
		return fieldErr("state", "state must be valid JSON")
	}
	switch a.Reason {
	case "auth", "request", "resume_expired":
	default:
		return fieldErr("reason", "reason must be auth, request or resume_expired")
	}
	return nil
}

// ErrorArgs is the body of an error message. RequestID optionally correlates
// the error with a rejected side-effect request.
type ErrorArgs struct {
	Code      ErrorCode `json:"code"`
	Message   string    `json:"message"`
	Retryable bool      `json:"retryable,omitempty"`
	RequestID string    `json:"requestId,omitempty"`
}

func (a ErrorArgs) validate() error {
	if !a.Code.Valid() {
		return fieldErr("code", "unknown error code %q", a.Code)
	}
	if len(a.Message) > 256 || !plainText(a.Message, true) {
		return fieldErr("message", "message must be <=256 bytes of printable text")
	}
	if a.RequestID != "" && !IsValidRequestID(a.RequestID) {
		return fieldErr("requestId", "invalid requestId %q", a.RequestID)
	}
	return nil
}

// Result states of a side-effect command.
const (
	ResultStateSucceeded = "succeeded"
	ResultStateFailed    = "failed"
	ResultStateUnknown   = "unknown"
)

// ResultData is the host's answer to a side-effect command. It carries the
// same requestId in the envelope so the client can correlate it.
type ResultData struct {
	State     string          `json:"state"`
	Duplicate bool            `json:"duplicate,omitempty"`
	Data      json.RawMessage `json:"data,omitempty"`
	Code      ErrorCode       `json:"code,omitempty"`
	Message   string          `json:"message,omitempty"`
	Retryable bool            `json:"retryable,omitempty"`
}

func (a ResultData) validate() error {
	switch a.State {
	case ResultStateSucceeded, ResultStateFailed, ResultStateUnknown:
	default:
		return fieldErr("state", "state must be succeeded, failed or unknown")
	}
	if len(a.Data) > MaxResultDataBytes {
		return fieldErr("data", "data exceeds %d bytes", MaxResultDataBytes)
	}
	if len(a.Data) > 0 && !json.Valid(a.Data) {
		return fieldErr("data", "data must be valid JSON")
	}
	if a.Code != "" && !a.Code.Valid() {
		return fieldErr("code", "unknown error code %q", a.Code)
	}
	if len(a.Message) > 256 || !plainText(a.Message, true) {
		return fieldErr("message", "message must be <=256 bytes of printable text")
	}
	return nil
}

// StatusRequest asks the host for a status update ({}).
type StatusRequest struct{}

func (a StatusRequest) validate() error { return nil }

// StatusData is a host status response/notification.
type StatusData struct {
	TelephonyReady bool   `json:"telephonyReady"`
	BatteryPercent int    `json:"batteryPercent"`
	Charging       bool   `json:"charging"`
	Network        string `json:"network"`
	State          string `json:"state"`
	UpdatedAt      int64  `json:"updatedAt"`
	DeviceModel    string `json:"deviceModel,omitempty"`
	DeviceOS       string `json:"deviceOs,omitempty"`
	// Host storage state. Zero means "unknown / not reported"; when
	// StorageTotalBytes is zero StorageFreeBytes must also be zero, so an
	// old host that never sends these fields stays valid.
	StorageTotalBytes int64 `json:"storageTotalBytes,omitempty"`
	StorageFreeBytes  int64 `json:"storageFreeBytes,omitempty"`
	// Host-side TURN relay for the controller's WebRTC stack. Only the
	// authenticated controller receives these short-lived per-hosting
	// credentials (over the encrypted Direct v3 channel); they are never
	// persisted or logged. Empty means voice relay is unavailable.
	TurnURL      string `json:"turnUrl,omitempty"`
	TurnUsername string `json:"turnUsername,omitempty"`
	TurnPassword string `json:"turnPassword,omitempty"`
}

func (a StatusData) validate() error {
	if a.BatteryPercent < -1 || a.BatteryPercent > 100 {
		return fieldErr("batteryPercent", "batteryPercent must be -1..100")
	}
	if len(a.Network) > 32 || !plainText(a.Network, true) {
		return fieldErr("network", "invalid network")
	}
	if a.State == "" || len(a.State) > 32 || !tokenText(a.State) {
		return fieldErr("state", "invalid state")
	}
	if a.UpdatedAt < 0 {
		return fieldErr("updatedAt", "updatedAt must be non-negative")
	}
	if len(a.DeviceModel) > 64 || !plainText(a.DeviceModel, true) {
		return fieldErr("deviceModel", "invalid deviceModel")
	}
	if len(a.DeviceOS) > 32 || !plainText(a.DeviceOS, true) {
		return fieldErr("deviceOs", "invalid deviceOs")
	}
	if a.StorageTotalBytes < 0 {
		return fieldErr("storageTotalBytes", "storageTotalBytes must be non-negative")
	}
	if a.StorageFreeBytes < 0 {
		return fieldErr("storageFreeBytes", "storageFreeBytes must be non-negative")
	}
	if a.StorageTotalBytes == 0 && a.StorageFreeBytes != 0 {
		return fieldErr("storageTotalBytes", "storageFreeBytes requires storageTotalBytes")
	}
	if a.StorageTotalBytes > 0 && a.StorageFreeBytes > a.StorageTotalBytes {
		return fieldErr("storageFreeBytes", "storageFreeBytes must not exceed storageTotalBytes")
	}
	if len(a.TurnURL) > 256 || !plainText(a.TurnURL, true) {
		return fieldErr("turnUrl", "invalid turnUrl")
	}
	if len(a.TurnUsername) > 128 || !plainText(a.TurnUsername, true) {
		return fieldErr("turnUsername", "invalid turnUsername")
	}
	if len(a.TurnPassword) > 128 || !plainText(a.TurnPassword, true) {
		return fieldErr("turnPassword", "invalid turnPassword")
	}
	return nil
}

// Profile describes one SIM / line profile on the host.
type Profile struct {
	ProfileID   string `json:"profileId"`
	Slot        int    `json:"slot"`
	Carrier     string `json:"carrier,omitempty"`
	ICCIDSuffix string `json:"iccidSuffix,omitempty"`
	Active      bool   `json:"active"`
	Ready       bool   `json:"ready"`
	// PhoneNumber is the host-reported line number, when the platform exposes
	// it. It is optional: an empty value means "unknown", never a placeholder.
	PhoneNumber string `json:"phoneNumber,omitempty"`
	NetworkType string `json:"networkType,omitempty"`
	SignalLevel *int   `json:"signalLevel,omitempty"`
	SignalDbm   *int   `json:"signalDbm,omitempty"`
}

func (p Profile) validate() error {
	if !IsValidProfileID(p.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", p.ProfileID)
	}
	if p.Slot < 0 || p.Slot > 15 {
		return fieldErr("slot", "slot must be 0..15")
	}
	if len(p.Carrier) > 64 || !plainText(p.Carrier, true) {
		return fieldErr("carrier", "invalid carrier")
	}
	if len(p.ICCIDSuffix) > 4 || (p.ICCIDSuffix != "" && !digitsOnly(p.ICCIDSuffix)) {
		return fieldErr("iccidSuffix", "iccidSuffix must be at most 4 digits")
	}
	if p.PhoneNumber != "" && !phoneNumRe.MatchString(p.PhoneNumber) {
		return fieldErr("phoneNumber", "phoneNumber must be 3..20 digits with optional leading +")
	}
	if len(p.NetworkType) > 16 || !plainText(p.NetworkType, true) {
		return fieldErr("networkType", "invalid networkType")
	}
	if p.SignalLevel != nil && (*p.SignalLevel < -1 || *p.SignalLevel > 4) {
		return fieldErr("signalLevel", "signalLevel must be -1..4")
	}
	if p.SignalDbm != nil && (*p.SignalDbm < -200 || *p.SignalDbm > 0) {
		return fieldErr("signalDbm", "signalDbm must be -200..0")
	}
	return nil
}

// ProfilesRequest asks for the current profiles ({}).
type ProfilesRequest struct{}

func (a ProfilesRequest) validate() error { return nil }

// ProfilesData is the response to profiles.
type ProfilesData struct {
	Profiles []Profile `json:"profiles"`
}

func (a ProfilesData) validate() error {
	if len(a.Profiles) > 8 {
		return fieldErr("profiles", "at most 8 profiles")
	}
	seen := make(map[string]struct{}, len(a.Profiles))
	for _, p := range a.Profiles {
		if err := p.validate(); err != nil {
			return err
		}
		if _, dup := seen[p.ProfileID]; dup {
			return fieldErr("profiles", "duplicate profileId %q", p.ProfileID)
		}
		seen[p.ProfileID] = struct{}{}
	}
	return nil
}

// RemoteTicketArgs is the (empty) body of a remote_ticket request. The host
// mints a fresh one-time ticket; the request carries no parameters so a stale
// or replayed request cannot widen the grant.
type RemoteTicketArgs struct{}

func (a RemoteTicketArgs) validate() error { return nil }

// RemoteTicketData is the host's answer to remote_ticket. The ticket is a
// short-lived, single-use bearer secret: it is never logged, never placed in a
// URL query and never broadcast to other controllers.
type RemoteTicketData struct {
	Ticket    string `json:"ticket"`
	Port      int    `json:"port"`
	Path      string `json:"path"`
	ExpiresAt int64  `json:"expiresAt"`
}

func (a RemoteTicketData) validate() error {
	if !screenTicketRe.MatchString(a.Ticket) {
		return fieldErr("ticket", "ticket must be 1..128 base64url characters")
	}
	if a.Port < 1 || a.Port > 65535 {
		return fieldErr("port", "port must be 1..65535")
	}
	if len(a.Path) == 0 || len(a.Path) > 64 || a.Path[0] != '/' {
		return fieldErr("path", "path must start with '/' and be at most 64 bytes")
	}
	if a.ExpiresAt <= 0 {
		return fieldErr("expiresAt", "expiresAt must be positive")
	}
	return nil
}

// ProfileUpdateArgs is the body of a profile_update event.
type ProfileUpdateArgs struct {
	Profile Profile `json:"profile"`
}

func (a ProfileUpdateArgs) validate() error { return a.Profile.validate() }

// SwitchProfileArgs requests switching the active SIM profile. Confirm must be
// explicitly true; the host enforces mutual exclusion and a 15 second cooldown.
type SwitchProfileArgs struct {
	ProfileID string `json:"profileId"`
	Confirm   bool   `json:"confirm"`
}

func (a SwitchProfileArgs) validate() error {
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if !a.Confirm {
		return fieldErr("confirm", "explicit confirm=true is required")
	}
	return nil
}

// ReserveArgs reserves a media session before ICE signaling ({}, sessionId is
// carried in the envelope).
type ReserveArgs struct{}

func (a ReserveArgs) validate() error { return nil }

// SDPArgs carries an SDP offer or answer.
type SDPArgs struct {
	SDP string `json:"sdp"`
}

func (a SDPArgs) validate() error {
	if len(a.SDP) == 0 || len(a.SDP) > MaxSDPBytes {
		return fieldErr("sdp", "sdp must be 1..%d bytes", MaxSDPBytes)
	}
	if !utf8.ValidString(a.SDP) || strings.ContainsRune(a.SDP, 0) {
		return fieldErr("sdp", "sdp must be valid utf-8 without NUL")
	}
	if !strings.HasPrefix(a.SDP, "v=0") {
		return fieldErr("sdp", "sdp must start with v=0")
	}
	return nil
}

// CandidateArgs carries one trickle ICE candidate.
type CandidateArgs struct {
	Candidate        string `json:"candidate"`
	SDPMid           string `json:"sdpMid"`
	SDPMLineIndex    int    `json:"sdpMLineIndex"`
	UsernameFragment string `json:"usernameFragment,omitempty"`
}

func (a CandidateArgs) validate() error {
	if len(a.Candidate) == 0 || len(a.Candidate) > MaxCandidateBytes || !plainText(a.Candidate, false) {
		return fieldErr("candidate", "candidate must be 1..%d bytes of printable text", MaxCandidateBytes)
	}
	if len(a.SDPMid) > 64 || !plainText(a.SDPMid, true) {
		return fieldErr("sdpMid", "invalid sdpMid")
	}
	if a.SDPMLineIndex < 0 || a.SDPMLineIndex > 64 {
		return fieldErr("sdpMLineIndex", "sdpMLineIndex must be 0..64")
	}
	if len(a.UsernameFragment) > 256 || !plainText(a.UsernameFragment, true) {
		return fieldErr("usernameFragment", "invalid usernameFragment")
	}
	return nil
}

// MediaReadyArgs reports media readiness for a session generation.
type MediaReadyArgs struct {
	Ready bool `json:"ready"`
}

func (a MediaReadyArgs) validate() error { return nil }

// ReleaseArgs releases a media session generation.
type ReleaseArgs struct {
	Reason string `json:"reason"`
}

func (a ReleaseArgs) validate() error {
	switch a.Reason {
	case "user_hangup", "error", "replaced", "timeout", "shutdown", "call_ended":
		return nil
	default:
		return fieldErr("reason", "invalid release reason %q", a.Reason)
	}
}

// DialArgs places a cellular call on the selected profile.
type DialArgs struct {
	ProfileID string `json:"profileId"`
	Number    string `json:"number"`
}

func (a DialArgs) validate() error {
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if !phoneNumRe.MatchString(a.Number) {
		return fieldErr("number", "number must be 3..20 digits with optional leading +")
	}
	return nil
}

// CallActionArgs is the empty body of answer_call and hangup; callId is in the
// envelope and requestId makes the action idempotent.
type CallActionArgs struct{}

func (a CallActionArgs) validate() error { return nil }

// Call states reported by call_state events.
const (
	CallStateRinging = "ringing"
	CallStateDialing = "dialing"
	CallStateActive  = "active"
	CallStateHeld    = "held"
	CallStateEnded   = "ended"
)

// CallStateArgs is the body of a call_state event.
type CallStateArgs struct {
	State     string `json:"state"`
	Direction string `json:"direction"`
	ProfileID string `json:"profileId"`
	Peer      string `json:"peer,omitempty"`
	Reason    string `json:"reason,omitempty"`
}

func (a CallStateArgs) validate() error {
	switch a.State {
	case CallStateRinging, CallStateDialing, CallStateActive, CallStateHeld, CallStateEnded:
	default:
		return fieldErr("state", "invalid call state %q", a.State)
	}
	if a.Direction != "incoming" && a.Direction != "outgoing" {
		return fieldErr("direction", "direction must be incoming or outgoing")
	}
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if a.Peer != "" && !smsPeerRe.MatchString(a.Peer) {
		return fieldErr("peer", "invalid peer")
	}
	if len(a.Reason) > 64 || !plainText(a.Reason, true) {
		return fieldErr("reason", "invalid reason")
	}
	return nil
}

// SMSDirection values.
const (
	SMSDirectionIncoming = "incoming"
	SMSDirectionOutgoing = "outgoing"
)

// SMS delivery states. "delivered" must only be used with a carrier receipt.
const (
	SMSStatusSubmitted = "submitted"
	SMSStatusSent      = "sent"
	SMSStatusDelivered = "delivered"
	SMSStatusFailed    = "failed"
	SMSStatusUnknown   = "unknown"
)

// SmsRecord is one SMS message attributed to a host profile.
type SmsRecord struct {
	SMSID       string `json:"smsId"`
	ProfileID   string `json:"profileId"`
	Peer        string `json:"peer"`
	Body        string `json:"body"`
	TimestampMS int64  `json:"timestampMs"`
	Direction   string `json:"direction"`
	Status      string `json:"status"`
}

func (r SmsRecord) validate() error {
	if !smsIDRe.MatchString(r.SMSID) {
		return fieldErr("smsId", "invalid smsId %q", r.SMSID)
	}
	if !IsValidProfileID(r.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", r.ProfileID)
	}
	if !smsPeerRe.MatchString(r.Peer) {
		return fieldErr("peer", "invalid peer %q", r.Peer)
	}
	if !isValidSMSBody(r.Body, true) {
		return fieldErr("body", "invalid SMS body or body exceeds %d bytes", MaxSMSBodyBytes)
	}
	if r.TimestampMS < 0 {
		return fieldErr("timestampMs", "timestampMs must be non-negative")
	}
	if r.Direction != SMSDirectionIncoming && r.Direction != SMSDirectionOutgoing {
		return fieldErr("direction", "direction must be incoming or outgoing")
	}
	switch r.Status {
	case SMSStatusSubmitted, SMSStatusSent, SMSStatusDelivered, SMSStatusFailed, SMSStatusUnknown:
	default:
		return fieldErr("status", "invalid SMS status %q", r.Status)
	}
	return nil
}

// SMSHistoryRequest queries stored SMS for a profile.
type SMSHistoryRequest struct {
	ProfileID string `json:"profileId,omitempty"`
	Peer      string `json:"peer,omitempty"`
	Cursor    string `json:"cursor,omitempty"`
	Limit     int    `json:"limit,omitempty"`
}

func (a SMSHistoryRequest) validate() error {
	if a.ProfileID != "" && !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if a.Peer != "" && !smsPeerRe.MatchString(a.Peer) {
		return fieldErr("peer", "invalid peer")
	}
	if len(a.Cursor) > 128 || !plainText(a.Cursor, true) {
		return fieldErr("cursor", "invalid cursor")
	}
	if a.Limit < 0 || a.Limit > 100 {
		return fieldErr("limit", "limit must be 0..100")
	}
	return nil
}

// SMSHistoryData is a page of SMS history.
type SMSHistoryData struct {
	Messages   []SmsRecord `json:"messages"`
	NextCursor string      `json:"nextCursor,omitempty"`
	HasMore    bool        `json:"hasMore"`
}

func (a SMSHistoryData) validate() error {
	if len(a.Messages) > 200 {
		return fieldErr("messages", "at most 200 messages per page")
	}
	for _, m := range a.Messages {
		if err := m.validate(); err != nil {
			return err
		}
	}
	if len(a.NextCursor) > 128 || !plainText(a.NextCursor, true) {
		return fieldErr("nextCursor", "invalid nextCursor")
	}
	return nil
}

// CallLogRequest queries the host's system call log. Cursor is the previous
// page's nextCursor (the raw CallLog _id), so paging stays stable while new
// calls arrive at the head of the list.
type CallLogRequest struct {
	ProfileID string `json:"profileId,omitempty"`
	Cursor    string `json:"cursor,omitempty"`
	Limit     int    `json:"limit,omitempty"`
}

func (a CallLogRequest) validate() error {
	if a.ProfileID != "" && !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if len(a.Cursor) > 128 || !plainText(a.Cursor, true) {
		return fieldErr("cursor", "invalid cursor")
	}
	if a.Limit < 0 || a.Limit > 100 {
		return fieldErr("limit", "limit must be 0..100")
	}
	return nil
}

// Call log directions reported by call_log records.
const (
	CallLogIncoming = "incoming"
	CallLogOutgoing = "outgoing"
	CallLogMissed   = "missed"
	CallLogRejected = "rejected"
	CallLogUnknown  = "unknown"
)

// CallLogRecord is one entry of the host's system call log. Number is omitted
// when the host could not resolve it; the direction is normalized so the
// controller never has to know the platform's CallLog.Calls type codes.
type CallLogRecord struct {
	CallID      string `json:"callId"`
	ProfileID   string `json:"profileId"`
	Number      string `json:"number,omitempty"`
	Direction   string `json:"direction"`
	StartedAt   int64  `json:"startedAt"`
	DurationSec int    `json:"durationSec"`
}

func (a CallLogRecord) validate() error {
	if !tokenText(a.CallID) || len(a.CallID) > 64 {
		return fieldErr("callId", "invalid callId")
	}
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if a.Number != "" && !smsPeerRe.MatchString(a.Number) {
		return fieldErr("number", "invalid number")
	}
	switch a.Direction {
	case CallLogIncoming, CallLogOutgoing, CallLogMissed, CallLogRejected, CallLogUnknown:
	default:
		return fieldErr("direction", "invalid direction %q", a.Direction)
	}
	if a.StartedAt < 0 {
		return fieldErr("startedAt", "startedAt must be non-negative")
	}
	if a.DurationSec < 0 || a.DurationSec > 86400 {
		return fieldErr("durationSec", "durationSec must be 0..86400")
	}
	return nil
}

// CallLogData is a page of call log entries.
type CallLogData struct {
	Entries    []CallLogRecord `json:"entries"`
	NextCursor string          `json:"nextCursor,omitempty"`
	HasMore    bool            `json:"hasMore"`
}

func (a CallLogData) validate() error {
	if len(a.Entries) > 200 {
		return fieldErr("entries", "at most 200 entries per page")
	}
	for _, e := range a.Entries {
		if err := e.validate(); err != nil {
			return err
		}
	}
	if len(a.NextCursor) > 128 || !plainText(a.NextCursor, true) {
		return fieldErr("nextCursor", "invalid nextCursor")
	}
	return nil
}

// SMSSendArgs sends an SMS through a specific profile. requestId in the
// envelope is the idempotency key.
type SMSSendArgs struct {
	ProfileID string `json:"profileId"`
	Number    string `json:"number"`
	Body      string `json:"body"`
}

func (a SMSSendArgs) validate() error {
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if !phoneNumRe.MatchString(a.Number) {
		return fieldErr("number", "number must be 3..20 digits with optional leading +")
	}
	if !isValidSMSBody(a.Body, false) {
		return fieldErr("body", "body must be 1..%d bytes without control characters", MaxSMSBodyBytes)
	}
	return nil
}

// SMSReceivedArgs is the body of an sms_received event.
type SMSReceivedArgs struct {
	Message SmsRecord `json:"message"`
}

func (a SMSReceivedArgs) validate() error {
	if err := a.Message.validate(); err != nil {
		return err
	}
	if a.Message.Direction != SMSDirectionIncoming {
		return fieldErr("direction", "sms_received requires direction=incoming")
	}
	return nil
}

// SMSStatusArgs is the body of an sms_status event.
type SMSStatusArgs struct {
	RequestID string `json:"requestId"`
	SMSID     string `json:"smsId"`
	ProfileID string `json:"profileId"`
	PartIndex int    `json:"partIndex"`
	Status    string `json:"status"`
	Detail    string `json:"detail,omitempty"`
}

func (a SMSStatusArgs) validate() error {
	if !IsValidRequestID(a.RequestID) {
		return fieldErr("requestId", "invalid requestId %q", a.RequestID)
	}
	if !smsIDRe.MatchString(a.SMSID) {
		return fieldErr("smsId", "invalid smsId %q", a.SMSID)
	}
	if !IsValidProfileID(a.ProfileID) {
		return fieldErr("profileId", "invalid profileId %q", a.ProfileID)
	}
	if a.PartIndex < 0 || a.PartIndex > 255 {
		return fieldErr("partIndex", "partIndex must be 0..255")
	}
	switch a.Status {
	case SMSStatusSubmitted, SMSStatusSent, SMSStatusDelivered, SMSStatusFailed, SMSStatusUnknown:
	default:
		return fieldErr("status", "invalid SMS status %q", a.Status)
	}
	if len(a.Detail) > 128 || !plainText(a.Detail, true) {
		return fieldErr("detail", "invalid detail")
	}
	return nil
}

// MediaStatsArgs is a media diagnostics update. It must never contain audio,
// credentials, full phone numbers or verification codes.
type MediaStatsArgs struct {
	RTPPacketsSent     uint64 `json:"rtpPacketsSent"`
	RTPPacketsReceived uint64 `json:"rtpPacketsReceived"`
	RTPBytesSent       uint64 `json:"rtpBytesSent"`
	RTPBytesReceived   uint64 `json:"rtpBytesReceived"`
	RTTMs              int    `json:"rttMs"`
	JitterMs           int    `json:"jitterMs"`
	PacketsLost        uint64 `json:"packetsLost"`
	Path               string `json:"path"`
}

func (a MediaStatsArgs) validate() error {
	if a.RTTMs < 0 || a.RTTMs > 60_000 {
		return fieldErr("rttMs", "rttMs out of range")
	}
	if a.JitterMs < 0 || a.JitterMs > 60_000 {
		return fieldErr("jitterMs", "jitterMs out of range")
	}
	switch a.Path {
	case "direct", "relayed", "unknown":
	default:
		return fieldErr("path", "path must be direct, relayed or unknown")
	}
	return nil
}

// ---------------------------------------------------------------------------
// Small validation helpers
// ---------------------------------------------------------------------------

// plainText reports whether s is valid UTF-8 without control characters. When
// allowEmpty is false s must be non-empty.
func plainText(s string, allowEmpty bool) bool {
	if !utf8.ValidString(s) {
		return false
	}
	if !allowEmpty && s == "" {
		return false
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

func tokenText(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' {
			continue
		}
		return false
	}
	return true
}

func digitsOnly(s string) bool {
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func validateDeviceName(field, s string) error {
	if s == "" || len(s) > MaxDeviceNameBytes || strings.TrimSpace(s) != s || !plainText(s, false) {
		return fieldErr(field, "%s must be 1..%d bytes of trimmed printable text", field, MaxDeviceNameBytes)
	}
	return nil
}

func isValidSMSBody(s string, allowEmpty bool) bool {
	if !utf8.ValidString(s) || len(s) > MaxSMSBodyBytes {
		return false
	}
	if !allowEmpty && len(s) == 0 {
		return false
	}
	for _, r := range s {
		if r == '\n' || r == '\r' || r == '\t' {
			continue
		}
		if r < 0x20 || r == 0x7f {
			return false
		}
	}
	return true
}

func validateTimestamps(issuedField string, issued int64, expiresField string, expires int64) error {
	// Unix milliseconds. The range check rejects seconds and absurd dates
	// before any clock comparison happens.
	const minMS = int64(1_577_836_800_000) // 2020-01-01T00:00:00Z
	const maxMS = int64(4_102_444_800_000) // 2100-01-01T00:00:00Z
	if issued < minMS || issued > maxMS {
		return fieldErr(issuedField, "%s must be a unix millisecond timestamp", issuedField)
	}
	if expires <= issued {
		return fieldErr(expiresField, "%s must be greater than %s", expiresField, issuedField)
	}
	if expires-issued > int64(10*time.Minute/time.Millisecond) {
		return fieldErr(expiresField, "%s is too far in the future", expiresField)
	}
	return nil
}

// ---------------------------------------------------------------------------
// Event log for cursor based resume
// ---------------------------------------------------------------------------

// EventLog is a bounded, sequenced log of host events. Sequence numbers are
// assigned monotonically starting at 1. Evicting old events advances the base
// so clients with a stale cursor are told to take a fresh snapshot.
type EventLog struct {
	mu     sync.Mutex
	base   uint64 // smallest retained seq; == next when empty
	next   uint64 // next seq to assign, starts at 1
	limit  int
	events []Envelope
}

// NewEventLog creates a log retaining at most limit events (default
// MaxEventLogEntries).
func NewEventLog(limit int) *EventLog {
	if limit <= 0 {
		limit = MaxEventLogEntries
	}
	return &EventLog{base: 1, next: 1, limit: limit}
}

// Append assigns the next sequence number to env (which must not already have
// one), retains it and returns the sequenced copy.
func (l *EventLog) Append(env Envelope) (Envelope, error) {
	if env.Seq != 0 {
		return Envelope{}, protoErr(ErrCodeInvalidField, "event already has seq %d", env.Seq)
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	env = cloneEnvelope(env)
	env.Seq = l.next
	l.next++
	l.events = append(l.events, env)
	if len(l.events) > l.limit {
		drop := len(l.events) - l.limit
		l.events = append([]Envelope(nil), l.events[drop:]...)
		l.base += uint64(drop)
	}
	return cloneEnvelope(env), nil
}

// Cursor returns the sequence number of the newest event (0 when none).
func (l *EventLog) Cursor() uint64 {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.next - 1
}

// Len returns the number of retained events.
func (l *EventLog) Len() int {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.events)
}

// Since returns retained events with Seq > cursor. ok is false when cursor is
// ahead of the log or has fallen behind the retained window; the caller must
// then send a fresh snapshot. The returned envelopes are copies.
func (l *EventLog) Since(cursor uint64) (events []Envelope, ok bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	last := l.next - 1
	if cursor > last {
		return nil, false
	}
	if cursor+1 < l.base {
		return nil, false
	}
	for _, ev := range l.events {
		if ev.Seq > cursor {
			events = append(events, cloneEnvelope(ev))
		}
	}
	return events, true
}

// ---------------------------------------------------------------------------
// Idempotency ledger for side-effect commands
// ---------------------------------------------------------------------------

// RequestState is the persisted lifecycle state of a side-effect request.
type RequestState string

const (
	// RequestStateInFlight means execution started (or is about to start) and
	// no final outcome has been recorded. A duplicate must not re-execute.
	RequestStateInFlight RequestState = "in_flight"
	// RequestStateSucceeded means the command completed with a definite result.
	RequestStateSucceeded RequestState = "succeeded"
	// RequestStateFailed means the command definitely failed.
	RequestStateFailed RequestState = "failed"
	// RequestStateUnknown means the command may have reached the telephony
	// stack but the result could not be confirmed (timeout, crash). It must
	// never be re-executed automatically; only result queries are allowed.
	RequestStateUnknown RequestState = "unknown"
)

func (s RequestState) terminal() bool {
	return s == RequestStateSucceeded || s == RequestStateFailed || s == RequestStateUnknown
}

// RequestOutcome is the final outcome recorded for a request.
type RequestOutcome struct {
	State     RequestState    `json:"state"`
	Data      json.RawMessage `json:"data,omitempty"`
	Code      ErrorCode       `json:"code,omitempty"`
	Message   string          `json:"message,omitempty"`
	Retryable bool            `json:"retryable,omitempty"`
}

// RequestRecord is the ledger entry persisted before a side-effect command is
// handed to the telephony layer.
type RequestRecord struct {
	HostID    string         `json:"hostId"`
	RequestID string         `json:"requestId"`
	Op        Op             `json:"op"`
	Digest    string         `json:"digest"`
	State     RequestState   `json:"state"`
	Outcome   RequestOutcome `json:"outcome"`
	CreatedAt time.Time      `json:"createdAt"`
	UpdatedAt time.Time      `json:"updatedAt"`
}

// requestJournal is an optional persistence hook. Save is called synchronously
// before a new side-effect command is executed and after every state change.
// Implementations should persist to the host's attempts database (for example
// attempts.db) so an in-flight request survives a process restart as unknown.
type requestJournal interface {
	Save(rec RequestRecord) error
}

// Default idempotency tuning.
const (
	defaultIdempotencyTTL         = 24 * time.Hour
	defaultIdempotencyMaxRecords  = 4096
	defaultIdempotencyInflightTTL = 10 * time.Minute
)

// IdempotencyStore tracks side-effect requests by (hostId, requestId).
type IdempotencyStore struct {
	mu          sync.Mutex
	records     map[string]*RequestRecord
	order       []string
	ttl         time.Duration
	maxRecords  int
	inflightTTL time.Duration
	journal     requestJournal
	now         func() time.Time
}

// newIdempotencyStore creates a ledger with a 24 hour retention and a cap of
// 4096 records per host. journal may be nil.
func newIdempotencyStore(journal requestJournal) *IdempotencyStore {
	return &IdempotencyStore{
		records:     make(map[string]*RequestRecord),
		ttl:         defaultIdempotencyTTL,
		maxRecords:  defaultIdempotencyMaxRecords,
		inflightTTL: defaultIdempotencyInflightTTL,
		journal:     journal,
		now:         time.Now,
	}
}

func ledgerKey(hostID, requestID string) string { return hostID + "\x00" + requestID }

// requestDigest binds a requestId to the exact operation, targets and
// arguments. Two requests with the same requestId but any difference produce
// different digests and the second is rejected with REQUEST_CONFLICT.
func requestDigest(hostID string, env Envelope) (string, error) {
	canonArgs, err := canonicalJSON(env.Args)
	if err != nil {
		return "", err
	}
	h := sha256.New()
	writeLP(h, "tailphone-direct-v3/request-digest")
	writeLP(h, hostID)
	writeLP(h, string(env.Op))
	writeLP(h, env.SessionID)
	writeLP(h, env.CallID)
	writeLP(h, fmt.Sprintf("%d", env.Generation))
	h.Write(canonArgs)
	return hex.EncodeToString(h.Sum(nil)), nil
}

func canonicalJSON(raw []byte) ([]byte, error) {
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return nil, protoErr(ErrCodeInvalidMessage, "invalid json: %v", err)
	}
	return json.Marshal(v)
}

// Begin starts or looks up a side-effect request. It returns the existing or
// newly created record and duplicate=true when requestId was already seen.
//
//   - Same requestId with a different digest: REQUEST_CONFLICT.
//   - Already succeeded/failed/unknown: record returned with duplicate=true;
//     the caller must NOT execute again (unknown must be queried, not retried).
//   - Still in flight: REQUEST_IN_FLIGHT (retryable).
//   - New: record is stored as in_flight and persisted through the journal
//     before Begin returns, so the caller may now execute the side effect.
func (s *IdempotencyStore) Begin(hostID string, env Envelope) (rec RequestRecord, duplicate bool, err error) {
	if !IsSideEffectOp(env.Op) {
		return RequestRecord{}, false, protoErr(ErrCodeOpNotAllowed, "op %q is not a side-effect operation", env.Op)
	}
	if !IsValidHostID(hostID) || env.HostID != hostID {
		return RequestRecord{}, false, protoErr(ErrCodeHostIDMismatch, "hostId %q does not match %q", env.HostID, hostID)
	}
	if !IsValidRequestID(env.RequestID) {
		return RequestRecord{}, false, fieldErr("requestId", "invalid requestId %q", env.RequestID)
	}
	if err := env.ValidateFor(RoleHost); err != nil {
		return RequestRecord{}, false, err
	}
	digest, err := requestDigest(hostID, env)
	if err != nil {
		return RequestRecord{}, false, err
	}
	key := ledgerKey(hostID, env.RequestID)

	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	s.pruneLocked(now)

	if existing, ok := s.records[key]; ok {
		if existing.Digest != digest {
			return RequestRecord{}, false, protoErr(ErrCodeRequestConflict, "requestId %q was already used with different parameters", env.RequestID)
		}
		cp := cloneRecord(*existing)
		switch existing.State {
		case RequestStateInFlight:
			return cp, true, &ProtocolError{Code: ErrCodeRequestInFlight, Message: "request is still in flight", Field: env.RequestID}
		case RequestStateUnknown:
			return cp, true, &ProtocolError{Code: ErrCodeResultUnknown, Message: "request result is unknown; query the result instead of retrying", Field: env.RequestID}
		default:
			return cp, true, nil
		}
	}

	if len(s.records) >= s.maxRecords {
		s.evictLocked()
		if len(s.records) >= s.maxRecords {
			return RequestRecord{}, false, protoErr(ErrCodeStoreFull, "idempotency store is full")
		}
	}
	rec = RequestRecord{
		HostID:    hostID,
		RequestID: env.RequestID,
		Op:        env.Op,
		Digest:    digest,
		State:     RequestStateInFlight,
		CreatedAt: now,
		UpdatedAt: now,
	}
	if s.journal != nil {
		if err := s.journal.Save(cloneRecord(rec)); err != nil {
			return RequestRecord{}, false, protoErr(ErrCodeInternal, "journal unavailable: %v", err)
		}
	}
	stored := cloneRecord(rec)
	s.records[key] = &stored
	s.order = append(s.order, key)
	return rec, false, nil
}

func cloneRecord(r RequestRecord) RequestRecord {
	r.Outcome.Data = append(json.RawMessage(nil), r.Outcome.Data...)
	return r
}

// Complete records the terminal outcome of an in-flight or unknown request.
// Unknown may be resolved to succeeded or failed later (for example after the
// host queries the telephony stack); succeeded/failed are final.
func (s *IdempotencyStore) Complete(hostID, requestID string, outcome RequestOutcome) error {
	if !IsValidHostID(hostID) || !IsValidRequestID(requestID) {
		return fieldErr("requestId", "invalid hostId/requestId")
	}
	switch outcome.State {
	case RequestStateSucceeded, RequestStateFailed, RequestStateUnknown:
	default:
		return fieldErr("state", "outcome state must be succeeded, failed or unknown")
	}
	if len(outcome.Data) > MaxResultDataBytes {
		return fieldErr("data", "outcome data too large")
	}
	if len(outcome.Data) > 0 && !json.Valid(outcome.Data) {
		return fieldErr("data", "outcome data must be valid JSON")
	}
	if outcome.Code != "" && !outcome.Code.Valid() {
		return fieldErr("code", "unknown error code %q", outcome.Code)
	}
	if len(outcome.Message) > 256 || !plainText(outcome.Message, true) {
		return fieldErr("message", "invalid outcome message")

	}
	key := ledgerKey(hostID, requestID)
	s.mu.Lock()
	defer s.mu.Unlock()
	rec, ok := s.records[key]
	if !ok {
		return protoErr(ErrCodeSessionNotFound, "unknown request %q", requestID)
	}
	allowed := false
	switch rec.State {
	case RequestStateInFlight:
		allowed = true
	case RequestStateUnknown:
		allowed = outcome.State == RequestStateSucceeded || outcome.State == RequestStateFailed
	case RequestStateSucceeded, RequestStateFailed:
		allowed = false
	}
	if !allowed {
		return protoErr(ErrCodeRequestConflict, "request %q is already %s", requestID, rec.State)
	}
	now := s.now()
	rec.State = outcome.State
	rec.Outcome = RequestOutcome{
		State:     outcome.State,
		Data:      append(json.RawMessage(nil), outcome.Data...),
		Code:      outcome.Code,
		Message:   outcome.Message,
		Retryable: outcome.Retryable,
	}
	rec.UpdatedAt = now
	if s.journal != nil {
		if err := s.journal.Save(cloneRecord(*rec)); err != nil {
			// Roll back the in-memory transition so a later duplicate does not
			// report an outcome that was not persisted.
			rec.State = RequestStateInFlight
			if outcome.State == RequestStateUnknown {
				rec.State = RequestStateUnknown
			}
			return protoErr(ErrCodeInternal, "journal unavailable: %v", err)
		}
	}
	return nil
}

func (s *IdempotencyStore) pruneLocked(now time.Time) {
	for key, rec := range s.records {
		expired := now.Sub(rec.UpdatedAt) > s.ttl
		staleInflight := rec.State == RequestStateInFlight && now.Sub(rec.UpdatedAt) > s.inflightTTL
		if rec.State.terminal() && expired {
			delete(s.records, key)
		} else if staleInflight {
			// A request left in flight beyond the in-flight window (for
			// example after a crash) becomes unknown: never auto-retried.
			rec.State = RequestStateUnknown
			rec.Outcome = RequestOutcome{
				State:   RequestStateUnknown,
				Code:    ErrCodeResultUnknown,
				Message: "request was left in flight beyond the in-flight window",
			}
			rec.UpdatedAt = now
		}
	}
}

func (s *IdempotencyStore) evictLocked() {
	for _, key := range s.order {
		rec, ok := s.records[key]
		if !ok {
			continue
		}
		if rec.State.terminal() {
			delete(s.records, key)
			if len(s.records) < s.maxRecords {
				break
			}
		}
	}
	// Compact order.
	kept := s.order[:0]
	for _, key := range s.order {
		if _, ok := s.records[key]; ok {
			kept = append(kept, key)
		}
	}
	s.order = kept
}

// ---------------------------------------------------------------------------
// Call and media generation guards
// ---------------------------------------------------------------------------

// CallRegistry tracks live cellular calls and tombstones of ended calls so a
// stale answer_call/hangup can never act on a different, newer call.
type CallRegistry struct {
	mu       sync.Mutex
	calls    map[string]*callEntry
	maxCalls int
	now      func() time.Time
}

type callEntry struct {
	hostID    string
	callID    string
	ended     bool
	updatedAt time.Time
}

// NewCallRegistry creates an empty call registry.
func NewCallRegistry() *CallRegistry {
	return &CallRegistry{calls: make(map[string]*callEntry), maxCalls: 1024, now: time.Now}
}

func callKey(hostID, callID string) string { return hostID + "\x00" + callID }

// OpenCall registers a new active call. Reusing the callId of an ended call is
// rejected with CALL_ENDED; registering an already active call is idempotent.
func (r *CallRegistry) OpenCall(hostID, callID string) error {
	if !IsValidHostID(hostID) || !IsValidCallID(callID) {
		return fieldErr("callId", "invalid hostId/callId")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	key := callKey(hostID, callID)
	if e, ok := r.calls[key]; ok {
		if e.ended {
			return protoErr(ErrCodeCallEnded, "callId %q has already ended", callID)
		}
		return nil
	}
	// Evict the oldest tombstone when the table is full; active calls are
	// never evicted.
	if len(r.calls) >= r.maxCalls {
		var oldestEndedKey string
		var oldest time.Time
		for k, e := range r.calls {
			if e.ended && (oldestEndedKey == "" || e.updatedAt.Before(oldest)) {
				oldestEndedKey, oldest = k, e.updatedAt
			}
		}
		if oldestEndedKey != "" {
			delete(r.calls, oldestEndedKey)
		} else {
			return protoErr(ErrCodeStoreFull, "too many active calls")
		}
	}
	r.calls[key] = &callEntry{hostID: hostID, callID: callID, updatedAt: r.now()}
	return nil
}

// EndCall marks an active call ended, keeping a tombstone for later checks.
func (r *CallRegistry) EndCall(hostID, callID string) error {
	if !IsValidHostID(hostID) || !IsValidCallID(callID) {
		return fieldErr("callId", "invalid hostId/callId")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	e, ok := r.calls[callKey(hostID, callID)]
	if !ok {
		return protoErr(ErrCodeCallNotFound, "call %q not found", callID)
	}
	if e.ended {
		return nil
	}
	e.ended = true
	e.updatedAt = r.now()
	return nil
}

// CheckCall returns nil only when callID is an active call on hostID. Ended
// calls return CALL_ENDED; unknown ids return CALL_NOT_FOUND.
func (r *CallRegistry) CheckCall(hostID, callID string) error {
	if !IsValidHostID(hostID) || !IsValidCallID(callID) {
		return fieldErr("callId", "invalid hostId/callId")
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	e, ok := r.calls[callKey(hostID, callID)]
	if !ok {
		return protoErr(ErrCodeCallNotFound, "call %q not found", callID)
	}
	if e.ended {
		return protoErr(ErrCodeCallEnded, "call %q has ended", callID)
	}
	return nil
}

// MediaGuard enforces media session ownership and monotonic ICE generations.
// A new offer with a higher generation retires all older generations, so late
// candidates from a previous ICE generation are rejected with
// GENERATION_STALE. Released sessions are tombstoned: a stale release or
// candidate cannot revive them, and a new call must use a new sessionId.
type MediaGuard struct {
	mu          sync.Mutex
	sessions    map[string]*mediaSession
	maxSessions int
	maxTomb     int
	now         func() time.Time
}

type mediaSession struct {
	hostID      string
	sessionID   string
	clientID    string
	generation  int
	closed      bool
	updatedAt   time.Time
	generations []int
}

// NewMediaGuard creates an empty media guard with a cap of 16 concurrent
// sessions per host.
func NewMediaGuard() *MediaGuard {
	return &MediaGuard{sessions: make(map[string]*mediaSession), maxSessions: 16, maxTomb: 512, now: time.Now}
}

func sessionKey(hostID, sessionID string) string { return hostID + "\x00" + sessionID }

func (g *MediaGuard) activeCountLocked(hostID string) int {
	n := 0
	for _, s := range g.sessions {
		if s.hostID == hostID && !s.closed {
			n++
		}
	}
	return n
}

// ReserveSession reserves sessionID for clientID on hostID. Reserving the
// same active session for the same client is idempotent.
func (g *MediaGuard) ReserveSession(hostID, clientID, sessionID string) error {
	if !IsValidHostID(hostID) || !IsValidSessionID(sessionID) || !IsValidClientID(clientID) {
		return fieldErr("sessionId", "invalid hostId/sessionId/clientID")
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	key := sessionKey(hostID, sessionID)
	if s, ok := g.sessions[key]; ok {
		if s.closed {
			return protoErr(ErrCodeSessionClosed, "session %q is closed; a new call needs a new sessionId", sessionID)
		}
		if s.clientID != clientID {
			return protoErr(ErrCodeSessionConflict, "session %q belongs to another controller", sessionID)
		}
		return nil
	}
	if g.activeCountLocked(hostID) >= g.maxSessions {
		return protoErr(ErrCodeSessionLimit, "too many active media sessions")
	}
	g.evictTombstonesLocked()
	g.sessions[key] = &mediaSession{hostID: hostID, sessionID: sessionID, clientID: clientID, updatedAt: g.now()}
	return nil
}

// OfferGeneration starts a new ICE generation for a reserved session. The
// generation must be strictly greater than the current one. If an older
// generation was active it is retired (bounded handover window), and any late
// candidate tagged with it is rejected.
func (g *MediaGuard) OfferGeneration(hostID, clientID, sessionID string, generation int) error {
	if !IsValidGeneration(generation) {
		return fieldErr("generation", "generation must be 1..%d", MaxGeneration)
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	s, err := g.liveSessionLocked(hostID, clientID, sessionID)
	if err != nil {
		return err
	}
	if generation <= s.generation {
		return protoErr(ErrCodeGenerationStale, "generation %d is not newer than current generation %d", generation, s.generation)
	}
	if s.generation > 0 {
		s.generations = append(s.generations, s.generation)
		if len(s.generations) > 4 {
			s.generations = s.generations[len(s.generations)-4:]
		}
	}
	s.generation = generation
	s.updatedAt = g.now()
	return nil
}

// CancelReservation removes a reservation that never reached an ICE offer
// (for example when the application rejected a reserve request). It must not
// be used for sessions that already have a generation; those are released
// through ReleaseSession.
func (g *MediaGuard) CancelReservation(hostID, clientID, sessionID string) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	s, err := g.liveSessionLocked(hostID, clientID, sessionID)
	if err != nil {
		return err
	}
	if s.generation != 0 {
		return protoErr(ErrCodeGenerationStale, "session %q already has an ICE generation", sessionID)
	}
	delete(g.sessions, sessionKey(hostID, sessionID))
	return nil
}

// CheckGeneration verifies that sessionID is live, owned by clientID and at
// exactly generation.
func (g *MediaGuard) CheckGeneration(hostID, clientID, sessionID string, generation int) error {
	if !IsValidGeneration(generation) {
		return fieldErr("generation", "generation must be 1..%d", MaxGeneration)
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	s, err := g.liveSessionLocked(hostID, clientID, sessionID)
	if err != nil {
		return err
	}
	if s.generation == 0 || generation != s.generation {
		return protoErr(ErrCodeGenerationStale, "generation %d does not match current generation %d", generation, s.generation)
	}
	return nil
}

// ReleaseSession closes a live session at the current generation. Releasing a
// retired generation is rejected with GENERATION_STALE; releasing an already
// closed session is rejected with SESSION_CLOSED.
func (g *MediaGuard) ReleaseSession(hostID, clientID, sessionID string, generation int) error {
	if !IsValidGeneration(generation) {
		return fieldErr("generation", "generation must be 1..%d", MaxGeneration)
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	s, err := g.liveSessionLocked(hostID, clientID, sessionID)
	if err != nil {
		return err
	}
	if s.generation == 0 || generation != s.generation {
		return protoErr(ErrCodeGenerationStale, "generation %d does not match current generation %d", generation, s.generation)
	}
	s.closed = true
	s.updatedAt = g.now()
	return nil
}

// SessionOwner returns the clientID that owns the live session, or
// SESSION_NOT_FOUND when the session is unknown or closed.
func (g *MediaGuard) SessionOwner(hostID, sessionID string) (string, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	s, ok := g.sessions[sessionKey(hostID, sessionID)]
	if !ok || s.closed {
		return "", protoErr(ErrCodeSessionNotFound, "session %q is not live", sessionID)
	}
	return s.clientID, nil
}

// CloseSessionsForClient closes every live session owned by clientID (used
// when a controller is revoked). It returns the ids that were closed.
func (g *MediaGuard) CloseSessionsForClient(hostID, clientID string) []string {
	g.mu.Lock()
	defer g.mu.Unlock()
	var closed []string
	now := g.now()
	for _, s := range g.sessions {
		if s.hostID == hostID && s.clientID == clientID && !s.closed {
			s.closed = true
			s.updatedAt = now
			closed = append(closed, s.sessionID)
		}
	}
	return closed
}

// ActiveSessions returns the live session ids of hostID.
func (g *MediaGuard) ActiveSessions(hostID string) []string {
	g.mu.Lock()
	defer g.mu.Unlock()
	var ids []string
	for _, s := range g.sessions {
		if s.hostID == hostID && !s.closed {
			ids = append(ids, s.sessionID)
		}
	}
	return ids
}

func (g *MediaGuard) liveSessionLocked(hostID, clientID, sessionID string) (*mediaSession, error) {
	if !IsValidHostID(hostID) || !IsValidClientID(clientID) || !IsValidSessionID(sessionID) {
		return nil, fieldErr("sessionId", "invalid hostId/sessionId/clientID")
	}
	s, ok := g.sessions[sessionKey(hostID, sessionID)]
	if !ok {
		return nil, protoErr(ErrCodeSessionNotFound, "session %q not found", sessionID)
	}
	if s.closed {
		return nil, protoErr(ErrCodeSessionClosed, "session %q is closed", sessionID)
	}
	if s.clientID != clientID {
		return nil, protoErr(ErrCodeSessionConflict, "session %q belongs to another controller", sessionID)
	}
	return s, nil
}

func (g *MediaGuard) evictTombstonesLocked() {
	closedCount := 0
	var oldestKey string
	var oldest time.Time
	for k, s := range g.sessions {
		if !s.closed {
			continue
		}
		closedCount++
		if oldestKey == "" || s.updatedAt.Before(oldest) {
			oldestKey, oldest = k, s.updatedAt
		}
	}
	if closedCount >= g.maxTomb && oldestKey != "" {
		delete(g.sessions, oldestKey)
	}
}
