package wallet

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"

	bip32 "github.com/bsv-blockchain/go-sdk/compat/bip32"
	"github.com/bsv-blockchain/go-sdk/compat/bip39"
	"github.com/bsv-blockchain/go-sdk/script"
	"github.com/bsv-blockchain/go-sdk/transaction"
	chaincfg "github.com/bsv-blockchain/go-sdk/transaction/chaincfg"
	"github.com/bsv-blockchain/go-sdk/transaction/template/p2pkh"

	"bsv.money/vault/kernel/chain"
)

// BIP39 test vector (Trezor): 24 words from 32 bytes of 0x7f.
const vecMnemonic = "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title"

var vecEntropy = bytes.Repeat([]byte{0x7f}, 32)

func testSeed(t testing.TB, pass string) *Seed {
	s, err := OpenSeed(vecEntropy, []byte(pass))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(s.Close)
	return s
}

func TestMnemonicVector(t *testing.T) {
	m, err := NewMnemonic(vecEntropy)
	if err != nil || m != vecMnemonic {
		t.Fatal(m, err)
	}
	e, err := EntropyFromMnemonic("  " + strings.ToUpper(vecMnemonic) + " ")
	if err != nil || !bytes.Equal(e, vecEntropy) {
		t.Fatal(err)
	}
	bad := strings.Replace(vecMnemonic, "title", "legal", 1)
	if _, err := EntropyFromMnemonic(bad); err == nil {
		t.Fatal("bad checksum accepted")
	}
	// Trezor vector: seed and master xprv for passphrase "TREZOR".
	seed := bip39.NewSeed(vecMnemonic, "TREZOR")
	if hex.EncodeToString(seed) != "bc09fca1804f7e69da93c2f2028eb238c227f2e9dda30cd63699232578480a4021b146ad717fbb7e451ce9eb835f43620bf5c514db0f8add49f5d121449d3e87" {
		t.Fatal("seed vector")
	}
	master, _ := bip32.NewMaster(seed, &chaincfg.MainNet)
	if master.String() != "xprv9s21ZrQH143K3Y1sd2XVu9wtqxJRvybCfAetjUrMMco6r3v9qZTBeXiBZkS8JxWbcGJZyio8TrZtm6pkbzG8SYt1sxwNLh3Wx7to5pgiVFU" {
		t.Fatal("xprv vector")
	}
}

func TestDerivationMatchesReference(t *testing.T) {
	s := testSeed(t, "TREZOR")
	// Independent derivation with the SDK's string path API.
	seed := bip39.NewSeed(vecMnemonic, "TREZOR")
	master, _ := bip32.NewMaster(seed, &chaincfg.MainNet)
	for _, tc := range []struct{ account, chain, index uint32 }{{0, 0, 0}, {0, 1, 7}, {3, 0, 250}} {
		ref, err := master.DeriveChildFromPath(strings.TrimPrefix(PathString(FullPath(tc.account, tc.chain, tc.index)), "m/"))
		if err != nil {
			t.Fatal(err)
		}
		want := ref.Address(&chaincfg.MainNet)
		got, err := s.Address(Mainnet, tc.account, tc.chain, tc.index)
		if err != nil || got != want {
			t.Fatalf("%v: got %s want %s (%v)", tc, got, want, err)
		}
		xpub, _ := s.AccountXpub(Mainnet, tc.account)
		acct, err := OpenAccount(xpub, Mainnet)
		if err != nil {
			t.Fatal(err)
		}
		if hot, _ := acct.Address(tc.chain, tc.index); hot != want {
			t.Fatalf("xpub derivation differs: %s", hot)
		}
	}
	if PathString(FullPath(2, 1, 9)) != "m/44'/236'/2'/1/9" {
		t.Fatal("path string")
	}
	// Passphrase changes everything; testnet uses tpub and different addresses.
	other := testSeed(t, "")
	if bytes.Equal(other.Fingerprint(), s.Fingerprint()) {
		t.Fatal("passphrase ignored")
	}
	tpub, _ := s.AccountXpub(Testnet, 0)
	if !strings.HasPrefix(tpub, "tpub") {
		t.Fatal(tpub)
	}
	if _, err := OpenAccount(tpub, Mainnet); err == nil {
		t.Fatal("tpub accepted on mainnet")
	}
	if _, err := OpenAccount(master.String(), Mainnet); err == nil {
		t.Fatal("xprv accepted as account")
	}
	for _, bad := range [][]uint32{{44 | Hardened, 1 | Hardened, Hardened, 0, 0}, {49 | Hardened, 236 | Hardened, Hardened, 0, 0}, {44 | Hardened, 236 | Hardened, 0, 0, 0}, {44 | Hardened, 236 | Hardened, Hardened, 2, 0}, {44 | Hardened, 236 | Hardened, Hardened, 0, Hardened}, {44 | Hardened, 236 | Hardened, Hardened, 0}} {
		if _, _, _, err := SplitPath(bad); err == nil {
			t.Fatalf("path %v accepted", bad)
		}
	}
}

