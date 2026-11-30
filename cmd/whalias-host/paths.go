package main

// Host paths the release install owns. The app installs this command.
const (
	tunnelLabel    = "dev.whalias.tunnel"
	launchdPlist   = "/Library/LaunchDaemons/dev.whalias.tunnel.plist"
	resolverFile   = "/etc/resolver/wha.internal"
	etcDir         = "/etc/whalias"
	configFile     = "/etc/whalias/config.env"
	caFile         = "/etc/whalias/ca.pem"
	caUntrusted    = "/etc/whalias/ca.untrusted"
	cliPath        = "/usr/local/bin/whalias"
	libexecDir     = "/usr/local/libexec/whalias"
	stateDir       = "/var/lib/whalias"
	dockerHostFile = "/var/lib/whalias/docker.host"
	runDir         = "/var/run/whalias"
	ifaceFile      = "/var/run/whalias/iface"
	tunNameFile    = "/var/run/whalias/tun.name"
	logDir         = "/var/log/whalias"
	hostsFile      = "/etc/hosts"
	hostsBegin     = "# BEGIN Whalias"
	hostsEnd       = "# END Whalias"
	systemKeychain = "/Library/Keychains/System.keychain"
	stableNet      = "10.254.253.0/24"
	tunnelAddress  = "10.254.254.1"
	controllerName = "whalias"
	bridgeName     = "whalias"
	volumeName     = "whalias-data"

	// dockerLeft is the sentence uninstall prints when the engine does not
	// answer. The controller, bridge, and volume stay.
	dockerLeft = "Docker did not answer. The whalias container, the whalias bridge, and the whalias-data volume were left."
	// dockerNoUser is printed when root has no logged-in user to run the
	// docker client as. The same three objects stay.
	dockerNoUser = "No logged-in user was found to run docker as. The whalias container, the whalias bridge, and the whalias-data volume were left."
)
