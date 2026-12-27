package main

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/option"
	"golang.org/x/crypto/ssh"
)

func testProfileGraph() error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	address := strings.TrimPrefix(target.URL, "https://")
	exit, err := localProxy(address, 'D', 0)
	if err != nil {
		return err
	}
	defer exit.Close()
	entry, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer entry.Close()
	var hits atomic.Int32
	go entryProxy(entry, exit.Addr().String(), &hits)
	body := fmt.Sprintf(`{"outbounds":[
 {"type":"selector","tag":"Site","outbounds":["Chain","direct"],"default":"Chain"},
 {"type":"http","tag":"Chain","server":"127.0.0.1","server_port":%d,"detour":"§hide§Entry"},
 {"type":"http","tag":"§hide§Entry","server":"127.0.0.1","server_port":%d},
 {"type":"direct","tag":"direct"}]}`, exit.Addr().(*net.TCPAddr).Port, entry.Addr().(*net.TCPAddr).Port)
	cfg, _ := readSettings("")
	cfg.TestURL = target.URL + "/generate_204"
	shared := editDocument(request{Content: body, Query: "Chain"})
	if shared.Code != ok || !strings.Contains(shared.Document, "§hide§Entry") ||
		strings.Contains(shared.Document, "Site") || strings.Contains(shared.Document, `"type":"direct"`) {
		return errors.New("single node included unrelated config or lost a required detour")
	}
	if nodes, code := parseNodes(shared.Document); code != ok || len(nodes) != 1 || nodes[0].Tag != "Chain" {
		return fmt.Errorf("single node is not a usable profile %d", code)
	}
	if editDocument(request{Content: vpnLoginPrefix + body}).Document != "" ||
		editDocument(request{Content: body, Query: "unknown"}).Document != "" {
		return errors.New("editor accepted a private frame or unknown node")
	}
	for _, req := range []request{
		{Content: "proxies:\n  - {name: local, type: socks5, server: 127.0.0.1, port: 1080}\n", ID: "yaml"},
		{Content: "socks://127.0.0.1:1080#local"},
		{Content: `{"outbounds":[{"protocol":"socks","tag":"local","settings":{"servers":[{"address":"127.0.0.1","port":1080}]}}]}`},
	} {
		doc := editDocument(req)
		if nodes, code := parseNodes(doc.Document); code != ok || len(nodes) == 0 {
			return fmt.Errorf("editor round trip %s %d/%d", req.ID, doc.Code, code)
		}
	}
	fmt.Fprintln(output, "Editor: single node dependency closure, private input rejection, Clash YAML, Xray and URI conversions passed")
	for i, input := range []string{body, filterPrefix + `{"keepNames":["Chain"]}` + "\n" + body} {
		nodes, code := parseNodes(input)
		if code != ok || len(nodes) != 2-i || nodes[0].Tag != []string{"Site", "Chain"}[i] {
			return fmt.Errorf("dependency graph %d parse %d/%d", i, code, len(nodes))
		}
		s, code := startProxy(-1, nodes, os.TempDir(), cfg, -1)
		if code != ok {
			return fmt.Errorf("dependency graph start %d", code)
		}
		before := hits.Load()
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		_, err := urltest.URLTest(ctx, cfg.TestURL, s.proxies.selector)
		cancel()
		s.close()
		if err != nil || hits.Load() == before {
			return fmt.Errorf("dependency graph selector did not dial through hidden HTTP member: %v", err)
		}
	}
	fmt.Fprintln(output, "Profile graph: selector, hidden detour, no direct fallback and filtered dependencies via HTTPS passed")
	const direct = `{"type":"direct","tag":"Serverless","tls_fragment":{"enabled":true,"size":"10-20","sleep":"1-2"}}`
	directNodes, directCode := parseNodes(`{"outbounds":[` + direct + `]}`)
	if directCode != ok || len(directNodes) != 1 || directNodes[0].Type != "direct" {
		return fmt.Errorf("serverless parsed as %d, %d", directCode, len(directNodes))
	}
	if _, code := cfg.planChain(directNodes, 0); code == ok {
		return errors.New("serverless permitted without consent")
	}
	permitted := cfg
	permitted.Serverless = true
	permitted.KillSwitch = true
	if _, code := permitted.planChain(directNodes, 0); code == ok {
		return errors.New("serverless permitted during kill switch")
	}
	permitted.KillSwitch = false
	directSession, directCode := startProxy(-1, directNodes, os.TempDir(), permitted, -1)
	if directCode != ok {
		return fmt.Errorf("serverless local start %d", directCode)
	}
	directSession.close()
	if rows, code := parseNodes(`{"outbounds":[` + direct + `,{"type":"socks","tag":"S","server":"127.0.0.1","server_port":1080}]}`); code != ok || len(rows) != 1 || rows[0].Type != "socks" {
		return errors.New("serverless exposed in a mixed subscription")
	}
	fmt.Fprintln(output, "Serverless standalone startup, consent, kill-switch and mixed subscription isolation passed")
	host, _, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	key, err := ssh.NewPublicKey(host)
	if err != nil {
		return err
	}
	pin := strings.TrimSpace(string(ssh.MarshalAuthorizedKey(key)))
	const noHost = `{"type":"ssh","tag":"SSH","server":"127.0.0.1","server_port":2222,"user":"tester","password":"fixture"}`
	pinned := strings.TrimSuffix(noHost, "}") + `,"host_key":["` + pin + `"]}`
	for _, missing := range []string{noHost, "ssh://tester:fixture@127.0.0.1:2222#Fixture"} {
		var report importReport
		if _, code := readProfile(missing, nil, &report); code == ok || report.Reason != "hostKey" {
			return fmt.Errorf("missing SSH host key check %d/%s", code, report.Reason)
		}
	}
	if err := verifySSHHost(cfg, pinned); err != nil {
		return err
	}
	if err := verifySSHForward(cfg, target.Listener.Addr().(*net.TCPAddr)); err != nil {
		return err
	}
	wg := base64.StdEncoding.EncodeToString([]byte(strings.Repeat("x", 32)))
	awg := `{"type":"awg","tag":"AWG","private_key":"` + wg + `","address":["10.1.1.2/32"],"awg":{"jc":2,"jmin":10,"jmax":35},"peers":[{"public_key":"` + wg + `","address":"127.0.0.1","port":4318,"allowed_ips":["0.0.0.0/0"]}]}`
	for i, raw := range []string{
		awg,
		pinned,
		`{"type":"shadowtls","tag":"ShadowTLS","server":"127.0.0.1","server_port":8443,"version":2,"tls":{"enabled":true,"server_name":"test.invalid"},"password":"fixture"}`,
		`{"type":"juicity","tag":"Juicity","server":"127.0.0.1","server_port":8444,"uuid":"11111111-2222-4333-8444-555555555555","password":"fixture","tls":{"enabled":true,"server_name":"test.invalid"}}`,
		`{"type":"mieru","tag":"Mieru","server":"127.0.0.1","portBindings":[{"protocol":"TCP","port":8445}],"username":"tester","password":"fixture"}`,
		`{"type":"trusttunnel","tag":"TrustTunnel","server":"127.0.0.1","server_port":8446,"username":"tester","password":"fixture","tls":{"enabled":true,"server_name":"test.invalid"}}`,
		"ssh://tester:fixture@127.0.0.1:2222?hk=" + url.QueryEscape(pin) + "#Fixture",
	} {
		nodes, code := parseNodes(raw)
		if code != ok || len(nodes) != 1 {
			return fmt.Errorf("additional protocol %d parsed as %d, %d", i, code, len(nodes))
		}
		s, code := startProxy(-1, nodes, os.TempDir(), cfg, -1)
		if code != ok {
			return fmt.Errorf("additional protocol %d failed (%d)", i, code)
		}
		s.close()
	}
	for _, raw := range []string{
		strings.Replace(awg, `"type":"awg"`, `"type":"awg","listen_port":4321`, 1),
		strings.Replace(awg, `"type":"awg"`, `"type":"awg","useIntegratedTun":true`, 1),
		strings.TrimSuffix(pinned, "}") + `,"private_key_path":"test.key"}`,
	} {
		if _, code := parseNodes(raw); code == ok {
			return errors.New("unsafe standalone protocol accepted")
		}
	}
	fmt.Fprintln(output, "AWG, SSH, ShadowTLS, Juicity, Mieru, TrustTunnel local startup and path guards passed")
	conf := "[Interface]\nPrivateKey = " + wg + "\nAddress = 10.1.1.2/32\n[Peer]\nPublicKey = " + wg + "\nAllowedIPs = 0.0.0.0/0\nEndpoint = 127.0.0.1:4318\n"
	sstp := `{"type":"sstp-client","tag":"SSTP","server":"127.0.0.1","server_port":443,"tls":{"enabled":true}}`
	openvpn := "client\ndev tun\nproto tcp\nremote 127.0.0.1 1194\nauth-user-pass\nremote-cert-tls server\npeer-fingerprint " + strings.Repeat("cd", 32) + "\n"
	ovpnJSON := `{"type":"openvpn-client","tag":"vpn","server":"127.0.0.1","server_port":1194,"tls":{"peer_fingerprint":"` + strings.Repeat("cd", 32) + `"}}`
	if err := testLoginBindings(sstp); err != nil {
		return err
	}
	for i, raw := range []string{conf, sstp, openvpn, `{"endpoints":[` + sstp + `]}`, `{"endpoints":[` + ovpnJSON + `]}`, ovpnJSON} {
		var hints []vpnHint
		nodes, code := readLogins(raw, nil, nil, &hints)
		if code != ok || len(nodes) != 1 || !isEndpoint(nodes[0]) {
			return fmt.Errorf("standalone endpoint %d parsed as %d, %d", i, code, len(nodes))
		}
		if i > 0 {
			if len(hints) != 1 || !hints[0].Missing || len(hints[0].Key) != 64 {
				return fmt.Errorf("endpoint %d missing login prompt", i)
			}
			fp := strings.Repeat("AF:", 31) + "AF"
			if loginFailure(hints[0], errors.New("authentication failed: temporary failure")) != nil || loginFailure(hints[0], errors.New("authentication failed")) == nil {
				return errors.New("login classification")
			}
			hint := loginFailure(hints[0], errors.New("peer fingerprint mismatch: peer-fingerprint "+fp))
			if hint == nil || hint.Fingerprint != fp || !hint.Changed || hint.Name != "" {
				return errors.New("wrong trust prompt")
			}
			credentials, _ := json.Marshal([]vpnLogin{{Key: hints[0].Key, Revision: hints[0].Revision, Username: "fixture", Password: "fixture", Fingerprint: fp}})
			hints = nil
			nodes, code = readLogins(vpnLoginPrefix+string(credentials)+"\n"+raw, nil, nil, &hints)
			if code != ok || len(hints) != 1 || hints[0].Missing {
				return fmt.Errorf("endpoint %d login not applied", i)
			}
			switch o := plainNode(nodes[0]).Options.(type) {
			case *option.OpenVPNClientEndpointOptions:
				if o.Username != "fixture" || o.TLS == nil || len(o.TLS.PeerFingerprint) != 1 || o.TLS.PeerFingerprint[0] != strings.Repeat("af", 32) {
					return errors.New("OpenVPN trust")
				}
			case *option.SSTPClientEndpointOptions:
				if o.Username != "fixture" || o.TLS == nil || o.TLS.Insecure || len(o.TLS.CertificateSHA256) != 1 || len(o.TLS.CertificateSHA256[0]) != 32 {
					return errors.New("SSTP trust")
				}
			}
			hints = nil
			_, code = readLogins(vpnLoginPrefix+string(credentials)+"\n"+strings.ReplaceAll(raw, "127.0.0.1", "127.0.0.2"), nil, nil, &hints)
			if code != ok || len(hints) != 1 || !hints[0].Missing {
				return errors.New("credentials moved to another server")
			}
		}
		s, code := startProxy(-1, nodes, os.TempDir(), cfg, -1)
		if code != ok {
			return fmt.Errorf("standalone endpoint %d failed (%d)", i, code)
		}
		s.close()
	}
	for _, raw := range []string{strings.Replace(sstp, `"enabled":true`, `"enabled":true,"certificate_path":"fixture.pem"`, 1),
		`{"endpoints":[{"type":"openvpn-client","server":"127.0.0.1","server_port":1194,"tls":{"client_key_path":"fixture.key"}}]}`,
		`{"endpoints":[{"type":"openvpn-client","server":"127.0.0.1","server_port":1194,"system":true}]}`} {
		if _, code := parseNodes(raw); code == ok {
			return errors.New("unsafe endpoint path or system tunnel accepted")
		}
	}
	fmt.Fprintln(output, "Profile graph: WG conf, SSTP and OpenVPN, missing and rejected credentials, pinning, identity and path guards passed")
	return nil
}

