package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"strings"
)

// parseWhaliasCert accepts one public certificate whose subject and issuer
// are both exactly CN=Whalias,O=Whalias. A private key in the same bytes is
// refused. The controller keeps the private key in the whalias-data volume.
func parseWhaliasCert(data []byte) (*x509.Certificate, error) {
	if bytes.Contains(data, []byte("PRIVATE KEY")) {
		return nil, errors.New("certificate bytes include a private key")
	}
	trimmed := bytes.TrimSpace(data)
	if !bytes.HasPrefix(trimmed, []byte("-----BEGIN CERTIFICATE-----")) {
		return nil, errors.New("certificate PEM has unexpected prefix")
	}
	block, rest := pem.Decode(trimmed)
	if block == nil || block.Type != "CERTIFICATE" || len(block.Headers) != 0 {
		return nil, errors.New("not a certificate")
	}
	if len(bytes.TrimSpace(rest)) != 0 {
		return nil, errors.New("more than one PEM block")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return nil, err
	}
	if !isWhaliasName(cert.RawSubject) {
		return nil, errors.New("certificate subject is not CN=Whalias,O=Whalias")
	}
	if !isWhaliasName(cert.RawIssuer) {
		return nil, errors.New("certificate issuer is not CN=Whalias,O=Whalias")
	}
	return cert, nil
}

func canonicalCertPEM(cert *x509.Certificate) []byte {
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: cert.Raw})
}

var (
	oidOrganization = asn1.ObjectIdentifier{2, 5, 4, 10}
	oidCommonName   = asn1.ObjectIdentifier{2, 5, 4, 3}
)

// isWhaliasName is true only for the name internal/ca writes: one O=Whalias
// RDN followed by one CN=Whalias RDN, which RFC 2253 prints as
// CN=Whalias,O=Whalias. Any other attribute, a multi-valued RDN, or another
// order is a different name.
func isWhaliasName(raw []byte) bool {
	var seq pkix.RDNSequence
	rest, err := asn1.Unmarshal(raw, &seq)
	if err != nil || len(rest) != 0 || len(seq) != 2 {
		return false
	}
	want := []asn1.ObjectIdentifier{oidOrganization, oidCommonName}
	for i, rdn := range seq {
		if len(rdn) != 1 || !rdn[0].Type.Equal(want[i]) {
			return false
		}
		value, ok := rdn[0].Value.(string)
		if !ok || value != "Whalias" {
			return false
		}
	}
	return true
}

func certSHA256(cert *x509.Certificate) string {
	sum := sha256.Sum256(cert.Raw)
	return strings.ToUpper(hex.EncodeToString(sum[:]))
}

func splitCertificates(data string) [][]byte {
	const end = "-----END CERTIFICATE-----"
	var out [][]byte
	rest := data
	for {
		start := strings.Index(rest, "-----BEGIN CERTIFICATE-----")
		if start < 0 {
			return out
		}
		rest = rest[start:]
		stop := strings.Index(rest, end)
		if stop < 0 {
			return out
		}
		stop += len(end)
		block := strings.TrimSpace(rest[:stop]) + "\n"
		out = append(out, []byte(block))
		rest = rest[stop:]
	}
}
