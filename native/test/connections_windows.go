// Real active flows through the Windows gVisor fixture. The HTTP CONNECT and
// UDP SOCKS servers return a unique byte so that a reported assignment can be
// compared to the proxy that actually handled that connection.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"github.com/sagernet/sing-tun"
	M "github.com/sagernet/sing/common/metadata"
)

func livePage(query string, offset, limit int) *connectionPage {
	request, _ := json.Marshal(request{Op: "connections", Query: query, Offset: offset, Limit: limit})
	reply := command(string(request))
	if reply.Code != ok || reply.Connections == nil {
		panic(fmt.Sprintf("connection list failed: %d", reply.Code))
	}
	encoded, err := json.Marshal(reply)
	if err != nil || len(encoded) > 128<<10 || strings.Contains(string(encoded), "PRIVATE") {
		panic("invalid connection payload or exposed subscription data")
	}
	return reply.Connections
}

func closeFlow(id string) {
	body, _ := json.Marshal(request{Op: "closeConnection", ID: id})
	if cmd := command(string(body)); cmd.Code != ok {
		panic(fmt.Sprintf("close command failed: %d", cmd.Code))
	}
}

func testConnections() error {
	if command(`{"op":"connections"}`).Code != notConnected {
		return errors.New("connection list must not outlive a session")
	}
	if err := connectionFlows(false); err != nil {
		return err
	}
	if err := connectionFlows(true); err != nil {
		return err
	}
	fmt.Fprintln(output, "Connections: real TCP/UDP rotation, rule, privacy, search, pagination, rates, single and all close passed")
	return nil
}

