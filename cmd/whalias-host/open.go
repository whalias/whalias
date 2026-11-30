package main

import (
	"context"
	"fmt"
	"io"
	"strings"
)

func cmdOpen(ctx context.Context, args []string, stdout, stderr io.Writer, sys System) int {
	if len(args) != 1 || args[0] == "" || strings.HasPrefix(args[0], "-") {
		fmt.Fprint(stderr, "usage: whalias open <name>\n")
		return 2
	}
	out, errText, err := runDocker(ctx, sys, "exec", controllerName, "whalias", "ls", "--json")
	if err != nil {
		fmt.Fprintf(stderr, "whalias open: %s\n", dockerFailure(errText, err))
		return 1
	}
	link, err := urlForName([]byte(out), args[0])
	if err != nil {
		fmt.Fprintf(stderr, "whalias open: %v\n", err)
		return 1
	}
	if !strings.HasPrefix(link, "https://") || strings.Contains(link, "http://") {
		fmt.Fprintf(stderr, "whalias open: refusing %q\n", link)
		return 1
	}
	if _, errText, err = sys.Run(ctx, "/usr/bin/open", link); err != nil {
		fmt.Fprintf(stderr, "whalias open: %s\n", dockerFailure(errText, err))
		return 1
	}
	fmt.Fprintln(stdout, link)
	return 0
}
