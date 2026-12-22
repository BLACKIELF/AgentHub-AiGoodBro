package main

import (
	"context"
	"net/http"
	"testing"
	"time"
)

func TestLateResultPreservesActiveCooldown(t *testing.T) {
	for _, late := range []error{
		upstreamError{status: http.StatusServiceUnavailable},
		upstreamError{status: http.StatusTooManyRequests, delay: time.Second},
		nil,
	} {
		p := readyPool(1)
		now := time.Now().Truncate(time.Second)
		p.now = func() time.Time { return now }
		entry := p.entries[p.order[0]]
		entry.view.ConcurrencyLimit = 2
		first, err := p.acquire(context.Background(), testModel, nil)
		if err != nil {
			t.Fatal(err)
		}
		second, err := p.acquire(context.Background(), testModel, nil)
		if err != nil {
			t.Fatal(err)
		}
		first.finish(upstreamError{status: http.StatusTooManyRequests, delay: 5 * time.Minute})
		second.finish(late)
		if entry.view.CooldownUntil != now.Add(5*time.Minute).Unix() || entry.view.LastError != "rate_limited" {
			t.Fatalf("late response (%v) replaced the active rate limit", late)
		}
		p.refreshCatalogs(context.Background(), &fakeBackend{}, noPersist)
		if entry.view.LastError != "rate_limited" {
			t.Fatal("model discovery cleared an active rate limit")
		}
		now = now.Add(time.Minute)
		if lease, err := p.acquire(context.Background(), testModel, nil); err == nil {
			lease.finish(nil)
			t.Fatal("admitted before the longer cooldown expired")
		}
		now = now.Add(4 * time.Minute)
		lease, err := p.acquire(context.Background(), testModel, nil)
		if err != nil {
			t.Fatal("cooldown did not recover")
		}
		lease.finish(nil)
		if entry.view.LastError != "" {
			t.Fatal("successful request retained the expired rate limit")
		}
	}
}

func TestLateRequestCannotClearRevocation(t *testing.T) {
	p := readyPool(1)
	entry := p.entries[p.order[0]]
	entry.view.ConcurrencyLimit = 2
	first, err := p.acquire(context.Background(), testModel, nil)
	if err != nil {
		t.Fatal(err)
	}
	second, err := p.acquire(context.Background(), testModel, nil)
	if err != nil {
		t.Fatal(err)
	}
	first.finish(upstreamError{status: http.StatusUnauthorized})
	second.finish(nil)
	if entry.view.State != "reauth_required" || entry.view.LastError != "reauth_required" {
		t.Fatal("late success cleared the authentication failure")
	}
}