func TestAccountExportAndAddressCheck(t *testing.T) {
	s := testSeed(t, "")
	msg, err := s.ExportAccount(Testnet, 1, "金库 A")
	if err != nil {
		t.Fatal(err)
	}
	acc, err := ImportAccount(msg)
	if err != nil || acc.Account != 1 || acc.Name != "金库 A" || acc.Network != Testnet || acc.Path != "m/44'/236'/1'" {
		t.Fatal(acc, err)
	}
	want, _ := s.Address(Testnet, 1, 0, 0)
	if acc.FirstAddress != want {
		t.Fatal("first address")
	}
	check, err := BuildAddressCheck(Testnet, acc.Fingerprint, acc.Xpub, CoinType, 1, 0, 5)
	if err != nil {
		t.Fatal(err)
	}
	r, err := s.CheckAddress(Testnet, check)
	if err != nil || !r.Match || r.Index != 5 {
		t.Fatal(r, err)
	}
	// A hot wallet that swaps in an attacker's address is caught.
	var m AddressCheck
	_ = decode(check, &m)
	m.Address = "mipcBbFg9gMiCh81Kj8tqqdgoZub1ZJRfn"
	r, err = s.CheckAddress(Testnet, encode(&m))
	if err != nil || r.Match || r.Derived == m.Address {
		t.Fatal("swapped address not detected", r, err)
	}
	if _, err := s.CheckAddress(Mainnet, check); rejectCode(err) != RejectNetwork {
		t.Fatal(err)
	}
	if _, err := testSeed(t, "x").CheckAddress(Testnet, check); rejectCode(err) != RejectWallet {
		t.Fatal(err)
	}
	// Strict decoding: trailing bytes and unknown fields are refused.
	if _, err := ImportAccount(append(append([]byte(nil), msg...), 0)); err == nil {
		t.Fatal("trailing byte accepted")
	}
}

func rejectCode(err error) string {
	var r *Reject
	if errors.As(err, &r) {
		return r.Code
	}
	return ""
}

// fundingTx builds a fake confirmed transaction paying sats to each address.
func fundingTx(t testing.TB, salt byte, pays ...Payment) string {
	tx := transaction.NewTransaction()
	prev := bytes.Repeat([]byte{salt}, 32)
	if err := tx.AddInputFrom(hex.EncodeToString(prev), 0, "76a914"+strings.Repeat("11", 20)+"88ac", 1, nil); err != nil {
		t.Fatal(err)
	}
	us := script.Script{0x00}
	tx.Inputs[0].UnlockingScript = &us
	for _, p := range pays {
		a, err := script.NewAddressFromString(p.Address)
		if err != nil {
			t.Fatal(err)
		}
		lock, _ := p2pkh.Lock(a)
		tx.AddOutput(&transaction.TransactionOutput{Satoshis: p.Sats, LockingScript: lock})
	}
	return tx.Hex()
}

