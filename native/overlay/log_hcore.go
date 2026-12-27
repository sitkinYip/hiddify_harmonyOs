// Compiled into hcore only for this port. Keep the upstream observer and
// its non-blocking fan-out without opening a socket or installing a daemon.
package hcore

func HarmonySubscribeLogs() (<-chan *LogMessage, func()) {
	c := static.logObserver.Subscribe(logListenerBuffer)
	return c, func() { static.logObserver.Unsubscribe(c) }
}

func HarmonyLogLevel(level LogLevel) {
	static.logLevel.Store(int32(level))
}
