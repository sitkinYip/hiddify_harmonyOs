package hcore

import (
	"context"
	"io"
	"net/http"
	"strings"
	"time"
)

// Treat every subscription as private, including tokens embedded in a path.
// This call runs in the foreground app, where the system VPN still applies.
func HarmonyProfileFetch(parent context.Context, link, agent, auth, hwid string) (*FetchUrlResponse, error) {
	link, err := subscriptionTarget(link)
	if err != nil {
		return nil, http.ErrNotSupported
	}
	ctx, cancel := context.WithTimeout(parent, 18*time.Second)
	defer cancel()
	var headers []*HttpHeader
	for name, value := range map[string]string{"Authorization": auth, "X-Hwid": hwid} {
		if value != "" {
			headers = append(headers, &HttpHeader{Name: name, Value: value})
		}
	}
	req, err := newFetchURLRequest(ctx, link, agent, headers)
	if err != nil {
		return nil, err
	}
	if req.URL.User != nil || req.URL.Hostname() == "" || req.URL.Fragment != "" ||
		(req.URL.Scheme != "https" && (auth != "" || hwid != "")) {
		return nil, http.ErrNotSupported
	}
	return runFetchWays(ctx, req, true, "", connectionRoute{}, true, harmonyProfileAttempt)
}

// RoundTrip never follows redirects, so a password or identifying header
// cannot be replayed to another recipient.
func harmonyProfileAttempt(ctx context.Context, req *http.Request, transport http.RoundTripper) (*FetchUrlResponse, error) {
	r, err := transport.RoundTrip(req)
	if err != nil {
		return fetchURLFailure(ctx, err)
	}
	defer r.Body.Close()
	result := &FetchUrlResponse{StatusCode: int32(r.StatusCode)}
	for _, name := range []string{"Profile-Title", "Profile-Update-Interval", "Subscription-Userinfo",
		"Content-Disposition", "Keep-Top", "Connection-Test-Url", "Ipinfo-Url", "Fragment",
		"Extra-Security", "Block-Quic", "Www-Authenticate"} {
		if value := r.Header.Get(name); value != "" && len(value) <= 16384 {
			result.Headers = append(result.Headers, &HttpHeader{Name: strings.ToLower(name), Value: value})
		}
	}
	if r.StatusCode < 200 || r.StatusCode >= 300 {
		return result, nil
	}
	const limit = 8 << 20
	body, err := io.ReadAll(io.LimitReader(r.Body, limit+1))
	if err != nil {
		return fetchURLFailure(ctx, err)
	}
	if len(body) > limit {
		return &FetchUrlResponse{Error: FetchUrlError_FETCH_URL_ERROR_TOO_LARGE}, nil
	}
	result.Body = body
	return result, nil
}