type fixture struct {
	seed   *Seed
	acct   *ImportedAccount
	params *SpendParams
}

const payee = "1BvBMSEYstWetqTFn5Au4m4GFg7xJaNVN2"

func newFixture(t testing.TB) *fixture {
	s := testSeed(t, "pass")
	msg, _ := s.ExportAccount(Mainnet, 0, "vault")
	acct, err := ImportAccount(msg)
	if err != nil {
		t.Fatal(err)
	}
	a0, _ := s.Address(Mainnet, 0, 0, 0)
	a1, _ := s.Address(Mainnet, 0, 0, 1)
	return &fixture{s, acct, &SpendParams{
		Network: Mainnet, Fingerprint: acct.Fingerprint, Xpub: acct.Xpub, Account: 0,
		Inputs: []SpendInput{
			{RawTx: fundingTx(t, 1, Payment{payee, 5}, Payment{a0, 700_000}), Vout: 1, Chain: 0, Index: 0},
			{RawTx: fundingTx(t, 2, Payment{a1, 300_000}), Vout: 0, Chain: 0, Index: 1},
		},
		Payments:    []Payment{{payee, 600_000}},
		ChangeIndex: 4, FeeRate: 100,
	}}
}

func TestSignRoundTrip(t *testing.T) {
	f := newFixture(t)
	built, err := BuildSignRequest(f.params)
	if err != nil {
		t.Fatal(err)
	}
	rv, err := f.seed.ReviewRequest(Mainnet, built.Message, DefaultPolicy)
	if err != nil {
		t.Fatal(err)
	}
	if rv.InputTotal != 1_000_000 || rv.ExternalTotal != 600_000 || rv.Fee != built.Fee || rv.ChangeTotal != 1_000_000-600_000-built.Fee ||
		len(rv.Outputs) != 2 || rv.Outputs[0].Kind != "external" || rv.Outputs[0].Address != payee ||
		rv.Outputs[1].Kind != "change" || rv.Outputs[1].Path != "m/44'/236'/0'/1/4" || rv.NeedsFeeConfirm || len(rv.Warnings) != 0 || rv.ReqHash != built.ReqHash {
		t.Fatalf("%+v", rv)
	}
	if built.Fee != uint64((built.SignedSize*100+999)/1000) {
		t.Fatalf("fee %d for %d bytes", built.Fee, built.SignedSize)
	}
	res, _, err := f.seed.Sign(Mainnet, built.Message, DefaultPolicy, false)
	if err != nil {
		t.Fatal(err)
	}
	// RFC 6979: signing again gives byte-identical signatures.
	res2, _, _ := f.seed.Sign(Mainnet, built.Message, DefaultPolicy, false)
	if !bytes.Equal(res, res2) {
		t.Fatal("signatures are not deterministic")
	}
	v, err := VerifySignResult(built.Message, res)
	if err != nil {
		t.Fatal(err)
	}
	raw, _ := hex.DecodeString(v.RawTx)
	if n := len(raw); n > built.SignedSize || n < built.SignedSize-2*len(f.params.Inputs) {
		t.Fatalf("signed size %d, estimate %d", n, built.SignedSize)
	}
	info, _ := InspectTx(raw, Mainnet)
	if info.Txid != v.Txid || info.Outputs[0].Address != payee {
		t.Fatal(info)
	}
	// The same request signed with the official ts-sdk 4.2.2 (see ../interop)
	// gives this exact transaction; RFC 6979 makes the bytes reproducible.
	if v.Txid != "4c0492a3bb25eebd2265d155be8d786688e408932de396c567573d887aa507e5" {
		t.Fatalf("signed transaction differs from the ts-sdk reference: %s", v.Txid)
	}

	// The hot side refuses results that do not match the request.
	var sr SignResult
	_ = decode(res, &sr)
	tampered := sr
	tampered.Tx = append([]byte(nil), sr.Tx...)
	tampered.Tx[len(tampered.Tx)-30] ^= 1 // inside an output script
	if _, err := VerifySignResult(built.Message, encode(&tampered)); err == nil {
		t.Fatal("tampered tx accepted")
	}
	badSig := sr
	badSig.Tx = append([]byte(nil), sr.Tx...)
	badSig.Tx[60] ^= 1 // inside the first signature
	if _, err := VerifySignResult(built.Message, encode(&badSig)); err == nil {
		t.Fatal("bad signature accepted")
	}
	other, _ := BuildSignRequest(f.params)
	if _, err := VerifySignResult(other.Message, res); err == nil {
		t.Fatal("result accepted for a different request")
	}
}