// A controlled loopback host with a different identity must never receive
// a password callback. The application fixture contains no user credentials.
func verifySSHHost(cfg settings, pinned string) error {
	_, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	signer, err := ssh.NewSignerFromKey(key)
	if err != nil {
		return err
	}
	var attempted atomic.Bool
	config := &ssh.ServerConfig{PasswordCallback: func(_ ssh.ConnMetadata, _ []byte) (*ssh.Permissions, error) {
		attempted.Store(true)
		return nil, errors.New("unexpected authentication")
	}}
	config.AddHostKey(signer)
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer ln.Close()
	seen := make(chan struct{}, 1)
	go func() {
		// SSH may warm its connection in PostStart before the explicit probe.
		// Complete both handshakes so the second dial never waits in backlog.
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
			_, _, _, _ = ssh.NewServerConn(conn, config)
			_ = conn.Close()
			select {
			case seen <- struct{}{}:
			default:
			}
		}
	}()
	nodes, code := parseNodes(strings.Replace(pinned, "2222", fmt.Sprint(ln.Addr().(*net.TCPAddr).Port), 1))
	if code != ok || len(nodes) != 1 {
		return fmt.Errorf("SSH fixture rejected %d", code)
	}
	s, code := startProxy(-1, nodes, os.TempDir(), cfg, -1)
	if code != ok {
		return fmt.Errorf("SSH fixture start %d", code)
	}
	defer s.close()
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	_, err = urltest.URLTest(ctx, cfg.TestURL, s.proxies.out[0])
	select {
	case <-seen:
		if err == nil || attempted.Load() || !strings.Contains(err.Error(), "host key mismatch") {
			return errors.New("SSH host identity was not enforced")
		}
	case <-time.After(2 * time.Second):
		return fmt.Errorf("SSH host check timeout %T", err)
	}
	fmt.Fprintln(output, "SSH: required known host pin, mismatched loopback identity blocked before authentication")
	return nil
}

