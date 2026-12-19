// Package chain keeps a block header chain from a built-in checkpoint and
// validates every added header the way a BSV node does: linkage, proof of
// work, the cw-144 difficulty rule (bitcoin-sv src/pow.cpp,
// GetNextCashWorkRequired) and timestamps.
package chain

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"encoding/binary"
	"errors"
	"fmt"
	"math/big"
	"sort"
)

const (
	HeaderSize    = 80
	contextLen    = 147 // headers needed before a height to compute its bits
	targetSpacing = 600
	maxFutureSecs = 2 * 60 * 60
)

//go:embed checkpoint_main.bin
var checkpointMain []byte

//go:embed checkpoint_test.bin
var checkpointTest []byte

// Checkpoint heights: the last header in each embedded file.
const (
	CheckpointHeightMain = 979000
	CheckpointHeightTest = 1773000
)

var (
	powLimit, _ = new(big.Int).SetString("00000000ffffffffffffffffffffffffffffffffffffffffffffffffffffffff", 16)
	two256      = new(big.Int).Lsh(big.NewInt(1), 256)

	ErrFormat      = errors.New("chain: malformed header data")
	ErrDisconnect  = errors.New("chain: headers do not connect to the known chain")
	ErrCheckpoint  = errors.New("chain: headers conflict with the built-in checkpoint")
	ErrPoW         = errors.New("chain: header hash does not meet its target")
	ErrBits        = errors.New("chain: difficulty bits do not match the consensus rule")
	ErrTime        = errors.New("chain: header timestamp out of range")
	ErrUnknownHigh = errors.New("chain: no header at that height")
)

// Chain is the best header chain known to this device.
type Chain struct {
	testnet    bool
	base       uint32     // height of headers[0]
	checkpoint uint32     // heights <= checkpoint are fixed
	headers    []byte     // concatenated 80-byte headers
	work       []*big.Int // cumulative work, work[i] covers headers[0..i]
	history    []byte     // optional: every header from height 0 to the checkpoint
}

// New returns a chain holding only the built-in checkpoint.
func New(testnet bool) *Chain {
	data, cp := checkpointMain, uint32(CheckpointHeightMain)
	if testnet {
		data, cp = checkpointTest, CheckpointHeightTest
	}
	c := &Chain{testnet: testnet, base: cp - contextLen + 1, checkpoint: cp}
	c.setHeaders(append([]byte(nil), data...))
	return c
}

func (c *Chain) setHeaders(h []byte) {
	c.headers = h
	c.work = make([]*big.Int, 0, len(h)/HeaderSize)
	sum := new(big.Int)
	for i := 0; i < len(h); i += HeaderSize {
		sum = new(big.Int).Add(sum, blockWork(bitsOf(h[i:])))
		c.work = append(c.work, sum)
	}
}

func (c *Chain) count() int        { return len(c.headers) / HeaderSize }
func (c *Chain) at(i int) []byte   { return c.headers[i*HeaderSize : (i+1)*HeaderSize] }
func bitsOf(h []byte) uint32       { return binary.LittleEndian.Uint32(h[72:76]) }
func timeOf(h []byte) int64        { return int64(binary.LittleEndian.Uint32(h[68:72])) }
func prevOf(h []byte) []byte       { return h[4:36] }
func merkleRootOf(h []byte) []byte { return h[36:68] }

func hashOf(h []byte) [32]byte {
	a := sha256.Sum256(h[:HeaderSize])
	return sha256.Sum256(a[:])
}

// TipHeight is the height of the best known header.
func (c *Chain) TipHeight() uint32 { return c.base + uint32(c.count()) - 1 }

// CheckpointHeight is the height below which this chain cannot verify anything.
func (c *Chain) CheckpointHeight() uint32 { return c.checkpoint }

// Testnet reports which network the chain is for.
func (c *Chain) Testnet() bool { return c.testnet }

// TipHash returns the tip block hash in display (big-endian hex) order.
func (c *Chain) TipHash() string { return displayHash(hashOf(c.at(c.count() - 1))) }

func displayHash(h [32]byte) string {
	for i, j := 0, 31; i < j; i, j = i+1, j-1 {
		h[i], h[j] = h[j], h[i]
	}
	return fmt.Sprintf("%x", h[:])
}

