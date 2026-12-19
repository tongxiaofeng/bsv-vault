package wallet

import (
	"bytes"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/bsv-blockchain/go-sdk/chainhash"
	"github.com/bsv-blockchain/go-sdk/transaction"

	"bsv.money/vault/kernel/chain"
)

// Reject codes specific to deposit verification.
const (
	RejectHeaders = "bad_headers"
	RejectProof   = "bad_proof"
)

// VerifiedCoin is one output that the cold side has proven to be in a block
// of its own header chain.
type VerifiedCoin struct {
	Txid          string `json:"txid"`
	Vout          int    `json:"vout"`
	Sats          uint64 `json:"sats"`
	Address       string `json:"address"`
	Path          string `json:"path"`
	Height        uint32 `json:"height"`
	Confirmations uint32 `json:"confirmations"`
	Status        string `json:"status"` // "confirmed" or "pending" (below the threshold)
}

// DepositResult is the outcome of processing one Deposit message.
type DepositResult struct {
	HeadersAdded int            `json:"headersAdded"`
	TipHeight    uint32         `json:"tipHeight"`
	TipHash      string         `json:"tipHash"`
	Reorg        bool           `json:"reorg"`
	ReorgDepth   int            `json:"reorgDepth"`
	WeakerFork   bool           `json:"weakerFork"`
	Coins        []VerifiedCoin `json:"coins"`
}

// proveInBlock checks a merkle path for rawTx against the header chain and
// returns the txid and block height. The txid is computed from the bytes.
func proveInBlock(c *chain.Chain, rawTx, bump []byte) (*transaction.Transaction, *chainhash.Hash, uint32, error) {
	// A 64-byte "transaction" could be an inner merkle node in disguise.
	if len(rawTx) <= 64 {
		return nil, nil, 0, errors.New("transaction too short")
	}
	tx, err := parseTxStrict(rawTx)
	if err != nil {
		return nil, nil, 0, errors.New("transaction could not be read")
	}
	if len(bump) > 64*1024 {
		return nil, nil, 0, errors.New("merkle path too large")
	}
	mp, err := transaction.NewMerklePathFromBinary(bump)
	if err != nil {
		return nil, nil, 0, errors.New("merkle path could not be read")
	}
	txid := chainhash.DoubleHashH(rawTx)
	root, err := mp.ComputeRoot(&txid)
	if err != nil {
		return nil, nil, 0, errors.New("merkle path does not contain the transaction")
	}
	want, err := c.MerkleRoot(mp.BlockHeight)
	if err != nil {
		return nil, nil, 0, fmt.Errorf("no header for block %d on this device; sync headers first", mp.BlockHeight)
	}
	if !bytes.Equal(root[:], want) {
		return nil, nil, 0, fmt.Errorf("merkle root does not match block %d", mp.BlockHeight)
	}
	return tx, &txid, mp.BlockHeight, nil
}

// VerifyDeposit applies the headers in a Deposit message to the chain, then
// proves each transaction against it and lists the outputs that pay the
// stated address of this wallet (PRD C20, C21). now is the device clock.
func (s *Seed) VerifyDeposit(network int, c *chain.Chain, data []byte, minConfirmations uint32, now int64) (*DepositResult, error) {
	var m Deposit
	if err := decode(data, &m); err != nil || checkHeader(m.V, m.Network, m.FP) != nil {
		return nil, reject(RejectFormat, "the message could not be read")
	}
	if int(m.Network) != network || c.Testnet() != (network == Testnet) {
		return nil, reject(RejectNetwork, "the message is for the other network")
	}
	if !bytes.Equal(m.FP, s.fp[:]) {
		return nil, reject(RejectWallet, "the message is for a different wallet (fingerprint %x)", m.FP)
	}
	res := &DepositResult{Coins: []VerifiedCoin{}}
	if len(m.Headers) > 0 {
		r, err := c.AddHeaders(m.StartHeight, m.Headers, now)
		if err != nil {
			return nil, reject(RejectHeaders, "%v", err)
		}
		res.HeadersAdded, res.Reorg, res.ReorgDepth, res.WeakerFork = r.Added, r.Reorg, r.ReorgDepth, r.WeakerFork
	}
	res.TipHeight, res.TipHash = c.TipHeight(), c.TipHash()
	for i, p := range m.Proofs {
		if _, _, _, err := SplitPath(p.Path); err != nil {
			return nil, reject(RejectFormat, "payment %d has an invalid derivation path", i)
		}
		tx, txid, height, err := proveInBlock(c, p.Tx, p.Bump)
		if err != nil {
			return nil, reject(RejectProof, "payment %d: %v", i, err)
		}
		pkh, err := s.pubKeyHash(p.Path)
		if err != nil {
			return nil, err
		}
		addr, _ := addressFromHash(pkh, network)
		conf := res.TipHeight - height + 1
		status := "confirmed"
		if conf < minConfirmations {
			status = "pending"
		}
		found := false
		for vout, o := range tx.Outputs {
			if bytes.Equal(p2pkhHash(o.LockingScript), pkh) {
				found = true
				res.Coins = append(res.Coins, VerifiedCoin{txid.String(), vout, o.Satoshis, addr, PathString(p.Path), height, conf, status})
			}
		}
		if !found {
			return nil, reject(RejectProof, "payment %d does not pay %s (%s)", i, addr, PathString(p.Path))
		}
	}
	return res, nil
}