func TestSendAllAndNoChange(t *testing.T) {
	f := newFixture(t)
	f.params.SendAll, f.params.Payments = true, []Payment{{payee, 0}}
	built, err := BuildSignRequest(f.params)
	if err != nil || built.Change != 0 {
		t.Fatal(built, err)
	}
	rv, err := f.seed.ReviewRequest(Mainnet, built.Message, DefaultPolicy)
	if err != nil || rv.ExternalTotal+rv.Fee != 1_000_000 || len(rv.Outputs) != 1 {
		t.Fatal(rv, err)
	}
	f = newFixture(t)
	f.params.Payments[0].Sats = 2_000_000
	if _, err := BuildSignRequest(f.params); err == nil {
		t.Fatal("overspend built")
	}
	f = newFixture(t)
	f.params.Payments[0].Address = "mipcBbFg9gMiCh81Kj8tqqdgoZub1ZJRfn"
	if _, err := BuildSignRequest(f.params); err == nil {
		t.Fatal("testnet address accepted on mainnet")
	}
	f = newFixture(t)
	f.params.Inputs[1].Index = 9
	if _, err := BuildSignRequest(f.params); err == nil {
		t.Fatal("wrong input path built")
	}
}

// mutate decodes a valid request, lets fn change it, and re-encodes it the
// way a compromised hot wallet could.
func mutate(t testing.TB, msg []byte, fn func(r *SignRequest, tx *transaction.Transaction)) []byte {
	var r SignRequest
	if err := decode(msg, &r); err != nil {
		t.Fatal(err)
	}
	tx, _ := transaction.NewTransactionFromBytes(r.Tx)
	fn(&r, tx)
	r.Tx = tx.Bytes()
	return encode(&r)
}

