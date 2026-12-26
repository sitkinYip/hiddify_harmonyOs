package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/hiddify/hiddify-core/v2/hcore"
	"github.com/pion/stun/v3"
	"net"
	"strings"
	"time"
)

func testChecks() error {
	if matchesFamily(nil, "4") || matchesFamily(&checkAddress{IP: "1.1.1.1"}, "6") ||
		matchesFamily(&checkAddress{IP: "2606:4700:4700::1111"}, "4") ||
		!matchesFamily(&checkAddress{IP: "2606:4700:4700::1111"}, "6") ||
		!matchesFamily(&checkAddress{IP: "::ffff:1.1.1.1"}, "4") {
		return errors.New("mixed-family baseline")
	}
	if a := parseTraceAddress([]byte("fl=123\nip=2606:4700:4700::1111\r\nloc=US\n")); a == nil || a.Country != "US" || a.Source != "Cloudflare" {
		return errors.New("Cloudflare address")
	}
	for _, raw := range []string{"ip=192.168.1.5", "ip=198.18.0.4", "ip=8.8.8.8\nip=1.1.1.1", "blocked"} {
		if parseTraceAddress([]byte(raw)) != nil {
			return errors.New("invalid baseline address")
		}
	}
	addr := parseCheckGeo([]byte(`{"ip":"8.8.8.8","country_code":"us","as_number":15169,"isp_name":"DNS","as_network":"8.8.8.0/24","time_zone":"America/Chicago"}`))
	if addr == nil || addr.Country != "US" || addr.ASN != 15169 || addr.Network != "8.8.8.0/24" || addr.Zone != "America/Chicago" {
		return errors.New("bad dual stack sample")
	}
	if a := parseCheckGeo([]byte(`{"ip":"2606:4700:4700::1111","country":"us","asn":"AS13335 Cloudflare","org":"bad?token=private"}`)); a == nil || a.ASN != 13335 || a.Org != "" {
		return errors.New("bad DNS sample")
	}
	peers := parsePeers([]byte(`href='/1.1.1.1'>ip</a>, Port: <b>51413</b> href='/1.1.1.1'>ip</a>, Port: <b>51413</b> href='/127.0.0.1'>ip</a>, Port: <b>4</b>`))
	if len(peers) != 1 || peers[0].Port != 51413 {
		return errors.New("peer parsing")
	}
	if checkCommand(request{Op: "directStart"}).Code != notConnected || checkCommand(request{Op: "torrentCheck", ID: "?no"}).Code != badRequest {
		return errors.New("check gate")
	}
	report := networkSummary(&hcore.NetworkCheckReport{Done: true, Suggestion: 1, Results: []*hcore.NetworkCheckResult{{Id: 3, Status: 2, Targets: []*hcore.NetworkCheckTarget{{Name: "www.cloudflare.com", Status: 3, Detail: "private"}}}}})
	body, _ := json.Marshal(report)
	if strings.Contains(string(body), "private") || report.Progress != 1 || report.Suggestion != 1 {
		return errors.New("network check projection")
	}
	srv, err := net.ListenPacket("udp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer srv.Close()
	go func() {
		buf := make([]byte, 1024)
		n, dst, e := srv.ReadFrom(buf)
		if e != nil {
			return
		}
		var msg stun.Message
		if stun.Decode(buf[:n], &msg) != nil {
			return
		}
		for _, id := range [][12]byte{{}, msg.TransactionID} {
			a := "8.8.8.8"
			if id == msg.TransactionID {
				a = "1.1.1.1"
			}
			reply, _ := stun.Build(stun.BindingSuccess, stun.NewTransactionIDSetter(id), &stun.XORMappedAddress{IP: net.ParseIP(a), Port: 12345})
			srv.WriteTo(reply.Raw, dst)
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if stunBind(ctx, "udp4", srv.LocalAddr().String()) != "1.1.1.1" {
		return errors.New("STUN binding and transaction verification")
	}
	var j checkJob
	j.start(ctx, request{Op: "invalid"})
	j.stop()
	if j.snapshot() != nil {
		return errors.New("stale job")
	}
	fmt.Fprintln(output, "Leak test: dual-stack answers, DNS, STUN binding, cancellation, privacy and torrent parser passed")
	return nil
}
