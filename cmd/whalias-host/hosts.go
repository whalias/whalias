package main

import "strings"

// stripHostsBlock removes one well-formed Whalias block. The markers are the
// whole line "# BEGIN Whalias" and "# END Whalias". A missing block is left
// unchanged. A block that is not paired is left unchanged so a person's other
// lines are not rewritten from a broken marker.
func stripHostsBlock(content string) (next string, changed bool, ok bool) {
	lines := strings.Split(content, "\n")
	out := make([]string, 0, len(lines))
	depth := 0
	found := false
	bad := false
	for _, line := range lines {
		switch line {
		case hostsBegin:
			if depth != 0 {
				bad = true
			}
			depth = 1
			found = true
			continue
		case hostsEnd:
			if depth != 1 {
				bad = true
			}
			depth = 0
			continue
		}
		if depth == 0 {
			out = append(out, line)
		}
	}
	if bad || depth != 0 {
		return content, false, false
	}
	if !found {
		return content, false, true
	}
	next = strings.Join(out, "\n")
	return next, next != content, true
}