func TestColdRejectsMaliciousRequests(t *testing.T) {
	f := newFixture(t)
	built, _ := BuildSignRequest(f.params)
	attacker, _ := script.NewAddressFromString("1dice8EMZmqKvrGE4Qc9bUFf9PX3xaYDp")
	attackerLock, _ := p2pkh.Lock(attacker)
	a0, _ := f.seed.Address(Mainnet, 0, 0, 0)

	cases := []struct {
		name string
		want string
		fn   func(r *SignRequest, tx *transaction.Transaction)
	}{
		{"other network", RejectNetwork, func(r *SignRequest, _ *transaction.Transaction) { r.Network = Testnet }},
		{"other wallet", RejectWallet, func(r *SignRequest, _ *transaction.Transaction) { r.FP = []byte{1, 2, 3, 4} }},
		{"source withheld", RejectMissingSource, func(r *SignRequest, _ *transaction.Transaction) { r.Sources = r.Sources[:1] }},
		{"inflated input amount", RejectMissingSource, func(r *SignRequest, _ *transaction.Transaction) {
			// Changing the amount inside the source changes its txid.
			raw, _ := hex.DecodeString(fundingTx(t, 2, Payment{a0, 300_000_000}))
			r.Sources[1] = raw
		}},
		{"input of another account", RejectMixedAccounts, func(r *SignRequest, _ *transaction.Transaction) { r.InputPaths[1] = FullPath(1, 0, 1) }},
		{"input path does not match coin", RejectNotOurs, func(r *SignRequest, _ *transaction.Transaction) { r.InputPaths[1] = FullPath(0, 0, 2) }},
		{"spends someone else's coin", RejectNotOurs, func(r *SignRequest, tx *transaction.Transaction) { tx.Inputs[0].SourceTxOutIndex = 0 }},
		{"vout out of range", RejectSource, func(r *SignRequest, tx *transaction.Transaction) { tx.Inputs[0].SourceTxOutIndex = 9 }},
		{"non-standard output", RejectScript, func(r *SignRequest, tx *transaction.Transaction) {
			s := script.Script{0x6a, 0x01, 0x01}
			tx.Outputs[0].LockingScript = &s
		}},
		{"fee above request limit", RejectFeeLimit, func(r *SignRequest, tx *transaction.Transaction) { tx.Outputs[1].Satoshis -= 5000 }},
		{"outputs exceed inputs", RejectAmounts, func(r *SignRequest, tx *transaction.Transaction) { tx.Outputs[0].Satoshis = 2_000_000 }},
		{"duplicate input", RejectFormat, func(r *SignRequest, tx *transaction.Transaction) {
			tx.Inputs[1].SourceTXID, tx.Inputs[1].SourceTxOutIndex = tx.Inputs[0].SourceTXID, tx.Inputs[0].SourceTxOutIndex
		}},
		{"pre-filled script", RejectFormat, func(r *SignRequest, tx *transaction.Transaction) {
			s := script.Script{0x51}
			tx.Inputs[0].UnlockingScript = &s
		}},
		{"missing path", RejectFormat, func(r *SignRequest, _ *transaction.Transaction) { r.InputPaths = r.InputPaths[:1] }},
		{"bad request id", RejectFormat, func(r *SignRequest, _ *transaction.Transaction) { r.ReqID = r.ReqID[:8] }},
	}
	for _, tc := range cases {
		msg := mutate(t, built.Message, tc.fn)
		if _, err := f.seed.ReviewRequest(Mainnet, msg, DefaultPolicy); rejectCode(err) != tc.want {
			t.Errorf("%s: review: got %v, want %s", tc.name, err, tc.want)
		}
		if out, _, err := f.seed.Sign(Mainnet, msg, DefaultPolicy, true); err == nil || out != nil {
			t.Errorf("%s: signed", tc.name)
		}
	}

	// Change redirected to the attacker but still labelled as change: the
	// cold side shows it as an external output with a warning.
	msg := mutate(t, built.Message, func(r *SignRequest, tx *transaction.Transaction) { tx.Outputs[1].LockingScript = attackerLock })
	rv, err := f.seed.ReviewRequest(Mainnet, msg, DefaultPolicy)
	if err != nil || rv.Outputs[1].Kind != "external" || !rv.Outputs[1].FalseChange || rv.ChangeTotal != 0 ||
		rv.ExternalTotal != 1_000_000-rv.Fee || rv.Outputs[1].Address != attacker.AddressString {
		t.Fatalf("false change not flagged: %+v %v", rv, err)
	}
	// Change path pointing at another account is not accepted as change either.
	msg = mutate(t, built.Message, func(r *SignRequest, _ *transaction.Transaction) { r.Changes[0].Path = FullPath(1, 1, 4) })
	if rv, err = f.seed.ReviewRequest(Mainnet, msg, DefaultPolicy); err != nil || rv.Outputs[1].Kind != "external" {
		t.Fatal("cross-account change accepted", err)
	}

	// The device's own hard cap applies even when the request allows more.
	msg = mutate(t, built.Message, func(r *SignRequest, tx *transaction.Transaction) {
		tx.Outputs[1].Satoshis = 1
		r.MaxFee = 1 << 40
	})
	strict := Policy{ConfirmFeeSats: 50_000, ConfirmFeeRate: 1000, HardFeeSats: 100_000}
	if _, _, err := f.seed.Sign(Mainnet, msg, strict, true); rejectCode(err) != RejectFeeLimit {
		t.Fatal("device fee cap not enforced", err)
	}

	// A high fee within the request's own limit needs explicit confirmation.
	msg = mutate(t, built.Message, func(r *SignRequest, tx *transaction.Transaction) {
		tx.Outputs[1].Satoshis -= 80_000
		r.MaxFee = 200_000
	})
	rv, err = f.seed.ReviewRequest(Mainnet, msg, DefaultPolicy)
	if err != nil || !rv.NeedsFeeConfirm {
		t.Fatal("high fee not flagged", err)
	}
	if _, _, err := f.seed.Sign(Mainnet, msg, DefaultPolicy, false); rejectCode(err) != RejectFeeConfirm {
		t.Fatal("high fee signed without confirmation", err)
	}
	if _, _, err := f.seed.Sign(Mainnet, msg, DefaultPolicy, true); err != nil {
		t.Fatal(err)
	}
	// Garbage never panics.
	for _, junk := range [][]byte{nil, {0}, {0xa0}, built.Message[:len(built.Message)/2], bytes.Repeat([]byte{0xff}, 100)} {
		if _, err := f.seed.ReviewRequest(Mainnet, junk, DefaultPolicy); rejectCode(err) != RejectFormat {
			t.Fatal("junk accepted", err)
		}
	}
}

