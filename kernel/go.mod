module bsv.money/vault/kernel

go 1.27.5

require (
	github.com/bsv-blockchain/go-sdk v1.7.13
	github.com/fxamacker/cbor/v2 v2.10.0
	golang.org/x/mobile v0.0.0-20261210021432-8278c22f72ca
)

require (
	github.com/pkg/errors v0.9.1 // indirect
	github.com/x448/float16 v0.8.4 // indirect
	golang.org/x/crypto v0.61.0 // indirect
	golang.org/x/mod v0.44.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/text v0.45.0 // indirect
	golang.org/x/tools v0.54.0 // indirect
)

replace github.com/bsv-blockchain/go-sdk => ./.sdk
