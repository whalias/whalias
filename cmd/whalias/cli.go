package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"path/filepath"
	"text/tabwriter"

	"github.com/whalias/whalias/internal/address"
	"github.com/whalias/whalias/internal/ca"
)

// version is the binary version. A release build can set it with
// -ldflags "-X main.version=...".
var version = "dev"

// runDaemon starts the controller. Tests replace it.
var runDaemon = run

const schemaVersion = 1

func runCLI(ctx context.Context, args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		return serveDaemon(ctx, stderr)
	}
	switch args[0] {
	case "controller":
		if len(args) != 1 {
			fmt.Fprintf(stderr, "usage: whalias controller\n")
			return 2
		}
		return serveDaemon(ctx, stderr)
	case "ls":
		return cmdLS(args[1:], stdout, stderr)
	case "ca":
		return cmdCA(args[1:], stdout, stderr)
	case "version":
		return cmdVersion(args[1:], stdout, stderr)
	default:
		fmt.Fprintf(stderr, "whalias: unknown command %q\n", args[0])
		return 2
	}
}

func serveDaemon(ctx context.Context, stderr io.Writer) int {
	err := runDaemon(ctx)
	if err == nil || errors.Is(err, context.Canceled) {
		return 0
	}
	log.New(stderr, "", log.LstdFlags).Print(err)
	return 1
}

func addressPath() string {
	return filepath.Join(env("WHALIAS_DATA", "/data"), "addresses.json")
}

func cmdLS(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("ls", flag.ContinueOnError)
	fs.SetOutput(stderr)
	jsonOut := fs.Bool("json", false, "print JSON")
	fs.Usage = func() {
		fmt.Fprintf(stderr, "usage: whalias ls [--json]\n")
	}
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		fs.Usage()
		return 2
	}
	book, err := address.Open(addressPath())
	if err != nil {
		fmt.Fprintf(stderr, "whalias ls: %v\n", err)
		return 1
	}
	rows := book.ListedNames()
	if *jsonOut {
		if err := writeLSJSON(stdout, rows); err != nil {
			fmt.Fprintf(stderr, "whalias ls: %v\n", err)
			return 1
		}
		return 0
	}
	if err := writeLSText(stdout, rows); err != nil {
		fmt.Fprintf(stderr, "whalias ls: %v\n", err)
		return 1
	}
	return 0
}

func writeLSJSON(w io.Writer, rows []address.ListedName) error {
	type name struct {
		Name        string `json:"name"`
		Container   string `json:"container"`
		Source      string `json:"source"`
		Running     bool   `json:"running"`
		Address     string `json:"address"`
		DNAT        string `json:"dnat,omitempty"`
		URL         string `json:"url,omitempty"`
		Certificate string `json:"certificate,omitempty"`
	}
	doc := struct {
		SchemaVersion int    `json:"schemaVersion"`
		Names         []name `json:"names"`
	}{
		SchemaVersion: schemaVersion,
		Names:         make([]name, 0, len(rows)),
	}
	for _, row := range rows {
		doc.Names = append(doc.Names, name{
			Name:        row.Name,
			Container:   row.Container,
			Source:      row.Source,
			Running:     row.Running,
			Address:     row.Address,
			DNAT:        row.DNAT,
			URL:         row.URL,
			Certificate: row.Certificate,
		})
	}
	return writeJSON(w, doc)
}

func writeLSText(w io.Writer, rows []address.ListedName) error {
	tw := tabwriter.NewWriter(w, 0, 0, 2, ' ', 0)
	if _, err := fmt.Fprintln(tw, "NAME\tADDRESS\tDNAT\tCONTAINER\tURL"); err != nil {
		return err
	}
	for _, row := range rows {
		dnat := row.DNAT
		if dnat == "" {
			dnat = "-"
		}
		link := row.URL
		if link == "" {
			link = "-"
		}
		if _, err := fmt.Fprintf(tw, "%s\t%s\t%s\t%s\t%s\n", row.Name, row.Address, dnat, row.Container, link); err != nil {
			return err
		}
	}
	return tw.Flush()
}

func cmdCA(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("ca", flag.ContinueOnError)
	fs.SetOutput(stderr)
	jsonOut := fs.Bool("json", false, "print JSON")
	fs.Usage = func() {
		fmt.Fprintf(stderr, "usage: whalias ca [--json]\n")
	}
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		fs.Usage()
		return 2
	}
	pemBytes, err := ca.ReadCertificatePEM(env("WHALIAS_DATA", "/data"))
	if err != nil {
		fmt.Fprintf(stderr, "whalias ca: %v\n", err)
		return 1
	}
	if !*jsonOut {
		if _, err := stdout.Write(pemBytes); err != nil {
			fmt.Fprintf(stderr, "whalias ca: %v\n", err)
			return 1
		}
		return 0
	}
	doc := struct {
		SchemaVersion int    `json:"schemaVersion"`
		Certificate   string `json:"certificate"`
	}{
		SchemaVersion: schemaVersion,
		Certificate:   string(pemBytes),
	}
	if err := writeJSON(stdout, doc); err != nil {
		fmt.Fprintf(stderr, "whalias ca: %v\n", err)
		return 1
	}
	return 0
}

func cmdVersion(args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("version", flag.ContinueOnError)
	fs.SetOutput(stderr)
	jsonOut := fs.Bool("json", false, "print JSON")
	fs.Usage = func() {
		fmt.Fprintf(stderr, "usage: whalias version [--json]\n")
	}
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		fs.Usage()
		return 2
	}
	if !*jsonOut {
		if _, err := fmt.Fprintf(stdout, "%s\n", version); err != nil {
			fmt.Fprintf(stderr, "whalias version: %v\n", err)
			return 1
		}
		return 0
	}
	doc := struct {
		SchemaVersion int    `json:"schemaVersion"`
		Version       string `json:"version"`
	}{
		SchemaVersion: schemaVersion,
		Version:       version,
	}
	if err := writeJSON(stdout, doc); err != nil {
		fmt.Fprintf(stderr, "whalias version: %v\n", err)
		return 1
	}
	return 0
}

func writeJSON(w io.Writer, doc any) error {
	data, err := json.Marshal(doc)
	if err != nil {
		return err
	}
	data = append(data, '\n')
	_, err = w.Write(data)
	return err
}
