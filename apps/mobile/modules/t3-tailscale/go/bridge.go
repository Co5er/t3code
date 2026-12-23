package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	_ "golang.org/x/crypto/x509roots/fallback"
	"tailscale.com/client/local"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/netmon"
	"tailscale.com/net/netns"
	"tailscale.com/net/tsaddr"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
)

const (
	bridgePathPrefix = "/_t3ts/"
	readyWaitTimeout = 12 * time.Second
)

var fakeIPPrefix = netip.MustParsePrefix("198.18.0.0/15")

type startResponse struct {
	OK         bool   `json:"ok"`
	BridgePort int    `json:"bridgePort,omitempty"`
	Token      string `json:"token,omitempty"`
	State      string `json:"state,omitempty"`
	Error      string `json:"error,omitempty"`
}

type peerSnapshot struct {
	HostName      string   `json:"hostName"`
	DNSName       string   `json:"dnsName"`
	IPs           []string `json:"ips"`
	Online        bool     `json:"online"`
	Active        bool     `json:"active"`
	CurAddr       string   `json:"curAddr"`
	Relay         string   `json:"relay"`
	RxBytes       int64    `json:"rxBytes"`
	TxBytes       int64    `json:"txBytes"`
	LastHandshake string   `json:"lastHandshake,omitempty"`
}

type statusSnapshot struct {
	Running          bool           `json:"running"`
	BackendState     string         `json:"backendState"`
	AuthURL          string         `json:"authURL"`
	BridgePort       int            `json:"bridgePort"`
	SelfIPs          []string       `json:"selfIPs"`
	SelfDNSName      string         `json:"selfDNSName"`
	SelfHostName     string         `json:"selfHostName"`
	TailnetName      string         `json:"tailnetName"`
	Health           []string       `json:"health"`
	DefaultInterface string         `json:"defaultInterface"`
	Peers            []peerSnapshot `json:"peers"`
	RecentError      string         `json:"recentError"`
}

type pingSnapshot struct {
	OK            bool    `json:"ok"`
	Target        string  `json:"target"`
	IP            string  `json:"ip,omitempty"`
	DiscoLatency  float64 `json:"discoLatencyMs,omitempty"`
	DiscoEndpoint string  `json:"discoEndpoint,omitempty"`
	DiscoDERP     string  `json:"discoDerp,omitempty"`
	DiscoError    string  `json:"discoError,omitempty"`
	TSMPLatency   float64 `json:"tsmpLatencyMs,omitempty"`
	TSMPError     string  `json:"tsmpError,omitempty"`
	Error         string  `json:"error,omitempty"`
}

type parsedBridgeTarget struct {
	Token    string
	Scheme   string
	HostPort string
	OrigPath string
	RawPath  string
	RawQuery string
}

// isFakeIP reports whether ip falls in RFC 2544 198.18.0.0/15, commonly used
// for Fake-IP DNS by iOS/macOS proxy apps (Shadowrocket, Clash, Surge).
func isFakeIP(ip netip.Addr) bool {
	return ip.IsValid() && fakeIPPrefix.Contains(ip.Unmap())
}

// isTailscaleHost reports whether host (without port) belongs to a Tailscale
// tailnet: *.ts.net, CGNAT 100.64.0.0/10, or Tailscale ULA fd7a:115c:a1e0::/48.
func isTailscaleHost(host string) bool {
	h := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
	if h == "" {
		return false
	}
	if strings.HasSuffix(h, ".ts.net") {
		return true
	}
	if ip, err := netip.ParseAddr(h); err == nil {
		return tsaddr.IsTailscaleIP(ip.Unmap())
	}
	return false
}

func splitHostOnly(hostport string) string {
	if h, _, err := net.SplitHostPort(hostport); err == nil {
		return strings.Trim(h, "[]")
	}
	return strings.Trim(hostport, "[]")
}

func defaultPortForScheme(scheme string) string {
	switch strings.ToLower(scheme) {
	case "https", "wss":
		return "443"
	default:
		return "80"
	}
}