func TestSign100Inputs(t *testing.T) {
	s := testSeed(t, "")
	msg, _ := s.ExportAccount(Mainnet, 0, "")
	acct, _ := ImportAccount(msg)
	p := &SpendParams{Network: Mainnet, Fingerprint: acct.Fingerprint, Xpub: acct.Xpub, Payments: []Payment{{payee, 0}}, SendAll: true, FeeRate: 100}
	for i := uint32(0); i < 100; i++ {
		a, _ := s.Address(Mainnet, 0, 0, i)
		p.Inputs = append(p.Inputs, SpendInput{RawTx: fundingTx(t, byte(i), Payment{a, 1_000_000}), Chain: 0, Index: i})
	}
	built, err := BuildSignRequest(p)
	if err != nil {
		t.Fatal(err)
	}
	res, rv, err := s.Sign(Mainnet, built.Message, DefaultPolicy, false)
	if err != nil || len(rv.Inputs) != 100 {
		t.Fatal(err)
	}
	if _, err := VerifySignResult(built.Message, res); err != nil {
		t.Fatal(err)
	}
	t.Logf("request %d bytes, result %d bytes", len(built.Message), len(res))
}

func readHex(t testing.TB, name string) []byte {
	b, err := os.ReadFile("testdata/" + name)
	if err != nil {
		t.Fatal(err)
	}
	out, err := hex.DecodeString(strings.TrimSpace(string(b)))
	if err != nil {
		t.Fatal(err)
	}
	return out
}

