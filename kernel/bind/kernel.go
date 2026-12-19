// Package kernel is the gomobile-facing API shared by the cold and hot apps.
// Structured results cross the boundary as JSON strings; private keys never
// cross it at all.
package kernel

import (
	"encoding/hex"
	"encoding/json"
	"errors"
	"strconv"
	"strings"

	"github.com/bsv-blockchain/go-sdk/compat/bip39"

	"bsv.money/vault/kernel/chain"
	"bsv.money/vault/kernel/ur"
	"bsv.money/vault/kernel/wallet"
)

// KernelVersion identifies the kernel build shown on the cold wallet's
// version screen (PRD C19).
const KernelVersion = "0.1.0"

// Networks.
const (
	Mainnet = wallet.Mainnet
	Testnet = wallet.Testnet
)

// UR type names for the message kinds.
const (
	URAccount     = wallet.URAccount
	URAddress     = wallet.URAddress
	URSignRequest = wallet.URSignRequest
	URSignature   = wallet.URSignature
	URDeposit     = wallet.URDeposit
	URPaths       = wallet.URPaths
)

// wrap turns a wallet.Reject into "REJECT:<code>:<detail>" so the app can
// pick a localised message by code.
func wrap(err error) error {
	var r *wallet.Reject
	if errors.As(err, &r) {
		return errors.New("REJECT:" + r.Code + ":" + r.Detail)
	}
	return err
}

func toJSON(v any, err error) (string, error) {
	if err != nil {
		return "", wrap(err)
	}
	b, err := json.Marshal(v)
	return string(b), err
}

func u32(v int) (uint32, error) {
	if v < 0 || v > 0x7fffffff {
		return 0, errors.New("kernel: number out of range")
	}
	return uint32(v), nil
}

// ---- Transport ----

// UREncoder turns one message into QR strings.
type UREncoder struct{ e *ur.Encoder }

// NewUREncoder creates an encoder; maxFragmentLen is the payload bytes per frame.
func NewUREncoder(urType string, message []byte, maxFragmentLen int) (*UREncoder, error) {
	e, err := ur.NewEncoder(urType, message, maxFragmentLen)
	if err != nil {
		return nil, err
	}
	return &UREncoder{e}, nil
}

func (e *UREncoder) IsSinglePart() bool { return e.e.IsSinglePart() }
func (e *UREncoder) FragmentCount() int { return e.e.FragmentCount() }
func (e *UREncoder) NextPart() string   { return e.e.NextPart() }

// URDecoder reassembles one message from scanned QR strings.
//
// The zero value is ready to use. There is deliberately no NewURDecoder: gomobile
// would turn a no-argument constructor into a nullable Objective-C init, which
// conflicts with NSObject's nonnull init and fails device builds.
type URDecoder struct{ d ur.Decoder }

// Receive feeds one scanned string; an error means the frame was ignored.
func (d *URDecoder) Receive(part string) error { return d.d.Receive(part) }
func (d *URDecoder) IsComplete() bool          { return d.d.IsComplete() }
func (d *URDecoder) Progress() float64         { return d.d.Progress() }
func (d *URDecoder) Type() string              { return d.d.Type() }
func (d *URDecoder) Message() []byte           { return d.d.Message() }

// ---- Seed handling (cold) ----

// MnemonicFromEntropy returns the BIP39 words, space separated: 24 for the 32
// bytes of system randomness a new wallet is made from. The entropy is used as
// given; nothing is mixed into it.
func MnemonicFromEntropy(entropy []byte) (string, error) { return wallet.NewMnemonic(entropy) }

// EntropyFromMnemonic validates a BIP39 phrase of 12, 15, 18, 21 or 24 words
// and returns the entropy to store.
func EntropyFromMnemonic(words string) ([]byte, error) { return wallet.EntropyFromMnemonic(words) }

// MnemonicProblem classifies a phrase for the import screen: "" valid BIP39,
// "electrum" an Electrum / ElectrumSV seed, "count" wrong number of words,
// "invalid" wrong word or checksum.
func MnemonicProblem(words string) string {
	_, err := wallet.EntropyFromMnemonic(words)
	switch {
	case err == nil:
		return ""
	case errors.Is(err, wallet.ErrElectrum):
		return "electrum"
	case errors.Is(err, wallet.ErrWordCount):
		return "count"
	}
	return "invalid"
}

// ProbeCoinTypes lists the BIP44 coin types offered for an imported phrase, comma separated, ours first.
func ProbeCoinTypes() string {
	parts := make([]string, len(wallet.ProbeCoins))
	for i, c := range wallet.ProbeCoins {
		parts[i] = strconv.Itoa(int(c))
	}
	return strings.Join(parts, ",")
}

// WordList returns the BIP39 English word list, newline separated.
func WordList() string { return strings.Join(bip39.GetWordList(), "\n") }