// MerkleRoot returns the merkle root (internal byte order) at a height.
func (c *Chain) MerkleRoot(height uint32) ([]byte, error) {
	if height < c.base && uint64(height+1)*HeaderSize <= uint64(len(c.history)) {
		return append([]byte(nil), merkleRootOf(c.history[int(height)*HeaderSize:])...), nil
	}
	if height < c.base || height > c.TipHeight() {
		return nil, ErrUnknownHigh
	}
	return append([]byte(nil), merkleRootOf(c.at(int(height-c.base)))...), nil
}

func compactToTarget(bits uint32) (t *big.Int, negative, overflow bool) {
	size := bits >> 24
	word := bits & 0x007fffff
	t = new(big.Int)
	if size <= 3 {
		t.SetUint64(uint64(word >> (8 * (3 - size))))
	} else {
		t.SetUint64(uint64(word))
		t.Lsh(t, uint(8*(size-3)))
	}
	negative = word != 0 && bits&0x00800000 != 0
	overflow = word != 0 && (size > 34 || (word > 0xff && size > 33) || (word > 0xffff && size > 32))
	return
}

func targetToCompact(t *big.Int) uint32 {
	size := uint32((t.BitLen() + 7) / 8)
	var word uint32
	if size <= 3 {
		word = uint32(t.Uint64() << (8 * (3 - size)))
	} else {
		word = uint32(new(big.Int).Rsh(t, uint(8*(size-3))).Uint64())
	}
	if word&0x00800000 != 0 {
		word >>= 8
		size++
	}
	return word | size<<24
}

func blockWork(bits uint32) *big.Int {
	t, neg, over := compactToTarget(bits)
	if neg || over || t.Sign() == 0 {
		return new(big.Int)
	}
	// 2^256 / (target+1)
	return new(big.Int).Div(two256, new(big.Int).Add(t, big.NewInt(1)))
}

// view is a candidate chain: our headers up to keep, then extra.
type view struct {
	c     *Chain
	keep  int // number of our headers retained
	extra []byte
	work  []*big.Int // cumulative work for extra, continuing from c.work[keep-1]
}

func (v *view) count() int { return v.keep + len(v.extra)/HeaderSize }
func (v *view) at(i int) []byte {
	if i < v.keep {
		return v.c.at(i)
	}
	i -= v.keep
	return v.extra[i*HeaderSize : (i+1)*HeaderSize]
}
func (v *view) cumWork(i int) *big.Int {
	if i < v.keep {
		return v.c.work[i]
	}
	return v.work[i-v.keep]
}

// suitable is GetSuitableBlock: the median-by-time of i, i-1, i-2.
func (v *view) suitable(i int) int {
	b := [3]int{i - 2, i - 1, i}
	t := func(k int) int64 { return timeOf(v.at(b[k])) }
	if t(0) > t(2) {
		b[0], b[2] = b[2], b[0]
	}
	if t(0) > t(1) {
		b[0], b[1] = b[1], b[0]
	}
	if t(1) > t(2) {
		b[1], b[2] = b[2], b[1]
	}
	return b[1]
}

// requiredBits is GetNextCashWorkRequired for the header that follows index prev.
func (v *view) requiredBits(prev int, newTime int64) uint32 {
	limit := targetToCompact(powLimit)
	if v.c.testnet && newTime > timeOf(v.at(prev))+2*targetSpacing {
		return limit
	}
	last := v.suitable(prev)
	first := v.suitable(prev - 144)
	work := new(big.Int).Sub(v.cumWork(last), v.cumWork(first))
	work.Mul(work, big.NewInt(targetSpacing))
	span := timeOf(v.at(last)) - timeOf(v.at(first))
	if span > 288*targetSpacing {
		span = 288 * targetSpacing
	} else if span < 72*targetSpacing {
		span = 72 * targetSpacing
	}
	work.Div(work, big.NewInt(span))
	if work.Sign() <= 0 {
		return limit
	}
	target := new(big.Int).Sub(two256, work)
	target.Div(target, work)
	if target.Cmp(powLimit) > 0 {
		return limit
	}
	return targetToCompact(target)
}

func (v *view) medianTimePast(i int) int64 {
	var ts []int64
	for k := i; k >= 0 && k > i-11; k-- {
		ts = append(ts, timeOf(v.at(k)))
	}
	sort.Slice(ts, func(a, b int) bool { return ts[a] < ts[b] })
	return ts[len(ts)/2]
}

// AddResult describes what AddHeaders did.
type AddResult struct {
	Added      int    // headers appended to the best chain
	TipHeight  uint32 // tip after the call
	Reorg      bool   // the best chain was replaced from a fork point
	ReorgDepth int    // number of our headers that were replaced
	WeakerFork bool   // a valid fork with less work was offered and ignored
}

