package main

import (
	"runtime/debug"
	"testing"
)

func TestRuntimeBudget(t *testing.T) {
	if n := runtimeBudget("MemTotal:       8388608 kB\nMemFree: 1234 kB\n"); n != 1536<<20 {
		t.Fatalf("expected 3/16 of RAM, got %d", n)
	}
	for _, v := range []string{"", "MemTotal: -1 kB", "MemTotal: 9999999999999999999999 kB", "Other: 8388608 kB"} {
		if n := runtimeBudget(v); n != 256<<20 {
			t.Fatalf("fallback: %d", n)
		}
	}
	previous := debug.SetMemoryLimit(-1)
	reset := limitRuntimeMemory()
	defer reset()
	if n := debug.SetMemoryLimit(-1); n > previous {
		t.Fatalf("weakened existing memory budget: %d > %d", n, previous)
	}
	reset()
	if debug.SetMemoryLimit(-1) != previous {
		t.Fatal("session failed to release its memory budget")
	}
}
