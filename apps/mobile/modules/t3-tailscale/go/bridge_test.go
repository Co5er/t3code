package main

import (
	"bufio"
	"context"
	"crypto/sha1"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"
)

func TestIsTailscaleHost(t *testing.T) {
	cases := []struct {
		host string
		want bool
	}{
		{"zzz.tailb7e169.ts.net", true},
		{"ZZZ.TAILB7E169.TS.NET.", true},
		{"100.104.144.42", true},
		{"100.64.0.1", true},
		{"100.127.255.254", true},
		{"fd7a:115c:a1e0::3501:91d6", true},
		{"100.63.255.255", false},
		{"100.128.0.1", false},
		{"192.168.8.185", false},
		{"127.0.0.1", false},
		{"api.github.com", false},
		{"evilts.net", false},
		{"", false},
	}
	for _, tc := range cases {
		if got := isTailscaleHost(tc.host); got != tc.want {
			t.Errorf("isTailscaleHost(%q) = %v, want %v", tc.host, got, tc.want)
		}
	}
}

func TestIsFakeIP(t *testing.T) {
	if !isFakeIP(netip.MustParseAddr("198.18.0.10")) {
		t.Fatal("expected 198.18.0.10 to be Fake-IP")
	}
	if !isFakeIP(netip.MustParseAddr("198.19.255.254")) {
		t.Fatal("expected 198.19.255.254 to be Fake-IP")
	}
	if isFakeIP(netip.MustParseAddr("192.200.0.105")) {
		t.Fatal("did not expect 192.200.0.105 to be Fake-IP")
	}
}

func TestParseBridgeURL(t *testing.T) {
	u, err := url.Parse("http://127.0.0.1:54321/_t3ts/secret123/https/zzz.tailb7e169.ts.net/api/v1/threads?limit=20&cursor=a%2Fb")
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := parseBridgeURL(u)
	if err != nil {
		t.Fatal(err)
	}
	if parsed.Token != "secret123" || parsed.Scheme != "https" || parsed.HostPort != "zzz.tailb7e169.ts.net" {
		t.Fatalf("unexpected parsed target: %+v", parsed)
	}
	if parsed.OrigPath != "/api/v1/threads" || parsed.RawQuery != "limit=20&cursor=a%2Fb" {
		t.Fatalf("unexpected path/query: %+v", parsed)
	}

	uPort, _ := url.Parse("ws://127.0.0.1:54321/_t3ts/tok/ws/100.104.144.42%3A3773/ws")
	p2, err := parseBridgeURL(uPort)
	if err != nil {
		t.Fatal(err)
	}
	if p2.HostPort != "100.104.144.42:3773" || p2.OrigPath != "/ws" {
		t.Fatalf("unexpected port target: %+v", p2)
	}
}

func TestBridgeHTTPForwardingAndSecurity(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			w.Header().Set("Location", "/target?ok=1")
			w.WriteHeader(http.StatusFound)
			return
		}
		w.Header().Set("X-Seen-Host", r.Host)
		w.Header().Set("X-Seen-Auth", r.Header.Get("Authorization"))
		w.WriteHeader(http.StatusOK)
		_, _ = fmt.Fprintf(w, "path=%s query=%s", r.URL.Path, r.URL.RawQuery)
	}))
	defer upstream.Close()
	upstreamAddr := strings.TrimPrefix(upstream.URL, "http://")

	eng := &bridgeEngine{
		token: "testtoken",
		customDial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, network, upstreamAddr)
		},
	}
	bridge := httptest.NewServer(eng.newBridgeHandler())
	defer bridge.Close()

	// 1. Valid Tailscale host forwards path, query, Host, Authorization.
	req, _ := http.NewRequest("GET", bridge.URL+"/_t3ts/testtoken/http/100.104.144.42%3A3773/hello/world?a=1&b=2", nil)
	req.Header.Set("Authorization", "Bearer abc")
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != 200 || string(body) != "path=/hello/world query=a=1&b=2" {
		t.Fatalf("unexpected status=%d body=%q", resp.StatusCode, string(body))
	}
	if resp.Header.Get("X-Seen-Host") != "100.104.144.42:3773" || resp.Header.Get("X-Seen-Auth") != "Bearer abc" {
		t.Fatalf("unexpected headers: host=%q auth=%q", resp.Header.Get("X-Seen-Host"), resp.Header.Get("X-Seen-Auth"))
	}

	// 2. Relative redirect on Tailscale host gets rewritten back through bridge.
	noRedirect := &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp2, err := noRedirect.Get(bridge.URL + "/_t3ts/testtoken/http/100.104.144.42%3A3773/redirect")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp2.Body.Close()
	if gotLoc := resp2.Header.Get("Location"); gotLoc != "/_t3ts/testtoken/http/100.104.144.42:3773/target?ok=1" {
		t.Fatalf("unexpected rewritten Location: %q", gotLoc)
	}

	// 3. Invalid token rejected with 403.
	resp3, err := http.Get(bridge.URL + "/_t3ts/wrong/http/100.104.144.42%3A3773/hello")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp3.Body.Close()
	if resp3.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for bad token, got %d", resp3.StatusCode)
	}

	// 4. Non-Tailscale host rejected with 403.
	resp4, err := http.Get(bridge.URL + "/_t3ts/testtoken/http/example.com/hello")
	if err != nil {
		t.Fatal(err)
	}
	_ = resp4.Body.Close()
	if resp4.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for non-tailscale host, got %d", resp4.StatusCode)
	}
}

