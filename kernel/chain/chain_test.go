package chain

import (
	"bytes"
	"encoding/binary"
	"errors"
	"math/big"
	"os"
	"testing"
)

func load(t testing.TB, name string) []byte {
	b, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// Real headers: every block's bits must equal what our difficulty rule computes.
func TestRealMainnetHeaders(t *testing.T) {
	c := New(false)
	raw := load(t, "main_979001_980000.bin")
	// Feed in uneven chunks, with overlap.
	r, err := c.AddHeaders(979001, raw[:300*80], 0)
	if err != nil || r.Added != 300 {
		t.Fatal(err, r)
	}
	r, err = c.AddHeaders(979201, raw[200*80:], 0)
	if err != nil || r.Added != 700 || r.TipHeight != 980000 || r.Reorg {
		t.Fatal(err, r)
	}
	// Block 980000 as reported by a public explorer.
	if c.TipHash() != "0000000000000000162e5b78716cb942078cb55963bd2f52c9b9b709f54e516c" {
		t.Fatal(c.TipHash())
	}
	root, _ := c.MerkleRoot(980000)
	for i, j := 0, 31; i < j; i, j = i+1, j-1 {
		root[i], root[j] = root[j], root[i]
	}
	if hex(root) != "f1feaa174fcb583f949ecaa3ed77aef02ad320899af1f4ffb2df311e2d21fdd2" {
		t.Fatal(hex(root))
	}
	back, err := Load(c.Serialize())
	if err != nil || back.TipHeight() != 980000 || back.TipHash() != c.TipHash() {
		t.Fatal(err)
	}
}

func hex(b []byte) string {
	const d = "0123456789abcdef"
	out := make([]byte, 0, len(b)*2)
	for _, x := range b {
		out = append(out, d[x>>4], d[x&15])
	}
	return string(out)
}

func TestRealTestnetHeaders(t *testing.T) {
	c := New(true)
	r, err := c.AddHeaders(1773001, load(t, "test_1773001_1774000.bin"), 0)
	if err != nil || r.Added != 1000 {
		t.Fatal(err, r)
	}
}

func TestRejectsTampering(t *testing.T) {
	raw := load(t, "main_979001_980000.bin")[:50*80]
	mutate := func(i int, f func(h []byte)) []byte {
		b := append([]byte(nil), raw...)
		f(b[i*80 : (i+1)*80])
		return b
	}
	cases := map[string]struct {
		data []byte
		want error
	}{
		"nonce":      {mutate(10, func(h []byte) { h[76] ^= 1 }), ErrPoW},
		"merkleroot": {mutate(10, func(h []byte) { h[40] ^= 1 }), ErrPoW},
		"prev":       {mutate(10, func(h []byte) { h[5] ^= 1 }), ErrDisconnect},
		"truncated":  {raw[:79], ErrFormat},
	}
	for name, tc := range cases {
		c := New(false)
		if _, err := c.AddHeaders(979001, tc.data, 0); !errors.Is(err, tc.want) {
			t.Errorf("%s: got %v want %v", name, err, tc.want)
		}
		if c.TipHeight() != CheckpointHeightMain {
			t.Errorf("%s: chain changed after a rejected batch", name)
		}
	}
	c := New(false)
	if _, err := c.AddHeaders(979003, raw, 0); !errors.Is(err, ErrDisconnect) {
		t.Error("gap accepted", err)
	}
	if _, err := c.AddHeaders(979001, raw, 1); !errors.Is(err, ErrTime) {
		t.Error("future timestamp accepted", err)
	}
	// Rewriting the checkpoint itself is refused.
	cp := append([]byte(nil), checkpointMain[len(checkpointMain)-80:]...)
	cp[76] ^= 1
	if _, err := c.AddHeaders(979000, cp, 0); !errors.Is(err, ErrCheckpoint) {
		t.Error("checkpoint rewrite accepted", err)
	}
}

// fakeFork builds n linked headers on top of our header at index parent,
// with the bits the consensus rule requires but no real proof of work.
func fakeFork(c *Chain, parent, n int) []byte {
	v := &view{c: c, keep: parent + 1}
	sum := c.work[parent]
	for i := 0; i < n; i++ {
		prev := v.at(v.count() - 1)
		h := make([]byte, 80)
		ph := hashOf(prev)
		copy(h[4:36], ph[:])
		h[36] = byte(i + 1)
		ts := timeOf(prev) + 600
		binary.LittleEndian.PutUint32(h[68:], uint32(ts))
		bits := v.requiredBits(v.count()-1, ts)
		binary.LittleEndian.PutUint32(h[72:], bits)
		sum = new(big.Int).Add(sum, blockWork(bits))
		v.extra = append(v.extra, h...)
		v.work = append(v.work, sum)
	}
	return v.extra
}

func TestForkChoice(t *testing.T) {
	real := load(t, "main_979001_980000.bin")
	c := New(false)
	if _, err := c.AddHeaders(979001, real[:20*80], 0); err != nil {
		t.Fatal(err)
	}
	tipBefore := c.TipHash()
	parent := c.count() - 1 - 10 // fork off 10 blocks below the tip
	short, long := fakeFork(c, parent, 3), fakeFork(c, parent, 15)

	// Without real proof of work the fork is rejected outright.
	if _, err := c.AddHeaders(979011, short, 0); !errors.Is(err, ErrPoW) {
		t.Fatal("fork without PoW accepted", err)
	}
	skipHashCheckForTest = true
	defer func() { skipHashCheckForTest = false }()

	// With the hash check out of the way, wrong difficulty bits are still refused.
	easy := append([]byte(nil), short...)
	binary.LittleEndian.PutUint32(easy[72:], 0x1d00ffff)
	if _, err := c.AddHeaders(979011, easy, 0); !errors.Is(err, ErrBits) {
		t.Fatal("wrong bits accepted", err)
	}
	r, err := c.AddHeaders(979011, short, 0)
	if err != nil || !r.WeakerFork || r.Reorg || c.TipHash() != tipBefore {
		t.Fatal("weaker fork changed the chain", err, r)
	}
	r, err = c.AddHeaders(979011, long, 0)
	if err != nil || !r.Reorg || r.ReorgDepth != 10 || r.TipHeight != 979025 {
		t.Fatal("stronger fork not adopted", err, r)
	}
	// The real chain, being longer still, takes over again.
	r, err = c.AddHeaders(979001, real, 0)
	if err != nil || !r.Reorg || r.ReorgDepth != 15 || c.TipHeight() != 980000 {
		t.Fatal("real chain did not win back", err, r)
	}
	if !bytes.Equal(c.at(c.count()-1), real[len(real)-80:]) {
		t.Fatal("did not end on the real chain")
	}
}

func BenchmarkYearOfHeaders(b *testing.B) {
	raw := load(b, "main_979001_980000.bin")
	for i := 0; i < b.N; i++ {
		c := New(false)
		if _, err := c.AddHeaders(979001, raw, 0); err != nil {
			b.Fatal(err)
		}
	}
}
