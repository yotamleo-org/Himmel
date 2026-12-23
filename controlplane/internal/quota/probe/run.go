package probe

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"
)

// Doer is the part of *http.Client the probes use.
type Doer interface {
	Do(*http.Request) (*http.Response, error)
}

// Auth adds a provider's credentials to a request. It is implemented by the
// auth package; the probe never sees where a secret is kept.
type Auth interface {
	Authorize(ctx context.Context, providerID string, req *http.Request) error
}

func (c *Config) lookup(id string, transport string) (Provider, spec, error) {
	p, ok := c.Providers[id]
	if !ok {
		return Provider{}, spec{}, fmt.Errorf("probe: unknown provider %q", id)
	}
	if p.Transport != transport {
		return Provider{}, spec{}, fmt.Errorf("probe: %s is a %s provider", id, p.Transport)
	}
	return p, parsers[id], nil
}

// ProbeHTTP queries an http provider within its timeout. Any failure returns
// unknown observations; it never returns a zero reading.
func (c *Config) ProbeHTTP(ctx context.Context, id string, doer Doer, auth Auth, now int64) ([]Observation, error) {
	p, s, err := c.lookup(id, TransportHTTP)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(p.TimeoutMS)*time.Millisecond)
	defer cancel()
	var reqBody io.Reader
	if len(p.Body) != 0 {
		reqBody = bytes.NewReader(p.Body)
	}
	req, err := http.NewRequestWithContext(ctx, p.Method, p.URL, reqBody)
	if err != nil {
		return s.failAll(p, ReasonTransport, now), nil
	}
	if reqBody != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if auth != nil {
		if err := auth.Authorize(ctx, id, req); err != nil {
			return s.failAll(p, ReasonTransport, now), nil
		}
	}
	resp, err := doer.Do(req)
	if err != nil {
		return s.failAll(p, failReason(ctx, err), now), nil
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return s.failAll(p, ReasonHTTPError, now), nil
	}
	body, reason := c.readBody(ctx, resp.Body)
	if reason != ReasonNone {
		return s.failAll(p, reason, now), nil
	}
	return s.parse(c, p, body, now), nil
}

// ProbeStream parses a stream provider's response (a forwarded statusline or a
// CLI reply) within its timeout. On timeout an r that is an io.Closer is closed,
// which ends the pending read.
func (c *Config) ProbeStream(ctx context.Context, id string, r io.Reader, now int64) ([]Observation, error) {
	p, s, err := c.lookup(id, TransportStream)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(p.TimeoutMS)*time.Millisecond)
	defer cancel()
	body, reason := c.readBody(ctx, r)
	if cl, ok := r.(io.Closer); ok && reason == ReasonTimeout {
		_ = cl.Close()
	}
	if reason != ReasonNone {
		return s.failAll(p, reason, now), nil
	}
	return s.parse(c, p, body, now), nil
}

type readResult struct {
	body []byte
	err  error
}

// readBody reads at most MaxBodyBytes, giving up when ctx ends.
func (c *Config) readBody(ctx context.Context, r io.Reader) ([]byte, Reason) {
	ch := make(chan readResult, 1)
	go func() {
		b, err := io.ReadAll(io.LimitReader(r, c.MaxBodyBytes+1))
		ch <- readResult{b, err}
	}()
	select {
	case <-ctx.Done():
		return nil, ReasonTimeout
	case res := <-ch:
		if res.err != nil {
			return nil, failReason(ctx, res.err)
		}
		if int64(len(res.body)) > c.MaxBodyBytes || len(res.body) == 0 {
			return nil, ReasonMalformed
		}
		return res.body, ReasonNone
	}
}

func failReason(ctx context.Context, err error) Reason {
	if errors.Is(err, context.DeadlineExceeded) || ctx.Err() != nil {
		return ReasonTimeout
	}
	return ReasonTransport
}