// AddHeaders validates raw headers starting at startHeight and extends or
// reorganises the chain. now is the device clock (Unix seconds), or 0 to skip
// the future-timestamp check. On any error the chain is unchanged.
func (c *Chain) AddHeaders(startHeight uint32, raw []byte, now int64) (*AddResult, error) {
	if len(raw) == 0 || len(raw)%HeaderSize != 0 {
		return nil, ErrFormat
	}
	if startHeight < c.base+1 || startHeight > c.TipHeight()+1 {
		return nil, ErrDisconnect
	}
	idx := int(startHeight - c.base)
	// Skip the part we already have.
	for len(raw) > 0 && idx < c.count() && bytes.Equal(raw[:HeaderSize], c.at(idx)) {
		raw = raw[HeaderSize:]
		idx++
	}
	res := &AddResult{TipHeight: c.TipHeight()}
	if len(raw) == 0 {
		return res, nil
	}
	if c.base+uint32(idx) <= c.checkpoint {
		return nil, ErrCheckpoint
	}
	v := &view{c: c, keep: idx, extra: raw}
	sum := c.work[idx-1]
	for i := idx; i < v.count(); i++ {
		h := v.at(i)
		prevHash := hashOf(v.at(i - 1))
		if !bytes.Equal(prevOf(h), prevHash[:]) {
			return nil, ErrDisconnect
		}
		bits := bitsOf(h)
		target, neg, over := compactToTarget(bits)
		if neg || over || target.Sign() == 0 || target.Cmp(powLimit) > 0 {
			return nil, ErrPoW
		}
		hash := hashOf(h)
		for a, b := 0, 31; a < b; a, b = a+1, b-1 {
			hash[a], hash[b] = hash[b], hash[a]
		}
		if !skipHashCheckForTest && new(big.Int).SetBytes(hash[:]).Cmp(target) > 0 {
			return nil, ErrPoW
		}
		if bits != v.requiredBits(i-1, timeOf(h)) {
			return nil, fmt.Errorf("%w (height %d)", ErrBits, c.base+uint32(i))
		}
		if timeOf(h) <= v.medianTimePast(i-1) || (now > 0 && timeOf(h) > now+maxFutureSecs) {
			return nil, fmt.Errorf("%w (height %d)", ErrTime, c.base+uint32(i))
		}
		sum = new(big.Int).Add(sum, blockWork(bits))
		v.work = append(v.work, sum)
	}
	if idx < c.count() { // fork: keep the chain with more accumulated work
		if sum.Cmp(c.work[c.count()-1]) <= 0 {
			res.WeakerFork = true
			return res, nil
		}
		res.Reorg, res.ReorgDepth = true, c.count()-idx
	}
	c.headers = append(c.headers[:idx*HeaderSize:idx*HeaderSize], raw...)
	c.work = append(c.work[:idx:idx], v.work...)
	res.Added = len(raw) / HeaderSize
	res.TipHeight = c.TipHeight()
	return res, nil
}

// skipHashCheckForTest lets tests build forks without mining. Never set outside tests.
var skipHashCheckForTest = false

const magic = "BSVH1"

// Serialize returns the chain for local storage.
func (c *Chain) Serialize() []byte {
	out := make([]byte, 0, len(magic)+5+len(c.headers))
	out = append(out, magic...)
	if c.testnet {
		out = append(out, 1)
	} else {
		out = append(out, 0)
	}
	out = binary.BigEndian.AppendUint32(out, c.base)
	return append(out, c.headers...)
}

// Load restores a serialized chain. It re-checks linkage and that the stored
// chain starts from a checkpoint this build knows; full validation was done
// when the headers were added.
func Load(data []byte) (*Chain, error) {
	n := len(magic) + 5
	if len(data) < n+contextLen*HeaderSize || string(data[:len(magic)]) != magic || (len(data)-n)%HeaderSize != 0 {
		return nil, ErrFormat
	}
	fresh := New(data[len(magic)] == 1)
	base := binary.BigEndian.Uint32(data[len(magic)+1:])
	h := data[n:]
	if base != fresh.base || !bytes.Equal(h[:len(fresh.headers)], fresh.headers) {
		return nil, ErrCheckpoint
	}
	for i := HeaderSize; i < len(h); i += HeaderSize {
		prev := hashOf(h[i-HeaderSize:])
		if !bytes.Equal(prevOf(h[i:]), prev[:]) {
			return nil, ErrDisconnect
		}
	}
	fresh.setHeaders(append([]byte(nil), h...))
	return fresh, nil
}
