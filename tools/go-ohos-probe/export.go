package main

import "C"

//export ProbeCore
func ProbeCore() C.int {
	return C.int(probe())
}
