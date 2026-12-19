package kernel

import (
	"bytes"
	"encoding/json"
	"strings"
	"testing"
)

// The whole cold/hot conversation through the exported API and the QR layer.
func TestEndToEndOverUR(t *testing.T) {
	entropy := bytes.Repeat([]byte{7}, 32)
	words, err := MnemonicFromEntropy(entropy)
	if err != nil || len(strings.Fields(words)) != 24 {
		t.Fatal(err)
	}
	if back, err := EntropyFromMnemonic(words); err != nil || !bytes.Equal(back, entropy) {
		t.Fatal(err)
	}
	if len(strings.Split(WordList(), "\n")) != 2048 {
		t.Fatal("word list")
	}
	cold, err := OpenVault(entropy, []byte("第二因子"), Testnet, 236)
	if err != nil {
		t.Fatal(err)
	}
	defer cold.Close()

	send := func(urType string, msg []byte) []byte {
		enc, err := NewUREncoder(urType, msg, 300)
		if err != nil {
			t.Fatal(err)
		}
		dec := &URDecoder{}
		for i := 0; !dec.IsComplete(); i++ {
			part := enc.NextPart()
			if i%3 == 1 {
				continue // dropped frame
			}
			if err := dec.Receive(part); err != nil {
				t.Fatal(err)
			}
		}
		if dec.Type() != urType {
			t.Fatal(dec.Type())
		}
		return dec.Message()
	}

	export, _ := cold.ExportAccount(0, "main vault")
	var acct struct {
		Fingerprint, Xpub, FirstAddress string
		Network                         int
	}
	js, err := ImportAccount(send(URAccount, export))
	if err != nil {
		t.Fatal(err)
	}
	_ = json.Unmarshal([]byte(js), &acct)
	if acct.Fingerprint != cold.Fingerprint() || acct.Network != Testnet {
		t.Fatal(js)
	}
	hotAddr, _ := AccountAddress(acct.Xpub, Testnet, 0, 3)
	coldAddr, _ := cold.Address(0, 0, 3)
	if hotAddr != coldAddr || !IsValidAddress(hotAddr, Testnet) || IsValidAddress(hotAddr, Mainnet) {
		t.Fatal(hotAddr, coldAddr)
	}
	check, _ := BuildAddressCheck(Testnet, acct.Fingerprint, acct.Xpub, 236, 0, 0, 3)
	js, err = cold.CheckAddress(send(URAddress, check))
	if err != nil || !strings.Contains(js, `"match":true`) {
		t.Fatal(js, err)
	}
	// Reject codes survive the boundary.
	other, _ := OpenVault(entropy, nil, Testnet, 236)
	if _, err := other.CheckAddress(check); err == nil || !strings.HasPrefix(err.Error(), "REJECT:wrong_wallet:") {
		t.Fatal(err)
	}
	if _, err := BuildSignRequest(`{"network":1}`); err == nil {
		t.Fatal("empty spend built")
	}
	hc, _ := NewHeaderChain(Mainnet)
	back, err := LoadHeaderChain(hc.Serialize())
	if err != nil || back.TipHeight() != hc.CheckpointHeight() || back.TipHash() != hc.TipHash() {
		t.Fatal(err)
	}
	if _, err := hc.MerkleRoot(hc.TipHeight() + 1); err == nil {
		t.Fatal("root beyond tip")
	}
}
