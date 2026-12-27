package main

/*
#include <stdint.h>
#include <stdlib.h>

typedef int (*HdyOwnerLookup)(uint64_t, int, const char*, int, const char*, int, char*, int);

static inline int callOwnerLookup(HdyOwnerLookup fn, uint64_t generation, int protocol,
		const char *local, int localPort, const char *remote, int remotePort, char *out, int capacity) {
	return fn(generation, protocol, local, localPort, remote, remotePort, out, capacity);
}
*/
import "C"

import (
	"net/netip"
	"unsafe"
)

// The function is resident in libhiddify. The caller must copy the IPs
// before dispatching to ArkTS and must not retain the result buffer.
//
//export HdySetOwnerFinder
func HdySetOwnerFinder(callback C.HdyOwnerLookup, generation C.uint64_t) {
	if callback == nil || generation == 0 {
		currentOwner.Store(nil)
		return
	}
	currentOwner.Store(&ownerBinding{find: func(protocol int32, local, remote netip.AddrPort) string {
		source := C.CString(local.Addr().String())
		defer C.free(unsafe.Pointer(source))
		target := C.CString(remote.Addr().String())
		defer C.free(unsafe.Pointer(target))
		var name [129]C.char
		n := C.callOwnerLookup(callback, generation, C.int(protocol), source, C.int(local.Port()),
			target, C.int(remote.Port()), &name[0], C.int(len(name)))
		if n <= 0 || int(n) >= len(name) {
			return ""
		}
		return C.GoStringN(&name[0], n)
	}})
}
