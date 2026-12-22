// A tailnet for tests, with no account: a control server and relay on this Mac, and one computer in it that serves a page.
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"tailscale.com/ipn/store/mem"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

// quiet is what Tailscale's test helpers want instead of a test.
type quiet struct{ testing.TB }

func (quiet) Helper()                   {}
func (quiet) Logf(string, ...any)       {}
func (quiet) Cleanup(func())            {}
func (quiet) Fatal(a ...any)            { log.Fatal(a...) }
func (quiet) Fatalf(f string, a ...any) { log.Fatalf(f, a...) }

func main() {
	needLogin := flag.Bool("login", false, "make new devices sign in, on a page with a link")
	port := flag.Int("port", 0, "port of the control server")
	flag.Parse()
	netns.SetEnabled(false)
	derp := integration.RunDERPAndSTUN(quiet{}, logger.Discard, "127.0.0.1")
	c := &testcontrol.Server{DERPMap: derp, DNSConfig: &tailcfg.DNSConfig{Proxied: true}, MagicDNSDomain: "test-net.ts.net", Logf: logger.Discard, RequireAuth: *needLogin}
	c.HTTPTestServer = httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/" || strings.Contains(r.URL.Path, "icon") { // looking for the site's icon, which would end the control server
			http.NotFound(w, r)
		} else if !strings.HasPrefix(r.URL.Path, "/auth/") {
			c.ServeHTTP(w, r)
		} else if w.Header().Set("Content-Type", "text/html"); r.URL.RawQuery == "" {
			fmt.Fprint(w, "<meta name=viewport content='width=device-width'><title>Sign in</title><body style='font:24px system-ui;padding:40px'><a href='?yes'>Join the test network</a>")
		} else {
			c.CompleteAuth(r.URL.Path)
			fmt.Fprint(w, "<title>Signed in</title>You can close this page")
		}
	}))
	if *port != 0 {
		l, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", *port))
		if err != nil {
			log.Fatal(err)
		}
		c.HTTPTestServer.Listener.Close()
		c.HTTPTestServer.Listener = l
	}
	c.HTTPTestServer.Start()
	dir, _ := os.MkdirTemp("", "testnet")
	s := &tsnet.Server{Dir: dir, ControlURL: c.HTTPTestServer.URL, Hostname: "desk", Store: new(mem.Store), Ephemeral: true, Logf: logger.Discard, UserLogf: log.Printf}
	if err := s.Start(); err != nil {
		log.Fatal(err)
	}
	lc, _ := s.LocalClient()
	for {
		st, err := lc.Status(context.Background())
		if err == nil && st.AuthURL != "" && *needLogin {
			c.CompleteAuth(st.AuthURL)
		}
		if err == nil && st.BackendState == "Running" {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	l, err := s.Listen("tcp", ":80")
	if err != nil {
		log.Fatal(err)
	}
	ip4, _ := s.TailscaleIPs()
	fmt.Printf("CONTROL=%s\nIP=%s\nNAME=desk.test-net.ts.net\n", c.HTTPTestServer.URL, ip4)
	log.Fatal(http.Serve(l, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/big":
			w.Write(make([]byte, 20<<20))
		case "/n.js":
			w.Header().Set("Content-Type", "text/javascript")
			fmt.Fprint(w, "window.n=(window.n||0)+1")
		default:
			w.Header().Set("Content-Type", "text/html")
			fmt.Fprintf(w, "<meta name=viewport content='width=device-width'><title>Tailnet page</title><h1>Hello from %s</h1>", r.Host)
			for i := range 40 {
				fmt.Fprintf(w, "<script src='/n.js?%d'></script>", i)
			}
		}
	})))
}
