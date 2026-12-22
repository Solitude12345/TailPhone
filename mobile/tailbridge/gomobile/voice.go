// Host voice media bindings (gomobile facade).
//
// These wrap the root package's host voice engine: host TURN on the tsnet
// IPv4, a Pion PCMU WebRTC answerer, and the 16k PCM <-> PCMU RTP bridge.
// Only string/int arguments and results are used so gobind generates clean
// Java/Kotlin methods on app.tailphone.gomobile.Gomobile.
//
// All comments stay ASCII: gobind copies them into generated javadoc.
package gomobile

import "tailphone/mobile/tailbridge"

// GetVoiceIceConfig lazily starts the host TURN server and returns JSON
// {"url","username","password"} for relay-only ICE on the controller.
func GetVoiceIceConfig(listenerHandle string) (string, error) {
	return tailbridge.GetVoiceIceConfig(listenerHandle)
}

// HostVoiceOffer answers a controller SDP offer. The answer_sdp and host
// candidates are delivered asynchronously through the control session.
func HostVoiceOffer(listenerHandle, sessionID string, generation int, offerSDP string) error {
	return tailbridge.HostVoiceOffer(listenerHandle, sessionID, generation, offerSDP)
}

// HostVoiceCandidate adds one remote trickle candidate (CandidateArgs JSON).
func HostVoiceCandidate(listenerHandle, sessionID string, generation int, candidateJSON string) error {
	return tailbridge.HostVoiceCandidate(listenerHandle, sessionID, generation, candidateJSON)
}

// HostVoiceRelease closes the voice peer connection for sessionID.
func HostVoiceRelease(listenerHandle, sessionID string) error {
	return tailbridge.HostVoiceRelease(listenerHandle, sessionID)
}

// HostVoiceReleaseAll closes every voice session on the listener.
func HostVoiceReleaseAll(listenerHandle string) error {
	return tailbridge.HostVoiceReleaseAll(listenerHandle)
}

// HostVoicePushPCM queues one base64 640-byte 16k mono PCM16LE downlink frame.
func HostVoicePushPCM(listenerHandle, pcmBase64 string) error {
	return tailbridge.HostVoicePushPCM(listenerHandle, pcmBase64)
}

// HostVoicePullPCM returns up to maxFrames queued uplink frames as newline
// separated base64 ("" when empty).
func HostVoicePullPCM(listenerHandle string, maxFrames int) (string, error) {
	return tailbridge.HostVoicePullPCM(listenerHandle, maxFrames)
}

// HostVoiceStatus returns the host voice diagnostics JSON.
func HostVoiceStatus(listenerHandle string) (string, error) {
	return tailbridge.HostVoiceStatus(listenerHandle)
}
