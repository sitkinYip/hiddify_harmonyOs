package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"

	"github.com/hiddify/hiddify-core/v2/confenc"
)

func testProfileFetch() error {
	var hits atomic.Int32
	service := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if r.URL.Path == "/redirect" {
			http.Redirect(w, r, "/other", 302)
			return
		}
		if r.URL.Path != "/list" || r.Header.Get("User-Agent") != "Fixture" {
			w.WriteHeader(403)
			return
		}
		w.Header().Set("Profile-Title", "Fixture")
		w.Header().Set("Set-Cookie", "omit=true")
		fmt.Fprint(w, "socks://localhost:1080")
	}))
	defer service.Close()
	fetch := func(path, auth string) *profileReply {
		data, _ := json.Marshal(fields{"source": service.URL + path, "agent": "Fixture", "auth": auth})
		raw, _ := json.Marshal(request{Op: "profileFetch", Content: string(data)})
		return command(string(raw)).Fetch
	}
	if r := fetch("/list", ""); r == nil || r.Status != 200 || r.Body != "socks://localhost:1080" ||
		r.Header["profile-title"] != "Fixture" || len(r.Header) != 1 {
		return errors.New("profile fallback reply invalid")
	}
	if r := fetch("/redirect", ""); r == nil || r.Status != 302 || r.Body != "" {
		return errors.New("profile fallback followed a redirect")
	}
	if fetch("/list", "Basic fixture") != nil || hits.Load() != 2 {
		return errors.New("insecure subscription credentials were accepted")
	}
	private, public, err := confenc.GenerateKeyPair()
	if err != nil {
		return err
	}
	restore := confenc.SetPrivateKeyForTest(private, public)
	defer restore()
	for _, path := range []string{"/list", "/redirect"} {
		link, err := confenc.EncryptFull([]byte(service.URL+path), confenc.Options{PublicKey: public})
		if err != nil {
			return err
		}
		data, _ := json.Marshal(fields{"source": link, "agent": "Fixture"})
		raw, _ := json.Marshal(request{Op: "profileFetch", Content: string(data)})
		response := command(string(raw))
		view, _ := json.Marshal(response)
		want := int32(200)
		if path == "/redirect" {
			want = 302
		}
		if response.Fetch == nil || response.Fetch.Status != want || strings.Contains(string(view), service.URL) {
			return errors.New("encrypted profile download did not preserve link privacy")
		}
	}
	if hits.Load() != 4 {
		return errors.New("encrypted profile followed a redirect")
	}
	for _, link := range []string{"http://user:pass@127.0.0.1:8080#Fixture", "https://127.0.0.1:443?sni=example.invalid#Fixture"} {
		nodes, code := parseNodes(link)
		if code != ok || len(nodes) != 1 || nodes[0].Type != "http" {
			return errors.New("standalone HTTP proxy not parsed")
		}
	}
	fmt.Fprintln(output, "Profile fallback download, redirect/credential isolation and standalone HTTP(S) proxies passed")
	return nil
}
