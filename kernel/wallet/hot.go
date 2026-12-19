package wallet

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"

	"github.com/bsv-blockchain/go-sdk/script"
	"github.com/bsv-blockchain/go-sdk/transaction"
	"github.com/bsv-blockchain/go-sdk/transaction/template/p2pkh"
)

// ImportedAccount is what the hot wallet stores about an account.
type ImportedAccount struct {
	Network      int    `json:"network"`
	Fingerprint  string `json:"fingerprint"`
	Account      uint32 `json:"account"`
	Coin         uint32 `json:"coin"`
	Path         string `json:"path"`
	Xpub         string `json:"xpub"`
	Name         string `json:"name"`
	FirstAddress string `json:"firstAddress"`
}

// ImportAccount parses an AccountExport message (PRD H1).
func ImportAccount(data []byte) (*ImportedAccount, error) {
	var m AccountExport
	if err := decode(data, &m); err != nil || checkHeader(m.V, m.Network, m.FP) != nil || len(m.Name) > 64 {
		return nil, ErrMessage
	}
	return importAccount(int(m.Network), m.FP, m.Path, m.Xpub, m.Name)
}

func importAccount(network int, fp []byte, path []uint32, xpub, name string) (*ImportedAccount, error) {
	coin, account, err := checkAccountPath(path)
	if err != nil {
		return nil, err
	}
	acct, err := OpenAccount(xpub, network)
	if err != nil {
		return nil, err
	}
	first, err := acct.Address(0, 0)
	if err != nil {
		return nil, err
	}
	return &ImportedAccount{network, hex.EncodeToString(fp), account, coin, PathString(path), xpub, name, first}, nil
}

// ImportPathProbe parses a PathProbe message into one candidate account per coin type.
func ImportPathProbe(data []byte) ([]*ImportedAccount, error) {
	var m PathProbe
	if err := decode(data, &m); err != nil || checkHeader(m.V, m.Network, m.FP) != nil || len(m.Accounts) == 0 || len(m.Accounts) > 8 {
		return nil, ErrMessage
	}
	var out []*ImportedAccount
	for _, a := range m.Accounts {
		acct, err := importAccount(int(m.Network), m.FP, a.Path, a.Xpub, "")
		if err != nil {
			return nil, err
		}
		out = append(out, acct)
	}
	return out, nil
}

func parseFP(fp string) ([]byte, error) {
	b, err := hex.DecodeString(fp)
	if err != nil || len(b) != 4 {
		return nil, errors.New("wallet: fingerprint must be 8 hex characters")
	}
	return b, nil
}

// BuildAddressCheck builds the message that asks the cold side to confirm an address (PRD H3).
func BuildAddressCheck(network int, fingerprint, xpub string, coin, account, chain, index uint32) ([]byte, error) {
	fp, err := parseFP(fingerprint)
	if err != nil {
		return nil, err
	}
	if !ValidCoin(coin) {
		return nil, ErrCoin
	}
	acct, err := OpenAccount(xpub, network)
	if err != nil {
		return nil, err
	}
	addr, err := acct.Address(chain, index)
	if err != nil {
		return nil, err
	}
	return encode(&AddressCheck{Version, uint(network), fp, FullPathCoin(coin, account, chain, index), addr}), nil
}

// SpendInput names one coin to spend and where its key sits below the account.
type SpendInput struct {
	RawTx string `json:"rawTx"` // complete source transaction, hex
	Vout  uint32 `json:"vout"`
	Chain uint32 `json:"chain"`
	Index uint32 `json:"index"`
}

// Payment is one external output.
type Payment struct {
	Address string `json:"address"`
	Sats    uint64 `json:"sats"`
}

// SpendParams describes a transaction for BuildSignRequest (PRD H8).
type SpendParams struct {
	Network     int          `json:"network"`
	Fingerprint string       `json:"fingerprint"`
	Xpub        string       `json:"xpub"`
	Account     uint32       `json:"account"`
	Coin        *uint32      `json:"coin"` // BIP44 coin type of the account; absent means 236
	Inputs      []SpendInput `json:"inputs"`
	Payments    []Payment    `json:"payments"`
	SendAll     bool         `json:"sendAll"`     // the single payment receives everything minus the fee
	ChangeIndex uint32       `json:"changeIndex"` // fresh index on the internal chain
	FeeRate     uint64       `json:"feeRate"`     // sat/kB
	MaxFee      uint64       `json:"maxFee"`      // 0 = twice the computed fee, at least 1000 sat
}

// BuiltRequest is the result of BuildSignRequest.
type BuiltRequest struct {
	Message    []byte `json:"-"`
	ReqID      string `json:"reqId"`
	ReqHash    string `json:"reqHash"`
	Fee        uint64 `json:"fee"`
	Change     uint64 `json:"change"`
	ChangeAddr string `json:"changeAddress"`
	InputTotal uint64 `json:"inputTotal"`
	SignedSize int    `json:"signedSize"`
}

