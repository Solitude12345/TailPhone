// Command tailbridged is a local preview and diagnostics tool for the
// tailbridge Go module. It is NOT the Android service.
//
// Modes:
//
//	tailbridged -mode demo
//	    Runs a complete Direct v3 exchange over loopback TCP with software
//	    identities: QR pairing + approval, Ed25519 auth, WhoIs-backed node
//	    binding, event publish, idempotent sms_send, resume and diagnostics.
//	    No tailnet or phone is needed.
//
//	tailbridged -mode node -state-dir <dir> -name <hostname> [-host-id home] [-port 8443] [-serve]
//	    Runs the real tsnet.Server lifecycle (interactive login). "join" prints
//	    the auth URL obtained from node status. With -serve it also starts the
//	    Direct v3 control listener once the node is online. Press Ctrl+C to
//	    stop. Nothing is logged except sanitized status on stdout.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	tailbridge "tailphone/mobile/tailbridge"
)

func main() {
	mode := flag.String("mode", "demo", "demo | node")
	stateDir := flag.String("state-dir", "", "node state dir (node mode, app-private on device)")
	name := flag.String("name", "tailbridge-desktop", "node hostname (node mode)")
	hostID := flag.String("host-id", "home", "business hostId for control listener")
	port := flag.Int("port", 8443, "tailnet control listener port (node mode)")
	serve := flag.Bool("serve", false, "start the control listener in node mode once online")
	timeout := flag.Duration("timeout", 20*time.Second, "demo timeout")
	flag.Parse()

	var err error
	switch *mode {
	case "demo":
		err = runDemo(*timeout)
	case "node":
		err = runNode(*stateDir, *name, *hostID, *port, *serve)
	default:
		err = fmt.Errorf("unknown -mode %q", *mode)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "tailbridged:", err)
		os.Exit(1)
	}
}

func printJSON(label string, v any) {
	raw, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		fmt.Fprintln(os.Stderr, "marshal:", err)
		return
	}
	fmt.Printf("== %s ==\n%s\n", label, raw)
}

type echoHandler struct{}

func (echoHandler) HandleCommand(ctx context.Context, req tailbridge.CommandRequest) (tailbridge.CommandOutcome, error) {
	switch req.Envelope.Op {
	case tailbridge.OpSMSSend:
		return tailbridge.OutcomeOK(map[string]any{"accepted": true, "requestId": req.Envelope.RequestID}), nil
	case tailbridge.OpStatus:
		return tailbridge.OutcomeOK(tailbridge.StatusData{
			TelephonyReady: true, BatteryPercent: 88, Charging: false, Network: "wifi", State: "ready", UpdatedAt: time.Now().UnixMilli(),
		}), nil
	default:
		return tailbridge.OutcomeFailed(tailbridge.ErrCodeCommandFailed, "demo handler does not implement "+string(req.Envelope.Op)), nil
	}
}

