package main

import (
	"encoding/json"
	"strings"

	"github.com/hiddify/hiddify-core/v2/hcore"
)

type profileReply struct {
	Status  int32             `json:"status"`
	Problem int32             `json:"problem"`
	Via     string            `json:"via"`
	Body    string            `json:"body"`
	Header  map[string]string `json:"header"`
}

func profileFetch(q request) status {
	result := emptyStatus(0)
	var input struct{ Source, Agent, Auth, HWID string }
	if len(q.Content) > 65536 || json.Unmarshal([]byte(q.Content), &input) != nil ||
		len(input.Source) > 16384 || len(input.Agent) > 512 || strings.ContainsAny(input.Agent, "\r\n\x00") ||
		len(input.Auth) > 8192 || len(input.HWID) > 512 {
		return result.withCode(badRequest)
	}
	r, err := hcore.HarmonyProfileFetch(input.Source, input.Agent, input.Auth, input.HWID)
	if err != nil || r == nil {
		return result.withCode(internalFailure)
	}
	f := &profileReply{Status: r.StatusCode, Problem: int32(r.Error), Via: r.Via, Body: string(r.Body), Header: map[string]string{}}
	for _, h := range r.Headers {
		f.Header[h.Name] = h.Value
	}
	result.Fetch = f
	return result
}
