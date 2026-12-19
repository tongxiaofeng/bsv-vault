package ur

import (
	"bytes"
	"encoding/hex"
	"hash/crc32"
	"math/rand"
	"reflect"
	"strings"
	"testing"
)

func makeMessage(n int) []byte { return newXoshiro([]byte("Wolf")).nextBytes(n) }

// Vectors below are from BCR-2020-012, BCR-2020-005 and BCR-2024-001.

func TestBytewordsVector(t *testing.T) {
	body, _ := hex.DecodeString("d99d6ca20150c7098580125e2ab0981253468b2dbc5202c11947da")
	const want = "tantjzoeadgdstaslplabghydrpfmkbggufgludprfgmaosecffltnsoaawkbd"
	if got := EncodeMinimal(body); got != want {
		t.Fatalf("got %s", got)
	}
	back, err := DecodeMinimal(strings.ToUpper(want))
	if err != nil || !bytes.Equal(back, body) {
		t.Fatal("decode", err)
	}
	if _, err := DecodeMinimal("tantjzoeadgdstaslplabghydrpfmkbggufgludprfgmaosecffltnsoaawkbe"); err == nil {
		t.Fatal("corruption not detected")
	}
}

func TestSinglePartURVector(t *testing.T) {
	cbor, _ := hex.DecodeString("a10150c7098580125e2ab0981253468b2dbc52")
	e, err := NewEncoder("seed", cbor, 200)
	if err != nil || !e.IsSinglePart() {
		t.Fatal(err)
	}
	if got := strings.ToLower(e.NextPart()); got != "ur:seed/oyadgdstaslplabghydrpfmkbggufgludprfgmamdpwmox" {
		t.Fatalf("got %s", got)
	}
	var d Decoder
	if err := d.Receive(e.NextPart()); err != nil || !d.IsComplete() || d.Type() != "seed" || !bytes.Equal(d.Message(), cbor) {
		t.Fatal("decode", err)
	}
}

func TestPrimitives(t *testing.T) {
	if crc32.ChecksumIEEE([]byte("Wolf")) != 0x598c84dc {
		t.Fatal("crc")
	}
	rng := newXoshiro([]byte("Wolf"))
	want := []int{42, 81, 85, 8, 82, 84, 76, 73, 70, 88}
	for i, w := range want {
		if got := int(rng.next() % 100); got != w {
			t.Fatalf("rng[%d]=%d", i, got)
		}
	}
	rng = newXoshiro([]byte("Wolf"))
	for i, w := range []int{6, 5, 8, 4, 10, 5, 7, 10, 4, 9} {
		if got := rng.nextInt(1, 10); got != w {
			t.Fatalf("nextInt[%d]=%d", i, got)
		}
	}
	if hex.EncodeToString(makeMessage(10)) != "916ec65cf77cadf55cd7" {
		t.Fatal("nextBytes")
	}
	if fragmentLength(12345, 1955) != 1764 || fragmentLength(12345, 30000) != 12345 {
		t.Fatal("fragmentLength")
	}
}

func TestFragmentChooserVector(t *testing.T) {
	msg := makeMessage(1024)
	fr := partition(msg, fragmentLength(len(msg), 100))
	if len(fr) != 11 {
		t.Fatalf("fragments=%d", len(fr))
	}
	c := newChooser(len(fr), crc32.ChecksumIEEE(msg))
	want := [][]int{{9}, {2, 5, 6, 8, 9, 10}, {8}, {1, 5}, {1}, {0, 2, 4, 5, 8, 10}, {5}, {2}, {2},
		{0, 1, 3, 4, 5, 7, 9, 10}, {0, 1, 2, 3, 5, 6, 8, 9, 10}, {0, 2, 4, 5, 7, 8, 9, 10}, {3, 5}, {4},
		{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10}, {0, 1, 3, 4, 5, 6, 7, 9, 10}, {6}, {5, 6}, {7}, {4, 9, 10}}
	for i, w := range want {
		if got := c.choose(uint32(12 + i)); !reflect.DeepEqual(got, w) {
			t.Fatalf("part %d: %v want %v", 12+i, got, w)
		}
	}
}