// Vault is an unlocked seed on the cold device. Close it when done.
type Vault struct {
	seed    *wallet.Seed
	network int
}

// OpenVault derives the master key. passphrase may be empty. coin is the BIP44
// coin type the wallet lives under: 236 for every wallet created here, 0 or
// 145 only for a phrase imported from another wallet.
func OpenVault(entropy, passphrase []byte, network, coin int) (*Vault, error) {
	if network != Mainnet && network != Testnet {
		return nil, wallet.ErrNetwork
	}
	ct, err := u32(coin)
	if err != nil {
		return nil, err
	}
	s, err := wallet.OpenSeedCoin(entropy, passphrase, ct)
	if err != nil {
		return nil, err
	}
	return &Vault{s, network}, nil
}

// Close zeroes the key material held by the vault.
func (v *Vault) Close() { v.seed.Close() }

// Fingerprint is the master key fingerprint as 8 hex characters.
func (v *Vault) Fingerprint() string { return hex.EncodeToString(v.seed.Fingerprint()) }

// CoinType is the BIP44 coin type this vault derives under.
func (v *Vault) CoinType() int { return int(v.seed.Coin()) }

// ExportPathProbe returns the bsv-paths message: account 0 under every candidate coin type.
func (v *Vault) ExportPathProbe() ([]byte, error) { return v.seed.ExportPathProbe(v.network) }

// Address derives m/44'/coin'/account'/chain/index.
func (v *Vault) Address(account, chain, index int) (string, error) {
	a, e1 := u32(account)
	c, e2 := u32(chain)
	i, e3 := u32(index)
	if err := errors.Join(e1, e2, e3); err != nil {
		return "", err
	}
	return v.seed.Address(v.network, a, c, i)
}

// ExportAccount returns the bsv-account message for one account.
func (v *Vault) ExportAccount(account int, name string) ([]byte, error) {
	a, err := u32(account)
	if err != nil {
		return nil, err
	}
	return v.seed.ExportAccount(v.network, a, name)
}

// CheckAddress re-derives the address in a bsv-address message. JSON result.
func (v *Vault) CheckAddress(message []byte) (string, error) {
	return toJSON(v.seed.CheckAddress(v.network, message))
}

func parsePolicy(policyJSON string) (wallet.Policy, error) {
	p := wallet.DefaultPolicy
	if policyJSON == "" {
		return p, nil
	}
	err := json.Unmarshal([]byte(policyJSON), &p)
	return p, err
}

// DefaultPolicy returns the built-in fee policy as JSON.
func DefaultPolicy() string {
	b, _ := json.Marshal(wallet.DefaultPolicy)
	return string(b)
}

// ReviewRequest validates a bsv-sign-request and returns the review as JSON.
func (v *Vault) ReviewRequest(message []byte, policyJSON string) (string, error) {
	p, err := parsePolicy(policyJSON)
	if err != nil {
		return "", err
	}
	return toJSON(v.seed.ReviewRequest(v.network, message, p))
}

// Sign validates again and returns the bsv-signature message.
func (v *Vault) Sign(message []byte, policyJSON string, feeConfirmed bool) ([]byte, error) {
	p, err := parsePolicy(policyJSON)
	if err != nil {
		return nil, err
	}
	out, _, err := v.seed.Sign(v.network, message, p, feeConfirmed)
	return out, wrap(err)
}

// VerifyDeposit applies headers and proves payments from a bsv-deposit message.
func (v *Vault) VerifyDeposit(c *HeaderChain, message []byte, minConfirmations int, now int64) (string, error) {
	m, err := u32(minConfirmations)
	if err != nil {
		return "", err
	}
	return toJSON(v.seed.VerifyDeposit(v.network, c.c, message, m, now))
}

// ---- Header chain (both sides) ----

// HeaderChain is a validated block header chain from the built-in checkpoint.
type HeaderChain struct{ c *chain.Chain }

func NewHeaderChain(network int) (*HeaderChain, error) {
	if network != Mainnet && network != Testnet {
		return nil, wallet.ErrNetwork
	}
	return &HeaderChain{chain.New(network == Testnet)}, nil
}

func LoadHeaderChain(data []byte) (*HeaderChain, error) {
	c, err := chain.Load(data)
	if err != nil {
		return nil, err
	}
	return &HeaderChain{c}, nil
}

func (h *HeaderChain) Serialize() []byte     { return h.c.Serialize() }
func (h *HeaderChain) TipHeight() int        { return int(h.c.TipHeight()) }
func (h *HeaderChain) TipHash() string       { return h.c.TipHash() }
func (h *HeaderChain) CheckpointHeight() int { return int(h.c.CheckpointHeight()) }

