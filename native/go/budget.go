package main

import (
	"os"
	"runtime/debug"
	"runtime/metrics"
	"strconv"
	"strings"
)

// Android's DeviceMemory gives the core one quarter of RAM. libbox reserves
// another quarter of that for native allocations. The Go runtime's limit is
// soft: allocations may exceed it when the live heap cannot be reclaimed.
func physicalRAM(meminfo string) int64 {
	line, _, _ := strings.Cut(meminfo, "\n")
	fields := strings.Fields(line)
	if len(fields) == 3 && fields[0] == "MemTotal:" && fields[2] == "kB" {
		kb, err := strconv.ParseInt(fields[1], 10, 44)
		if err == nil && kb >= 128*1024 {
			return kb * 1024
		}
	}
	return 0
}

func runtimeBudget(meminfo string) int64 {
	if ram := physicalRAM(meminfo); ram > 0 {
		return ram / 4 * 3 / 4
	}
	// Some sandbox policies hide /proc/meminfo.
	return 256 << 20
}

func smallDevice(ram int64) bool { return ram > 0 && ram < 2560<<20 }

// Only an online session owns the process-wide budget. Its lifecycle is
// serialized by guarded(), including start failure and hot reconstruction.
func limitRuntimeMemory() func() {
	data, _ := os.ReadFile("/proc/meminfo")
	target := runtimeBudget(string(data))
	previous := debug.SetMemoryLimit(-1)
	debug.SetMemoryLimit(min(previous, target))
	return func() { debug.SetMemoryLimit(previous) }
}

// Live is measured at the end of the last completed GC. Mapped excludes
// pages the runtime already returned to the OS. Neither metric is RSS.
type goMemory struct {
	Live     uint64 `json:"live"`
	Objects  uint64 `json:"objects"`
	Free     uint64 `json:"free"`
	Mapped   uint64 `json:"mapped"`
	GC       uint64 `json:"gc"`
	Routines uint64 `json:"routines"`
}

func memoryCounters() goMemory {
	samples := []metrics.Sample{
		{Name: "/gc/heap/live:bytes"},
		{Name: "/memory/classes/heap/objects:bytes"},
		{Name: "/memory/classes/heap/free:bytes"},
		{Name: "/memory/classes/total:bytes"},
		{Name: "/memory/classes/heap/released:bytes"},
		{Name: "/gc/cycles/total:gc-cycles"},
		{Name: "/sched/goroutines:goroutines"},
	}
	metrics.Read(samples)
	value := func(i int) uint64 { return samples[i].Value.Uint64() }
	return goMemory{Live: value(0) >> 10, Objects: value(1) >> 10, Free: value(2) >> 10,
		Mapped: (value(3) - value(4)) >> 10, GC: value(5), Routines: value(6)}
}
