package tailbridge

// lan.go implements the direct LAN transport of Direct v3: a plain TCP control
// listener and dialer that need no tailnet at all. The wire protocol, pairing,
// replay protection, media guards and idempotency are unchanged. Only the peer
// identity source differs, and that is isolated behind PeerVerifier: on the
// tailnet it is tsnet WhoIs, on the LAN it is nothing, because the plain TCP
// transport has no address identity to offer.
//
// Security note: on the LAN link the authorization is the paired Ed25519 device
// key plus the signed one-time challenge. The connection is not confidential
// (no TLS), so it belongs on a trusted local network only; the pairing token is
// also the only thing that lets a new device enroll, and it is single use with
// a two minute TTL.

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net"
	"strconv"
	"strings"
)

// lanNodeDomain domain-separates the derived LAN node id from every other hash
// in the protocol.
const lanNodeDomain = "tailphone-direct-v3/lan-node"

// LANNodeID derives the stable pseudo node id used when a device has no tailnet
// node id (LAN-only deployments). It is bound to the device Ed25519 public key,
// so it cannot be chosen freely by a peer and it survives restarts. The result
// fits IsValidNodeID ("lan-" plus 16 lowercase hex characters).
func LANNodeID(publicKeyBase64 string) (string, error) {
	pub, err := DecodePublicKey(publicKeyBase64)
	if err != nil {
		return "", fmt.Errorf("lan node id: %w", err)
	}
	h := sha256.New()
	h.Write([]byte(lanNodeDomain))
	h.Write([]byte{0})
	h.Write(pub)
	sum := h.Sum(nil)
	return "lan-" + hex.EncodeToString(sum[:8]), nil
}

// LANIPv4 returns the IPv4 address a controller on the same network should dial
// for this device, or "" when the device has no usable LAN address. Wi-Fi
// interfaces are preferred because that is the transport the app is meant to
// use, then any other non-loopback, non-link-local IPv4 interface.
func LANIPv4() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	if ip := firstIPv4Of(ifaces, func(name string) bool { return strings.HasPrefix(name, "wlan") }); ip != "" {
		return ip
	}
	return firstIPv4Of(ifaces, func(string) bool { return true })
}

func firstIPv4Of(ifaces []net.Interface, keep func(name string) bool) string {
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		if !keep(iface.Name) {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, a := range addrs {
			var ip net.IP
			switch v := a.(type) {
			case *net.IPNet:
				ip = v.IP
			case *net.IPAddr:
				ip = v.IP
			}
			if ip == nil || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
				continue
			}
			if v4 := ip.To4(); v4 != nil {
				return v4.String()
			}
		}
	}
	return ""
}

// LANAddress builds the "host:port" a controller dials for a LAN listener.
func LANAddress(ip string, port int) string {
	if ip == "" {
		return ""
	}
	return net.JoinHostPort(ip, strconv.Itoa(port))
}
