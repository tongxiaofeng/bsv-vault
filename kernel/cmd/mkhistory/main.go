// mkhistory assembles the mainnet header history file from downloaded range
// files named "<first>_<last>_headers.bin" and verifies it. It reads local
// files only.
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"sort"

	"bsv.money/vault/kernel/chain"
)

func main() {
	dir := flag.String("dir", "", "directory with the downloaded range files")
	out := flag.String("out", "", "file to write")
	flag.Parse()
	if err := run(*dir, *out); err != nil {
		fmt.Fprintln(os.Stderr, "mkhistory:", err)
		os.Exit(1)
	}
}

func run(dir, out string) error {
	names, err := filepath.Glob(filepath.Join(dir, "*_headers.bin"))
	if err != nil {
		return err
	}
	type part struct {
		first, last int
		name        string
	}
	var parts []part
	for _, n := range names {
		var p part
		if _, err := fmt.Sscanf(filepath.Base(n), "%d_%d_headers.bin", &p.first, &p.last); err != nil {
			return fmt.Errorf("unexpected file name %s", n)
		}
		p.name = n
		parts = append(parts, p)
	}
	sort.Slice(parts, func(i, j int) bool { return parts[i].first < parts[j].first })
	var data []byte
	next := 0
	for _, p := range parts {
		if p.first != next {
			return fmt.Errorf("headers from height %d are missing", next)
		}
		b, err := os.ReadFile(p.name)
		if err != nil {
			return err
		}
		if len(b) != (p.last-p.first+1)*chain.HeaderSize {
			return fmt.Errorf("%s has %d bytes, expected %d headers", p.name, len(b), p.last-p.first+1)
		}
		data = append(data, b...)
		next = p.last + 1
		if len(data) >= chain.HistoryMainSize {
			break
		}
	}
	if len(data) < chain.HistoryMainSize {
		return fmt.Errorf("downloaded headers stop at height %d, before the checkpoint", next-1)
	}
	data = data[:chain.HistoryMainSize]
	sum, err := chain.VerifyHistory(data)
	if err != nil {
		return err
	}
	fmt.Println("verified", chain.HistoryMainSize/chain.HeaderSize, "headers, sha256", sum)
	if chain.HistoryMainSHA256 != "" && sum != chain.HistoryMainSHA256 {
		return fmt.Errorf("digest differs from the pinned %s", chain.HistoryMainSHA256)
	}
	return os.WriteFile(out, data, 0o644)
}
