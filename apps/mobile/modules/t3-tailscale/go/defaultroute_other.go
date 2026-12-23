//go:build !darwin && !ios

package main

func setPlatformDefaultRouteInterface(_ string) {}

func currentDetectedInterface() string { return "" }

func disableJetsamLimit() {}
