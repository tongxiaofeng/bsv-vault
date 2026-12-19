package wallet

import (
	"bytes"
	"encoding/hex"
	"errors"
	"strings"
	"testing"

	"github.com/bsv-blockchain/go-sdk/compat/bip39"
)

// Official BIP39 test vectors (trezor/python-mnemonic vectors.json), entropy to words.
var bip39Vectors = []struct{ entropy, words string }{
	{"00000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"},
	{"7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f", "legal winner thank year wave sausage worth useful legal winner thank yellow"},
	{"80808080808080808080808080808080", "letter advice cage absurd amount doctor acoustic avoid letter advice cage above"},
	{"ffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong"},
	{"000000000000000000000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon agent"},
	{"7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f7f", "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal will"},
	{"ffffffffffffffffffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo when"},
	{"0000000000000000000000000000000000000000000000000000000000000000", "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"},
	{"8080808080808080808080808080808080808080808080808080808080808080", "letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic avoid letter advice cage absurd amount doctor acoustic bless"},
	{"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff", "zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo vote"},
	{"9e885d952ad362caeb4efe34a8e91bd2", "ozone drill grab fiber curtain grace pudding thank cruise elder eight picnic"},
}

func TestBIP39Vectors(t *testing.T) {
	for _, v := range bip39Vectors {
		e, _ := hex.DecodeString(v.entropy)
		m, err := NewMnemonic(e)
		if err != nil || m != v.words {
			t.Fatalf("%s: got %q %v", v.entropy, m, err)
		}
		back, err := EntropyFromMnemonic(v.words)
		if err != nil || !bytes.Equal(back, e) {
			t.Fatalf("%s: round trip %x %v", v.entropy, back, err)
		}
	}
	seed := bip39.NewSeed(bip39Vectors[0].words, "TREZOR")
	if hex.EncodeToString(seed) != "c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e53495531f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04" {
		t.Fatalf("seed %x", seed)
	}
}

func TestMnemonicLengths(t *testing.T) {
	for _, n := range []int{16, 20, 24, 28, 32} {
		e := bytes.Repeat([]byte{0x5a}, n)
		m, err := NewMnemonic(e)
		if err != nil || len(strings.Fields(m)) != n*3/4 {
			t.Fatal(n, m, err)
		}
		back, err := EntropyFromMnemonic(m)
		if err != nil || !bytes.Equal(back, e) {
			t.Fatal(n, err)
		}
		s, err := OpenSeed(e, nil)
		if err != nil {
			t.Fatal(n, err)
		}
		s.Close()
	}
	for _, n := range []int{0, 15, 17, 33, 64} {
		if _, err := NewMnemonic(make([]byte, n)); err == nil {
			t.Fatal("accepted entropy of", n)
		}
	}
	for _, words := range []string{"", "abandon", strings.Repeat("abandon ", 13), strings.Repeat("abandon ", 27)} {
		if _, err := EntropyFromMnemonic(words); !errors.Is(err, ErrWordCount) {
			t.Fatalf("%q: %v", words, err)
		}
	}
	if _, err := EntropyFromMnemonic(strings.Repeat("abandon ", 12)); !errors.Is(err, ErrMnemonic) {
		t.Fatal("bad checksum:", err)
	}
}

func TestElectrumSeed(t *testing.T) {
	// Seeds Electrum's own test suite (tests/test_mnemonic.py) classifies as
	// "standard" and "2fa"; ElectrumSV wallets were created with the standard kind.
	for _, electrum := range []string{
		"cram swing cover prefer miss modify ritual silly deliver chunk behind inform able",
		"ostrich security deer aunt climb inner alpha arm mutual marble solid task",
		"   oStRiCh sEcUrItY DeEr aUnT ClImB       InNeR AlPhA ArM MuTuAl mArBlE   SoLiD TaSk  ",
		"science dawn member doll dutch real can brick knife deny drive list",
	} {
		if !IsElectrumSeed(electrum) {
			t.Fatalf("electrum seed not recognised: %q", electrum)
		}
		if _, err := EntropyFromMnemonic(electrum); !errors.Is(err, ErrElectrum) {
			t.Fatalf("%q: %v", electrum, err)
		}
	}
	// The same words one short are no Electrum seed (Electrum's test_new_seed).
	if IsElectrumSeed("cram swing cover prefer miss modify ritual silly deliver chunk behind inform") || IsElectrumSeed("") {
		t.Fatal("non-seed recognised as Electrum")
	}
	// A valid BIP39 phrase stays BIP39.
	for _, v := range bip39Vectors {
		if _, err := EntropyFromMnemonic(v.words); err != nil {
			t.Fatal(v.words, err)
		}
	}
}

func TestCoinTypes(t *testing.T) {
	e, _ := hex.DecodeString(bip39Vectors[10].entropy)
	if _, err := OpenSeedCoin(e, nil, 1); !errors.Is(err, ErrCoin) {
		t.Fatal("coin 1 accepted:", err)
	}
	firsts := map[string]bool{}
	for _, coin := range ProbeCoins {
		s, err := OpenSeedCoin(e, nil, coin)
		if err != nil {
			t.Fatal(err)
		}
		defer s.Close()
		msg, err := s.ExportAccount(Mainnet, 0, "")
		if err != nil {
			t.Fatal(err)
		}
		acct, err := ImportAccount(msg)
		if err != nil || acct.Coin != coin || acct.Path != PathString(AccountPathCoin(coin, 0)) {
			t.Fatal(acct, err)
		}
		own, _ := s.Address(Mainnet, 0, 0, 0)
		if own != acct.FirstAddress || firsts[own] {
			t.Fatal("address mismatch or repeated across coin types", own)
		}
		firsts[own] = true

		// The address check must carry this coin type, and a seed opened under
		// another one must not answer for it.
		check, err := BuildAddressCheck(Mainnet, acct.Fingerprint, acct.Xpub, coin, 0, 0, 3)
		if err != nil {
			t.Fatal(err)
		}
		res, err := s.CheckAddress(Mainnet, check)
		if err != nil || !res.Match {
			t.Fatal(res, err)
		}
		for _, other := range ProbeCoins {
			if other == coin {
				continue
			}
			o, _ := OpenSeedCoin(e, nil, other)
			if _, err := o.CheckAddress(Mainnet, check); err == nil {
				t.Fatalf("seed under coin %d answered for coin %d", other, coin)
			}
			if _, err := o.privateKey(FullPathCoin(coin, 0, 0, 0)); !errors.Is(err, ErrPath) {
				t.Fatalf("seed under coin %d derived a key under coin %d", other, coin)
			}
			o.Close()
		}
	}

	// The probe lists the same accounts whatever coin type the seed was opened with.
	s, _ := OpenSeedCoin(e, nil, CoinBCH)
	defer s.Close()
	probe, err := s.ExportPathProbe(Mainnet)
	if err != nil {
		t.Fatal(err)
	}
	cands, err := ImportPathProbe(probe)
	if err != nil || len(cands) != len(ProbeCoins) {
		t.Fatal(cands, err)
	}
	for i, c := range cands {
		if c.Coin != ProbeCoins[i] || !firsts[c.FirstAddress] {
			t.Fatal("probe candidate", i, c)
		}
	}
	if _, err := BuildAddressCheck(Mainnet, cands[0].Fingerprint, cands[0].Xpub, 1, 0, 0, 0); !errors.Is(err, ErrCoin) {
		t.Fatal("coin 1 accepted in address check")
	}
}
