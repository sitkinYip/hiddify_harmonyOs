package main

/*
#cgo LDFLAGS: -lnet_connection
#include <network/netmanager/net_connection.h>
#include <string.h>
*/
import "C"

import (
	"net/netip"
	"unsafe"
)

// Do not use the protected process's default network. Only a single,
// active VPN with both of our addresses may receive the listener socket.
func vpnNetwork() int32 {
	var list C.NetConn_NetHandleList
	if C.OH_NetConn_GetAllNets(&list) != 0 || list.netHandleListSize <= 0 ||
		int(list.netHandleListSize) > len(list.netHandles) {
		return 0
	}
	var selected int32
	for i := 0; i < int(list.netHandleListSize); i++ {
		handle := &list.netHandles[i]
		var caps C.NetConn_NetCapabilities
		if C.OH_NetConn_GetNetCapabilities(handle, &caps) != 0 || caps.bearerTypesSize < 0 ||
			int(caps.bearerTypesSize) > len(caps.bearerTypes) {
			return 0
		}
		for j := 0; j < int(caps.bearerTypesSize); j++ {
			if caps.bearerTypes[j] == C.NETCONN_BEARER_VPN {
				if selected != 0 || handle.netId <= 0 {
					return 0
				}
				selected = int32(handle.netId)
				break
			}
		}
	}
	if selected == 0 {
		return 0
	}
	handle := C.NetConn_NetHandle{netId: C.int32_t(selected)}
	var props C.NetConn_ConnectionProperties
	if C.OH_NetConn_GetConnectionProperties(&handle, &props) != 0 || props.netAddrListSize <= 0 ||
		int(props.netAddrListSize) > len(props.netAddrList) {
		return 0
	}
	var v4, v6 bool
	for i := 0; i < int(props.netAddrListSize); i++ {
		raw := &props.netAddrList[i].address
		p := (*C.char)(unsafe.Pointer(&raw[0]))
		name := C.GoStringN(p, C.int(C.strnlen(p, C.size_t(len(raw)))))
		ip, err := netip.ParseAddr(name)
		if err == nil {
			v4 = v4 || ip == vpnAddr4
			v6 = v6 || ip == vpnAddr6
		}
	}
	if v4 && v6 {
		return selected
	}
	return 0
}

func (n *natCounters) bindListener(fd int) {
	if id := vpnNetwork(); id > 0 {
		n.natFound.Add(1)
		handle := C.NetConn_NetHandle{netId: C.int32_t(id)}
		if C.OH_NetConn_BindSocket(C.int32_t(fd), &handle) == 0 {
			n.natBind.Add(1)
			return
		}
	}
	// Preserve the original stack when this optional binding is unavailable.
	n.natBindFail.Add(1)
}
