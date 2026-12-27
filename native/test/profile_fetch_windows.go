package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"time"

	"github.com/hiddify/hiddify-core/v2/confenc"
)

func testProfileFetch() error {
	if err := testCancelProfileFetch(); err != nil {
		return err
	}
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

func testCancelProfileFetch() error {
	started := make(chan struct{}, 8)
	closed := make(chan struct{}, 8)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started <- struct{}{}
		select {
		case <-r.Context().Done():
			closed <- struct{}{}
		case <-time.After(4 * time.Second):
			fmt.Fprint(w, "unexpected late result")
		}
	}))
	defer server.Close()
	commandFor := func(op, id string) status {
		body, _ := json.Marshal(fields{"source": server.URL, "agent": "Fixture"})
		raw, _ := json.Marshal(request{Op: op, ID: id, Content: string(body)})
		return command(string(raw))
	}
	commandFor("profileFetchCancel", "cancel-before")
	if commandFor("profileFetch", "cancel-before").Code == 0 || len(started) != 0 {
		return errors.New("cancelled subscription started")
	}
	for _, id := range []string{"in-flight", "new-attempt"} {
		done := make(chan status, 1)
		go func() { done <- commandFor("profileFetch", id) }()
		select {
		case <-started:
		case <-time.After(3 * time.Second):
			return errors.New("subscription never reached test server")
		}
		if commandFor("profileFetch", id).Code == 0 {
			return errors.New("duplicate download accepted")
		}
		commandFor("profileFetchCancel", id)
		select {
		case result := <-done:
			if result.Fetch != nil || result.Code == 0 {
				return errors.New("cancelled fetch delivered a reply")
			}
		case <-time.After(2 * time.Second):
			return errors.New("subscription cancellation timed out")
		}
		select {
		case <-closed:
		case <-time.After(2 * time.Second):
			return errors.New("cancelled request kept its connection")
		}
	}
	fmt.Fprintln(output, "Subscription cancellation before and during download, duplicate ID rejection and cleanup passed")
	return nil
}