// Only the existing HTTPS test listener can be reached. Never dial an address
// supplied by the SSH client, even after checking the channel request.
type sshForwardFixture struct {
	target    *net.TCPAddr
	forwarded atomic.Bool
	denied    atomic.Bool
}

func (f *sshForwardFixture) serve(ctx context.Context, conn net.Conn, config *ssh.ServerConfig) {
	defer conn.Close()
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	server, channels, requests, err := ssh.NewServerConn(conn, config)
	if err != nil {
		return
	}
	defer server.Close()
	go ssh.DiscardRequests(requests)
	for ch := range channels {
		var dest struct {
			Host       string
			Port       uint32
			Origin     string
			OriginPort uint32
		}
		if ch.ChannelType() != "direct-tcpip" || ssh.Unmarshal(ch.ExtraData(), &dest) != nil ||
			dest.Host != "127.0.0.1" || dest.Port != uint32(f.target.Port) {
			f.denied.Store(true)
			_ = ch.Reject(ssh.Prohibited, "fixture only")
			continue
		}
		upstream, err := (&net.Dialer{}).DialContext(ctx, "tcp4", f.target.String())
		if err != nil {
			_ = ch.Reject(ssh.ConnectionFailed, "fixture unavailable")
			continue
		}
		_ = upstream.SetDeadline(deadline)
		stream, reqs, err := ch.Accept()
		if err != nil {
			upstream.Close()
			continue
		}
		go ssh.DiscardRequests(reqs)
		f.forwarded.Store(true)
		done := make(chan struct{})
		go func() {
			defer close(done)
			_, _ = io.Copy(upstream, io.LimitReader(stream, 64<<10))
			upstream.Close()
		}()
		_, _ = io.Copy(stream, io.LimitReader(upstream, 64<<10))
		stream.Close()
		upstream.Close()
		<-done
	}
}

