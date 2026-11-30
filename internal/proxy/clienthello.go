package proxy

import (
	"bytes"
	"errors"
	"io"
	"strings"
)

const maxClientHello = 1 << 16

// readClientHello reads one TLS ClientHello, including the record headers,
// so the bytes can be replayed. sni is empty when the handshake is valid and
// carries no server name. A non-TLS stream or a truncated hello is an error.
func readClientHello(r io.Reader) (raw []byte, sni string, err error) {
	var buf bytes.Buffer
	hdr := make([]byte, 5)
	if _, err = io.ReadFull(r, hdr); err != nil {
		return nil, "", err
	}
	if hdr[0] != 22 {
		return nil, "", errors.New("proxy: not a TLS handshake")
	}
	payload, err := readRecord(r, hdr, &buf)
	if err != nil {
		return nil, "", err
	}
	if len(payload) < 4 || payload[0] != 1 {
		return nil, "", errors.New("proxy: not a TLS ClientHello")
	}
	hsLen := int(payload[1])<<16 | int(payload[2])<<8 | int(payload[3])
	if hsLen < 34 || hsLen > maxClientHello {
		return nil, "", errors.New("proxy: ClientHello length")
	}
	need := 4 + hsLen
	for len(payload) < need {
		if buf.Len() > maxClientHello {
			return nil, "", errors.New("proxy: ClientHello too large")
		}
		if _, err = io.ReadFull(r, hdr); err != nil {
			return nil, "", err
		}
		if hdr[0] != 22 {
			return nil, "", errors.New("proxy: not a TLS handshake")
		}
		next, err := readRecord(r, hdr, &buf)
		if err != nil {
			return nil, "", err
		}
		payload = append(payload, next...)
	}
	sni, err = sniFromClientHello(payload[4:need])
	if err != nil {
		return nil, "", err
	}
	return buf.Bytes(), sni, nil
}

func readRecord(r io.Reader, hdr []byte, buf *bytes.Buffer) ([]byte, error) {
	n := int(hdr[3])<<8 | int(hdr[4])
	if n <= 0 || n > maxClientHello {
		return nil, errors.New("proxy: TLS record length")
	}
	payload := make([]byte, n)
	if _, err := io.ReadFull(r, payload); err != nil {
		return nil, err
	}
	buf.Write(hdr)
	buf.Write(payload)
	return payload, nil
}

func sniFromClientHello(body []byte) (string, error) {
	if len(body) < 34 {
		return "", errors.New("proxy: short ClientHello")
	}
	i := 34
	if err := skipVector(body, &i, 1); err != nil {
		return "", err
	}
	if err := skipVector(body, &i, 2); err != nil {
		return "", err
	}
	if err := skipVector(body, &i, 1); err != nil {
		return "", err
	}
	if i == len(body) {
		return "", nil
	}
	if i+2 > len(body) {
		return "", errors.New("proxy: short extensions")
	}
	extLen := int(body[i])<<8 | int(body[i+1])
	i += 2
	if extLen > len(body)-i {
		return "", errors.New("proxy: extensions overrun")
	}
	end := i + extLen
	for i+4 <= end {
		typ := int(body[i])<<8 | int(body[i+1])
		n := int(body[i+2])<<8 | int(body[i+3])
		i += 4
		if n > end-i {
			return "", errors.New("proxy: extension overrun")
		}
		if typ == 0 {
			return hostFromSNI(body[i : i+n])
		}
		i += n
	}
	return "", nil
}

func skipVector(body []byte, i *int, lenBytes int) error {
	if *i+lenBytes > len(body) {
		return errors.New("proxy: short ClientHello")
	}
	n := int(body[*i])
	if lenBytes == 2 {
		n = int(body[*i])<<8 | int(body[*i+1])
	}
	*i += lenBytes
	if n > len(body)-*i {
		return errors.New("proxy: short ClientHello")
	}
	*i += n
	return nil
}

func hostFromSNI(b []byte) (string, error) {
	if len(b) < 2 {
		return "", errors.New("proxy: short SNI")
	}
	list := int(b[0])<<8 | int(b[1])
	if list > len(b)-2 {
		return "", errors.New("proxy: short SNI")
	}
	rest := b[2 : 2+list]
	if len(rest) < 3 {
		return "", nil
	}
	if rest[0] != 0 {
		return "", errors.New("proxy: bad SNI")
	}
	n := int(rest[1])<<8 | int(rest[2])
	if n > len(rest)-3 {
		return "", errors.New("proxy: short SNI")
	}
	return string(rest[3 : 3+n]), nil
}

// serverNameMatches reports whether sni is one of this container's names.
// Comparison ignores case and a single trailing dot. An empty name does not
// match, so a handshake with no server name is not a Whalias name.
func serverNameMatches(sni string, names []string) bool {
	sni = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(sni), "."))
	if sni == "" {
		return false
	}
	for _, name := range names {
		name = strings.ToLower(strings.TrimSuffix(strings.TrimSpace(name), "."))
		if name != "" && name == sni {
			return true
		}
	}
	return false
}