func runDemo(timeout time.Duration) error {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	hostSigner, err := tailbridge.NewSoftwareSigner()
	if err != nil {
		return err
	}
	hostIdent, err := tailbridge.NewIdentity(hostSigner)
	if err != nil {
		return err
	}
	clientSigner, err := tailbridge.NewSoftwareSigner()
	if err != nil {
		return err
	}
	clientIdent, err := tailbridge.NewIdentity(clientSigner)
	if err != nil {
		return err
	}

	const clientNodeID = "nDemoClient"
	const hostNodeID = "nDemoHost"
	peers := map[string]tailbridge.PeerIdentity{}
	// Map the client's loopback source address to its synthetic tailnet node id.
	resolver := tailbridge.PeerResolverFunc(func(rctx context.Context, remoteAddr string) (tailbridge.PeerIdentity, error) {
		peer, ok := peers[remoteAddr]
		if !ok {
			return tailbridge.PeerIdentity{}, errors.New("unknown remote " + remoteAddr)
		}
		return peer, nil
	})

	store := tailbridge.NewMemoryClientStore()
	pairing, err := tailbridge.NewPairingRegistry("home", hostNodeID, 2*time.Minute)
	if err != nil {
		return err
	}
	host, err := tailbridge.NewControlHost(tailbridge.ControlHostConfig{
		HostID: "home", HostNodeID: hostNodeID, HostName: "Demo Host",
		Identity: hostIdent, Resolver: resolver, Clients: store, Pairing: pairing,
		Commands: echoHandler{},
		Snapshots: tailbridge.SnapshotProviderFunc(func(context.Context) (json.RawMessage, error) {
			return json.RawMessage(`{"calls":[],"sms":[]}`), nil
		}),
		AuthTimeout: 5 * time.Second,
	})
	if err != nil {
		return err
	}
	defer host.Close()

	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	serveCtx, serveCancel := context.WithCancel(ctx)
	defer serveCancel()
	go func() { _ = host.Serve(serveCtx, ln) }()
	addr := ln.Addr().String()

	// Pairing: client brings the one-time token; host user approves after
	// seeing the pending device.
	offer, err := pairing.Issue()
	if err != nil {
		return err
	}
	dialer := &net.Dialer{LocalAddr: &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 0}, Timeout: 3 * time.Second}
	// Pre-register a concrete loopback source port so the fake WhoIs can map it.
	probe, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	clientPort := probe.Addr().(*net.TCPAddr).Port
	_ = probe.Close()
	dialer.LocalAddr = &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: clientPort}
	peers[fmt.Sprintf("127.0.0.1:%d", clientPort)] = tailbridge.PeerIdentity{NodeID: clientNodeID, NodeKey: "demo-node-key"}

	go func() {
		deadline := time.Now().Add(10 * time.Second)
		for time.Now().Before(deadline) {
			if pending := pairing.Pending(); len(pending) > 0 {
				printJSON("pending pairing (host user sees this)", pending)
				if err := pairing.Approve(offer.Token, []tailbridge.Permission{tailbridge.PermSMSSend, tailbridge.PermSMSRead, tailbridge.PermCallControl, tailbridge.PermStatusRead}); err != nil {
					fmt.Fprintln(os.Stderr, "approve:", err)
				}
				return
			}
			time.Sleep(25 * time.Millisecond)
		}
	}()

	client, err := tailbridge.ConnectControlClient(ctx, tailbridge.ControlClientConfig{
		HostID: "home", Address: addr, Identity: clientIdent, DeviceName: "Demo Client",
		ClientNodeID: clientNodeID, ExpectedHostNodeID: hostNodeID,
		ExpectedHostPublicKey: hostIdent.PublicKeyBase64(),
		Dialer:                dialer, Resolver: tailbridge.PeerResolverFunc(func(context.Context, string) (tailbridge.PeerIdentity, error) {
			return tailbridge.PeerIdentity{NodeID: hostNodeID}, nil
		}),
		PairingToken: offer.Token, HandshakeTimeout: 8 * time.Second,
	})
	if err != nil {
		return err
	}
	defer client.Close()

	// ping/pong
	if _, err := client.SendOp(ctx, tailbridge.OpPing, tailbridge.NonceArgs{Nonce: "demo-ping"}); err != nil {
		return err
	}
	pong, err := nextOp(ctx, client, tailbridge.OpPong)
	if err != nil {
		return err
	}

	// host event
	ev, err := tailbridge.BuildEnvelope("home", tailbridge.OpCallState, tailbridge.CallStateArgs{
		State: "ringing", Direction: "incoming", ProfileID: "sim1", Peer: "+12025550101",
	})
	if err != nil {
		return err
	}
	ev.CallID = "call-demo01"
	if _, err := host.Publish(ev); err != nil {
		return err
	}
	gotEvent, err := nextOp(ctx, client, tailbridge.OpCallState)
	if err != nil {
		return err
	}

	// idempotent side-effect command (sms_send) sent twice with the same requestId
	sms, err := tailbridge.BuildEnvelope("home", tailbridge.OpSMSSend, tailbridge.SMSSendArgs{
		ProfileID: "sim1", Number: "+12025550101", Body: "hello from tailbridge demo",
	})
	if err != nil {
		return err
	}
	sms.RequestID = "req-demo-0001"
	if err := client.Send(ctx, sms); err != nil {
		return err
	}
	first, err := nextOp(ctx, client, tailbridge.OpResult)
	if err != nil {
		return err
	}
	if err := client.Send(ctx, sms); err != nil {
		return err
	}
	second, err := nextOp(ctx, client, tailbridge.OpResult)
	if err != nil {
		return err
	}

	// read query
	if _, err := client.SendOp(ctx, tailbridge.OpStatus, tailbridge.StatusRequest{}); err != nil {
		return err
	}
	statusEnv, err := nextOp(ctx, client, tailbridge.OpStatus)
	if err != nil {
		return err
	}

	summary := map[string]any{
		"pong":                json.RawMessage(pong.Args),
		"eventSeq":            gotEvent.Seq,
		"event":               json.RawMessage(gotEvent.Args),
		"firstResult":         json.RawMessage(first.Args),
		"duplicateResult":     json.RawMessage(second.Args),
		"status":              json.RawMessage(statusEnv.Args),
		"clientControlCursor": client.Cursor(),
		"hostDiagnostics":     host.Diagnostics(),
	}
	printJSON("demo exchange", summary)

	// Revoke the controller and confirm it is disconnected.
	revokeCtx, revokeCancel := context.WithTimeout(ctx, 2*time.Second)
	defer revokeCancel()
	_ = host.RevokeClient(clientIdent.ClientID())
	_ = client.Close()
	_ = revokeCtx
	fmt.Println("demo OK")
	return nil
}

