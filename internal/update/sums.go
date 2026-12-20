// Package update finds, downloads and verifies Rymesh releases from GitHub.
//
// Trust model: the only trusted input is the public key compiled into the
// program (PublicKeyHex). A release's SHA256SUMS file is believed only after
// its ed25519 signature (SHA256SUMS.sig) verifies with that key; every file
// is then believed only if its SHA-256 matches a line of those sums. The
// routes (GitHub itself or a mirror) are plain, untrusted transport.
package update

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"
)

// PublicKeyHex is the ed25519 key that signs releases (hex). The private half
// lives outside the repository (see HANDOFF.md).
const PublicKeyHex = "e877696d1e57a518a595ab89ca4b858e80a622ac35898897cd97ba00abd447c5"

// Asset names inside a release.
const (
	SumsName    = "SHA256SUMS"
	SigName     = "SHA256SUMS.sig"
	VersionName = "version"
)

var versionRe = regexp.MustCompile(`^\d+\.\d+\.\d+$`)

// ValidVersion reports whether v looks like x.y.z.
func ValidVersion(v string) bool { return versionRe.MatchString(v) }

// PublicKey returns the embedded release key.
func PublicKey() ed25519.PublicKey {
	b, err := hex.DecodeString(PublicKeyHex)
	if err != nil || len(b) != ed25519.PublicKeySize {
		return nil
	}
	return ed25519.PublicKey(b)
}

// AssetName is the node program's file name for a platform (gzip).
func AssetName(goos, goarch string) string { return "rymesh_" + goos + "_" + goarch + ".gz" }

// ParseSums reads `shasum -a 256` output into name -> lowercase hex.
func ParseSums(b []byte) (map[string]string, error) {
	out := map[string]string{}
	sc := bufio.NewScanner(bytes.NewReader(b))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		f := strings.Fields(line)
		if len(f) != 2 {
			return nil, fmt.Errorf("bad SHA256SUMS line %q", line)
		}
		name := strings.TrimPrefix(f[1], "*")
		sum := strings.ToLower(f[0])
		if len(sum) != 64 {
			return nil, fmt.Errorf("bad SHA-256 for %s", name)
		}
		if _, err := hex.DecodeString(sum); err != nil || strings.ContainsAny(name, `/\`) || name == "" || name == ".." {
			return nil, fmt.Errorf("bad SHA256SUMS entry %q", line)
		}
		out[name] = sum
	}
	return out, sc.Err()
}

// VerifySums checks the signature over the SHA256SUMS bytes.
func VerifySums(pub ed25519.PublicKey, sums, sig []byte) error {
	if len(pub) != ed25519.PublicKeySize {
		return errors.New("no valid release public key")
	}
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(string(sig)))
	if err != nil || len(raw) != ed25519.SignatureSize {
		return errors.New("bad signature file")
	}
	if !ed25519.Verify(pub, sums, raw) {
		return errors.New("signature of SHA256SUMS does not match the release key")
	}
	return nil
}

// Sign returns the contents of SHA256SUMS.sig for sums.
func Sign(priv ed25519.PrivateKey, sums []byte) []byte {
	return []byte(base64.StdEncoding.EncodeToString(ed25519.Sign(priv, sums)) + "\n")
}

// LoadPrivateKey reads a key written by GenerateKey (hex of the 64-byte key).
func LoadPrivateKey(path string) (ed25519.PrivateKey, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	raw, err := hex.DecodeString(strings.TrimSpace(string(b)))
	if err != nil || len(raw) != ed25519.PrivateKeySize {
		return nil, errors.New("not a Rymesh release signing key")
	}
	return ed25519.PrivateKey(raw), nil
}

// GenerateKey writes a new private key (mode 0600, never overwriting) and
// returns the public key in hex.
func GenerateKey(path string) (string, error) {
	pub, priv, err := ed25519.GenerateKey(nil)
	if err != nil {
		return "", err
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return "", err
	}
	_, werr := f.WriteString(hex.EncodeToString(priv) + "\n")
	if cerr := f.Close(); werr == nil {
		werr = cerr
	}
	if werr != nil {
		return "", werr
	}
	return hex.EncodeToString(pub), nil
}

// HashFile returns the SHA-256 (hex) of a file.
func HashFile(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
