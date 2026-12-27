package main

import (
	"bufio"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"time"

	"github.com/sagernet/sing-box/option"
	"golang.org/x/net/proxy"
)

func echoMixed(c net.Conn) error {
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := c.Write([]byte("!")); err != nil {
		return err
	}
	var data [1]byte
	if _, err := io.ReadFull(c, data[:]); err != nil || data[0] != 'M' {
		return errors.New("mixed listener did not reach selected proxy")
	}
	return nil
}

func checkMixed(addr, password string) error {
	const target = "192.0.2.42:8080"
	c, err := net.DialTimeout("tcp4", addr, time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(3 * time.Second))
	auth := base64.StdEncoding.EncodeToString([]byte("hiddify:" + password))
	fmt.Fprintf(c, "CONNECT %s HTTP/1.1\r\nHost: %s\r\nProxy-Authorization: Basic %s\r\n\r\n", target, target, auth)
	response, err := http.ReadResponse(bufio.NewReader(c), &http.Request{Method: "CONNECT"})
	if err != nil {
		return err
	}
	if password == "wrong" {
		if response.StatusCode != 407 {
			return errors.New("unauthorized CONNECT accepted")
		}
	} else if response.StatusCode != 200 {
		return fmt.Errorf("mixed CONNECT: %d", response.StatusCode)
	} else if err = echoMixed(c); err != nil {
		return err
	}
	d, err := proxy.SOCKS5("tcp", addr, &proxy.Auth{User: "hiddify", Password: password}, &net.Dialer{Timeout: time.Second})
	if err != nil {
		return err
	}
	sock, err := d.Dial("tcp", target)
	if password == "wrong" {
		if err == nil {
			sock.Close()
			return errors.New("unauthorized SOCKS accepted")
		}
		return nil
	}
	if err != nil {
		return err
	}
	return echoMixed(sock)
}

func testMixed() error {
	for _, raw := range []string{
		`{"mixedPort":12338}`, `{"serviceMode":"proxy","killSwitch":true}`, `{"lanSharingAllowedIps":["0/33"]}`,
		`{"localProxyAuth":true,"lanSharingPassword":""}`, `{"allowConnectionFromLan":true,"lanSharingPassword":""}`,
		`{"allowConnectionFromLan":true,"lanSharingPassword":"    "}`, `{"allowConnectionFromLan":true}`,
	} {
		if _, valid := readSettings(raw); valid {
			return errors.New("invalid proxy options accepted")
		}
	}
	s, _ := readSettings("")
	if in, _, _ := s.mixedListeners(); len(in) != 0 {
		return errors.New("default VPN leaked a proxy listener")
	}
	// Generate LAN options without binding a wildcard socket.
	s.LocalProxyInVpn, s.AllowConnectionFromLAN = true, true
	if in, _, err := s.mixedListeners(); err == nil || len(in) != 0 {
		return errors.New("empty password created shared listener")
	}
	s.LanSharingPassword, s.LanSharingAllowedIPs = "fixture", []string{"192.0.2.4/32", "fd00::1"}
	in, guards, err := s.mixedListeners()
	if err != nil || len(in) < 2 || len(guards) != 1 || guards[0].LogicalOptions.Action != "reject" {
		return errors.New("missing LAN source guard")
	}
	src := guards[0].LogicalOptions.Rules[1].DefaultOptions
	if !src.Invert || len(src.SourceIPCIDR) != 4 || len(in[0].Options.(*option.HTTPMixedInboundOptions).Users) != 0 ||
		len(in[len(in)-1].Options.(*option.HTTPMixedInboundOptions).Users) != 1 {
		return errors.New("mixed local and shared authentication policies")
	}
	target, err := localProxy("", 'M', 0)
	if err != nil {
		return err
	}
	defer target.Close()
	body := fmt.Sprintf(`{"outbounds":[{"type":"http","tag":"selected","server":"127.0.0.1","server_port":%d}]}`,
		target.Addr().(*net.TCPAddr).Port)
	for _, fd := range []int{proxyOnlyFD, 1} {
		temp, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return err
		}
		addr := temp.Addr().String()
		mode := "proxy"
		if fd >= 0 {
			mode = "tun"
		}
		raw := fmt.Sprintf(`{"serviceMode":"%s","mixedPort":%d,"localProxyAuth":true,"localProxyInVpn":true,"lanSharingPassword":"fixture"}`,
			mode, temp.Addr().(*net.TCPAddr).Port)
		temp.Close()
		live, code := openWithSettings(fd, body, "selected", os.TempDir(), raw)
		if code != ok {
			return fmt.Errorf("mixed start %s failed: %d", mode, code)
		}
		for _, pw := range []string{"fixture", "wrong"} {
			if err := checkMixed(addr, pw); err != nil {
				live.close()
				return fmt.Errorf("%s: %w", mode, err)
			}
		}
		if err := live.close(); err != nil {
			return err
		}
		if c, err := net.DialTimeout("tcp4", addr, time.Second); err == nil {
			c.Close()
			return errors.New("proxy still accepts connections after stop")
		}
	}
	fmt.Fprintln(output, "Mixed HTTP/SOCKS5 via proxy-only and VPN, password rejection, LAN guard and port cleanup passed")
	return nil
}
