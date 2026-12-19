package wallet

import (
	"encoding/hex"
	"encoding/json"
	"os"
	"testing"
)

// TestDumpInteropFixture writes the unsigned request used for the ts-sdk
// cross-check when INTEROP_OUT is set.
func TestDumpInteropFixture(t *testing.T) {
	out := os.Getenv("INTEROP_OUT")
	if out == "" {
		t.Skip()
	}
	f := newFixture(t)
	built, err := BuildSignRequest(f.params)
	if err != nil {
		t.Fatal(err)
	}
	var req SignRequest
	_ = decode(built.Message, &req)
	res, _, err := f.seed.Sign(Mainnet, built.Message, DefaultPolicy, false)
	if err != nil {
		t.Fatal(err)
	}
	var sr SignResult
	_ = decode(res, &sr)
	var sources, paths []string
	for _, s := range req.Sources {
		sources = append(sources, hex.EncodeToString(s))
	}
	for _, p := range req.InputPaths {
		paths = append(paths, PathString(p))
	}
	b, _ := json.MarshalIndent(map[string]any{
		"mnemonic": vecMnemonic, "passphrase": "pass", "unsignedTx": hex.EncodeToString(req.Tx),
		"sources": sources, "paths": paths, "goSignedTx": hex.EncodeToString(sr.Tx),
		"xpub": f.acct.Xpub, "fingerprint": f.acct.Fingerprint, "firstAddress": f.acct.FirstAddress,
	}, "", " ")
	_ = os.WriteFile(out, b, 0o644)
}
