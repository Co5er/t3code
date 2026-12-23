//go:build !cgo

package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"tailscale.com/net/netmon"
	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
)

type daemonConfig struct {
	Enabled  bool   `json:"enabled"`
	Hostname string `json:"hostname"`
}

type daemonController struct {
	mu          sync.Mutex
	stateDir    string
	secretToken string
	listenPort  int
	cfg         daemonConfig
	engine      *bridgeEngine
}

func (d *daemonController) configPath() string {
	return filepath.Join(d.stateDir, "daemon.json")
}

func (d *daemonController) loadConfig() {
	d.mu.Lock()
	defer d.mu.Unlock()
	b, err := os.ReadFile(d.configPath())
	if err == nil {
		_ = json.Unmarshal(b, &d.cfg)
	}
	if strings.TrimSpace(d.cfg.Hostname) == "" {
		d.cfg.Hostname = "relay-modern-ios"
	}
}

func (d *daemonController) saveConfigLocked() {
	_ = os.MkdirAll(d.stateDir, 0o700)
	if b, err := json.MarshalIndent(d.cfg, "", "  "); err == nil {
		_ = os.WriteFile(d.configPath(), b, 0o600)
	}
}

func (d *daemonController) startEngine(authKey string) statusSnapshot {
	d.mu.Lock()
	d.cfg.Enabled = true
	hostname := d.cfg.Hostname
	d.saveConfigLocked()
	eng := d.engine
	d.mu.Unlock()

	eng.mu.Lock()
	alreadyRunning := eng.running
	eng.mu.Unlock()
	if alreadyRunning {
		return d.statusSnapshot()
	}

	if err := os.MkdirAll(d.stateDir, 0o700); err != nil {
		return d.statusSnapshotWithError(fmt.Sprintf("mkdir stateDir: %v", err))
	}

	setPlatformDefaultRouteInterface("")
	staticMon := netmon.NewStatic()
	nsDialer := netns.NewDialer(func(string, ...any) {}, staticMon)

	srv := &tsnet.Server{
		Dir:      d.stateDir,
		Hostname: hostname,
		AuthKey:  authKey,
		SystemDial: func(ctx context.Context, network, address string) (net.Conn, error) {
			return eng.systemDial(ctx, nsDialer, network, address)
		},
		Logf: func(format string, args ...any) {
			msg := fmt.Sprintf(format, args...)
			eng.recordLog(msg)
			log.Printf("[tsnet] %s", msg)
		},
	}

	if err := srv.Start(); err != nil {
		return d.statusSnapshotWithError(fmt.Sprintf("tsnet.Start: %v", err))
	}
	lc, err := srv.LocalClient()
	if err != nil {
		_ = srv.Close()
		return d.statusSnapshotWithError(fmt.Sprintf("tsnet.LocalClient: %v", err))
	}

	watchCtx, cancelWatch := context.WithCancel(context.Background())

	eng.mu.Lock()
	eng.server = srv
	eng.localClient = lc
	eng.bridgePort = d.listenPort
	eng.token = d.secretToken
	eng.stateDir = d.stateDir
	eng.hostname = hostname
	eng.lastAuthURL = ""
	eng.recentError = ""
	eng.running = true
	eng.cancelWatch = cancelWatch
	eng.mu.Unlock()

	go eng.watchAuthState(watchCtx, lc)
	return d.statusSnapshot()
}

func (d *daemonController) stopEngine() statusSnapshot {
	d.mu.Lock()
	d.cfg.Enabled = false
	d.saveConfigLocked()
	eng := d.engine
	d.mu.Unlock()

	eng.mu.Lock()
	cancel := eng.cancelWatch
	srv := eng.server
	eng.cancelWatch = nil
	eng.server = nil
	eng.localClient = nil
	eng.running = false
	eng.lastAuthURL = ""
	eng.mu.Unlock()

	if cancel != nil {
		cancel()
	}
	if srv != nil {
		_ = srv.Close()
	}
	return d.statusSnapshot()
}

func (d *daemonController) logoutEngine() statusSnapshot {
	d.mu.Lock()
	d.cfg.Enabled = false
	d.saveConfigLocked()
	eng := d.engine
	d.mu.Unlock()

	eng.mu.Lock()
	lc := eng.localClient
	eng.mu.Unlock()
	if lc != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		_ = lc.Logout(ctx)
		cancel()
	}
	_ = d.stopEngine()
	_ = os.RemoveAll(filepath.Join(d.stateDir, "tailscaled.state"))
	_ = os.RemoveAll(filepath.Join(d.stateDir, "profile-data"))
	return d.statusSnapshot()
}

func (d *daemonController) statusSnapshot() statusSnapshot {
	snap := d.engine.getStatus()
	d.mu.Lock()
	enabled := d.cfg.Enabled
	hostname := d.cfg.Hostname
	port := d.listenPort
	d.mu.Unlock()
	snap.BridgePort = port
	if snap.SelfHostName == "" {
		snap.SelfHostName = hostname
	}
	if !enabled && !snap.Running {
		snap.BackendState = "Stopped"
	}
	return snap
}