func TestEncoderCBORVector(t *testing.T) {
	want := []string{
		"8501091901001a0167aa07581d916ec65cf77cadf55cd7f9cda1a1030026ddd42e905b77adc36e4f2d3c",
		"8502091901001a0167aa07581dcba44f7f04f2de44f42d84c374a0e149136f25b01852545961d55f7f7a",
		"8503091901001a0167aa07581d8cde6d0e2ec43f3b2dcb644a2209e8c9e34af5c4747984a5e873c9cf5f",
		"8504091901001a0167aa07581d965e25ee29039fdf8ca74f1c769fc07eb7ebaec46e0695aea6cbd60b3e",
		"8505091901001a0167aa07581dc4bbff1b9ffe8a9e7240129377b9d3711ed38d412fbb4442256f1e6f59",
		"8506091901001a0167aa07581d5e0fc57fed451fb0a0101fb76b1fb1e1b88cfdfdaa946294a47de8fff1",
		"8507091901001a0167aa07581d73f021c0e6f65b05c0a494e50791270a0050a73ae69b6725505a2ec8a5",
		"8508091901001a0167aa07581d791457c9876dd34aadd192a53aa0dc66b556c0c215c7ceb8248b717c22",
		"8509091901001a0167aa07581d951e65305b56a3706e3e86eb01c803bbf915d80edcd64d4d0000000000",
		"850a091901001a0167aa07581d330f0f33a05eead4f331df229871bee733b50de71afd2e5a79f196de09",
		"850b091901001a0167aa07581d3b205ce5e52d8c24a52cffa34c564fa1af3fdffcd349dc4258ee4ee828",
		"850c091901001a0167aa07581ddd7bf725ea6c16d531b5f03254783803048ca08b87148daacd1cd7a006",
		"850d091901001a0167aa07581d760be7ad1c6187902bbc04f539b9ee5eb8ea6833222edea36031306c01",
		"850e091901001a0167aa07581d5bf4031217d2c3254b088fa7553778b5003632f46e21db129416f65b55",
		"850f091901001a0167aa07581d73f021c0e6f65b05c0a494e50791270a0050a73ae69b6725505a2ec8a5",
		"8510091901001a0167aa07581db8546ebfe2048541348910267331c643133f828afec9337c318f71b7df",
		"8511091901001a0167aa07581d23dedeea74e3a0fb052befabefa13e2f80e4315c9dceed4c8630612e64",
		"8512091901001a0167aa07581dd01a8daee769ce34b6b35d3ca0005302724abddae405bdb419c0a6b208",
		"8513091901001a0167aa07581d3171c5dc365766eff25ae47c6f10e7de48cfb8474e050e5fe997a6dc24",
		"8514091901001a0167aa07581de055c2433562184fa71b4be94f262e200f01c6f74c284b0dc6fae6673f",
	}
	e := newFountainEncoder(makeMessage(256), 30)
	for i, w := range want {
		p := e.next()
		if got := hex.EncodeToString(p.cbor()); got != w {
			t.Fatalf("part %d:\n got %s\nwant %s", i+1, got, w)
		}
		back, err := parsePart(p.cbor())
		if err != nil || !reflect.DeepEqual(back, p) {
			t.Fatalf("part %d does not round-trip: %v", i+1, err)
		}
	}
}

func TestRoundTripWithLoss(t *testing.T) {
	r := rand.New(rand.NewSource(1))
	for _, size := range []int{11, 300, 5000, 50_000, 500_000} {
		msg := make([]byte, size)
		r.Read(msg)
		e, err := NewEncoder("bsv-sign-req", msg, 400)
		if err != nil {
			t.Fatal(err)
		}
		var d Decoder
		sent := 0
		// Start mid-stream and drop 30% of frames.
		for i := 0; i < 37; i++ {
			e.NextPart()
		}
		for !d.IsComplete() {
			s := e.NextPart()
			sent++
			if r.Intn(10) < 3 {
				continue
			}
			if err := d.Receive(s); err != nil {
				t.Fatalf("size %d: %v", size, err)
			}
			if !d.IsComplete() && d.Progress() >= 1 {
				t.Fatal("progress reached 1 early")
			}
			if sent > e.FragmentCount()*4+50 {
				t.Fatalf("size %d: no convergence after %d parts (%d fragments)", size, sent, e.FragmentCount())
			}
		}
		if !bytes.Equal(d.Message(), msg) || d.Type() != "bsv-sign-req" {
			t.Fatalf("size %d: mismatch", size)
		}
		t.Logf("size %d: %d fragments, %d parts shown", size, e.FragmentCount(), sent)
	}
}

func TestDecoderRejects(t *testing.T) {
	a, _ := NewEncoder("bsv-sign-req", makeMessage(2000), 100)
	b, _ := NewEncoder("bsv-sign-req", makeMessage(2100), 100)
	c, _ := NewEncoder("bsv-other", makeMessage(2000), 100)
	var d Decoder
	if err := d.Receive(a.NextPart()); err != nil {
		t.Fatal(err)
	}
	if d.Receive(b.NextPart()) == nil || d.Receive(c.NextPart()) == nil {
		t.Fatal("accepted a part from another message")
	}
	for _, bad := range []string{"", "ur:", "ur:x", "http://x", "ur:bytes/1-2/zz", "ur:bytes/aeaeaeae", "ur:BAD_TYPE/oyadgdstaslplabghydrpfmkbggufgludprfgmamdpwmox"} {
		var d2 Decoder
		if d2.Receive(bad) == nil {
			t.Fatalf("accepted %q", bad)
		}
	}
	if _, err := NewEncoder("t", make([]byte, MaxMessageLen+1), 100); err != ErrTooLarge {
		t.Fatal("oversize message accepted")
	}
}

func FuzzReceive(f *testing.F) {
	e, _ := NewEncoder("bsv-sign-req", makeMessage(500), 50)
	for i := 0; i < 5; i++ {
		f.Add(e.NextPart())
	}
	f.Add("ur:seed/oyadgdstaslplabghydrpfmkbggufgludprfgmamdpwmox")
	f.Fuzz(func(t *testing.T, s string) {
		var d Decoder
		_ = d.Receive(s)
		_ = d.Receive(e.NextPart())
		_ = d.Receive(s)
	})
}

func FuzzParsePart(f *testing.F) {
	f.Add([]byte{0x85, 0x0c, 0x08, 0x18, 0x64, 0x1a, 0x12, 0x34, 0x56, 0x78, 0x45, 1, 5, 3, 3, 5})
	f.Fuzz(func(t *testing.T, b []byte) {
		if p, err := parsePart(b); err == nil {
			var d fountainDecoder
			_ = d.receive(p)
		}
	})
}
