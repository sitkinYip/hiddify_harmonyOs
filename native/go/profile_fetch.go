package main

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"

	"github.com/hiddify/hiddify-core/v2/hcore"
)

type profileReply struct {
	Status  int32             `json:"status"`
	Problem int32             `json:"problem"`
	Via     string            `json:"via"`
	Body    string            `json:"body"`
	Header  map[string]string `json:"header"`
}

// N-API workers can receive a cancellation before the fetch is dispatched.
// Retain a bounded, short-lived marker for that case. Never reuse request IDs.
var profileJobs = struct {
	sync.Mutex
	running map[string]context.CancelFunc
	stopped map[string]time.Time
}{running: make(map[string]context.CancelFunc), stopped: make(map[string]time.Time)}

func cancelProfileFetch(id string) status {
	if id == "" || len(id) > 64 {
		return status{Code: badRequest}
	}
	profileJobs.Lock()
	defer profileJobs.Unlock()
	if cancel := profileJobs.running[id]; cancel != nil {
		cancel()
	} else {
		now := time.Now()
		for key, until := range profileJobs.stopped {
			if now.After(until) {
				delete(profileJobs.stopped, key)
			}
		}
		if len(profileJobs.stopped) < 128 {
			profileJobs.stopped[id] = now.Add(time.Minute)
		}
	}
	return status{}
}

func registerProfileFetch(id string, cancel context.CancelFunc) bool {
	profileJobs.Lock()
	defer profileJobs.Unlock()
	if len(id) > 64 || len(profileJobs.running) >= 8 || profileJobs.running[id] != nil ||
		time.Now().Before(profileJobs.stopped[id]) {
		return false
	}
	profileJobs.running[id] = cancel
	return true
}

func profileFetch(q request) status {
	result := emptyStatus(0)
	var input struct{ Source, Agent, Auth, HWID string }
	if len(q.Content) > 65536 || json.Unmarshal([]byte(q.Content), &input) != nil ||
		len(input.Source) > 32768 || len(input.Agent) > 512 || strings.ContainsAny(input.Agent, "\r\n\x00") ||
		len(input.Auth) > 8192 || len(input.HWID) > 512 {
		return result.withCode(badRequest)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if q.ID != "" {
		if !registerProfileFetch(q.ID, cancel) {
			return result.withCode(badRequest)
		}
		defer func() {
			profileJobs.Lock()
			delete(profileJobs.running, q.ID)
			profileJobs.Unlock()
		}()
	}
	r, err := hcore.HarmonyProfileFetch(ctx, input.Source, input.Agent, input.Auth, input.HWID)
	if err != nil || r == nil || ctx.Err() != nil {
		return result.withCode(internalFailure)
	}
	f := &profileReply{Status: r.StatusCode, Problem: int32(r.Error), Via: r.Via, Body: string(r.Body), Header: map[string]string{}}
	for _, h := range r.Headers {
		f.Header[h.Name] = h.Value
	}
	result.Fetch = f
	return result
}
