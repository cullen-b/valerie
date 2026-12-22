// Tailscale inside Valerie: a node of your tailnet that lives in the app, and a proxy on this device that web views reach
// it through. Built into ValerieVPN.xcframework by ios/scripts/build-vpn.sh.
package main

/*
#include <stdlib.h>
typedef void (*vpn_save)(const char *state);
static inline void vpn_call_save(vpn_save f, const char *state) { if (f) f(state); }
*/
import "C"

import (
	"context"
	"encoding/json"
	"net"
	"os"
	"strings"
	"sync"
	"time"
	"unsafe"

	"tailscale.com/envknob"
	"tailscale.com/ipn"
	"tailscale.com/net/socks5"
	"tailscale.com/tsnet"
)

func main() {}

// store keeps the node's keys in memory and hands every change to the app, which has the keychain.
type store struct {
	mu   sync.Mutex
	all  map[ipn.StateKey][]byte
	save func(string)
}

func (s *store) ReadState(id ipn.StateKey) ([]byte, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if b, ok := s.all[id]; ok {
		return append([]byte(nil), b...), nil
	}
	return nil, ipn.ErrStateNotExist
}

func (s *store) WriteState(id ipn.StateKey, b []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if b == nil {
		delete(s.all, id)
	} else {
		s.all[id] = append([]byte(nil), b...)
	}
	j, err := json.Marshal(s.all)
	if err != nil {
		return err
	}
	s.save(string(j))
	return nil
}

var (
	mu     sync.Mutex
	node   *tsnet.Server
	proxy  net.Listener
	routes bool // the tailnet's subnet routes are accepted
)

func stop() {
	if proxy != nil {
		proxy.Close()
	}
	if node != nil {
		node.Close()
	}
	node, proxy, routes = nil, nil, false
}

// start is VPNStart without C.
func start(dir, name, control, state string, save func(string)) error {
	mu.Lock()
	defer mu.Unlock()
	stop()
	// Tailscale's library sends its logs to Tailscale unless told not to.
	envknob.SetNoLogsNoSupport()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	s := &store{all: map[ipn.StateKey][]byte{}, save: save}
	if state != "" {
		if err := json.Unmarshal([]byte(state), &s.all); err != nil {
			return err
		}
	}
	quiet := func(string, ...any) {}
	n := &tsnet.Server{Dir: dir, Hostname: name, ControlURL: control, Store: s, Logf: quiet, UserLogf: quiet}
	if err := n.Start(); err != nil {
		n.Close()
		return err
	}
	node = n
	return nil
}

// State is what the app shows and routes by.
type State struct {
	State   string   `json:"state"`   // NoState, NeedsLogin, NeedsMachineAuth, Stopped, Starting or Running
	Login   string   `json:"login"`   // where to sign in, while that's needed
	Name    string   `json:"name"`    // this device's name in the tailnet
	Tailnet string   `json:"tailnet"` // the tailnet's name
	Hosts   []string `json:"hosts"`   // names and addresses of its computers
	Domains []string `json:"domains"` // endings of the names it answers for
	Routes  []string `json:"routes"`  // networks behind its computers, such as 192.168.1.0/24
	Error   string   `json:"error"`
}

func current() State {
	mu.Lock()
	n := node
	mu.Unlock()
	out := State{State: "Stopped", Hosts: []string{}, Domains: []string{}, Routes: []string{}}
	if n == nil {
		return out
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	lc, err := n.LocalClient()
	if err != nil {
		out.Error = err.Error()
		return out
	}
	st, err := lc.Status(ctx)
	if err != nil {
		out.Error = err.Error()
		return out
	}
	out.State, out.Login = st.BackendState, st.AuthURL
	if st.Self != nil {
		out.Name = strings.TrimSuffix(st.Self.DNSName, ".")
	}
	if t := st.CurrentTailnet; t != nil {
		out.Tailnet = t.Name
		if t.MagicDNSSuffix != "" {
			out.Domains = append(out.Domains, t.MagicDNSSuffix)
		}
	}
	for _, p := range st.Peer {
		if d := strings.TrimSuffix(p.DNSName, "."); d != "" {
			first, _, _ := strings.Cut(d, ".")
			out.Hosts = append(out.Hosts, d, first)
		}
		for _, ip := range p.TailscaleIPs {
			out.Hosts = append(out.Hosts, ip.String())
		}
		if p.PrimaryRoutes != nil {
			for _, r := range p.PrimaryRoutes.All() {
				if r.Bits() > 0 {
					out.Routes = append(out.Routes, r.String())
				}
			}
		}
	}
	if st.BackendState == ipn.Running.String() {
		mu.Lock()
		first := !routes && node == n
		if first {
			routes = true
		}
		mu.Unlock()
		if first {
			lc.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{RouteAll: true}, RouteAllSet: true})
		}
	}
	return out
}

// open starts the proxy anew: iOS takes the old one's socket away while the app is suspended.
func open(user, pass string) (int, error) {
	mu.Lock()
	defer mu.Unlock()
	if node == nil {
		return 0, net.ErrClosed
	}
	if proxy != nil {
		proxy.Close()
	}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	proxy = l
	s := &socks5.Server{Logf: func(string, ...any) {}, Dialer: node.Dial, Username: user, Password: pass}
	go s.Serve(l)
	return l.Addr().(*net.TCPAddr).Port, nil
}

func logout() error {
	mu.Lock()
	n := node
	mu.Unlock()
	if n == nil {
		return net.ErrClosed
	}
	lc, err := n.LocalClient()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return lc.Logout(ctx)
}

func words(err error) *C.char {
	if err == nil {
		return nil
	}
	return C.CString(err.Error())
}

// VPNStart starts the node without waiting for it. `state` is what `save` was last given. Returns nil, or an error to free.
//
//export VPNStart
func VPNStart(dir, name, control, state *C.char, save C.vpn_save) *C.char {
	return words(start(C.GoString(dir), C.GoString(name), C.GoString(control), C.GoString(state), func(s string) {
		c := C.CString(s)
		defer C.free(unsafe.Pointer(c))
		C.vpn_call_save(save, c)
	}))
}

// VPNState returns a State as JSON, to free.
//
//export VPNState
func VPNState() *C.char {
	j, _ := json.Marshal(current())
	return C.CString(string(j))
}

// VPNProxy opens a SOCKS5 proxy on 127.0.0.1 in place of the one before, and returns its port, or -1.
//
//export VPNProxy
func VPNProxy(user, pass *C.char) C.int {
	port, err := open(C.GoString(user), C.GoString(pass))
	if err != nil {
		return -1
	}
	return C.int(port)
}

// VPNLogout takes this device out of the tailnet. Returns nil, or an error to free.
//
//export VPNLogout
func VPNLogout() *C.char { return words(logout()) }

//export VPNStop
func VPNStop() {
	mu.Lock()
	defer mu.Unlock()
	stop()
}
