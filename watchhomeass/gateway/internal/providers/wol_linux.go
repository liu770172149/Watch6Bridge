package providers

import (
	"context"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"syscall"
	"time"
	"watchhomeass/gateway/internal/api"
	"watchhomeass/gateway/internal/config"
)

type WOL struct {
	send  func(context.Context, string, []byte) error
	probe func(context.Context, string) bool
}

func NewWOL() *WOL { return &WOL{send: sendUDP, probe: probeTCP} }
func magicPacket(mac string) ([]byte, error) {
	address, e := net.ParseMAC(mac)
	if e != nil || len(address) != 6 {
		return nil, api.ErrRejected
	}
	b := make([]byte, 102)
	for i := 0; i < 6; i++ {
		b[i] = 255
	}
	for i := 6; i < len(b); i += 6 {
		copy(b[i:i+6], address)
	}
	return b, nil
}
func (w *WOL) Send(ctx context.Context, it config.Item) error {
	ip, e := netip.ParseAddr(it.Broadcast)
	if it.Type != "wol" || it.Risk != "medium" || e != nil || !ip.Is4() || (!ip.IsPrivate() && ip.String() != "255.255.255.255") {
		return api.ErrRejected
	}
	p, e := magicPacket(it.MAC)
	if e != nil {
		return e
	}
	return w.send(ctx, net.JoinHostPort(ip.String(), "9"), p)
}
func sendUDP(ctx context.Context, target string, p []byte) error {
	dialer := net.Dialer{Control: func(_, _ string, raw syscall.RawConn) error {
		var optErr error
		e := raw.Control(func(fd uintptr) { optErr = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_BROADCAST, 1) })
		if e != nil {
			return e
		}
		return optErr
	}}
	conn, e := dialer.DialContext(ctx, "udp4", target)
	if e != nil {
		return api.ErrRejected
	}
	defer conn.Close()
	deadline, ok := ctx.Deadline()
	if !ok {
		deadline = time.Now().Add(time.Second)
	}
	if ctx.Err() != nil || conn.SetWriteDeadline(deadline) != nil {
		return api.ErrRejected
	}
	n, e := conn.Write(p)
	if e != nil || n != len(p) {
		return errors.New("WOL send result uncertain")
	}
	return nil
}
func validProbe(addr string) bool {
	host, port, e := net.SplitHostPort(addr)
	if e != nil {
		return false
	}
	ip, e := netip.ParseAddr(host)
	n, pe := strconv.Atoi(port)
	return e == nil && ip.Is4() && ip.IsPrivate() && pe == nil && n >= 1 && n <= 65535
}
func (w *WOL) Read(ctx context.Context, it config.Item) (api.State, error) {
	if it.Type != "wol" || it.Risk != "medium" {
		return api.State{}, api.ErrRejected
	}
	if it.ProbeAddr == "" {
		return api.State{State: "unknown", Subtitle: "未配置在线探测"}, nil
	}
	if !validProbe(it.ProbeAddr) {
		return api.State{}, api.ErrRejected
	}
	probeCtx, stop := context.WithTimeout(ctx, 500*time.Millisecond)
	defer stop()
	if w.probe(probeCtx, it.ProbeAddr) {
		return api.State{State: "reachable", Subtitle: "探测可达"}, nil
	}
	return api.State{State: "unknown", Subtitle: "探测不通，状态未知"}, nil
}
func probeTCP(ctx context.Context, addr string) bool {
	c, e := (&net.Dialer{}).DialContext(ctx, "tcp4", addr)
	if e != nil {
		return false
	}
	c.Close()
	return true
}