// AttachHistory loads the bundled file with every mainnet header up to the
// checkpoint. It fails unless the file matches the digest pinned in this build.
func (h *HeaderChain) AttachHistory(path string) error { return h.c.AttachHistory(path) }

// EarliestHeight is the lowest height MerkleRoot can answer for.
func (h *HeaderChain) EarliestHeight() int { return int(h.c.EarliestHeight()) }

func (h *HeaderChain) IsTestnet() bool { return h.c.Testnet() }

// AddHeaders validates and appends raw 80-byte headers. JSON result.
func (h *HeaderChain) AddHeaders(startHeight int, raw []byte, now int64) (string, error) {
	s, err := u32(startHeight)
	if err != nil {
		return "", err
	}
	return toJSON(h.c.AddHeaders(s, raw, now))
}

// MerkleRoot returns the merkle root at height in display (explorer) order.
func (h *HeaderChain) MerkleRoot(height int) (string, error) {
	ht, err := u32(height)
	if err != nil {
		return "", err
	}
	root, err := h.c.MerkleRoot(ht)
	if err != nil {
		return "", err
	}
	for i, j := 0, len(root)-1; i < j; i, j = i+1, j-1 {
		root[i], root[j] = root[j], root[i]
	}
	return hex.EncodeToString(root), nil
}

// ---- Watch-only side (hot) ----

// ImportAccount parses a bsv-account message. JSON result.
func ImportAccount(message []byte) (string, error) { return toJSON(wallet.ImportAccount(message)) }

// ImportPathProbe parses a bsv-paths message. JSON array of candidate accounts.
func ImportPathProbe(message []byte) (string, error) {
	return toJSON(wallet.ImportPathProbe(message))
}

// AccountAddress derives chain/index below an account xpub.
func AccountAddress(xpub string, network, chain, index int) (string, error) {
	c, e1 := u32(chain)
	i, e2 := u32(index)
	if err := errors.Join(e1, e2); err != nil {
		return "", err
	}
	a, err := wallet.OpenAccount(xpub, network)
	if err != nil {
		return "", err
	}
	return a.Address(c, i)
}

// BuildAddressCheck returns a bsv-address message for the cold side to confirm.
func BuildAddressCheck(network int, fingerprint, xpub string, coin, account, chain, index int) ([]byte, error) {
	ct, e0 := u32(coin)
	a, e1 := u32(account)
	c, e2 := u32(chain)
	i, e3 := u32(index)
	if err := errors.Join(e0, e1, e2, e3); err != nil {
		return nil, err
	}
	return wallet.BuildAddressCheck(network, fingerprint, xpub, ct, a, c, i)
}

// SignRequestDraft is a built bsv-sign-request plus its summary.
type SignRequestDraft struct {
	Message []byte
	Info    string // JSON: reqId, reqHash, fee, change, changeAddress, inputTotal, signedSize
}

// BuildSignRequest builds the unsigned transaction from JSON SpendParams.
func BuildSignRequest(paramsJSON string) (*SignRequestDraft, error) {
	var p wallet.SpendParams
	if err := json.Unmarshal([]byte(paramsJSON), &p); err != nil {
		return nil, err
	}
	b, err := wallet.BuildSignRequest(&p)
	if err != nil {
		return nil, err
	}
	info, _ := json.Marshal(b)
	return &SignRequestDraft{b.Message, string(info)}, nil
}

// VerifySignResult checks a bsv-signature against its request. JSON {rawTx, txid}.
func VerifySignResult(request, result []byte) (string, error) {
	return toJSON(wallet.VerifySignResult(request, result))
}

// InspectTx parses a raw transaction. JSON result.
func InspectTx(raw []byte, network int) (string, error) {
	return toJSON(wallet.InspectTx(raw, network))
}

// ParseBEEF extracts a mined transaction and its merkle path from BEEF. JSON result.
func ParseBEEF(beef []byte) (string, error) { return toJSON(wallet.ParseBEEF(beef)) }

// BuildDeposit returns a bsv-deposit message. proofsJSON is an array of
// {rawTx, bump, chain, index} and may be empty for a headers-only message.
func BuildDeposit(network int, fingerprint string, coin, account, startHeight int, headers []byte, proofsJSON string) ([]byte, error) {
	ct, e0 := u32(coin)
	a, e1 := u32(account)
	s, e2 := u32(startHeight)
	if err := errors.Join(e0, e1, e2); err != nil {
		return nil, err
	}
	var proofs []wallet.ProofInput
	if proofsJSON != "" {
		if err := json.Unmarshal([]byte(proofsJSON), &proofs); err != nil {
			return nil, err
		}
	}
	return wallet.BuildDeposit(network, fingerprint, ct, a, s, headers, proofs)
}

// IsValidAddress reports whether addr is a P2PKH address on network.
func IsValidAddress(addr string, network int) bool { return wallet.IsValidAddress(addr, network) }
