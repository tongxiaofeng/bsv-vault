package wallet

import (
	"bytes"
	"errors"

	"github.com/fxamacker/cbor/v2"
)

// UR types of the four message kinds plus account export (PRD Q5).
const (
	URAccount     = "bsv-account"
	URAddress     = "bsv-address"
	URSignRequest = "bsv-sign-request"
	URSignature   = "bsv-signature"
	URDeposit     = "bsv-deposit"
	URPaths       = "bsv-paths"

	Version = 1
)

var ErrMessage = errors.New("wallet: malformed or unsupported message")

// AccountExport is sent cold to hot once per account.
type AccountExport struct {
	V       uint     `cbor:"1,keyasint"`
	Network uint     `cbor:"2,keyasint"`
	FP      []byte   `cbor:"3,keyasint"`
	Path    []uint32 `cbor:"4,keyasint"`
	Xpub    string   `cbor:"5,keyasint"`
	Name    string   `cbor:"6,keyasint"`
}

// PathProbe is sent cold to hot while a recovery phrase from another wallet is
// being imported: the first account under each candidate coin type, so the hot
// side can look up which one holds the funds (PRD C4).
type PathProbe struct {
	V        uint            `cbor:"1,keyasint"`
	Network  uint            `cbor:"2,keyasint"`
	FP       []byte          `cbor:"3,keyasint"`
	Accounts []ProbedAccount `cbor:"4,keyasint"`
}

type ProbedAccount struct {
	Path []uint32 `cbor:"1,keyasint"`
	Xpub string   `cbor:"2,keyasint"`
}

// AddressCheck is sent hot to cold so the cold side can re-derive an address.
type AddressCheck struct {
	V       uint     `cbor:"1,keyasint"`
	Network uint     `cbor:"2,keyasint"`
	FP      []byte   `cbor:"3,keyasint"`
	Path    []uint32 `cbor:"4,keyasint"`
	Address string   `cbor:"5,keyasint"`
}

// ChangeRef claims that an output pays back to this wallet.
type ChangeRef struct {
	Index uint32   `cbor:"1,keyasint"`
	Path  []uint32 `cbor:"2,keyasint"`
}

// SignRequest is sent hot to cold. Sources holds the complete source
// transaction of every input; BUMPs are deliberately not included.
type SignRequest struct {
	V          uint        `cbor:"1,keyasint"`
	Network    uint        `cbor:"2,keyasint"`
	FP         []byte      `cbor:"3,keyasint"`
	ReqID      []byte      `cbor:"4,keyasint"`
	Tx         []byte      `cbor:"5,keyasint"`
	Sources    [][]byte    `cbor:"6,keyasint"`
	InputPaths [][]uint32  `cbor:"7,keyasint"`
	Changes    []ChangeRef `cbor:"8,keyasint"`
	MaxFee     uint64      `cbor:"9,keyasint"`
}

// SignResult is sent cold to hot.
type SignResult struct {
	V       uint   `cbor:"1,keyasint"`
	Network uint   `cbor:"2,keyasint"`
	FP      []byte `cbor:"3,keyasint"`
	ReqID   []byte `cbor:"4,keyasint"`
	ReqHash []byte `cbor:"5,keyasint"`
	Tx      []byte `cbor:"6,keyasint"`
}

// DepositProof is one received transaction with its merkle path.
type DepositProof struct {
	Tx   []byte   `cbor:"1,keyasint"`
	Bump []byte   `cbor:"2,keyasint"`
	Path []uint32 `cbor:"3,keyasint"`
}

// Deposit is sent hot to cold: new block headers and/or payments to verify.
type Deposit struct {
	V           uint           `cbor:"1,keyasint"`
	Network     uint           `cbor:"2,keyasint"`
	FP          []byte         `cbor:"3,keyasint"`
	StartHeight uint32         `cbor:"4,keyasint"`
	Headers     []byte         `cbor:"5,keyasint"`
	Proofs      []DepositProof `cbor:"6,keyasint"`
}

var (
	encMode cbor.EncMode
	decMode cbor.DecMode
)

func init() {
	var err error
	if encMode, err = cbor.CoreDetEncOptions().EncMode(); err != nil {
		panic(err)
	}
	decMode, err = cbor.DecOptions{
		DupMapKey:         cbor.DupMapKeyEnforcedAPF,
		IndefLength:       cbor.IndefLengthForbidden,
		TagsMd:            cbor.TagsForbidden,
		ExtraReturnErrors: cbor.ExtraDecErrorUnknownField,
		MaxNestedLevels:   8,
		MaxArrayElements:  8192,
		MaxMapPairs:       16,
		UTF8:              cbor.UTF8RejectInvalid,
	}.DecMode()
	if err != nil {
		panic(err)
	}
}

func encode(v any) []byte {
	b, err := encMode.Marshal(v)
	if err != nil {
		panic(err) // only fixed struct types are encoded
	}
	return b
}

// decode parses a message strictly: unknown fields, duplicate keys, tags,
// indefinite lengths and trailing bytes are all errors.
func decode(data []byte, v any) error {
	if len(data) == 0 || len(data) > 1<<20 {
		return ErrMessage
	}
	if err := decMode.NewDecoder(bytes.NewReader(data)).Decode(v); err != nil {
		return ErrMessage
	}
	// Reject trailing bytes and non-canonical encodings in one go.
	if !bytes.Equal(encode(v), data) {
		return ErrMessage
	}
	return nil
}

func checkHeader(v, network uint, fp []byte) error {
	if v != Version || network > Testnet || len(fp) != 4 {
		return ErrMessage
	}
	return nil
}
