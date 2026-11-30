package main

import (
	"context"
	"io"
	"os"
)

// System is how the command reaches Docker, launchd, the keychain, and the
// filesystem. Tests supply a fake. go test does not construct realSystem.
type System interface {
	Root() bool
	// Elevate runs the same whalias arguments as root, through one
	// administrator prompt, and returns that process's exit code.
	Elevate(ctx context.Context, args []string, stdout, stderr io.Writer) (int, error)
	DockerBinary() (string, error)
	// DockerUID is the logged-in user a root process runs docker as. The
	// user's client is never executed as root.
	DockerUID() (int, error)
	Run(ctx context.Context, name string, args ...string) (stdout, stderr string, err error)
	ReadFile(path string) ([]byte, error)
	WriteFile(path string, data []byte, perm os.FileMode) error
	// ReplaceFile swaps in new contents with a rename, keeping the owner and
	// mode of the existing regular file. If either cannot be kept, the file
	// is left as it was.
	ReplaceFile(path string, data []byte) error
	Remove(path string) error
	RemoveAll(path string) error
	Lstat(path string) (FileState, error)
	// MkdirTemp makes a new directory only root can enter. Files root writes
	// for security(1) go there, never at a predictable /tmp name.
	MkdirTemp() (string, error)
}

// FileState is the part of a directory entry uninstall needs. Symlink is set
// from lstat, so a link is not treated as the directory it points at.
type FileState struct {
	Mode    os.FileMode
	UID     uint32
	Dir     bool
	Symlink bool
}
