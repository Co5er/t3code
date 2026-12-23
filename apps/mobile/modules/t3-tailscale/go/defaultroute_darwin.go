//go:build darwin || ios

package main

import (
	"net"
	"strings"

	"tailscale.com/net/netmon"
)

func setPlatformDefaultRouteInterface(ifName string) {
	if ifName == "" {
		ifName = detectPhysicalInterface()
	}
	if ifName != "" {
		netmon.UpdateLastKnownDefaultRouteInterface(ifName)
	}
}

func detectPhysicalInterface() string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return ""
	}
	hasGlobalOrLANV4 := func(iface net.Interface) bool {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			return false
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			if ipnet, ok := a.(*net.IPNet); ok && ipnet.IP.To4() != nil && !ipnet.IP.IsLinkLocalUnicast() {
				return true
			}
		}
		return false
	}
	for _, pref := range []string{"en0", "en1", "en2", "pdp_ip0"} {
		for _, iface := range ifaces {
			if iface.Name == pref && hasGlobalOrLANV4(iface) {
				return iface.Name
			}
		}
	}
	for _, iface := range ifaces {
		if (strings.HasPrefix(iface.Name, "en") || strings.HasPrefix(iface.Name, "pdp_ip")) && hasGlobalOrLANV4(iface) {
			return iface.Name
		}
	}
	return ""
}
