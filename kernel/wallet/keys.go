// Package wallet holds the key derivation, message formats and transaction
// logic shared by the cold and hot apps. Private keys exist only inside a Seed
// and never leave this package.
package wallet

import (
	"crypto/hmac"
	"crypto/sha512"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"

	bip32 "github.com/bsv-blockchain/go-sdk/compat/bip32"
	"github.com/bsv-blockchain/go-sdk/compat/bip39"
	ec "github.com/bsv-blockchain/go-sdk/primitives/ec"
	hash "github.com/bsv-blockchain/go-sdk/primitives/hash"
	"github.com/bsv-blockchain/go-sdk/script"
	chaincfg "github.com/bsv-blockchain/go-sdk/transaction/chaincfg"
)

const (
	Hardened = uint32(0x80000000)
	Purpose  = 44
	CoinType = 236 // decision 2: BIP44 coin type 236 on both networks; every new wallet uses it
	// Coin types other wallets used for BSV. Accepted only for a recovery phrase
	// brought in from elsewhere (PRD C4).
	CoinBTC = 0
	CoinBCH = 145

	Mainnet = 0
	Testnet = 1

	maxAccount = 1 << 20
)

var (
	ErrEntropy = errors.New("wallet: entropy must be 16, 20, 24, 28 or 32 bytes")
	ErrCoin    = errors.New("wallet: unsupported coin type in derivation path")
	ErrNetwork = errors.New("wallet: unknown network")
	ErrPath    = errors.New("wallet: derivation path is not m/44'/coin'/account'/chain/index of this wallet")
	ErrXpub    = errors.New("wallet: not an account-level extended public key for this network")
)

func netParams(network int) (*chaincfg.Params, error) {
	switch network {
	case Mainnet:
		return &chaincfg.MainNet, nil
	case Testnet:
		return &chaincfg.TestNet, nil
	}
	return nil, ErrNetwork
}

// ValidCoin reports whether coin is one of the coin types this wallet derives under.
func ValidCoin(coin uint32) bool {
	return coin == CoinType || coin == CoinBTC || coin == CoinBCH
}

// ProbeCoins lists the coin types offered when an imported phrase's path is unknown, ours first.
var ProbeCoins = []uint32{CoinType, CoinBTC, CoinBCH}

func validEntropyLen(n int) bool { return n >= 16 && n <= 32 && n%4 == 0 }

// NewMnemonic returns the BIP39 words for the entropy: 24 words for the 32
// bytes every new wallet is created from, fewer for an imported shorter phrase.
func NewMnemonic(entropy []byte) (string, error) {
	if !validEntropyLen(len(entropy)) {
		return "", ErrEntropy
	}
	return bip39.NewMnemonic(entropy)
}

var (
	ErrWordCount = errors.New("wallet: the recovery phrase must have 12, 15, 18, 21 or 24 words")
	ErrElectrum  = errors.New("wallet: this is an Electrum / ElectrumSV seed, not a BIP39 recovery phrase; it is not supported")
	ErrMnemonic  = errors.New("wallet: the recovery phrase is not valid (wrong word or checksum)")
)

// IsElectrumSeed reports whether the phrase carries Electrum's seed version
// marker (the scheme ElectrumSV wallets were created with). Such a phrase is
// stretched and derived differently from BIP39 and is not supported.
func IsElectrumSeed(mnemonic string) bool {
	normalized := strings.Join(strings.Fields(strings.ToLower(mnemonic)), " ")
	if normalized == "" {
		return false
	}
	mac := hmac.New(sha512.New, []byte("Seed version"))
	mac.Write([]byte(normalized))
	v := hex.EncodeToString(mac.Sum(nil))
	// 01 standard, 100 segwit, 101 and 102 two-factor.
	return strings.HasPrefix(v, "01") || strings.HasPrefix(v, "100") || strings.HasPrefix(v, "101") || strings.HasPrefix(v, "102")
}

// EntropyFromMnemonic validates a BIP39 mnemonic of 12 to 24 words (word list
// and checksum). A phrase that passes is taken as BIP39 even if it happens to
// look like an Electrum seed too; one that fails and looks like Electrum's is
// reported as such.
func EntropyFromMnemonic(mnemonic string) ([]byte, error) {
	words := strings.Fields(strings.ToLower(mnemonic))
	phrase := strings.Join(words, " ")
	if n := len(words); n < 12 || n > 24 || n%3 != 0 {
		if IsElectrumSeed(phrase) {
			return nil, ErrElectrum
		}
		return nil, ErrWordCount
	}
	e, err := bip39.EntropyFromMnemonic(phrase)
	if err != nil || !validEntropyLen(len(e)) {
		if IsElectrumSeed(phrase) {
			return nil, ErrElectrum
		}
		return nil, ErrMnemonic
	}
	return e, nil
}