func dialAddressForTarget(scheme, hostport string) string {
	if _, _, err := net.SplitHostPort(hostport); err == nil {
		return hostport
	}
	return net.JoinHostPort(strings.Trim(hostport, "[]"), defaultPortForScheme(scheme))
}

func isSecureScheme(scheme string) bool {
	s := strings.ToLower(scheme)
	return s == "https" || s == "wss"
}

func isWebSocketUpgrade(r *http.Request, targetScheme string) bool {
	if strings.EqualFold(targetScheme, "ws") || strings.EqualFold(targetScheme, "wss") {
		return true
	}
	return strings.EqualFold(r.Header.Get("Upgrade"), "websocket")
}

// parseBridgeURL parses /_t3ts/<token>/<scheme>/<hostport>/<origPath>?<query>.
func parseBridgeURL(u *url.URL) (*parsedBridgeTarget, error) {
	rawPath := u.EscapedPath()
	if !strings.HasPrefix(rawPath, bridgePathPrefix) {
		return nil, errors.New("missing bridge prefix")
	}
	rest := strings.TrimPrefix(rawPath, bridgePathPrefix)
	// Split into at most 4 parts: token / scheme / hostport / remainder
	parts := strings.SplitN(rest, "/", 4)
	if len(parts) < 3 {
		return nil, errors.New("incomplete bridge path")
	}
	token := parts[0]
	scheme := strings.ToLower(parts[1])
	hostport, err := url.PathUnescape(parts[2])
	if err != nil || hostport == "" {
		return nil, errors.New("invalid bridge hostport")
	}
	switch scheme {
	case "http", "https", "ws", "wss":
	default:
		return nil, fmt.Errorf("unsupported bridge scheme %q", scheme)
	}

	origRawPath := "/"
	if len(parts) == 4 && parts[3] != "" {
		origRawPath = "/" + parts[3]
	}
	origPath, err := url.PathUnescape(origRawPath)
	if err != nil {
		origPath = origRawPath
	}

	return &parsedBridgeTarget{
		Token:    token,
		Scheme:   scheme,
		HostPort: hostport,
		OrigPath: origPath,
		RawPath:  origRawPath,
		RawQuery: u.RawQuery,
	}, nil
}

func buildBridgePath(token, scheme, hostport, origPath, rawQuery string) string {
	if origPath == "" {
		origPath = "/"
	}
	if !strings.HasPrefix(origPath, "/") {
		origPath = "/" + origPath
	}
	out := bridgePathPrefix + token + "/" + strings.ToLower(scheme) + "/" + url.PathEscape(hostport) + origPath
	if rawQuery != "" {
		out += "?" + rawQuery
	}
	return out
}

