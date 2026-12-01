package main

import (
	"fmt"
	"io"
	"os"

	"github.com/whalias/whalias/internal/ca"
)

// cmdCA prints the public certificate saved at /etc/whalias/ca.pem.
// The path and a short note go to stderr, so redirecting stdout saves the
// certificate alone. The private key stays in the whalias-data volume.
func cmdCA(args []string, stdout, stderr io.Writer, sys System) int {
	if len(args) != 0 {
		fmt.Fprint(stderr, "usage: whalias ca\n")
		return 2
	}
	state, err := sys.Lstat(caFile)
	if err != nil {
		fmt.Fprintf(stderr, "whalias ca: %s\n", caFileError(err))
		return 1
	}
	if state.Symlink || state.Dir || !state.Mode.IsRegular() {
		fmt.Fprintf(stderr, "whalias ca: %s is not a regular file\n", caFile)
		return 1
	}
	data, err := sys.ReadFile(caFile)
	if err != nil {
		fmt.Fprintf(stderr, "whalias ca: %s\n", caFileError(err))
		return 1
	}
	if _, err := parseWhaliasCert(data); err != nil {
		fmt.Fprintf(stderr, "whalias ca: %v\n", err)
		return 1
	}
	pemBytes, err := ca.PublicRootPEM(data)
	if err != nil {
		fmt.Fprintf(stderr, "whalias ca: %v\n", err)
		return 1
	}
	if _, err := fmt.Fprintf(stderr, "%s\nThe Mac trusts this certificate. A container does not, until this file is installed inside it.\n", caFile); err != nil {
		return 1
	}
	if _, err := stdout.Write(pemBytes); err != nil {
		fmt.Fprintf(stderr, "whalias ca: %v\n", err)
		return 1
	}
	return 0
}

func caFileError(err error) string {
	if os.IsNotExist(err) {
		return caFile + " does not exist"
	}
	return err.Error()
}