// Seed is an unlocked wallet seed. Close it as soon as the operation is done.
type Seed struct {
	master *bip32.ExtendedKey
	fp     [4]byte
	coin   uint32
}

// OpenSeed derives the BIP32 master key from entropy and an optional BIP39
// passphrase, for a wallet on this app's own coin type.
func OpenSeed(entropy, passphrase []byte) (*Seed, error) {
	return OpenSeedCoin(entropy, passphrase, CoinType)
}

// OpenSeedCoin is OpenSeed for a wallet that lives under another coin type.
// The seed then signs and derives only below m/44'/coin'.
func OpenSeedCoin(entropy, passphrase []byte, coin uint32) (*Seed, error) {
	if !ValidCoin(coin) {
		return nil, ErrCoin
	}
	mnemonic, err := NewMnemonic(entropy)
	if err != nil {
		return nil, err
	}
	seed := bip39.NewSeed(mnemonic, string(passphrase))
	defer wipe(seed)
	master, err := bip32.NewMaster(seed, &chaincfg.MainNet)
	if err != nil {
		return nil, err
	}
	pub, err := master.ECPubKey()
	if err != nil {
		return nil, err
	}
	s := &Seed{master: master, coin: coin}
	copy(s.fp[:], hash.Hash160(pub.Compressed()))
	return s, nil
}

// Close zeroes the master key.
func (s *Seed) Close() {
	if s != nil && s.master != nil {
		s.master.Zero()
		s.master = nil
	}
}

func wipe(b []byte) {
	for i := range b {
		b[i] = 0
	}
}

// Fingerprint is the first four bytes of HASH160 of the master public key.
func (s *Seed) Fingerprint() []byte { return append([]byte(nil), s.fp[:]...) }

// Coin is the coin type this seed derives under.
func (s *Seed) Coin() uint32 { return s.coin }

// AccountPath is m/44'/236'/account'.
func AccountPath(account uint32) []uint32 { return AccountPathCoin(CoinType, account) }

// AccountPathCoin is m/44'/coin'/account'.
func AccountPathCoin(coin, account uint32) []uint32 {
	return []uint32{Purpose | Hardened, coin | Hardened, account | Hardened}
}

// FullPath is m/44'/236'/account'/chain/index.
func FullPath(account, chain, index uint32) []uint32 {
	return FullPathCoin(CoinType, account, chain, index)
}

// FullPathCoin is m/44'/coin'/account'/chain/index.
func FullPathCoin(coin, account, chain, index uint32) []uint32 {
	return append(AccountPathCoin(coin, account), chain, index)
}

func pathCoinOK(p uint32) bool { return p&Hardened != 0 && ValidCoin(p&^Hardened) }

// PathString renders a path as m/44'/236'/0'/0/5.
func PathString(path []uint32) string {
	var b strings.Builder
	b.WriteString("m")
	for _, p := range path {
		if p&Hardened != 0 {
			fmt.Fprintf(&b, "/%d'", p&^Hardened)
		} else {
			fmt.Fprintf(&b, "/%d", p)
		}
	}
	return b.String()
}

// SplitPath checks that path is a receive or change address path of this
// wallet scheme and returns its components.
func SplitPath(path []uint32) (account, chain, index uint32, err error) {
	if len(path) != 5 || path[0] != Purpose|Hardened || !pathCoinOK(path[1]) ||
		path[2]&Hardened == 0 || path[2]&^Hardened >= maxAccount ||
		path[3] > 1 || path[4]&Hardened != 0 {
		return 0, 0, 0, ErrPath
	}
	return path[2] &^ Hardened, path[3], path[4], nil
}

func checkAccountPath(path []uint32) (coin, account uint32, err error) {
	if len(path) != 3 || path[0] != Purpose|Hardened || !pathCoinOK(path[1]) ||
		path[2]&Hardened == 0 || path[2]&^Hardened >= maxAccount {
		return 0, 0, ErrPath
	}
	return path[1] &^ Hardened, path[2] &^ Hardened, nil
}

func (s *Seed) derive(path []uint32) (*bip32.ExtendedKey, error) {
	k := s.master
	for i, p := range path {
		next, err := k.Child(p)
		if i > 0 {
			k.Zero()
		}
		if err != nil {
			return nil, err
		}
		k = next
	}
	return k, nil
}