// ProofInput is one payment for BuildDeposit.
type ProofInput struct {
	RawTx string `json:"rawTx"`
	Bump  string `json:"bump"`
	Chain uint32 `json:"chain"`
	Index uint32 `json:"index"`
}

// BuildDeposit builds a Deposit message from headers (concatenated 80-byte
// records starting at startHeight) and payments to verify (PRD H19).
func BuildDeposit(network int, fingerprint string, coin, account, startHeight uint32, headers []byte, proofs []ProofInput) ([]byte, error) {
	fp, err := parseFP(fingerprint)
	if err != nil {
		return nil, err
	}
	if !ValidCoin(coin) {
		return nil, ErrCoin
	}
	if len(headers)%chain.HeaderSize != 0 || (len(headers) == 0 && len(proofs) == 0) {
		return nil, ErrMessage
	}
	m := Deposit{V: Version, Network: uint(network), FP: fp, StartHeight: startHeight, Headers: headers}
	for i, p := range proofs {
		tx, err1 := hex.DecodeString(p.RawTx)
		bump, err2 := hex.DecodeString(p.Bump)
		if err1 != nil || err2 != nil {
			return nil, fmt.Errorf("wallet: payment %d is not valid hex", i)
		}
		m.Proofs = append(m.Proofs, DepositProof{tx, bump, FullPathCoin(coin, account, p.Chain, p.Index)})
	}
	out := encode(&m)
	if len(out) > 1<<20 {
		return nil, errors.New("wallet: the message is larger than 1 MB; send fewer headers at a time")
	}
	return out, nil
}

// ProvenTx is a mined transaction extracted from BEEF.
type ProvenTx struct {
	Txid       string `json:"txid"`
	RawTx      string `json:"rawTx"`
	Bump       string `json:"bump"`
	Height     uint32 `json:"height"`
	MerkleRoot string `json:"merkleRoot"` // display order, to compare with a header service
}

// ParseBEEF extracts the subject transaction of a BEEF (BRC-62/95) along
// with its merkle path and the root that path commits to (PRD H4, H5). The
// caller compares MerkleRoot with a trusted header at Height.
func ParseBEEF(beef []byte) (*ProvenTx, error) {
	tx, err := transaction.NewTransactionFromBEEF(beef)
	if err != nil {
		return nil, fmt.Errorf("wallet: invalid BEEF: %w", err)
	}
	if tx.MerklePath == nil {
		return nil, errors.New("wallet: the transaction in this BEEF is not mined yet")
	}
	raw := tx.Bytes()
	txid := chainhash.DoubleHashH(raw)
	root, err := tx.MerklePath.ComputeRoot(&txid)
	if err != nil {
		return nil, fmt.Errorf("wallet: invalid merkle path: %w", err)
	}
	return &ProvenTx{txid.String(), hex.EncodeToString(raw), hex.EncodeToString(tx.MerklePath.Bytes()), tx.MerklePath.BlockHeight, root.String()}, nil
}