func feeFor(size int, rate uint64) uint64 {
	fee := (uint64(size)*rate + 999) / 1000
	if fee == 0 {
		fee = 1
	}
	return fee
}

// BuildSignRequest constructs the unsigned transaction and the SignRequest
// message. Change always goes to a fresh internal address, never back to an
// input address (PRD P5).
func BuildSignRequest(p *SpendParams) (*BuiltRequest, error) {
	fp, err := parseFP(p.Fingerprint)
	if err != nil {
		return nil, err
	}
	acct, err := OpenAccount(p.Xpub, p.Network)
	if err != nil {
		return nil, err
	}
	coinType := uint32(CoinType)
	if p.Coin != nil {
		coinType = *p.Coin
	}
	if !ValidCoin(coinType) {
		return nil, ErrCoin
	}
	if len(p.Inputs) == 0 || len(p.Inputs) > maxInputs || len(p.Payments) == 0 || len(p.Payments) >= maxOutputs {
		return nil, errors.New("wallet: a transaction needs inputs and at least one payment")
	}
	if p.SendAll && len(p.Payments) != 1 {
		return nil, errors.New("wallet: send-all takes exactly one payment")
	}
	tx := transaction.NewTransaction()
	req := SignRequest{V: Version, Network: uint(p.Network), FP: fp, ReqID: make([]byte, 16)}
	if _, err := rand.Read(req.ReqID); err != nil {
		return nil, err
	}
	out := &BuiltRequest{}
	seenSrc := map[string]bool{}
	seenCoin := map[string]bool{}
	for i, in := range p.Inputs {
		raw, err := hex.DecodeString(in.RawTx)
		if err != nil {
			return nil, fmt.Errorf("wallet: input %d: source transaction is not hex", i)
		}
		src, err := parseTxStrict(raw)
		if err != nil || int(in.Vout) >= len(src.Outputs) {
			return nil, fmt.Errorf("wallet: input %d: source transaction is invalid", i)
		}
		pkh, err := acct.pubKeyHash(in.Chain, in.Index)
		if err != nil {
			return nil, err
		}
		o := src.Outputs[in.Vout]
		if !bytes.Equal(p2pkhHash(o.LockingScript), pkh) {
			return nil, fmt.Errorf("wallet: input %d does not pay to this account at %d/%d", i, in.Chain, in.Index)
		}
		txid := src.TxID()
		coin := fmt.Sprintf("%s:%d", txid, in.Vout)
		if seenCoin[coin] {
			return nil, fmt.Errorf("wallet: input %d is listed twice", i)
		}
		seenCoin[coin] = true
		tx.AddInput(&transaction.TransactionInput{SourceTXID: txid, SourceTxOutIndex: in.Vout, SequenceNumber: 0xffffffff, UnlockingScript: &script.Script{}})
		if !seenSrc[txid.String()] {
			seenSrc[txid.String()] = true
			req.Sources = append(req.Sources, raw)
		}
		req.InputPaths = append(req.InputPaths, FullPathCoin(coinType, p.Account, in.Chain, in.Index))
		out.InputTotal += o.Satoshis
	}
	var payTotal uint64
	for i, pay := range p.Payments {
		pkh, err := decodeAddress(pay.Address, p.Network)
		if err != nil {
			return nil, err
		}
		if !p.SendAll && (pay.Sats == 0 || pay.Sats > maxSatoshis) {
			return nil, fmt.Errorf("wallet: payment %d has an invalid amount", i)
		}
		addr, _ := script.NewAddressFromPublicKeyHash(pkh, p.Network == Mainnet)
		lock, err := p2pkh.Lock(addr)
		if err != nil {
			return nil, err
		}
		tx.AddOutput(&transaction.TransactionOutput{Satoshis: pay.Sats, LockingScript: lock})
		payTotal += pay.Sats
	}
	const outSize = 34
	base := len(tx.Bytes()) + signedInputAdd*len(tx.Inputs)
	switch {
	case p.SendAll:
		out.Fee = feeFor(base, p.FeeRate)
		if out.InputTotal <= out.Fee {
			return nil, errors.New("wallet: the selected coins do not cover the fee")
		}
		tx.Outputs[0].Satoshis = out.InputTotal - out.Fee
	default:
		feeNoChange, feeChange := feeFor(base, p.FeeRate), feeFor(base+outSize, p.FeeRate)
		if out.InputTotal < payTotal+feeNoChange {
			return nil, fmt.Errorf("wallet: insufficient funds: have %d sat, need %d sat", out.InputTotal, payTotal+feeNoChange)
		}
		if out.InputTotal > payTotal+feeChange {
			out.Fee, out.Change = feeChange, out.InputTotal-payTotal-feeChange
			pkh, err := acct.pubKeyHash(1, p.ChangeIndex)
			if err != nil {
				return nil, err
			}
			for _, path := range req.InputPaths {
				if path[3] == 1 && path[4] == p.ChangeIndex {
					return nil, errors.New("wallet: change must not go back to an input address")
				}
			}
			addr, _ := script.NewAddressFromPublicKeyHash(pkh, p.Network == Mainnet)
			lock, err := p2pkh.Lock(addr)
			if err != nil {
				return nil, err
			}
			out.ChangeAddr = addr.AddressString
			req.Changes = []ChangeRef{{uint32(len(tx.Outputs)), FullPathCoin(coinType, p.Account, 1, p.ChangeIndex)}}
			tx.AddOutput(&transaction.TransactionOutput{Satoshis: out.Change, LockingScript: lock})
		} else {
			out.Fee = out.InputTotal - payTotal // the remainder is too small for a change output
		}
	}
	req.Tx = tx.Bytes()
	req.MaxFee = p.MaxFee
	if req.MaxFee == 0 {
		req.MaxFee = max(out.Fee*2, 1000)
	}
	if out.Fee > req.MaxFee {
		return nil, fmt.Errorf("wallet: fee %d sat is above the stated limit %d sat", out.Fee, req.MaxFee)
	}
	out.Message = encode(&req)
	if len(out.Message) > 1<<20 {
		return nil, errors.New("wallet: the request is larger than 1 MB; split the transaction")
	}
	h := sha256.Sum256(out.Message)
	out.ReqID, out.ReqHash = hex.EncodeToString(req.ReqID), hex.EncodeToString(h[:])
	out.SignedSize = len(req.Tx) + signedInputAdd*len(tx.Inputs)
	return out, nil
}

