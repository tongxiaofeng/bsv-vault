package wallet

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"

	"github.com/bsv-blockchain/go-sdk/chainhash"
	ec "github.com/bsv-blockchain/go-sdk/primitives/ec"
	"github.com/bsv-blockchain/go-sdk/script"
	"github.com/bsv-blockchain/go-sdk/script/interpreter"
	"github.com/bsv-blockchain/go-sdk/transaction"
	sighash "github.com/bsv-blockchain/go-sdk/transaction/sighash"
	"github.com/bsv-blockchain/go-sdk/transaction/template/p2pkh"
)

// Reject is a refusal to sign. Code is stable so the app can localise it.
type Reject struct {
	Code   string
	Detail string
}

func (r *Reject) Error() string { return "wallet: " + r.Code + ": " + r.Detail }

func reject(code, format string, a ...any) *Reject {
	return &Reject{code, fmt.Sprintf(format, a...)}
}

// Reject codes.
const (
	RejectFormat        = "bad_format"
	RejectNetwork       = "wrong_network"
	RejectWallet        = "wrong_wallet"
	RejectMissingSource = "missing_source"
	RejectSource        = "source_mismatch"
	RejectNotOurs       = "input_not_ours"
	RejectMixedAccounts = "mixed_accounts"
	RejectScript        = "unknown_script"
	RejectAmounts       = "bad_amounts"
	RejectFeeLimit      = "fee_over_limit"
	RejectFeeConfirm    = "fee_needs_confirmation"
)

const (
	maxInputs      = 2000
	maxOutputs     = 2000
	maxSatoshis    = 21_000_000 * 100_000_000
	signedInputAdd = 107 // unlocking script bytes added per P2PKH input
)

// Policy is the cold wallet's own fee policy (PRD S3, C11).
type Policy struct {
	ConfirmFeeSats uint64 // fee above this needs a second confirmation
	ConfirmFeeRate uint64 // sat/kB above this needs a second confirmation
	HardFeeSats    uint64 // fee above this is refused outright; 0 = no cold-side cap
}

// DefaultPolicy is used when the app has not been configured otherwise.
var DefaultPolicy = Policy{ConfirmFeeSats: 50_000, ConfirmFeeRate: 1_000, HardFeeSats: 10_000_000}

// ReviewInput is one coin being spent.
type ReviewInput struct {
	Txid    string `json:"txid"`
	Vout    uint32 `json:"vout"`
	Sats    uint64 `json:"sats"`
	Address string `json:"address"`
	Path    string `json:"path"`
}

// ReviewOutput is one output. Kind is "change" only when the cold side
// derived the key itself and it matched; everything else is "external".
type ReviewOutput struct {
	Index       int    `json:"index"`
	Address     string `json:"address"`
	Sats        uint64 `json:"sats"`
	Kind        string `json:"kind"`
	Path        string `json:"path,omitempty"`
	FalseChange bool   `json:"falseChange,omitempty"` // claimed as change but is not ours
}

// Review is everything the cold screen must show before signing (PRD C9).
type Review struct {
	ReqID           string         `json:"reqId"`
	ReqHash         string         `json:"reqHash"`
	Account         uint32         `json:"account"`
	Coin            uint32         `json:"coin"` // BIP44 coin type the inputs are derived under
	Inputs          []ReviewInput  `json:"inputs"`
	Outputs         []ReviewOutput `json:"outputs"`
	InputTotal      uint64         `json:"inputTotal"`
	ExternalTotal   uint64         `json:"externalTotal"`
	ChangeTotal     uint64         `json:"changeTotal"`
	Fee             uint64         `json:"fee"`
	FeeRate         uint64         `json:"feeRate"` // sat/kB of the estimated signed size
	SignedSize      int            `json:"signedSize"`
	MaxFee          uint64         `json:"maxFee"`
	LockTime        uint32         `json:"lockTime"`
	NeedsFeeConfirm bool           `json:"needsFeeConfirm"`
	Warnings        []string       `json:"warnings"`
}

type checkedRequest struct {
	req     *SignRequest
	tx      *transaction.Transaction
	sources []*transaction.Transaction // per input
	review  *Review
}

func parseTxStrict(raw []byte) (*transaction.Transaction, error) {
	if len(raw) < 10 {
		return nil, ErrMessage
	}
	tx, err := transaction.NewTransactionFromBytes(raw)
	if err != nil || !bytes.Equal(tx.Bytes(), raw) {
		return nil, ErrMessage
	}
	return tx, nil
}