func randomHexToken(numBytes int) (string, error) {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

type dialFunc func(ctx context.Context, network, addr string) (net.Conn, error)

type bridgeEngine struct {
	mu               sync.Mutex
	server           *tsnet.Server
	localClient      *local.Client
	listener         net.Listener
	httpServer       *http.Server
	bridgePort       int
	token            string
	stateDir         string
	hostname         string
	defaultInterface string
	lastAuthURL      string
	recentError      string
	running          bool
	cancelWatch      context.CancelFunc
	customDial       dialFunc // test seam; nil in production (uses server.Dial)
	allowAnyHostTest bool     // test seam only
}

var globalEngine = &bridgeEngine{}

func (e *bridgeEngine) start(stateDir, hostname, authKey, defaultIfName string) startResponse {
	e.mu.Lock()
	if e.running && e.stateDir == stateDir && e.hostname == hostname && e.bridgePort > 0 {
		resp := startResponse{
			OK:         true,
			BridgePort: e.bridgePort,
			Token:      e.token,
			State:      "Starting",
		}
		e.mu.Unlock()
		if defaultIfName != "" {
			e.setDefaultInterface(defaultIfName)
		}
		return resp
	}
	e.mu.Unlock()

	// Ensure any previous instance is torn down cleanly.
	e.stop()

	if strings.TrimSpace(stateDir) == "" {
		return startResponse{OK: false, Error: "stateDir is required"}
	}
	if strings.TrimSpace(hostname) == "" {
		hostname = "relay-modern-ios"
	}
	if err := os.MkdirAll(stateDir, 0o700); err != nil {
		return startResponse{OK: false, Error: fmt.Sprintf("mkdir stateDir: %v", err)}
	}

	token, err := randomHexToken(16)
	if err != nil {
		return startResponse{OK: false, Error: fmt.Sprintf("generate bridge token: %v", err)}
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return startResponse{OK: false, Error: fmt.Sprintf("listen loopback bridge: %v", err)}
	}
	port := ln.Addr().(*net.TCPAddr).Port

	setPlatformDefaultRouteInterface(defaultIfName)

	staticMon := netmon.NewStatic()
	nsDialer := netns.NewDialer(func(string, ...any) {}, staticMon)

	var srv *tsnet.Server
	srv = &tsnet.Server{
		Dir:      stateDir,
		Hostname: hostname,
		AuthKey:  authKey,
		SystemDial: func(ctx context.Context, network, address string) (net.Conn, error) {
			return e.systemDial(ctx, nsDialer, network, address)
		},
		Logf: func(format string, args ...any) {
			msg := fmt.Sprintf(format, args...)
			e.recordLog(msg)
		},
	}

	if err := srv.Start(); err != nil {
		_ = ln.Close()
		return startResponse{OK: false, Error: fmt.Sprintf("tsnet.Start: %v", err)}
	}

	lc, err := srv.LocalClient()
	if err != nil {
		_ = srv.Close()
		_ = ln.Close()
		return startResponse{OK: false, Error: fmt.Sprintf("tsnet.LocalClient: %v", err)}
	}

	watchCtx, cancelWatch := context.WithCancel(context.Background())

	e.mu.Lock()
	e.server = srv
	e.localClient = lc
	e.listener = ln
	e.bridgePort = port
	e.token = token
	e.stateDir = stateDir
	e.hostname = hostname
	e.defaultInterface = defaultIfName
	e.lastAuthURL = ""
	e.recentError = ""
	e.running = true
	e.cancelWatch = cancelWatch
	httpSrv := &http.Server{
		Handler:           e.newBridgeHandler(),
		ReadHeaderTimeout: 30 * time.Second,
	}
	e.httpServer = httpSrv
	e.mu.Unlock()

	go func() {
		_ = httpSrv.Serve(ln)
	}()

	go e.watchAuthState(watchCtx, lc)

	return startResponse{
		OK:         true,
		BridgePort: port,
		Token:      token,
		State:      "Starting",
	}
}

func (e *bridgeEngine) systemDial(ctx context.Context, nsDialer netns.Dialer, network, address string) (net.Conn, error) {
	if host, _, err := net.SplitHostPort(address); err == nil {
		if ip, err := netip.ParseAddr(host); err == nil && isFakeIP(ip) {
			return nil, fmt.Errorf("rejecting fake-ip %s to use bootstrap DNS", host)
		}
	}

	// Fast path: bind directly to physical interface (en0 / pdp_ip0) via IP_BOUND_IF,
	// bypassing active third-party VPN tunnels like Shadowrocket utun.
	directCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	conn, err := nsDialer.DialContext(directCtx, network, address)
	cancel()
	if err == nil {
		return conn, nil
	}

	// Fallback: if direct physical interface failed (e.g. restrictive firewall) and caller
	// context is still alive, try standard OS routing (which may use an active proxy VPN).
	if ctx.Err() != nil {
		return nil, err
	}
	fallbackDialer := &net.Dialer{Timeout: 6 * time.Second}
	fbConn, fbErr := fallbackDialer.DialContext(ctx, network, address)
	if fbErr == nil {
		return fbConn, nil
	}
	return nil, err
}

func (e *bridgeEngine) recordLog(msg string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if idx := strings.Index(msg, "https://login.tailscale.com/"); idx >= 0 {
		fields := strings.Fields(msg[idx:])
		if len(fields) > 0 {
			e.lastAuthURL = fields[0]
		}
	}
	if strings.Contains(msg, "Received error:") || strings.Contains(msg, "fetch control key:") {
		e.recentError = msg
	}
}

func (e *bridgeEngine) watchAuthState(ctx context.Context, lc *local.Client) {
	ticker := time.NewTicker(1 * time.Second)
	defer ticker.Stop()
	loginTriggered := false
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			qctx, cancel := context.WithTimeout(ctx, 4*time.Second)
			st, err := lc.StatusWithoutPeers(qctx)
			cancel()
			if err != nil || st == nil {
				continue
			}
			if st.BackendState == "NeedsLogin" && st.AuthURL == "" && !loginTriggered {
				loginTriggered = true
				lctx, lcancel := context.WithTimeout(ctx, 10*time.Second)
				_ = lc.StartLoginInteractive(lctx)
				lcancel()
			}
			if st.AuthURL != "" {
				e.mu.Lock()
				e.lastAuthURL = st.AuthURL
				e.mu.Unlock()
			}
			if st.BackendState == "Running" {
				e.mu.Lock()
				e.lastAuthURL = ""
				e.recentError = ""
				e.mu.Unlock()
				loginTriggered = false
			}
		}
	}
}

