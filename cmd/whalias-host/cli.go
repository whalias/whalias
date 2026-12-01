package main

import (
	"context"
	"fmt"
	"io"
)

func runCLI(ctx context.Context, args []string, stdout, stderr io.Writer, sys System) int {
	if len(args) == 0 {
		fmt.Fprint(stderr, usageText)
		return 2
	}
	switch args[0] {
	case "ls":
		return cmdLS(ctx, args[1:], stdout, stderr, sys)
	case "open":
		return cmdOpen(ctx, args[1:], stdout, stderr, sys)
	case "uninstall":
		return cmdUninstall(ctx, args[1:], stdout, stderr, sys)
	case "ca":
		return cmdCA(args[1:], stdout, stderr, sys)
	case "doctor", "install", "update", "config", "version":
		fmt.Fprintf(stderr, "whalias: unknown command %q\n%s", args[0], usageText)
		return 2
	case "-h", "--help", "help":
		fmt.Fprint(stderr, usageText)
		return 2
	default:
		fmt.Fprintf(stderr, "whalias: unknown command %q\n%s", args[0], usageText)
		return 2
	}
}

const usageText = `usage: whalias ls [--json]
       whalias open <name>
       whalias ca
       whalias uninstall
`
