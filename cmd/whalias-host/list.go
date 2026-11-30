package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"strings"
)

func cmdLS(ctx context.Context, args []string, stdout, stderr io.Writer, sys System) int {
	fs := flag.NewFlagSet("ls", flag.ContinueOnError)
	fs.SetOutput(stderr)
	jsonOut := fs.Bool("json", false, "print the controller's JSON")
	fs.Usage = func() {
		fmt.Fprint(stderr, "usage: whalias ls [--json]\n")
	}
	if err := fs.Parse(args); err != nil {
		return 2
	}
	if fs.NArg() != 0 {
		fs.Usage()
		return 2
	}
	execArgs := []string{"exec", controllerName, "whalias", "ls"}
	if *jsonOut {
		execArgs = append(execArgs, "--json")
	}
	out, errText, err := runDocker(ctx, sys, execArgs...)
	if err != nil {
		fmt.Fprintf(stderr, "whalias ls: %s\n", dockerFailure(errText, err))
		return 1
	}
	if *jsonOut {
		if err := validateNameList([]byte(out)); err != nil {
			fmt.Fprintf(stderr, "whalias ls: %v\n", err)
			return 1
		}
	} else if strings.Contains(strings.ToLower(out), "http://") {
		fmt.Fprintf(stderr, "whalias ls: the controller list contains an http URL\n")
		return 1
	}
	if _, err := io.WriteString(stdout, out); err != nil {
		fmt.Fprintf(stderr, "whalias ls: %v\n", err)
		return 1
	}
	return 0
}

func runDocker(ctx context.Context, sys System, args ...string) (string, string, error) {
	for _, arg := range args {
		if arg == "-t" || arg == "-it" || arg == "-i" || arg == "--tty" {
			return "", "", errors.New("refusing to allocate a tty for docker exec")
		}
	}
	bin, err := sys.DockerBinary()
	if err != nil {
		return "", "", err
	}
	return sys.Run(ctx, bin, args...)
}

func dockerFailure(stderr string, err error) string {
	stderr = strings.TrimSpace(stderr)
	if stderr != "" {
		return stderr
	}
	return err.Error()
}

// validateNameList checks the controller's schema version 1 document.
// url is https://<name> with no port, or the field is omitted.
// certificate is container or whalias, or omitted with the url.
// The host command does not invent these fields.
func validateNameList(data []byte) error {
	if bytes.Contains(bytes.ToLower(data), []byte("http://")) {
		return errors.New("the controller list contains an http URL")
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	var raw map[string]json.RawMessage
	if err := dec.Decode(&raw); err != nil {
		return fmt.Errorf("controller JSON: %w", err)
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		return errors.New("controller JSON has extra values")
	}
	version, ok := raw["schemaVersion"]
	if !ok || string(version) != "1" {
		return errors.New("controller JSON schemaVersion is not 1")
	}
	namesRaw, ok := raw["names"]
	if !ok || string(namesRaw) == "null" || len(namesRaw) == 0 || namesRaw[0] != '[' {
		return errors.New("controller JSON names must be an array")
	}
	var names []map[string]json.RawMessage
	if err := json.Unmarshal(namesRaw, &names); err != nil {
		return fmt.Errorf("controller JSON names: %w", err)
	}
	for _, item := range names {
		name, err := requiredString(item, "name")
		if err != nil || !validListedName(name) {
			return errors.New("controller JSON has a name that is not a wha.internal name")
		}
		url, hasURL, err := optionalString(item, "url")
		if err != nil {
			return err
		}
		cert, hasCert, err := optionalString(item, "certificate")
		if err != nil {
			return err
		}
		if hasURL != hasCert {
			return fmt.Errorf("controller JSON name %s must omit url and certificate together", name)
		}
		if !hasURL {
			continue
		}
		if url != "https://"+name {
			return fmt.Errorf("controller JSON url for %s is not https://%s", name, name)
		}
		if cert != "container" && cert != "whalias" {
			return fmt.Errorf("controller JSON certificate for %s is %q", name, cert)
		}
	}
	return nil
}

func requiredString(item map[string]json.RawMessage, key string) (string, error) {
	raw, ok := item[key]
	if !ok {
		return "", fmt.Errorf("missing %s", key)
	}
	return jsonString(raw)
}

func optionalString(item map[string]json.RawMessage, key string) (string, bool, error) {
	raw, ok := item[key]
	if !ok {
		return "", false, nil
	}
	if string(raw) == "null" {
		return "", false, fmt.Errorf("controller JSON %s is null", key)
	}
	value, err := jsonString(raw)
	if err != nil {
		return "", false, err
	}
	if value == "" {
		return "", false, fmt.Errorf("controller JSON %s is empty", key)
	}
	return value, true, nil
}

func jsonString(raw json.RawMessage) (string, error) {
	var value string
	if err := json.Unmarshal(raw, &value); err != nil {
		return "", err
	}
	return value, nil
}

// validListedName is a lowercase DNS name under wha.internal, the form the
// controller writes. Any other byte could turn https://<name> into a URL for
// a different host or with a port, path, query, or fragment.
func validListedName(name string) bool {
	if len(name) > 253 || !strings.HasSuffix(name, ".wha.internal") || name == ".wha.internal" {
		return false
	}
	for _, label := range strings.Split(name, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for i := 0; i < len(label); i++ {
			ch := label[i]
			if (ch < 'a' || ch > 'z') && (ch < '0' || ch > '9') && ch != '-' {
				return false
			}
		}
	}
	return true
}

func urlForName(data []byte, want string) (string, error) {
	if err := validateNameList(data); err != nil {
		return "", err
	}
	var doc struct {
		Names []struct {
			Name string `json:"name"`
			URL  string `json:"url"`
		} `json:"names"`
	}
	if err := json.Unmarshal(data, &doc); err != nil {
		return "", err
	}
	var found string
	var matches int
	for _, name := range doc.Names {
		if name.Name != want {
			continue
		}
		matches++
		found = name.URL
	}
	if matches == 0 {
		return "", fmt.Errorf("%s is not in the controller list", want)
	}
	if matches != 1 {
		return "", fmt.Errorf("%s is listed more than once", want)
	}
	if found == "" {
		return "", fmt.Errorf("%s has no https URL", want)
	}
	if found != "https://"+want {
		return "", fmt.Errorf("%s url is not https://%s", want, want)
	}
	return found, nil
}