func (e *bridgeEngine) stop() {
	e.mu.Lock()
	cancel := e.cancelWatch
	httpSrv := e.httpServer
	ln := e.listener
	srv := e.server
	e.cancelWatch = nil
	e.httpServer = nil
	e.listener = nil
	e.server = nil
	e.localClient = nil
	e.bridgePort = 0
	e.token = ""
	e.running = false
	e.lastAuthURL = ""
	e.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if httpSrv != nil {
		ctx, c := context.WithTimeout(context.Background(), 2*time.Second)
		_ = httpSrv.Shutdown(ctx)
		c()
	}
	if ln != nil {
		_ = ln.Close()
	}
	if srv != nil {
		_ = srv.Close()
	}
}

func (e *bridgeEngine) logout() map[string]any {
	e.mu.Lock()
	lc := e.localClient
	stateDir := e.stateDir
	e.mu.Unlock()

	var logoutErr error
	if lc != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		logoutErr = lc.Logout(ctx)
		cancel()
	}
	e.stop()

	// Also remove persisted Tailscale state so re-enabling starts fresh.
	if stateDir != "" {
		_ = os.RemoveAll(filepath.Join(stateDir, "tailscaled.state"))
		_ = os.RemoveAll(filepath.Join(stateDir, "profile-data"))
	}

	if logoutErr != nil {
		return map[string]any{"ok": true, "warning": logoutErr.Error()}
	}
	return map[string]any{"ok": true}
}

func (e *bridgeEngine) setDefaultInterface(ifName string) {
	e.mu.Lock()
	e.defaultInterface = ifName
	e.mu.Unlock()
	setPlatformDefaultRouteInterface(ifName)
}

