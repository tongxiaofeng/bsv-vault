package chain

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"math/big"
	"os"
	"syscall"
)

// The history file holds every mainnet header from the genesis block to the
// built-in checkpoint, 80 bytes each. It ships inside the apps so that merkle
// roots of old blocks are available offline. The file is produced by
// scripts/fetch-headers.sh and is only accepted when its SHA-256 equals
// HistoryMainSHA256, so it carries the same trust as the checkpoint itself.
const (
	HistoryMainSize   = (CheckpointHeightMain + 1) * HeaderSize
	HistoryMainSHA256 = "9d2ca4d69734a81b95fc40a31e091522be4996ab9fc5029aed53a68b2e27702f"
	genesisMainHash   = "000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f"
)

var (
	ErrHistory        = errors.New("chain: block header history file is damaged or does not belong to this build")
	ErrHistoryNetwork = errors.New("chain: there is no header history for testnet")
)

// VerifyHistory checks a candidate history: its size, the genesis block, that
// every header links to the one before it and meets its own stated target, and
// that it ends in the built-in checkpoint. It returns the SHA-256 of the data.
func VerifyHistory(data []byte) (string, error) {
	if len(data) != HistoryMainSize {
		return "", ErrHistory
	}
	tail := data[len(data)-len(checkpointMain):]
	if !bytes.Equal(tail, checkpointMain) {
		return "", ErrCheckpoint
	}
	var prev [32]byte
	for i := 0; i < len(data); i += HeaderSize {
		h := data[i : i+HeaderSize]
		if !bytes.Equal(prevOf(h), prev[:]) {
			return "", ErrDisconnect
		}
		prev = hashOf(h)
		target, negative, overflow := compactToTarget(bitsOf(h))
		if negative || overflow || target.Sign() == 0 {
			return "", ErrPoW
		}
		var be [32]byte
		for j := range prev {
			be[j] = prev[31-j]
		}
		if new(big.Int).SetBytes(be[:]).Cmp(target) > 0 {
			return "", ErrPoW
		}
		if i == 0 && displayHash(prev) != genesisMainHash {
			return "", ErrHistory
		}
	}
	sum := sha256.Sum256(data)
	return fmt.Sprintf("%x", sum[:]), nil
}

// AttachHistory maps the history file read-only and, once its digest matches
// the pinned one, lets MerkleRoot answer for every height below the checkpoint.
func (c *Chain) AttachHistory(path string) error {
	if c.testnet {
		return ErrHistoryNetwork
	}
	f, err := os.Open(path)
	if err != nil {
		return ErrHistory
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil || st.Size() != HistoryMainSize {
		return ErrHistory
	}
	data, err := syscall.Mmap(int(f.Fd()), 0, HistoryMainSize, syscall.PROT_READ, syscall.MAP_PRIVATE)
	if err != nil {
		return ErrHistory
	}
	sum := sha256.Sum256(data)
	if HistoryMainSHA256 == "" || fmt.Sprintf("%x", sum[:]) != HistoryMainSHA256 {
		_ = syscall.Munmap(data)
		return ErrHistory
	}
	c.history = data
	return nil
}

// EarliestHeight is the lowest height MerkleRoot can answer for.
func (c *Chain) EarliestHeight() uint32 {
	if c.history != nil {
		return 0
	}
	return c.base
}
