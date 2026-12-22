// Host remote screen bindings (gomobile facade).
//
// These wrap the root package's remote screen engine: the ticket-authenticated
// screen WebSocket on the tsnet node, TPF1 JPEG frame downlink and JSON
// touch/key/text input uplink. Only string/int/bool arguments and results are
// used so gobind generates clean Java/Kotlin methods on
// app.tailphone.gomobile.Gomobile.
//
// All comments stay ASCII: gobind copies them into generated javadoc.
package gomobile

import "tailphone/mobile/tailbridge"

// HostScreenPoll drains up to max queued controller input messages and returns
// {"active":bool,"locked":bool,"inputs":[...]}. Without an active screen
// session active is false and inputs is empty.
func HostScreenPoll(listenerHandle string, max int) (string, error) {
	return tailbridge.HostScreenPoll(listenerHandle, max)
}

// HostScreenPublishFrame queues one base64 JPEG frame (width/height/rotation in
// device coordinates). It is a no-op when no screen session is active.
func HostScreenPublishFrame(listenerHandle, jpegBase64 string, width, height, rotation int, tsMs int64) error {
	return tailbridge.HostScreenPublishFrame(listenerHandle, jpegBase64, width, height, rotation, tsMs)
}

// HostScreenSetLocked records the host's lock-screen state for the controller.
func HostScreenSetLocked(listenerHandle string, locked bool) error {
	return tailbridge.HostScreenSetLocked(listenerHandle, locked)
}

// HostScreenSetReady records whether the host is capturing the screen. It
// gates the active flag returned by HostScreenPoll.
func HostScreenSetReady(listenerHandle string, ready bool) error {
	return tailbridge.HostScreenSetReady(listenerHandle, ready)
}

// HostScreenStop ends the active remote screen session with reason.
func HostScreenStop(listenerHandle, reason string) error {
	return tailbridge.HostScreenStop(listenerHandle, reason)
}

// HostScreenStatus returns the remote screen diagnostics JSON (no secrets).
func HostScreenStatus(listenerHandle string) (string, error) {
	return tailbridge.HostScreenStatus(listenerHandle)
}

// HostScreenAttachVideo attaches the screen session to the privileged
// process's loopback H.264 server on 127.0.0.1:port. Call it after remote_begin
// returned a videoPort and a hexadecimal videoToken. The dial, token proof and
// handshake happen synchronously; an error means the H.264 channel is
// unavailable and the controller stays on the JPEG fallback.
func HostScreenAttachVideo(listenerHandle string, port int, token string) error {
	return tailbridge.HostScreenAttachVideo(listenerHandle, port, token)
}

// HostScreenDetachVideo stops the H.264 video client and clears the
// attachment. It is idempotent and safe on every teardown path.
func HostScreenDetachVideo(listenerHandle string) {
	tailbridge.HostScreenDetachVideo(listenerHandle)
}

// HostScreenRequestKeyFrame records a sync frame request for the host app,
// surfaced as keyframe=true by the next HostScreenPoll. It is idempotent and
// returns nil when no video channel is attached.
func HostScreenRequestKeyFrame(listenerHandle string) error {
	return tailbridge.HostScreenRequestKeyFrame(listenerHandle)
}

// HostScreenVideoStatus returns the H.264 video diagnostics JSON (no secrets):
// attached/connected state, received packets and bytes, dropped frames and the
// last error. It never fails.
func HostScreenVideoStatus(listenerHandle string) string {
	return tailbridge.HostScreenVideoStatus(listenerHandle)
}

// SetPairedClientPermissions replaces one paired controller's permission set.
// permissionsJSON is a comma separated list ("sms.read,screen.control") or a
// JSON string array; removing screen.control ends that client's screen session.
func SetPairedClientPermissions(listenerHandle, clientID, permissionsJSON string) error {
	return tailbridge.SetPairedClientPermissions(listenerHandle, clientID, permissionsJSON)
}