func p2pkhHash(s *script.Script) []byte {
	if s == nil || len(*s) != 25 || !s.IsP2PKH() {
		return nil
	}
	h, err := s.PublicKeyHash()
	if err != nil || len(h) != 20 {
		return nil
	}
	return h
}

// check validates a sign request against this seed and builds the review.
func (s *Seed) check(network int, data []byte, policy Policy) (*checkedRequest, error) {
	var req SignRequest
	if err := decode(data, &req); err != nil || checkHeader(req.V, req.Network, req.FP) != nil || len(req.ReqID) != 16 {
		return nil, reject(RejectFormat, "the request could not be read")
	}
	if int(req.Network) != network {
		return nil, reject(RejectNetwork, "the request is for the other network")
	}
	if !bytes.Equal(req.FP, s.fp[:]) {
		return nil, reject(RejectWallet, "the request is for a different wallet (fingerprint %x)", req.FP)
	}
	tx, err := parseTxStrict(req.Tx)
	if err != nil {
		return nil, reject(RejectFormat, "the transaction could not be read")
	}
	if len(tx.Inputs) == 0 || len(tx.Inputs) > maxInputs || len(tx.Outputs) == 0 || len(tx.Outputs) > maxOutputs ||
		len(req.InputPaths) != len(tx.Inputs) || len(req.Sources) > len(tx.Inputs) || len(req.Changes) > len(tx.Outputs) {
		return nil, reject(RejectFormat, "input, output and path counts do not agree")
	}
	// Index source transactions by the hash of the bytes we were given.
	sources := map[chainhash.Hash]*transaction.Transaction{}
	for _, raw := range req.Sources {
		st, err := parseTxStrict(raw)
		if err != nil {
			return nil, reject(RejectSource, "a source transaction could not be read")
		}
		sources[chainhash.DoubleHashH(raw)] = st
	}
	hash := sha256.Sum256(data)
	rv := &Review{
		ReqID: hex.EncodeToString(req.ReqID), ReqHash: hex.EncodeToString(hash[:]),
		MaxFee: req.MaxFee, LockTime: tx.LockTime, Warnings: []string{},
	}
	cr := &checkedRequest{req: &req, tx: tx, review: rv}
	seen := map[string]bool{}
	account := uint32(0)
	for i, in := range tx.Inputs {
		if in.UnlockingScript != nil && len(*in.UnlockingScript) != 0 {
			return nil, reject(RejectFormat, "input %d is already signed", i)
		}
		key := fmt.Sprintf("%s:%d", in.SourceTXID, in.SourceTxOutIndex)
		if seen[key] {
			return nil, reject(RejectFormat, "input %d spends the same coin twice", i)
		}
		seen[key] = true
		src := sources[*in.SourceTXID]
		if src == nil {
			return nil, reject(RejectMissingSource, "the source transaction of input %d is missing", i)
		}
		if int(in.SourceTxOutIndex) >= len(src.Outputs) {
			return nil, reject(RejectSource, "input %d refers to an output that does not exist", i)
		}
		out := src.Outputs[in.SourceTxOutIndex]
		acct, _, _, err := SplitPath(req.InputPaths[i])
		if err != nil {
			return nil, reject(RejectNotOurs, "input %d has an invalid derivation path", i)
		}
		if i == 0 {
			account = acct
		} else if acct != account {
			return nil, reject(RejectMixedAccounts, "inputs come from more than one account")
		}
		pkh, err := s.pubKeyHash(req.InputPaths[i])
		if err != nil {
			return nil, err
		}
		if !bytes.Equal(p2pkhHash(out.LockingScript), pkh) {
			return nil, reject(RejectNotOurs, "input %d is not a coin of this account at %s", i, PathString(req.InputPaths[i]))
		}
		if out.Satoshis > maxSatoshis {
			return nil, reject(RejectAmounts, "input %d has an impossible amount", i)
		}
		addr, _ := addressFromHash(pkh, network)
		rv.Inputs = append(rv.Inputs, ReviewInput{in.SourceTXID.String(), in.SourceTxOutIndex, out.Satoshis, addr, PathString(req.InputPaths[i])})
		rv.InputTotal += out.Satoshis
		cr.sources = append(cr.sources, src)
	}
	rv.Account = account
	rv.Coin = s.coin
	claims := map[uint32][]uint32{}
	for _, c := range req.Changes {
		if int(c.Index) >= len(tx.Outputs) || claims[c.Index] != nil {
			return nil, reject(RejectFormat, "change references are inconsistent")
		}
		claims[c.Index] = c.Path
	}
	var outTotal uint64
	for i, out := range tx.Outputs {
		pkh := p2pkhHash(out.LockingScript)
		if pkh == nil {
			return nil, reject(RejectScript, "output %d is not a standard pay-to-address output", i)
		}
		if out.Satoshis == 0 || out.Satoshis > maxSatoshis {
			return nil, reject(RejectAmounts, "output %d has an invalid amount", i)
		}
		addr, _ := addressFromHash(pkh, network)
		ro := ReviewOutput{Index: i, Address: addr, Sats: out.Satoshis, Kind: "external"}
		if path := claims[uint32(i)]; path != nil {
			acct, _, _, err := SplitPath(path)
			var mine []byte
			if err == nil && acct == account {
				if mine, err = s.pubKeyHash(path); err != nil {
					return nil, err
				}
			}
			if mine != nil && bytes.Equal(mine, pkh) {
				ro.Kind, ro.Path = "change", PathString(path)
			} else {
				ro.FalseChange = true
				rv.Warnings = append(rv.Warnings, "false_change")
			}
		}
		if ro.Kind == "change" {
			rv.ChangeTotal += out.Satoshis
		} else {
			rv.ExternalTotal += out.Satoshis
		}
		outTotal += out.Satoshis
		rv.Outputs = append(rv.Outputs, ro)
	}
	if outTotal > rv.InputTotal {
		return nil, reject(RejectAmounts, "outputs exceed inputs")
	}
	rv.Fee = rv.InputTotal - outTotal
	rv.SignedSize = len(req.Tx) + signedInputAdd*len(tx.Inputs)
	rv.FeeRate = rv.Fee * 1000 / uint64(rv.SignedSize)
	if rv.Fee > req.MaxFee {
		return nil, reject(RejectFeeLimit, "fee %d sat is above the limit stated in the request (%d sat)", rv.Fee, req.MaxFee)
	}
	if policy.HardFeeSats > 0 && rv.Fee > policy.HardFeeSats {
		return nil, reject(RejectFeeLimit, "fee %d sat is above this device's limit (%d sat)", rv.Fee, policy.HardFeeSats)
	}
	rv.NeedsFeeConfirm = rv.Fee > policy.ConfirmFeeSats || rv.FeeRate > policy.ConfirmFeeRate
	if rv.NeedsFeeConfirm {
		rv.Warnings = append(rv.Warnings, "high_fee")
	}
	if tx.LockTime != 0 {
		rv.Warnings = append(rv.Warnings, "locktime")
	}
	if tx.Version != 1 && tx.Version != 2 {
		rv.Warnings = append(rv.Warnings, "tx_version")
	}
	return cr, nil
}

