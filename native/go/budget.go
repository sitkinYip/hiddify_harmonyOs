package main

import (
	"os"
	"runtime/debug"
	"strconv"
	"strings"
)

// Android's DeviceMemory gives the core one quarter of RAM. libbox reserves
// another quarter of that for native allocations. The Go runtime's limit is
// soft: allocations may exceed it when the live heap cannot be reclaimed.
func runtimeBudget(meminfo string) int64 {
	line, _, _ := strings.Cut(meminfo, "\n")
	fields := strings.Fields(line)
	if len(fields) == 3 && fields[0] == "MemTotal:" && fields[2] == "kB" {
		kb, err := strconv.ParseInt(fields[1], 10, 44)
		if err == nil && kb >= 128*1024 {
			return kb * 1024 / 4 * 3 / 4
		}
	}
	// Some sandbox policies hide /proc/meminfo.
	return 256 << 20
}

// Only an online session owns the process-wide budget. Its lifecycle is
// serialized by guarded(), including start failure and hot reconstruction.
func limitRuntimeMemory() func() {
	data, _ := os.ReadFile("/proc/meminfo")
	target := runtimeBudget(string(data))
	previous := debug.SetMemoryLimit(-1)
	debug.SetMemoryLimit(min(previous, target))
	return func() { debug.SetMemoryLimit(previous) }
}