// VerifiedTx is a signed transaction that is safe to broadcast.
type VerifiedTx struct {
	RawTx string `json:"rawTx"`
	Txid  string `json:"txid"`
}

// VerifySignResult checks that a SignResult answers exactly this request,
// that the transaction is byte-for-byte the requested one apart from the
// signatures, and that every signature is valid (PRD H9, Q6).
func VerifySignResult(request, result []byte) (*VerifiedTx, error) {
	var req SignRequest
	var res SignResult
	if decode(request, &req) != nil || decode(result, &res) != nil || checkHeader(res.V, res.Network, res.FP) != nil {
		return nil, ErrMessage
	}
	h := sha256.Sum256(request)
	if !bytes.Equal(res.ReqID, req.ReqID) || !bytes.Equal(res.ReqHash, h[:]) || res.Network != req.Network || !bytes.Equal(res.FP, req.FP) {
		return nil, errors.New("wallet: this signature belongs to a different request")
	}
	signed, err := parseTxStrict(res.Tx)
	if err != nil {
		return nil, ErrMessage
	}
	stripped := signed.Clone()
	for _, in := range stripped.Inputs {
		in.UnlockingScript = &script.Script{}
	}
	if !bytes.Equal(stripped.Bytes(), req.Tx) {
		return nil, errors.New("wallet: the signed transaction differs from the one requested")
	}
	byID := map[string]*transaction.Transaction{}
	for _, raw := range req.Sources {
		st, err := parseTxStrict(raw)
		if err != nil {
			return nil, ErrMessage
		}
		byID[st.TxID().String()] = st
	}
	sources := make([]*transaction.Transaction, len(signed.Inputs))
	for i, in := range signed.Inputs {
		st := byID[in.SourceTXID.String()]
		if st == nil || int(in.SourceTxOutIndex) >= len(st.Outputs) {
			return nil, ErrMessage
		}
		sources[i] = st
	}
	if err := verifyScripts(signed, sources); err != nil {
		return nil, err
	}
	return &VerifiedTx{hex.EncodeToString(res.Tx), signed.TxID().String()}, nil
}

// TxOutputInfo describes one output of a transaction.
type TxOutputInfo struct {
	Vout    int    `json:"vout"`
	Sats    uint64 `json:"sats"`
	Address string `json:"address"` // empty when not P2PKH
	Script  string `json:"script"`
}

// TxInfo is a parsed transaction for the hot wallet's own bookkeeping.
type TxInfo struct {
	Txid    string         `json:"txid"`
	Size    int            `json:"size"`
	Outputs []TxOutputInfo `json:"outputs"`
	Spends  []string       `json:"spends"` // txid:vout of every input
}

// InspectTx parses a raw transaction and recomputes its txid from the bytes.
func InspectTx(raw []byte, network int) (*TxInfo, error) {
	tx, err := parseTxStrict(raw)
	if err != nil {
		return nil, err
	}
	info := &TxInfo{Txid: tx.TxID().String(), Size: len(raw)}
	for i, o := range tx.Outputs {
		oi := TxOutputInfo{Vout: i, Sats: o.Satoshis, Script: hex.EncodeToString(*o.LockingScript)}
		if pkh := p2pkhHash(o.LockingScript); pkh != nil {
			oi.Address, _ = addressFromHash(pkh, network)
		}
		info.Outputs = append(info.Outputs, oi)
	}
	for _, in := range tx.Inputs {
		info.Spends = append(info.Spends, fmt.Sprintf("%s:%d", in.SourceTXID, in.SourceTxOutIndex))
	}
	return info, nil
}