func TestBridgeWebSocketRawUpgradePreservesExtensions(t *testing.T) {
	// Raw TCP echo server speaking HTTP/1.1 WebSocket Upgrade + raw bytes.
	upLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer upLn.Close()

	seenHeaders := make(chan string, 1)
	go func() {
		conn, err := upLn.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		br := bufio.NewReader(conn)
		var lines []string
		var wsKey string
		for {
			line, err := br.ReadString('\n')
			if err != nil {
				return
			}
			trimmed := strings.TrimRight(line, "\r\n")
			if trimmed == "" {
				break
			}
			lines = append(lines, trimmed)
			if strings.HasPrefix(strings.ToLower(trimmed), "sec-websocket-key:") {
				wsKey = strings.TrimSpace(trimmed[len("sec-websocket-key:"):])
			}
		}
		seenHeaders <- strings.Join(lines, "\n")
		sum := sha1.Sum([]byte(wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
		accept := base64.StdEncoding.EncodeToString(sum[:])
		_, _ = fmt.Fprintf(conn, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n", accept)
		// Echo payload after upgrade
		buf := make([]byte, 5)
		if _, err := io.ReadFull(br, buf); err == nil {
			_, _ = conn.Write(buf)
		}
	}()

	eng := &bridgeEngine{
		token: "wstoken",
		customDial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, network, upLn.Addr().String())
		},
	}
	bridge := httptest.NewServer(eng.newBridgeHandler())
	defer bridge.Close()

	conn, err := net.Dial("tcp", strings.TrimPrefix(bridge.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()

	_, err = fmt.Fprintf(conn,
		"GET /_t3ts/wstoken/ws/zzz.tailb7e169.ts.net/ws?token=abc HTTP/1.1\r\n"+
			"Host: 127.0.0.1\r\n"+
			"Upgrade: websocket\r\n"+
			"Connection: Upgrade\r\n"+
			"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"+
			"Sec-WebSocket-Version: 13\r\n"+
			"Sec-WebSocket-Extensions: permessage-deflate\r\n"+
			"Sec-WebSocket-Protocol: t3-rpc\r\n\r\n",
	)
	if err != nil {
		t.Fatal(err)
	}

	br := bufio.NewReader(conn)
	statusLine, err := br.ReadString('\n')
	if err != nil || !strings.Contains(statusLine, "101 Switching Protocols") {
		t.Fatalf("expected 101, got %q err=%v", statusLine, err)
	}
	var gotDeflate bool
	for {
		l, err := br.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if strings.TrimSpace(l) == "" {
			break
		}
		if strings.Contains(strings.ToLower(l), "permessage-deflate") {
			gotDeflate = true
		}
	}
	if !gotDeflate {
		t.Fatal("expected Sec-WebSocket-Extensions: permessage-deflate in 101 response")
	}

	if _, err := conn.Write([]byte("HELLO")); err != nil {
		t.Fatal(err)
	}
	echo := make([]byte, 5)
	if _, err := io.ReadFull(br, echo); err != nil {
		t.Fatal(err)
	}
	if string(echo) != "HELLO" {
		t.Fatalf("expected echoed HELLO, got %q", string(echo))
	}

	upReq := <-seenHeaders
	upReqLower := strings.ToLower(upReq)
	if !strings.Contains(upReq, "GET /ws?token=abc HTTP/1.1") ||
		!strings.Contains(upReqLower, "host: zzz.tailb7e169.ts.net") ||
		!strings.Contains(upReqLower, "sec-websocket-extensions: permessage-deflate") ||
		!strings.Contains(upReqLower, "sec-websocket-protocol: t3-rpc") {
		t.Fatalf("unexpected upstream request:\n%s", upReq)
	}
}