func (e *bridgeEngine) getStatus() statusSnapshot {
	e.mu.Lock()
	running := e.running
	lc := e.localClient
	bridgePort := e.bridgePort
	defaultIf := e.defaultInterface
	lastAuthURL := e.lastAuthURL
	recentErr := e.recentError
	e.mu.Unlock()

	snap := statusSnapshot{
		Running:          running,
		BackendState:     "Stopped",
		AuthURL:          lastAuthURL,
		BridgePort:       bridgePort,
		SelfIPs:          []string{},
		Health:           []string{},
		DefaultInterface: defaultIf,
		Peers:            []peerSnapshot{},
		RecentError:      recentErr,
	}

	if !running || lc == nil {
		return snap
	}

	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	st, err := lc.Status(ctx)
	cancel()
	if err != nil || st == nil {
		snap.BackendState = "Starting"
		if err != nil {
			snap.RecentError = err.Error()
		}
		return snap
	}

	snap.BackendState = st.BackendState
	if st.AuthURL != "" {
		snap.AuthURL = st.AuthURL
	} else if st.BackendState == "Running" {
		snap.AuthURL = ""
	}
	for _, ip := range st.TailscaleIPs {
		snap.SelfIPs = append(snap.SelfIPs, ip.String())
	}
	if st.Self != nil {
		snap.SelfDNSName = strings.TrimSuffix(st.Self.DNSName, ".")
		snap.SelfHostName = st.Self.HostName
	}
	if st.CurrentTailnet != nil {
		snap.TailnetName = st.CurrentTailnet.Name
	}
	if len(st.Health) > 0 {
		snap.Health = append(snap.Health, st.Health...)
	}

	peers := make([]peerSnapshot, 0, len(st.Peer))
	for _, p := range st.Peer {
		if p == nil {
			continue
		}
		ips := make([]string, 0, len(p.TailscaleIPs))
		for _, ip := range p.TailscaleIPs {
			ips = append(ips, ip.String())
		}
		var hs string
		if !p.LastHandshake.IsZero() {
			hs = p.LastHandshake.Format(time.RFC3339)
		}
		peers = append(peers, peerSnapshot{
			HostName:      p.HostName,
			DNSName:       strings.TrimSuffix(p.DNSName, "."),
			IPs:           ips,
			Online:        p.Online,
			Active:        p.Active,
			CurAddr:       p.CurAddr,
			Relay:         p.Relay,
			RxBytes:       p.RxBytes,
			TxBytes:       p.TxBytes,
			LastHandshake: hs,
		})
	}
	sort.Slice(peers, func(i, j int) bool {
		if peers[i].Online != peers[j].Online {
			return peers[i].Online
		}
		return strings.ToLower(peers[i].HostName) < strings.ToLower(peers[j].HostName)
	})
	snap.Peers = peers
	return snap
}

func (e *bridgeEngine) pingTarget(hostOrIP string) pingSnapshot {
	res := pingSnapshot{Target: strings.TrimSpace(hostOrIP)}
	e.mu.Lock()
	lc := e.localClient
	running := e.running
	e.mu.Unlock()
	if !running || lc == nil {
		res.Error = "Tailscale engine is not running"
		return res
	}

	target := strings.TrimSpace(hostOrIP)
	if strings.Contains(target, "://") {
		if u, err := url.Parse(target); err == nil && u.Hostname() != "" {
			target = u.Hostname()
		}
	}
	target = splitHostOnly(target)

	var targetIP netip.Addr
	if parsed, err := netip.ParseAddr(target); err == nil {
		targetIP = parsed.Unmap()
	} else {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		st, err := lc.Status(ctx)
		cancel()
		if err != nil || st == nil {
			res.Error = fmt.Sprintf("status lookup failed: %v", err)
			return res
		}
		targetIP = resolvePeerIP(st, target)
	}
	if !targetIP.IsValid() {
		res.Error = fmt.Sprintf("could not resolve tailnet peer %q", hostOrIP)
		return res
	}
	res.IP = targetIP.String()

	dctx, dcancel := context.WithTimeout(context.Background(), 8*time.Second)
	dp, derr := lc.Ping(dctx, targetIP, tailcfg.PingDisco)
	dcancel()
	if derr != nil {
		res.DiscoError = derr.Error()
	} else if dp != nil {
		res.DiscoLatency = dp.LatencySeconds * 1000
		res.DiscoEndpoint = dp.Endpoint
		res.DiscoDERP = dp.DERPRegionCode
		if dp.Err != "" {
			res.DiscoError = dp.Err
		}
	}

	tctx, tcancel := context.WithTimeout(context.Background(), 10*time.Second)
	tp, terr := lc.Ping(tctx, targetIP, tailcfg.PingTSMP)
	tcancel()
	if terr != nil {
		res.TSMPError = terr.Error()
	} else if tp != nil {
		res.TSMPLatency = tp.LatencySeconds * 1000
		if tp.Err != "" {
			res.TSMPError = tp.Err
		}
	}

	res.OK = res.TSMPError == "" && res.TSMPLatency > 0
	return res
}

