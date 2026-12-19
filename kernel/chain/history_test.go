package chain

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

const historyFile = "../../Resources/headers_main.bin"

func reversedHex(b []byte) string {
	out := make([]byte, len(b))
	for i := range b {
		out[i] = b[len(b)-1-i]
	}
	return fmt.Sprintf("%x", out)
}

func TestHistory(t *testing.T) {
	data, err := os.ReadFile(historyFile)
	if err != nil {
		t.Skip("no header history; run scripts/fetch-headers.sh")
	}
	sum, err := VerifyHistory(data)
	if err != nil {
		t.Fatal(err)
	}
	if sum != HistoryMainSHA256 {
		t.Fatalf("digest %s is not the pinned one", sum)
	}

	c := New(false)
	if _, err := c.MerkleRoot(0); err == nil {
		t.Fatal("height 0 answered without history")
	}
	if err := c.AttachHistory(historyFile); err != nil {
		t.Fatal(err)
	}
	if c.EarliestHeight() != 0 {
		t.Fatal("earliest height should be 0")
	}
	// Genesis block and block 170 (the first block with a payment transaction).
	for height, want := range map[uint32]string{
		0:   "4a5e1e4baab89f3a32518a88c31bc87f618f76673e2cc77ab2127b7afdeda33b",
		170: "7dac2c5666815c17a3b36427de37bb9d2e2c5ccec3f8633eb91a4205cb4c10ff",
	} {
		root, err := c.MerkleRoot(height)
		if err != nil || reversedHex(root) != want {
			t.Fatalf("merkle root at %d: %x %v", height, root, err)
		}
	}
	// The history and the validated chain agree where they overlap.
	fresh := New(false)
	a, _ := c.MerkleRoot(CheckpointHeightMain)
	b, _ := fresh.MerkleRoot(CheckpointHeightMain)
	if string(a) != string(b) {
		t.Fatal("history and checkpoint disagree")
	}

	if err := New(true).AttachHistory(historyFile); err != ErrHistoryNetwork {
		t.Fatalf("testnet accepted the mainnet history: %v", err)
	}
	// One flipped byte in an old header must be refused, both by the digest and by the checks.
	bad := append([]byte(nil), data...)
	bad[100000*HeaderSize+40] ^= 1
	if _, err := VerifyHistory(bad); err == nil {
		t.Fatal("damaged history verified")
	}
	p := filepath.Join(t.TempDir(), "bad.bin")
	if err := os.WriteFile(p, bad, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := New(false).AttachHistory(p); err != ErrHistory {
		t.Fatalf("damaged history attached: %v", err)
	}
	if err := New(false).AttachHistory(p + ".missing"); err != ErrHistory {
		t.Fatalf("missing history attached: %v", err)
	}
}