// AccountXpub returns the extended public key for m/44'/236'/account'.
func (s *Seed) AccountXpub(network int, account uint32) (string, error) {
	return s.accountXpub(network, s.coin, account)
}

func (s *Seed) accountXpub(network int, coin, account uint32) (string, error) {
	params, err := netParams(network)
	if err != nil {
		return "", err
	}
	if account >= maxAccount || !ValidCoin(coin) {
		return "", ErrPath
	}
	k, err := s.derive(AccountPathCoin(coin, account))
	if err != nil {
		return "", err
	}
	defer k.Zero()
	pub, err := k.Neuter()
	if err != nil {
		return "", err
	}
	pub.SetNet(params)
	return pub.String(), nil
}

// privateKey derives the signing key for a full address path.
func (s *Seed) privateKey(path []uint32) (*ec.PrivateKey, error) {
	if _, _, _, err := SplitPath(path); err != nil {
		return nil, err
	}
	// A path under another coin type is some other wallet's, even from the same seed.
	if path[1] != s.coin|Hardened {
		return nil, ErrPath
	}
	k, err := s.derive(path)
	if err != nil {
		return nil, err
	}
	defer k.Zero()
	return k.ECPrivKey()
}

// pubKeyHash derives HASH160(pubkey) for a full address path.
func (s *Seed) pubKeyHash(path []uint32) ([]byte, error) {
	priv, err := s.privateKey(path)
	if err != nil {
		return nil, err
	}
	defer zeroKey(priv)
	return hash.Hash160(priv.PubKey().Compressed()), nil
}

func zeroKey(k *ec.PrivateKey) {
	if k != nil && k.D != nil {
		k.D.SetInt64(0)
	}
}

// Address derives the P2PKH address at m/44'/236'/account'/chain/index.
func (s *Seed) Address(network int, account, chain, index uint32) (string, error) {
	pkh, err := s.pubKeyHash(FullPathCoin(s.coin, account, chain, index))
	if err != nil {
		return "", err
	}
	return addressFromHash(pkh, network)
}

func addressFromHash(pkh []byte, network int) (string, error) {
	if _, err := netParams(network); err != nil {
		return "", err
	}
	a, err := script.NewAddressFromPublicKeyHash(pkh, network == Mainnet)
	if err != nil {
		return "", err
	}
	return a.AddressString, nil
}

// Account is the watch-only view of one vault account, built from its xpub.
type Account struct {
	key     *bip32.ExtendedKey
	network int
}

// OpenAccount parses an account-level xpub/tpub and checks it fits the network.
func OpenAccount(xpub string, network int) (*Account, error) {
	params, err := netParams(network)
	if err != nil {
		return nil, err
	}
	k, err := bip32.NewKeyFromString(xpub)
	if err != nil || k.IsPrivate() || k.Depth() != 3 || !k.IsForNet(params) {
		return nil, ErrXpub
	}
	return &Account{k, network}, nil
}

func (a *Account) pubKeyHash(chain, index uint32) ([]byte, error) {
	if chain > 1 || index&Hardened != 0 {
		return nil, ErrPath
	}
	c, err := a.key.Child(chain)
	if err != nil {
		return nil, err
	}
	k, err := c.Child(index)
	if err != nil {
		return nil, err
	}
	pub, err := k.ECPubKey()
	if err != nil {
		return nil, err
	}
	return hash.Hash160(pub.Compressed()), nil
}

// Address derives the address at chain/index below the account.
func (a *Account) Address(chain, index uint32) (string, error) {
	pkh, err := a.pubKeyHash(chain, index)
	if err != nil {
		return "", err
	}
	return addressFromHash(pkh, a.network)
}

// decodeAddress returns the public key hash of a P2PKH address on network.
func decodeAddress(addr string, network int) ([]byte, error) {
	a, err := script.NewAddressFromString(addr)
	if err != nil {
		return nil, fmt.Errorf("wallet: invalid address %q", addr)
	}
	want, err := addressFromHash(a.PublicKeyHash, network)
	if err != nil || want != addr {
		return nil, fmt.Errorf("wallet: address %q is not a P2PKH address on this network", addr)
	}
	return a.PublicKeyHash, nil
}

// IsValidAddress reports whether addr is a P2PKH address on network.
func IsValidAddress(addr string, network int) bool {
	_, err := decodeAddress(addr, network)
	return err == nil
}