// ReviewRequest validates a sign request and returns what to show the user.
// A *Reject error means the request must not be signed.
func (s *Seed) ReviewRequest(network int, data []byte, policy Policy) (*Review, error) {
	cr, err := s.check(network, data, policy)
	if err != nil {
		return nil, err
	}
	return cr.review, nil
}

// Sign re-validates the request and signs every input with
// SIGHASH_ALL|FORKID and RFC 6979 nonces. feeConfirmed must be true when the
// review said NeedsFeeConfirm. It returns the encoded SignResult.
func (s *Seed) Sign(network int, data []byte, policy Policy, feeConfirmed bool) ([]byte, *Review, error) {
	cr, err := s.check(network, data, policy)
	if err != nil {
		return nil, nil, err
	}
	if cr.review.NeedsFeeConfirm && !feeConfirmed {
		return nil, nil, reject(RejectFeeConfirm, "the fee is unusually high and was not confirmed")
	}
	flag := sighash.AllForkID
	var keys []*ec.PrivateKey
	defer func() {
		for _, k := range keys {
			zeroKey(k)
		}
	}()
	tx := cr.tx
	for i, in := range tx.Inputs {
		priv, err := s.privateKey(cr.req.InputPaths[i])
		if err != nil {
			return nil, nil, err
		}
		keys = append(keys, priv)
		in.SourceTransaction = cr.sources[i]
		if in.UnlockingScriptTemplate, err = p2pkh.Unlock(priv, &flag); err != nil {
			return nil, nil, err
		}
	}
	if err := tx.Sign(); err != nil {
		return nil, nil, err
	}
	for _, in := range tx.Inputs {
		in.UnlockingScriptTemplate = nil
	}
	if err := verifyScripts(tx, cr.sources); err != nil {
		return nil, nil, err
	}
	hash, _ := hex.DecodeString(cr.review.ReqHash)
	res := SignResult{V: Version, Network: cr.req.Network, FP: cr.req.FP, ReqID: cr.req.ReqID, ReqHash: hash, Tx: tx.Bytes()}
	return encode(&res), cr.review, nil
}