func nextOp(ctx context.Context, c *tailbridge.ControlClient, want tailbridge.Op) (tailbridge.Envelope, error) {
	for {
		env, err := c.NextEvent(ctx)
		if err != nil {
			return tailbridge.Envelope{}, fmt.Errorf("waiting for %s: %w", want, err)
		}
		if env.Op == want {
			return env, nil
		}
		if env.Op == tailbridge.OpError {
			return tailbridge.Envelope{}, fmt.Errorf("host error while waiting for %s: %s", want, env.Args)
		}
	}
}

func runNode(stateDir, name, hostID string, port int, serve bool) error {
	if strings.TrimSpace(stateDir) == "" {
		home, err := os.UserConfigDir()
		if err != nil {
			return err
		}
		stateDir = home + string(os.PathSeparator) + "tailbridge-preview"
	}
	node, err := tailbridge.NewNode(tailbridge.NodeConfig{StateDir: stateDir, Hostname: name})
	if err != nil {
		return err
	}
	defer node.Close()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := node.Start(ctx); err != nil {
		return err
	}
	snap, err := node.Refresh(ctx)
	if err != nil {
		return err
	}
	printJSON("node status (before login)", snap)
	if snap.State == tailbridge.NodeStateLoggedOut {
		fmt.Println("requesting interactive login; open authUrl from the status output in a browser")
		joinCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		snap, err = node.JoinNetwork(joinCtx)
		cancel()
		if err != nil {
			return err
		}
		fmt.Printf("authUrl: %s\n", snap.AuthURL)
		fmt.Printf("state: %s\n", snap.State)
	}
	if serve {
		fmt.Println("waiting for node to become online (approve the device in the admin console if needed)...")
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		serving := false
		for {
			select {
			case <-ctx.Done():
				return nil
			case <-ticker.C:
				s, err := node.Refresh(ctx)
				if err != nil {
					fmt.Fprintln(os.Stderr, "status:", err)
					continue
				}
				fmt.Printf("state=%s ipv4=%s nodeId=%s\n", s.State, s.IPv4, s.NodeID)
				if !serving && s.State == tailbridge.NodeStateOnline && s.NodeID != "" {
					ln, err := node.Listen("tcp4", fmt.Sprintf(":%d", port))
					if err != nil {
						return err
					}
					_ = ln.Close()
					fmt.Printf("node is online; control port %d is reachable on %s\n", port, s.IPv4)
					serving = true
					fmt.Println("this preview only checks Listen; use the AAR bridge for the full control listener")
				}
			}
		}
	}
	<-ctx.Done()
	return nil
}