func connectionFlows(udp bool) error {
	target := httptest.NewTLSServer(http.HandlerFunc(testHTTP))
	defer target.Close()
	address := strings.TrimPrefix(target.URL, "https://")
	var members []fields
	for i, id := range []byte{'A', 'B', 'C'} {
		var listener net.Listener
		kind := "http"
		if udp {
			kind = "socks"
			listener = udpFixture(address, id)
		} else {
			proxy := startPolicyProxy(address, id, 35+i*10)
			defer proxy.outage(true)
			listener = proxy
		}
		defer listener.Close()
		members = append(members, fields{"type": kind, "tag": "PRIVATE-" + string(id),
			"server": "127.0.0.1", "server_port": listener.Addr().(*net.TCPAddr).Port})
	}
	profile, _ := json.Marshal(fields{"outbounds": members})
	options, _ := json.Marshal(fields{
		"autoMode": "spread", "balancerStrategy": "round-robin", "testUrl": target.URL + "/generate_204",
		"rules": []fields{{"enabled": true, "outbound": "proxy", "ipCidrs": []string{"192.0.2.0/24"}}},
	})
	s, code := openWithSettings(1, string(profile), autoTag, os.TempDir(), string(options))
	if code != ok {
		return fmt.Errorf("connection test startup failed: %d", code)
	}
	active = s
	defer func() { active = nil; s.close() }()
	client := policyClient()
	defer client.Close()
	expectDistribution(policyWait())
	if livePage("", 0, 0).Total != 0 {
		return errors.New("health probes appeared as user flows")
	}
	ports := make(map[string]net.Conn)
	membersBySource := make(map[string]byte)
	for i := 0; i < 3; i++ {
		var conn net.Conn
		if udp {
			dst := tcpip.FullAddress{NIC: tun.DefaultNIC, Addr: tun.AddressFromAddr(netip.MustParseAddr("192.0.2.8")), Port: 9999}
			c, err := gonet.DialUDP(client, nil, &dst, header.IPv4ProtocolNumber)
			if err != nil {
				return err
			}
			conn = c
		} else {
			conn = policyDial(client, 2)
		}
		defer conn.Close()
		if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
			return err
		}
		if _, err := conn.Write([]byte{'x'}); err != nil {
			return err
		}
		var reply [1]byte
		if _, err := io.ReadFull(conn, reply[:]); err != nil {
			return err
		}
		_, port, err := net.SplitHostPort(conn.LocalAddr().String())
		if err != nil {
			return err
		}
		ports[port] = conn
		membersBySource[port] = reply[0]
	}
	page := livePage("", 0, 0)
	if page.Total != 3 || page.Matched != 3 || len(page.Items) != 3 || page.UploadTotal < 3 || page.DownloadTotal < 3 {
		return fmt.Errorf("wrong active connection count or bytes: %+v", page)
	}
	distinct := make(map[string]bool)
	for _, row := range page.Items {
		_, port, err := net.SplitHostPort(row.Source)
		if err != nil {
			return err
		}
		letter := membersBySource[port]
		want := "node:" + strconv.Itoa(int(letter-'A'))
		if row.Upload < 1 || row.Download < 1 || row.Network != map[bool]string{true: "udp", false: "tcp"}[udp] ||
			row.StartedAt < 1 || row.Rule == "" || !slices.Equal(row.Chain, []string{"proxy", "auto", want}) {
			return fmt.Errorf("wrong connection route, want %s, got %+v", want, row)
		}
		if p := livePage("private-"+string(letter), 0, 1); p.Matched != 1 || len(p.Items) != 1 || p.Items[0].ID != row.ID {
			return errors.New("connection search by private label failed")
		}
		distinct[want] = true
		if policyEcho(ports[port]) != letter {
			return errors.New("live flow changed proxy")
		}
	}
	if len(distinct) != 3 {
		return errors.New("round robin connections did not use all three members")
	}
	if p := livePage("自动选择", 1, 1); p.Matched != 3 || len(p.Items) != 1 || p.Items[0].ID != page.Items[1].ID {
		return errors.New("connection filtering or pagination failed")
	}
	if p := livePage("no-match", 0, 30); p.Total != 3 || p.Matched != 0 || len(p.Items) != 0 {
		return errors.New("invalid search result")
	}
	matches := map[string]bool{page.Items[1].ID: true}
	appQuery, _ := json.Marshal(request{Op: "connections", Query: "no-match", Matches: matches})
	if p := command(string(appQuery)).Connections; p == nil || p.Matched != 1 || len(p.Items) != 1 || p.Items[0].ID != page.Items[1].ID {
		return errors.New("application match did not select the correct flow")
	}
	if command(`{"op":"closeConnection","id":"bad"}`).Code != badRequest ||
		command(`{"op":"connections","offset":-1}`).Code != badRequest ||
		command(`{"op":"connections","limit":101}`).Code != badRequest {
		return errors.New("invalid connection requests accepted")
	}
	time.Sleep(540 * time.Millisecond)
	if p := livePage("", 0, 3); len(p.Items) != 3 || p.Items[0].DownloadSpeed <= 0 || p.Items[0].UploadSpeed <= 0 {
		return fmt.Errorf("active flow speeds unavailable: %+v", p)
	}
	var sample trafficcontrol.TrackerMetadata
	sample.Metadata.Domain = "https://PRIVATE@bad/path"
	sample.Metadata.Destination = M.ParseSocksaddr("example.invalid:443")
	sample.Metadata.OriginDestination = M.ParseSocksaddr("[fc00::3]:443")
	sample.Metadata.RouteRule = "https://PRIVATE@bad/path"
	sample.Upload = active.running.Instance().TrafficManager().Connections()[0].Upload
	sample.Download = sample.Upload
	if result := s.proxies.row(&sample); result.Original != "[fc00::3]:443" || result.Host != "" || strings.Contains(result.Rule, "PRIVATE") {
		return errors.New("unsafe metadata or lost original destination")
	}
	closeFlow(page.Items[0].ID)
	closeFlow(page.Items[0].ID)
	if livePage("", 0, 0).Total != 2 {
		return errors.New("wrong number of remaining connections")
	}
	if !udp {
		_, port, _ := net.SplitHostPort(page.Items[0].Source)
		expectDisconnected(ports[port])
	}
	closeFlow("all")
	if livePage("", 0, 0).Total != 0 {
		return errors.New("close all left open connections")
	}
	if !udp {
		for _, row := range page.Items[1:] {
			_, port, _ := net.SplitHostPort(row.Source)
			expectDisconnected(ports[port])
		}
	}
	// onClose runs on the copying goroutine after the tracker closes.
	deadline := time.Now().Add(time.Second)
	for {
		pending := false
		s.proxies.balance.assigned.Range(func(_, _ any) bool { pending = true; return false })
		if !pending {
			break
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("stale balancer associations after close, udp=%v", udp)
		}
		time.Sleep(10 * time.Millisecond)
	}
	return nil
}
