//go:build cgo

package main

/*
#include <stdlib.h>
*/
import "C"

import "unsafe"

//export T3TsnetStart
func T3TsnetStart(stateDir *C.char, hostname *C.char, authKey *C.char, defaultIfName *C.char) *C.char {
	resp := globalEngine.start(
		C.GoString(stateDir),
		C.GoString(hostname),
		C.GoString(authKey),
		C.GoString(defaultIfName),
	)
	return C.CString(marshalJSON(resp))
}

//export T3TsnetStop
func T3TsnetStop() {
	globalEngine.stop()
}

//export T3TsnetLogout
func T3TsnetLogout() *C.char {
	return C.CString(marshalJSON(globalEngine.logout()))
}

//export T3TsnetGetStatusJSON
func T3TsnetGetStatusJSON() *C.char {
	return C.CString(marshalJSON(globalEngine.getStatus()))
}

//export T3TsnetSetDefaultInterface
func T3TsnetSetDefaultInterface(ifName *C.char) {
	globalEngine.setDefaultInterface(C.GoString(ifName))
}

//export T3TsnetPingJSON
func T3TsnetPingJSON(hostOrIP *C.char) *C.char {
	return C.CString(marshalJSON(globalEngine.pingTarget(C.GoString(hostOrIP))))
}

//export T3TsnetFreeString
func T3TsnetFreeString(s *C.char) {
	if s != nil {
		C.free(unsafe.Pointer(s))
	}
}

func main() {}
