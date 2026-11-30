package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

// realSystem talks to this Mac. Tests never construct it. Uninstall elevates
// once and the root process performs the cleanup; the user process does not
// stay root.
type realSystem struct{}

func (realSystem) Root() bool { return os.Geteuid() == 0 }

func (realSystem) Elevate(ctx context.Context, args []string, stdout, stderr io.Writer) (int, error) {
	exe, err := os.Executable()
	if err != nil {
		return 1, err
	}
	if resolved, err := filepath.EvalSymlinks(exe); err == nil {
		exe = resolved
	}
	if hasControl(exe) {
		return 1, errors.New("executable path contains a control character")
	}
	var command strings.Builder
	command.WriteString(shellQuote(exe))
	for _, arg := range args {
		if hasControl(arg) {
			return 1, errors.New("command argument contains a control character")
		}
		command.WriteByte(' ')
		command.WriteString(shellQuote(arg))
	}
	// do shell script returns the command's stdout. Fold stderr into it so
	// the person sees the "Docker did not answer" sentence, and keep LF line
	// endings so lines do not overwrite one another in a terminal.
	command.WriteString(" 2>&1")
	source := "do shell script " + appleQuote(command.String()) + " with administrator privileges without altering line endings"
	cmd := exec.CommandContext(ctx, "/usr/bin/osascript", "-e", source)
	var out, errb bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errb
	err = cmd.Run()
	if _, werr := io.WriteString(stdout, out.String()); werr != nil && err == nil {
		err = werr
	}
	if _, werr := io.WriteString(stderr, errb.String()); werr != nil && err == nil {
		err = werr
	}
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			return exit.ExitCode(), nil
		}
		return 1, err
	}
	return 0, nil
}

func (realSystem) DockerBinary() (string, error) {
	// Absolute client locations first. PATH is only the logged-in user's
	// client. This does not look in /Applications/Docker.app.
	candidates := []string{
		"/opt/homebrew/bin/docker",
		"/usr/local/bin/docker",
		"/usr/bin/docker",
	}
	for _, candidate := range candidates {
		info, err := os.Stat(candidate)
		if err == nil && !info.IsDir() && info.Mode()&0o111 != 0 {
			return candidate, nil
		}
	}
	found, err := exec.LookPath("docker")
	if err != nil || strings.Contains(found, "/Applications/Docker.app/") {
		return "", errors.New("docker client was not found")
	}
	return found, nil
}

// DockerUID is the sudo caller when there is one, otherwise the owner of the
// console. Root at the login window has no user to run docker as.
func (realSystem) DockerUID() (int, error) {
	if text := os.Getenv("SUDO_UID"); text != "" {
		if uid, err := strconv.Atoi(text); err == nil && uid > 0 {
			return uid, nil
		}
	}
	info, err := os.Stat("/dev/console")
	if err != nil {
		return 0, err
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok || st.Uid == 0 {
		return 0, errors.New("no user is logged in at the console")
	}
	return int(st.Uid), nil
}

func (realSystem) Run(ctx context.Context, name string, args ...string) (string, string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	var out, errb bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errb
	err := cmd.Run()
	return out.String(), errb.String(), err
}

func (realSystem) ReadFile(path string) ([]byte, error) { return os.ReadFile(path) }

func (realSystem) WriteFile(path string, data []byte, perm os.FileMode) error {
	return os.WriteFile(path, data, perm)
}

func (realSystem) ReplaceFile(path string, data []byte) error {
	return replaceFilePreserving(path, data)
}

func (realSystem) Remove(path string) error { return os.Remove(path) }

func (realSystem) RemoveAll(path string) error { return os.RemoveAll(path) }

func (realSystem) Lstat(path string) (FileState, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return FileState{}, err
	}
	var uid uint32 = ^uint32(0)
	if st, ok := info.Sys().(*syscall.Stat_t); ok {
		uid = st.Uid
	}
	return FileState{
		Mode:    info.Mode(),
		UID:     uid,
		Dir:     info.IsDir(),
		Symlink: info.Mode()&os.ModeSymlink != 0,
	}, nil
}

// /tmp is sticky and root-owned, so no other user can rename this directory
// away and put a link in its place. TMPDIR is not used for that reason.
func (realSystem) MkdirTemp() (string, error) { return os.MkdirTemp("/tmp", "whalias-ca-") }

// replaceFilePreserving writes data beside path and renames it over path. The
// temporary file starts as 0600, so it is renamed only after its mode and
// owner match the original.
func replaceFilePreserving(path string, data []byte) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("%s is not a regular file", path)
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return fmt.Errorf("the owner of %s could not be read", path)
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".whalias-"+filepath.Base(path)+".")
	if err != nil {
		return err
	}
	name := tmp.Name()
	renamed := false
	defer func() {
		if !renamed {
			_ = tmp.Close()
			_ = os.Remove(name)
		}
	}()
	if _, err := tmp.Write(data); err != nil {
		return err
	}
	if int(st.Uid) != os.Geteuid() || int(st.Gid) != os.Getegid() {
		if err := tmp.Chown(int(st.Uid), int(st.Gid)); err != nil {
			return err
		}
	}
	if err := tmp.Chmod(info.Mode().Perm()); err != nil {
		return err
	}
	if err := tmp.Sync(); err != nil {
		return err
	}
	got, err := tmp.Stat()
	if err != nil || got.Mode().Perm() != info.Mode().Perm() {
		return fmt.Errorf("the mode of %s could not be kept", path)
	}
	gotSt, ok := got.Sys().(*syscall.Stat_t)
	if !ok || gotSt.Uid != st.Uid || gotSt.Gid != st.Gid {
		return fmt.Errorf("the owner of %s could not be kept", path)
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(name, path); err != nil {
		return err
	}
	renamed = true
	return nil
}

func shellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

func appleQuote(s string) string {
	replacer := strings.NewReplacer(`\`, `\\`, `"`, `\"`)
	return `"` + replacer.Replace(s) + `"`
}