func verifySSHForward(cfg settings, target *net.TCPAddr) error {
	if !target.IP.Equal(net.IPv4(127, 0, 0, 1)) {
		return errors.New("SSH target must be the IPv4 loopback test server")
	}
	_, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return err
	}
	signer, err := ssh.NewSignerFromKey(key)
	if err != nil {
		return err
	}
	password := rand.Text()
	var authenticated atomic.Bool
	config := &ssh.ServerConfig{MaxAuthTries: 1, PasswordCallback: func(c ssh.ConnMetadata, value []byte) (*ssh.Permissions, error) {
		if c.User() != "fixture" || string(value) != password {
			return nil, errors.New("fixture login rejected")
		}
		authenticated.Store(true)
		return nil, nil
	}}
	config.AddHostKey(signer)
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	var clients sync.WaitGroup
	defer clients.Wait()
	defer cancel()
	defer ln.Close()
	fixture := &sshForwardFixture{target: target}
	clients.Go(func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			clients.Go(func() { fixture.serve(ctx, conn, config) })
		}
	})
	raw, err := json.Marshal(fields{"type": "ssh", "tag": "fixture", "server": "127.0.0.1",
		"server_port": ln.Addr().(*net.TCPAddr).Port, "user": "fixture", "password": password,
		"host_key": []string{strings.TrimSpace(string(ssh.MarshalAuthorizedKey(signer.PublicKey())))}})
	if err != nil {
		return err
	}
	nodes, code := parseNodes(string(raw))
	if code != ok || len(nodes) != 1 || nodes[0].Type != "ssh" {
		return fmt.Errorf("SSH forward profile rejected %d", code)
	}
	cfg.TestURL = "https://" + target.String() + "/generate_204"
	s, code := startProxy(-1, nodes, os.TempDir(), cfg, -1)
	if code != ok {
		return fmt.Errorf("SSH forward start failed %d", code)
	}
	defer s.close()
	out := s.proxies.out[0]
	if _, err := urltest.URLTest(ctx, cfg.TestURL, out); err != nil || !authenticated.Load() || !fixture.forwarded.Load() {
		return fmt.Errorf("SSH loopback authentication or HTTPS forwarding failed (%T)", err)
	}
	var rejection *ssh.OpenChannelError
	if _, err := urltest.URLTest(ctx, "https://"+ln.Addr().String()+"/denied", out); !errors.As(err, &rejection) ||
		rejection.Reason != ssh.Prohibited || !fixture.denied.Load() {
		return errors.New("SSH fixture did not reject a different loopback port")
	}
	fmt.Fprintln(output, "SSH: pinned host, password authentication, HTTPS to one loopback service and rejection of other ports passed")
	return nil
}

