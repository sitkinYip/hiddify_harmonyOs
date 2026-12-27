package main

// #include <stdlib.h>
// #include <string.h>
import "C"

import (
	"encoding/json"
	"unsafe"

	"github.com/hiddify/hiddify-core/v2/confenc"
	"github.com/hiddify/hiddify-core/v2/config"
	"github.com/sagernet/sing-box/option"
)

//export HdyValidateRules
func HdyValidateRules(data unsafe.Pointer, length, binary C.int) (result C.int) {
	defer func() { _ = recover() }()
	if data != nil && length > 0 && length <= maxRuleFile && validateRuleSource(C.GoBytes(data, length), binary != 0) {
		return 1
	}
	return 0
}

//export HdyUnlock
func HdyUnlock(content, password *C.char) (result *C.char) {
	defer func() { _ = recover() }()
	if plain, allowed := unlockProvider(C.GoString(content), C.GoString(password)); allowed {
		return C.CString(plain)
	}
	return nil
}

//export HdySeed
func HdySeed() (result *C.char) {
	defer func() { _ = recover() }()
	return C.CString(newSeed())
}

//export HdyHostID
func HdyHostID(seed, host *C.char) *C.char {
	return C.CString(hostID(C.GoBytes(unsafe.Pointer(seed), C.int(C.strlen(seed))), C.GoString(host)))
}

//export HdyDigest
func HdyDigest(input *C.char) *C.char {
	return C.CString(probeHash(C.GoString(input)))
}

//export HdyCheck
func HdyCheck() C.int {
	return C.int(guarded(check))
}

//export HdyStart
func HdyStart(fd C.int) C.int {
	return C.int(guarded(func() int { return start(int(fd)) }))
}

//export HdyStop
func HdyStop() C.int {
	return C.int(guarded(stop))
}

//export HdyParse
func HdyParse(content *C.char) *C.char {
	result := struct {
		Locked     bool      `json:"locked,omitempty"`
		Code       int       `json:"code"`
		Nodes      []string  `json:"nodes"`
		Types      []string  `json:"types"`
		Warnings   []string  `json:"warnings,omitempty"`
		Transports []string  `json:"transports"`
		Security   []string  `json:"security"`
		VPN        []vpnHint `json:"vpn,omitempty"`
		importReport
	}{Nodes: []string{}, Types: []string{}, Transports: []string{}, Security: []string{}}
	result.Code = guarded(func() int {
		input := C.GoString(content)
		if confenc.IsEnvelope([]byte(input)) {
			result.Locked = true
			return 13
		}
		nodes, code := readLogins(input, nil, &result.importReport, &result.VPN)
		if code == ok {
			for _, node := range nodes {
				node = plainNode(node)
				result.Nodes = append(result.Nodes, node.Tag)
				result.Types = append(result.Types, node.Type)
				result.Warnings = append(result.Warnings, option.InsecureReason(node.Options))
				result.Transports = append(result.Transports, config.ProxyTransport(node.Options))
				result.Security = append(result.Security, config.ProxySecurity(node.Options))
			}
		}
		return code
	})
	data, _ := json.Marshal(result)
	return C.CString(string(data))
}

//export HdyConnect
func HdyConnect(fd C.int, content, node, workDir *C.char) C.int {
	return HdyConnectWithOptions(fd, content, node, workDir, nil)
}

//export HdyConnectWithOptions
func HdyConnectWithOptions(fd C.int, content, node, workDir, options *C.char) C.int {
	return C.int(guarded(func() int {
		if active != nil {
			return alreadyStarted
		}
		cancelOffline()
		s, code := openWithSettings(int(fd), C.GoString(content), C.GoString(node), C.GoString(workDir), C.GoString(options))
		if code == ok {
			active = s
			currentTraffic.Store(s.stats)
		}
		return code
	}))
}

//export HdyCommand
func HdyCommand(raw *C.char) *C.char {
	data, _ := json.Marshal(command(C.GoString(raw)))
	return C.CString(string(data))
}

//export HdyStats
func HdyStats() *C.char { return C.CString(snapshot()) }

//export HdyHasReply
func HdyHasReply(port C.int) C.int {
	if currentTraffic.Load().hasReply(int(port)) {
		return 1
	}
	return 0
}

//export HdyFree
func HdyFree(p *C.char) { C.free(unsafe.Pointer(p)) }

func main() {}