func resolvePeerIP(st *ipnstate.Status, host string) netip.Addr {
	want := strings.TrimSuffix(strings.ToLower(strings.TrimSpace(host)), ".")
	for _, p := range st.Peer {
		if p == nil || len(p.TailscaleIPs) == 0 {
			continue
		}
		dns := strings.TrimSuffix(strings.ToLower(p.DNSName), ".")
		hn := strings.ToLower(p.HostName)
		if dns == want || hn == want || strings.HasPrefix(dns, want+".") {
			for _, ip := range p.TailscaleIPs {
				if ip.Is4() {
					return ip
				}
			}
			return p.TailscaleIPs[0]
		}
	}
	return netip.Addr{}
}

func (e *bridgeEngine) dialUpstream(ctx context.Context, network, addr string) (net.Conn, error) {
	e.mu.Lock()
	custom := e.customDial
	srv := e.server
	lc := e.localClient
	e.mu.Unlock()

	if custom != nil {
		return custom(ctx, network, addr)
	}
	if srv == nil {
		return nil, errors.New("tailscale engine is stopped")
	}

	// Wait briefly if tsnet is still warming up on cold app launch.
	if lc != nil {
		deadline := time.Now().Add(readyWaitTimeout)
		for time.Now().Before(deadline) {
			qctx, cancel := context.WithTimeout(ctx, 2*time.Second)
			st, err := lc.StatusWithoutPeers(qctx)
			cancel()
			if err == nil && st != nil {
				if st.BackendState == "Running" {
					break
				}
				if st.BackendState == "NeedsLogin" || st.BackendState == "Stopped" {
					return nil, fmt.Errorf("tailscale backend is %s", st.BackendState)
				}
			}
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-time.After(250 * time.Millisecond):
			}
		}
	}

	return srv.Dial(ctx, network, addr)
}

func (e *bridgeEngine) newBridgeHandler() http.Handler {
	transport := &http.Transport{
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return e.dialUpstream(ctx, network, addr)
		},
		ForceAttemptHTTP2:     true,
		MaxIdleConns:          32,
		IdleConnTimeout:       60 * time.Second,
		TLSHandshakeTimeout:   15 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
		DisableCompression:    true,
		TLSClientConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
		},
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		target, err := parseBridgeURL(r.URL)
		if err != nil {
			http.Error(w, "bad bridge url: "+err.Error(), http.StatusBadRequest)
			return
		}

		e.mu.Lock()
		expectedToken := e.token
		allowAny := e.allowAnyHostTest
		e.mu.Unlock()

		if expectedToken == "" || subtle.ConstantTimeCompare([]byte(target.Token), []byte(expectedToken)) != 1 {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}

		hostOnly := splitHostOnly(target.HostPort)
		if !allowAny && !isTailscaleHost(hostOnly) {
			http.Error(w, "non-tailscale host rejected", http.StatusForbidden)
			return
		}

		if isWebSocketUpgrade(r, target.Scheme) {
			e.handleWebSocketBridge(w, r, target)
			return
		}

		proxy := &httputil.ReverseProxy{
			Transport:     transport,
			FlushInterval: -1,
			Rewrite: func(pr *httputil.ProxyRequest) {
				out := pr.Out
				out.URL.Scheme = target.Scheme
				out.URL.Host = target.HostPort
				out.URL.Path = target.OrigPath
				out.URL.RawPath = target.RawPath
				out.URL.RawQuery = target.RawQuery
				out.Host = target.HostPort
				// Remove proxy-internal headers if any.
				out.Header.Del("X-Forwarded-For")
				out.Header.Del("X-Forwarded-Host")
				out.Header.Del("X-Forwarded-Proto")
			},
			ModifyResponse: func(resp *http.Response) error {
				if resp.StatusCode >= 300 && resp.StatusCode < 400 {
					if loc := resp.Header.Get("Location"); loc != "" {
						if rewritten := rewriteRedirectLocation(loc, target); rewritten != "" {
							resp.Header.Set("Location", rewritten)
						}
					}
				}
				return nil
			},
			ErrorHandler: func(rw http.ResponseWriter, _ *http.Request, proxyErr error) {
				http.Error(rw, "tsnet bridge error: "+proxyErr.Error(), http.StatusBadGateway)
			},
		}
		proxy.ServeHTTP(w, r)
	})
}