func testLoginBindings(sstp string) error {
	const base = `{"outbounds":[{"type":"http","tag":"Other","server":"127.0.0.1","server_port":8443}],"endpoints":[`
	const drop = filterPrefix + `{"dropNames":["SSTP"]}` + "\n"
	var hints []vpnHint
	nodes, code := readLogins(drop+base+sstp+`]}`, nil, nil, &hints)
	if code != ok || len(nodes) != 1 || len(hints) != 0 {
		return fmt.Errorf("filtered VPN endpoint triggered login (%d, %d, %d)", code, len(nodes), len(hints))
	}
	via := strings.Replace(base, `"tag":"Other"`, `"tag":"Other","detour":"SSTP"`, 1)
	_, code = readLogins(drop+via+sstp+`]}`, nil, nil, &hints)
	if code != ok || len(hints) != 1 || !hints[0].Missing {
		return fmt.Errorf("filtered VPN detour lost its login (%d, %d)", code, len(hints))
	}
	key := hints[0].Key
	row := vpnLogin{Key: key, Revision: hints[0].Revision, Username: "fixture", Password: "temporary"}
	frame, _ := json.Marshal([]vpnLogin{row})
	header := vpnLoginPrefix + string(frame) + "\n"
	for i, modified := range []string{
		strings.Replace(sstp, `"SSTP"`, `"SSTP-2"`, 1),
		strings.Replace(sstp, `"enabled":true`, `"enabled":true,"insecure":true`, 1),
		strings.Replace(sstp, `"server_port":443`, `"server_port":443,"auth_methods":["mschapv2"]`, 1),
	} {
		hints = nil
		_, code = readLogins(header+modified, nil, nil, &hints)
		if code != ok || len(hints) != 1 || hints[0].Key == key || !hints[0].Missing {
			return fmt.Errorf("changed VPN identity %d: code %d, hints %d", i, code, len(hints))
		}
	}
	hints = nil
	nodes, code = readLogins(header+sstp, nil, nil, &hints)
	if code != ok || len(hints) != 1 || hints[0].Key != key || hints[0].Missing {
		return errors.New("credential application changed endpoint identity")
	}
	cfg, _ := readSettings("")
	cfg.MainProfileID = "test-profile"
	plan, code := cfg.planChain(nodes, 0)
	if code != ok {
		return errors.New("VPN endpoint plan failed")
	}
	plan.bindLogin(nodeTag(0), cfg.MainProfileID, nodes[0].Options.(*profileVertex))
	ref := plan.logins[nodeTag(0)]
	if ref.Key != key || ref.Profile != cfg.MainProfileID || ref.Name != "" || ref.Revision != "" {
		return errors.New("login failure lost its profile or endpoint identity")
	}
	return nil
}
