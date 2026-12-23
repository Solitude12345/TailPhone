// Package gomobile is the gomobile binding layer for tailbridge.
//
// It exists for one reason: gobind generates Java abstract classes and Go proxies
// for EVERY exported interface in the package, and tailbridge internally has
// PairedClientStore and friends. gobind's code generation for those types is
// broken (proxies miss methods, C side references undeclared symbols). So this
// package exports only concrete functions whose parameters and results are
// strings: no interface ever appears in a bound signature.
//
// Command callbacks use a queue instead of an interface: the control listener runs
// without a native handler, commands land in the event queue, and the caller reads
// them with PollEvents and answers with RespondCommand.
//
// Note: all comments here stay ASCII on purpose. gobind copies Go doc comments into
// generated Java javadoc, and javac on a GBK console rejects non-ASCII text.
package gomobile

import "tailphone/mobile/tailbridge"

// StartNode starts the embedded tsnet node and returns its handle.
func StartNode(stateDir, nodeName string) (string, error) {
	return tailbridge.StartNode(stateDir, nodeName)
}

// StartNodeWithAuthKey enrolls the node unattended with the user's own auth key.
func StartNodeWithAuthKey(stateDir, nodeName, authKey string) (string, error) {
	return tailbridge.StartNodeWithAuthKey(stateDir, nodeName, authKey)
}

// StartNodeWithSeed starts the node with an externally supplied Ed25519 seed
// (base64, 32 bytes) instead of a seed file inside stateDir. The Android layer
// keeps the seed encrypted under a hardware-backed Keystore key and passes the
// plaintext only for this call, so the device private key never lands on disk.
func StartNodeWithSeed(stateDir, nodeName, seedBase64 string) (string, error) {
	return tailbridge.StartNodeWithSeed(stateDir, nodeName, seedBase64)
}

// StartNodeWithSeedAndAuthKey is StartNodeWithSeed plus unattended enrollment
// with the user's own auth key.
func StartNodeWithSeedAndAuthKey(stateDir, nodeName, seedBase64, authKey string) (string, error) {
	return tailbridge.StartNodeWithSeedAndAuthKey(stateDir, nodeName, seedBase64, authKey)
}

// CreateLocalIdentityWithSeed returns a node handle that only carries the
// device identity for LAN-only/system-Tailnet handshakes. Unlike StartNode it
// does not start tsnet or attempt any Tailscale login/network traffic.
func CreateLocalIdentityWithSeed(stateDir, nodeName, seedBase64 string) (string, error) {
	return tailbridge.CreateLocalIdentityWithSeed(stateDir, nodeName, seedBase64)
}

// NodeStatus returns the node status JSON (state, nodeId, ipv4, authUrl, ...).
func NodeStatus(handle string) (string, error) {
	return tailbridge.NodeStatus(handle)
}

// JoinNetwork starts the login flow; without an auth key it returns an auth URL.
func JoinNetwork(handle string) (string, error) {
	return tailbridge.JoinNetwork(handle)
}

// RefreshNodeNetwork makes tsnet re-enumerate interfaces after a network change.
func RefreshNodeNetwork(handle string) error {
	return tailbridge.RefreshNodeNetwork(handle)
}

// LogoutNode logs the node out, remote first.
func LogoutNode(handle string) (string, error) {
	return tailbridge.LogoutNode(handle)
}

// CloseNode releases the node.
func CloseNode(handle string) error {
	return tailbridge.CloseNode(handle)
}

// StartControlListener starts the Direct v3 control listener on the tailnet.
func StartControlListener(nodeHandle, configJSON string) (string, error) {
	return tailbridge.StartControlListener(nodeHandle, configJSON)
}

// StartSystemTailnetListener starts the Direct v3 control listener on the tsnet
// node but authorizes peers by device key (LAN style) instead of WhoIs, for
// controllers that reach the host through a system-level tailnet.
func StartSystemTailnetListener(nodeHandle, configJSON string) (string, error) {
	return tailbridge.StartSystemTailnetListener(nodeHandle, configJSON)
}

// StartLanListener starts the Direct v3 control listener on a plain TCP socket
// for LAN-only deployments (no tailnet, no WhoIs; the paired device key is the
// authorization).
func StartLanListener(nodeHandle, configJSON string) (string, error) {
	return tailbridge.StartLanListener(nodeHandle, configJSON)
}

// CloseControlListener stops the control listener.
func CloseControlListener(handle string) error {
	return tailbridge.CloseControlListener(handle)
}

// CreatePairingCode mints a single-use pairing code.
func CreatePairingCode(listenerHandle string) (string, error) {
	return tailbridge.CreatePairingCode(listenerHandle)
}

// ListPendingPairings lists pairing requests waiting for local approval.
func ListPendingPairings(listenerHandle string) (string, error) {
	return tailbridge.ListPendingPairings(listenerHandle)
}

// ApprovePairing approves one pairing request.
func ApprovePairing(listenerHandle, pairingToken, permissionsJSON string) error {
	return tailbridge.ApprovePairing(listenerHandle, pairingToken, permissionsJSON)
}

// RejectPairing rejects one pairing request.
func RejectPairing(listenerHandle, pairingToken string) error {
	return tailbridge.RejectPairing(listenerHandle, pairingToken)
}

// ListPairedClients lists authorized controllers.
func ListPairedClients(listenerHandle string) (string, error) {
	return tailbridge.ListPairedClients(listenerHandle)
}

// RevokePairedClient revokes one controller authorization.
func RevokePairedClient(listenerHandle, clientID string) error {
	return tailbridge.RevokePairedClient(listenerHandle, clientID)
}

// RespondCommand writes back the outcome of one command.
func RespondCommand(listenerHandle, requestID, outcomeJSON string) error {
	return tailbridge.RespondCommand(listenerHandle, requestID, outcomeJSON)
}

// ConnectControl connects to a host as a controller and returns a connection handle.
func ConnectControl(nodeHandle, configJSON string) (string, error) {
	return tailbridge.ConnectControl(nodeHandle, configJSON)
}

// SendControlAndWait sends a side-effect command and waits for its real result
// envelope; read commands return the queued status immediately.
func SendControlAndWait(connHandle, messageJSON string) (string, error) {
	return tailbridge.SendControlAndWait(connHandle, messageJSON)
}

// PublishHostEvent broadcasts one sequenced host event (call_state,
// sms_received, sms_status, profile_update).
func PublishHostEvent(listenerHandle, eventJSON string) (string, error) {
	return tailbridge.PublishHostEvent(listenerHandle, eventJSON)
}

// CloseControl closes a controller connection.
func CloseControl(handle string) error {
	return tailbridge.CloseControl(handle)
}

// PollEvents drains queued events for a listener or connection handle.
func PollEvents(handle string, max int) (string, error) {
	return tailbridge.PollEvents(handle, max)
}