func rewriteRedirectLocation(loc string, base *parsedBridgeTarget) string {
	baseURL := &url.URL{
		Scheme:   base.Scheme,
		Host:     base.HostPort,
		Path:     base.OrigPath,
		RawQuery: base.RawQuery,
	}
	ref, err := url.Parse(loc)
	if err != nil {
		return ""
	}
	resolved := baseURL.ResolveReference(ref)
	if !isTailscaleHost(resolved.Hostname()) {
		return ""
	}
	return buildBridgePath(base.Token, resolved.Scheme, resolved.Host, resolved.EscapedPath(), resolved.RawQuery)
}

func (e *bridgeEngine) handleWebSocketBridge(w http.ResponseWriter, r *http.Request, target *parsedBridgeTarget) {
	hj, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "hijacking unsupported", http.StatusInternalServerError)
		return
	}

	dialAddr := dialAddressForTarget(target.Scheme, target.HostPort)
	upstreamConn, err := e.dialUpstream(r.Context(), "tcp", dialAddr)
	if err != nil {
		http.Error(w, "tsnet dial failed: "+err.Error(), http.StatusBadGateway)
		return
	}

	if isSecureScheme(target.Scheme) {
		tlsConn := tls.Client(upstreamConn, &tls.Config{
			ServerName: splitHostOnly(target.HostPort),
			MinVersion: tls.VersionTLS12,
			// Force HTTP/1.1 ALPN so WebSocket Upgrade always succeeds over TLS.
			NextProtos: []string{"http/1.1"},
		})
		if err := tlsConn.HandshakeContext(r.Context()); err != nil {
			_ = upstreamConn.Close()
			http.Error(w, "tsnet tls handshake failed: "+err.Error(), http.StatusBadGateway)
			return
		}
		upstreamConn = tlsConn
	}

	clientConn, clientRW, err := hj.Hijack()
	if err != nil {
		_ = upstreamConn.Close()
		return
	}

	defer func() {
		_ = clientConn.Close()
		_ = upstreamConn.Close()
	}()

	reqURI := target.RawPath
	if reqURI == "" {
		reqURI = "/"
	}
	if target.RawQuery != "" {
		reqURI += "?" + target.RawQuery
	}

	// Write raw HTTP/1.1 Upgrade request with exact original headers (preserving
	// Sec-WebSocket-Extensions: permessage-deflate, subprotocols, cookies, auth).
	var hdr strings.Builder
	fmt.Fprintf(&hdr, "%s %s HTTP/1.1\r\n", r.Method, reqURI)
	fmt.Fprintf(&hdr, "Host: %s\r\n", target.HostPort)
	for k, vals := range r.Header {
		if strings.EqualFold(k, "Host") {
			continue
		}
		for _, v := range vals {
			fmt.Fprintf(&hdr, "%s: %s\r\n", k, v)
		}
	}
	hdr.WriteString("\r\n")

	if _, err := io.WriteString(upstreamConn, hdr.String()); err != nil {
		return
	}

	// Flush any bytes already buffered by net/http's bufio.Reader.
	if n := clientRW.Reader.Buffered(); n > 0 {
		if _, err := io.CopyN(upstreamConn, clientRW.Reader, int64(n)); err != nil {
			return
		}
	}

	done := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(upstreamConn, clientConn)
		closeWrite(upstreamConn)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(clientConn, upstreamConn)
		closeWrite(clientConn)
		done <- struct{}{}
	}()

	<-done
	// Give the peer half a short grace window to flush any close frame.
	_ = clientConn.SetDeadline(time.Now().Add(250 * time.Millisecond))
	_ = upstreamConn.SetDeadline(time.Now().Add(250 * time.Millisecond))
	<-done
}

func closeWrite(c net.Conn) {
	type halfCloser interface {
		CloseWrite() error
	}
	if hc, ok := c.(halfCloser); ok {
		_ = hc.CloseWrite()
	}
}

func marshalJSON(v any) string {
	b, err := json.Marshal(v)
	if err != nil {
		return `{"ok":false,"error":"json marshal failed"}`
	}
	return string(b)
}