func (d *daemonController) statusSnapshotWithError(errMsg string) statusSnapshot {
	snap := d.statusSnapshot()
	snap.RecentError = errMsg
	return snap
}

func (d *daemonController) statusPayload() map[string]any {
	snap := d.statusSnapshot()
	d.mu.Lock()
	enabled := d.cfg.Enabled
	hostname := d.cfg.Hostname
	d.mu.Unlock()
	raw, _ := json.Marshal(snap)
	var out map[string]any
	_ = json.Unmarshal(raw, &out)
	if out == nil {
		out = map[string]any{}
	}
	out["enabled"] = enabled
	out["hostname"] = hostname
	return out
}

func (d *daemonController) checkSecret(r *http.Request) bool {
	if d.secretToken == "" {
		return true
	}
	got := r.Header.Get("X-T3-Control-Secret")
	return subtle.ConstantTimeCompare([]byte(got), []byte(d.secretToken)) == 1
}

func (d *daemonController) writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(v)
}

func (d *daemonController) handler() http.Handler {
	bridgeHandler := d.engine.newBridgeHandler()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, bridgePathPrefix) {
			bridgeHandler.ServeHTTP(w, r)
			return
		}
		if !strings.HasPrefix(r.URL.Path, "/_t3ctrl/") {
			http.NotFound(w, r)
			return
		}
		if !d.checkSecret(r) {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		switch r.URL.Path {
		case "/_t3ctrl/status":
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/set-enabled":
			var body struct {
				Enabled bool `json:"enabled"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body.Enabled {
				_ = d.startEngine("")
			} else {
				_ = d.stopEngine()
			}
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/start":
			var body struct {
				AuthKey string `json:"authKey"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			_ = d.startEngine(body.AuthKey)
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/stop":
			_ = d.stopEngine()
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/logout":
			_ = d.logoutEngine()
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/hostname":
			var body struct {
				Hostname string `json:"hostname"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			if h := strings.TrimSpace(body.Hostname); h != "" {
				d.mu.Lock()
				d.cfg.Hostname = h
				d.saveConfigLocked()
				d.mu.Unlock()
			}
			d.writeJSON(w, d.statusPayload())
		case "/_t3ctrl/ping":
			var body struct {
				Target string `json:"target"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			target := strings.TrimSpace(body.Target)
			if target == "" {
				target = strings.TrimSpace(r.URL.Query().Get("target"))
			}
			d.writeJSON(w, d.engine.pingTarget(target))
		default:
			http.NotFound(w, r)
		}
	})
}

func main() {
	disableJetsamLimit()
	listenAddr := flag.String("listen", "127.0.0.1:18510", "loopback listen address")
	stateDir := flag.String("state-dir", "/var/mobile/Library/Application Support/t3-tailscale", "state directory")
	token := flag.String("token", "", "shared loopback secret token")
	hostname := flag.String("hostname", "relay-modern-ios", "default tailnet hostname")
	flag.Parse()

	secret := strings.TrimSpace(*token)
	if secret == "" {
		secret = strings.TrimSpace(os.Getenv("T3_TSNET_TOKEN"))
	}

	ln, err := net.Listen("tcp", *listenAddr)
	if err != nil {
		log.Fatalf("listen %s: %v", *listenAddr, err)
	}
	port := ln.Addr().(*net.TCPAddr).Port

	ctrl := &daemonController{
		stateDir:    *stateDir,
		secretToken: secret,
		listenPort:  port,
		cfg: daemonConfig{
			Enabled:  false,
			Hostname: *hostname,
		},
		engine: &bridgeEngine{
			bridgePort: port,
			token:      secret,
			stateDir:   *stateDir,
		},
	}
	ctrl.loadConfig()

	// Periodically track physical interface (en0 / pdp_ip0) for IP_BOUND_IF.
	go func() {
		var prev string
		for {
			// On darwin/ios, defaultroute_darwin.go detects physical interface.
			setPlatformDefaultRouteInterface("")
			if iface := currentDetectedInterface(); iface != "" && iface != prev {
				prev = iface
				ctrl.engine.mu.Lock()
				ctrl.engine.defaultInterface = iface
				ctrl.engine.mu.Unlock()
				log.Printf("physical default interface -> %s", iface)
			}
			time.Sleep(2 * time.Second)
		}
	}()

	if ctrl.cfg.Enabled {
		log.Printf("auto-starting tsnet (enabled in %s)", ctrl.configPath())
		_ = ctrl.startEngine("")
	}

	log.Printf("t3-tsnetd listening on http://127.0.0.1:%d (state=%s)", port, *stateDir)
	srv := &http.Server{
		Handler:           ctrl.handler(),
		ReadHeaderTimeout: 30 * time.Second,
	}
	if err := srv.Serve(ln); err != nil {
		log.Fatalf("serve: %v", err)
	}
}
