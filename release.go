package console

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"rymesh/internal/update"
)

// releaseKeyPath is where the maintainer's signing key lives, outside the
// repository.
func releaseKeyPath() string {
	if p := os.Getenv("RYMESH_RELEASE_KEY"); p != "" {
		return p
	}
	h, _ := os.UserHomeDir()
	return filepath.Join(h, ".config", "rymesh", "release-signing.key")
}

// releaseMain is the maintainers' tool (`make release` uses it):
//
//	rymesh release keygen [--key PATH]        new key; prints the public key only
//	rymesh release sign [--key PATH] SUMSFILE writes SUMSFILE.sig
//	rymesh release verify SUMSFILE            checks SUMSFILE.sig with the embedded key
//
// English only: it is not part of the user interface.
func releaseMain(args []string) int {
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "usage: rymesh release keygen|sign|verify")
		return 2
	}
	fset := flag.NewFlagSet("release "+args[0], flag.ContinueOnError)
	key := fset.String("key", releaseKeyPath(), "private key file (env RYMESH_RELEASE_KEY)")
	if err := fset.Parse(args[1:]); err != nil {
		return 2
	}
	switch args[0] {
	case "keygen":
		pub, err := update.GenerateKey(*key)
		if err != nil {
			fmt.Fprintln(os.Stderr, "keygen:", err)
			return 1
		}
		fmt.Println("public key (put it in internal/update/sums.go):", pub)
		return 0
	case "sign", "verify":
		if fset.NArg() != 1 {
			fmt.Fprintln(os.Stderr, "usage: rymesh release", args[0], "SHA256SUMS")
			return 2
		}
		sums, err := os.ReadFile(fset.Arg(0))
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
		if args[0] == "sign" {
			priv, err := update.LoadPrivateKey(*key)
			if err != nil {
				fmt.Fprintln(os.Stderr, "signing key:", err)
				return 1
			}
			if _, err := update.ParseSums(sums); err != nil {
				fmt.Fprintln(os.Stderr, err)
				return 1
			}
			sig := update.Sign(priv, sums)
			// The key must match the one compiled in, or nodes would reject the release.
			if err := update.VerifySums(update.PublicKey(), sums, sig); err != nil {
				fmt.Fprintln(os.Stderr, "this key does not match the public key embedded in the program:", err)
				return 1
			}
			if err := os.WriteFile(fset.Arg(0)+".sig", sig, 0o644); err != nil {
				fmt.Fprintln(os.Stderr, err)
				return 1
			}
			fmt.Println("signed", fset.Arg(0))
			return 0
		}
		sig, err := os.ReadFile(fset.Arg(0) + ".sig")
		if err == nil {
			err = update.VerifySums(update.PublicKey(), sums, sig)
		}
		if err != nil {
			fmt.Fprintln(os.Stderr, "verify:", err)
			return 1
		}
		fmt.Println("signature ok")
		return 0
	}
	fmt.Fprintln(os.Stderr, "usage: rymesh release keygen|sign|verify")
	return 2
}