// verifyScripts runs the script interpreter on every input and insists on
// the one signature form this wallet produces.
func verifyScripts(tx *transaction.Transaction, sources []*transaction.Transaction) error {
	for i, in := range tx.Inputs {
		prev := sources[i].Outputs[in.SourceTxOutIndex]
		if in.UnlockingScript == nil {
			return fmt.Errorf("wallet: input %d is not signed", i)
		}
		chunks, err := script.DecodeScript(*in.UnlockingScript)
		if err != nil || len(chunks) != 2 || len(chunks[0].Data) < 9 || len(chunks[1].Data) != 33 ||
			chunks[0].Data[len(chunks[0].Data)-1] != byte(sighash.AllForkID) {
			return fmt.Errorf("wallet: input %d does not carry a SIGHASH_ALL|FORKID signature", i)
		}
		if err := interpreter.NewEngine().Execute(
			interpreter.WithTx(tx, i, prev),
			interpreter.WithForkID(),
			interpreter.WithAfterGenesis(),
		); err != nil {
			return fmt.Errorf("wallet: signature of input %d is not valid: %w", i, err)
		}
	}
	return nil
}

// AddressCheckResult is the outcome of re-deriving an address on the cold side.
type AddressCheckResult struct {
	Match    bool   `json:"match"`
	Claimed  string `json:"claimed"`
	Derived  string `json:"derived"`
	Path     string `json:"path"`
	Account  uint32 `json:"account"`
	Chain    uint32 `json:"chain"`
	Index    uint32 `json:"index"`
	IsChange bool   `json:"isChange"`
}

// CheckAddress re-derives the address named in an AddressCheck message (PRD C7).
func (s *Seed) CheckAddress(network int, data []byte) (*AddressCheckResult, error) {
	var m AddressCheck
	if err := decode(data, &m); err != nil || checkHeader(m.V, m.Network, m.FP) != nil {
		return nil, reject(RejectFormat, "the message could not be read")
	}
	if int(m.Network) != network {
		return nil, reject(RejectNetwork, "the address is for the other network")
	}
	if !bytes.Equal(m.FP, s.fp[:]) {
		return nil, reject(RejectWallet, "the address belongs to a different wallet (fingerprint %x)", m.FP)
	}
	account, chain, index, err := SplitPath(m.Path)
	if err != nil {
		return nil, reject(RejectFormat, "invalid derivation path")
	}
	// Derived along the path as sent, so an address under another coin type is
	// refused instead of being compared with the wrong key.
	pkh, err := s.pubKeyHash(m.Path)
	if err != nil {
		return nil, reject(RejectWallet, "the address is on a derivation path this wallet does not use (%s)", PathString(m.Path))
	}
	derived, err := addressFromHash(pkh, network)
	if err != nil {
		return nil, err
	}
	return &AddressCheckResult{derived == m.Address, m.Address, derived, PathString(m.Path), account, chain, index, chain == 1}, nil
}

// ExportAccount builds the AccountExport message for m/44'/236'/account'.
func (s *Seed) ExportAccount(network int, account uint32, name string) ([]byte, error) {
	xpub, err := s.AccountXpub(network, account)
	if err != nil {
		return nil, err
	}
	if len(name) > 64 {
		return nil, ErrMessage
	}
	return encode(&AccountExport{Version, uint(network), s.Fingerprint(), AccountPathCoin(s.coin, account), xpub, name}), nil
}

// ExportPathProbe builds the PathProbe message: account 0 under every candidate
// coin type, whatever coin type this seed was opened with.
func (s *Seed) ExportPathProbe(network int) ([]byte, error) {
	m := PathProbe{V: Version, Network: uint(network), FP: s.Fingerprint()}
	for _, coin := range ProbeCoins {
		xpub, err := s.accountXpub(network, coin, 0)
		if err != nil {
			return nil, err
		}
		m.Accounts = append(m.Accounts, ProbedAccount{AccountPathCoin(coin, 0), xpub})
	}
	return encode(&m), nil
}
