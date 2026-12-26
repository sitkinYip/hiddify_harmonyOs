// Build from the upstream core module so its local replace directives apply.
package main

import (
	"fmt"
	"os"
	"reflect"
	"runtime"
	"time"

	"github.com/hiddify/hiddify-core/platform/ffi"
	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/experimental/libbox"
)

func probe() int {
	// Retain the service entry points in the linked image without starting them.
	for _, entry := range []any{ffi.SetupWithPlatform, ffi.Start, ffi.Stop} {
		if reflect.ValueOf(entry).Pointer() == 0 {
			return 1
		}
	}

	done := make(chan int, 1)
	go func() {
		time.Sleep(time.Millisecond)
		ctx := libbox.BaseContext(nil)
		input := config.ReadOptions{Content: `{"outbounds":[{"type":"direct","tag":"offline"}]}`}
		opts, err := config.ReadSingOptions(ctx, &input)
		if err != nil || opts == nil || len(opts.Outbounds) != 1 || opts.Outbounds[0].Tag != "offline" {
			done <- 2
			return
		}
		if ffi.FormatBytes(1024) == "" {
			done <- 3
			return
		}
		runtime.GC()
		done <- 42
	}()
	return <-done
}

func main() {
	result := probe()
	fmt.Printf("HostProbe=%d\n", result)
	if result != 42 {
		os.Exit(1)
	}
}