// Real mainnet transaction in block 979700, proven against real headers.
func TestRealSPV(t *testing.T) {
	const txid = "783ee2e30562f664d20a02031612fb7270f5e296ab844bbbbfc30ecbf236774e"
	pt, err := ParseBEEF(readHex(t, "beef_979700_tx5.hex"))
	if err != nil {
		t.Fatal(err)
	}
	if pt.Txid != txid || pt.Height != 979700 || pt.MerkleRoot != "2e74d322bf63fba5c9eb98317ab54687c57408ca003f090dc8ab1f6846ad1639" ||
		pt.RawTx != hex.EncodeToString(readHex(t, "tx_979700_tx5.hex")) {
		t.Fatalf("%+v", pt)
	}
	headers, _ := os.ReadFile("testdata/main_979001_980000.bin")
	s := testSeed(t, "")
	fp := hex.EncodeToString(s.Fingerprint())
	proof := ProofInput{RawTx: pt.RawTx, Bump: pt.Bump, Chain: 0, Index: 0}

	// The proof verifies against the cold chain, but the transaction does not
	// pay this wallet, so it is refused as a deposit.
	c := chain.New(false)
	msg, err := BuildDeposit(Mainnet, fp, CoinType, 0, 979001, headers, []ProofInput{proof})
	if err != nil {
		t.Fatal(err)
	}
	_, err = s.VerifyDeposit(Mainnet, c, msg, 6, 0)
	if rejectCode(err) != RejectProof || !strings.Contains(err.Error(), "does not pay") {
		t.Fatal(err)
	}
	if c.TipHeight() != 980000 {
		t.Fatal("headers were not applied")
	}
	raw, _ := hex.DecodeString(pt.RawTx)
	bump, _ := hex.DecodeString(pt.Bump)
	if _, id, h, err := proveInBlock(c, raw, bump); err != nil || id.String() != txid || h != 979700 {
		t.Fatal(err)
	}
	// Without the headers the cold side cannot verify.
	if _, _, _, err := proveInBlock(chain.New(false), raw, bump); err == nil {
		t.Fatal("verified without headers")
	}
	// A forged transaction with the same proof fails.
	forged := append([]byte(nil), raw...)
	forged[len(forged)-10] ^= 1
	if _, _, _, err := proveInBlock(c, forged, bump); err == nil {
		t.Fatal("forged tx verified")
	}
	// A proof moved to another block height fails.
	mp, _ := transaction.NewMerklePathFromBinary(bump)
	mp.BlockHeight = 979701
	if _, _, _, err := proveInBlock(c, raw, mp.Bytes()); err == nil {
		t.Fatal("proof accepted at the wrong height")
	}
	// Header-only message for the right wallet works and is idempotent.
	only, _ := BuildDeposit(Mainnet, fp, CoinType, 0, 979001, headers[:80*10], nil)
	r, err := s.VerifyDeposit(Mainnet, chain.New(false), only, 6, 0)
	if err != nil || r.HeadersAdded != 10 || r.TipHeight != 979010 || len(r.Coins) != 0 {
		t.Fatal(r, err)
	}
	bad := append([]byte(nil), headers[:80*10]...)
	bad[80*3+76] ^= 1
	only, _ = BuildDeposit(Mainnet, fp, CoinType, 0, 979001, bad, nil)
	if _, err := s.VerifyDeposit(Mainnet, chain.New(false), only, 6, 0); rejectCode(err) != RejectHeaders {
		t.Fatal(err)
	}
}

func FuzzReviewRequest(f *testing.F) {
	fx := newFixture(f)
	built, _ := BuildSignRequest(fx.params)
	f.Add(built.Message)
	f.Fuzz(func(t *testing.T, data []byte) {
		_, _ = fx.seed.ReviewRequest(Mainnet, data, DefaultPolicy)
		_, _ = ImportAccount(data)
		_, _ = fx.seed.CheckAddress(Mainnet, data)
		_, _ = fx.seed.VerifyDeposit(Mainnet, chain.New(false), data, 6, 0)
	})
}

// The app decodes the review with required fields: every one of them must be
// in the JSON, or the cold wallet cannot show any request (see SignReview in
// Shared/KernelFacade.swift).
func TestReviewJSONHasEveryFieldTheAppDecodes(t *testing.T) {
	f := newFixture(t)
	built, err := BuildSignRequest(f.params)
	if err != nil {
		t.Fatal(err)
	}
	rv, err := f.seed.ReviewRequest(Mainnet, built.Message, DefaultPolicy)
	if err != nil {
		t.Fatal(err)
	}
	if rv.Coin != CoinType {
		t.Fatalf("coin %d", rv.Coin)
	}
	js, _ := json.Marshal(rv)
	var got map[string]any
	_ = json.Unmarshal(js, &got)
	for _, key := range []string{"reqId", "reqHash", "account", "coin", "inputs", "outputs", "inputTotal", "externalTotal",
		"changeTotal", "fee", "feeRate", "signedSize", "maxFee", "lockTime", "needsFeeConfirm", "warnings"} {
		if _, ok := got[key]; !ok {
			t.Errorf("review JSON lacks %q", key)
		}
	}
}
