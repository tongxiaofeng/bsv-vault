package ur

import (
	"encoding/binary"
	"errors"
	"hash/crc32"
	"math"
	"sort"
)

// Limits applied to every incoming multipart message.
const (
	MaxMessageLen  = 1 << 20 // PRD Q7: 1 MB hard cap per message
	maxSeqLen      = 20000
	maxFragmentLen = 4096
	maxMixedParts  = 4096
)

var (
	ErrPart         = errors.New("ur: malformed part")
	ErrInconsistent = errors.New("ur: part belongs to a different message")
	ErrTooLarge     = errors.New("ur: message exceeds size limit")
	ErrChecksum     = errors.New("ur: reassembled message failed checksum")
)

type part struct {
	seqNum     uint32
	seqLen     int
	messageLen int
	checksum   uint32
	data       []byte
}

func cborUint(dst []byte, major byte, v uint64) []byte {
	m := major << 5
	switch {
	case v < 24:
		return append(dst, m|byte(v))
	case v <= 0xff:
		return append(dst, m|24, byte(v))
	case v <= 0xffff:
		return append(dst, m|25, byte(v>>8), byte(v))
	case v <= 0xffffffff:
		return append(dst, m|26, byte(v>>24), byte(v>>16), byte(v>>8), byte(v))
	}
	dst = append(dst, m|27)
	return binary.BigEndian.AppendUint64(dst, v)
}

// readHead reads one CBOR head, requiring the shortest (deterministic) form.
func readHead(b []byte) (major byte, v uint64, rest []byte, err error) {
	if len(b) == 0 {
		return 0, 0, nil, ErrPart
	}
	major, info := b[0]>>5, b[0]&0x1f
	b = b[1:]
	var n int
	switch {
	case info < 24:
		return major, uint64(info), b, nil
	case info == 24:
		n = 1
	case info == 25:
		n = 2
	case info == 26:
		n = 4
	case info == 27:
		n = 8
	default:
		return 0, 0, nil, ErrPart
	}
	if len(b) < n {
		return 0, 0, nil, ErrPart
	}
	for i := 0; i < n; i++ {
		v = v<<8 | uint64(b[i])
	}
	min := [9]uint64{0, 24, 0x100, 0, 0x10000, 0, 0, 0, 0x100000000}[n]
	if v < min {
		return 0, 0, nil, ErrPart
	}
	return major, v, b[n:], nil
}

func (p *part) cbor() []byte {
	out := make([]byte, 0, len(p.data)+24)
	out = append(out, 0x85)
	out = cborUint(out, 0, uint64(p.seqNum))
	out = cborUint(out, 0, uint64(p.seqLen))
	out = cborUint(out, 0, uint64(p.messageLen))
	out = cborUint(out, 0, uint64(p.checksum))
	out = cborUint(out, 2, uint64(len(p.data)))
	return append(out, p.data...)
}

func parsePart(b []byte) (*part, error) {
	if len(b) == 0 || b[0] != 0x85 {
		return nil, ErrPart
	}
	b = b[1:]
	var f [4]uint64
	for i := range f {
		major, v, rest, err := readHead(b)
		if err != nil || major != 0 {
			return nil, ErrPart
		}
		f[i], b = v, rest
	}
	major, n, rest, err := readHead(b)
	if err != nil || major != 2 || uint64(len(rest)) != n {
		return nil, ErrPart
	}
	if f[0] == 0 || f[0] > math.MaxUint32 || f[3] > math.MaxUint32 {
		return nil, ErrPart
	}
	if f[1] == 0 || f[1] > maxSeqLen || n == 0 || n > maxFragmentLen {
		return nil, ErrPart
	}
	if f[2] == 0 || f[2] > MaxMessageLen {
		return nil, ErrTooLarge
	}
	// messageLen must be consistent with seqLen fragments of this size.
	if f[2] > f[1]*n || f[2] <= (f[1]-1)*n {
		return nil, ErrPart
	}
	return &part{uint32(f[0]), int(f[1]), int(f[2]), uint32(f[3]), append([]byte(nil), rest...)}, nil
}

func fragmentLength(messageLen, maxFragmentLen int) int {
	count := (messageLen + maxFragmentLen - 1) / maxFragmentLen
	return (messageLen + count - 1) / count
}

func partition(message []byte, fragLen int) [][]byte {
	var out [][]byte
	for off := 0; off < len(message); off += fragLen {
		f := make([]byte, fragLen)
		copy(f, message[off:])
		out = append(out, f)
	}
	return out
}

type chooser struct {
	seqLen   int
	checksum uint32
	degrees  *sampler
}

func newChooser(seqLen int, checksum uint32) *chooser {
	w := make([]float64, seqLen)
	for i := range w {
		w[i] = 1 / float64(i+1)
	}
	return &chooser{seqLen, checksum, newSampler(w)}
}

// choose returns the sorted fragment indexes mixed into part seqNum.
func (c *chooser) choose(seqNum uint32) []int {
	if int64(seqNum) <= int64(c.seqLen) {
		return []int{int(seqNum) - 1}
	}
	var seed [8]byte
	binary.BigEndian.PutUint32(seed[:4], seqNum)
	binary.BigEndian.PutUint32(seed[4:], c.checksum)
	rng := newXoshiro(seed[:])
	degree := c.degrees.next(rng) + 1
	remaining := make([]int, c.seqLen)
	for i := range remaining {
		remaining[i] = i
	}
	out := make([]int, 0, degree)
	for len(out) < degree {
		i := rng.nextInt(0, len(remaining)-1)
		out = append(out, remaining[i])
		remaining = append(remaining[:i], remaining[i+1:]...)
	}
	sort.Ints(out)
	return out
}

func xorInto(dst, src []byte) {
	for i := range dst {
		dst[i] ^= src[i]
	}
}

type fountainEncoder struct {
	messageLen int
	checksum   uint32
	fragments  [][]byte
	chooser    *chooser
	seqNum     uint32
}

func newFountainEncoder(message []byte, maxFragLen int) *fountainEncoder {
	fr := partition(message, fragmentLength(len(message), maxFragLen))
	sum := crc32.ChecksumIEEE(message)
	return &fountainEncoder{len(message), sum, fr, newChooser(len(fr), sum), 0}
}

func (e *fountainEncoder) next() *part {
	e.seqNum++
	if e.seqNum == 0 {
		e.seqNum = 1
	}
	data := make([]byte, len(e.fragments[0]))
	for _, i := range e.chooser.choose(e.seqNum) {
		xorInto(data, e.fragments[i])
	}
	return &part{e.seqNum, len(e.fragments), e.messageLen, e.checksum, data}
}

type mixedPart struct {
	indexes []int
	data    []byte
}

type fountainDecoder struct {
	seqLen, messageLen, fragLen int
	checksum                    uint32
	chooser                     *chooser
	simple                      [][]byte // by fragment index, nil if unknown
	have                        int
	mixed                       map[string]*mixedPart
	result                      []byte
	failed                      error
}

func indexKey(ix []int) string {
	b := make([]byte, 0, len(ix)*2)
	for _, i := range ix {
		b = append(b, byte(i>>8), byte(i))
	}
	return string(b)
}

func isStrictSubset(a, b []int) bool { // both sorted
	if len(a) >= len(b) {
		return false
	}
	j := 0
	for _, v := range a {
		for j < len(b) && b[j] < v {
			j++
		}
		if j == len(b) || b[j] != v {
			return false
		}
	}
	return true
}

func difference(a, b []int) []int { // a \ b, both sorted
	out := make([]int, 0, len(a))
	j := 0
	for _, v := range a {
		for j < len(b) && b[j] < v {
			j++
		}
		if j < len(b) && b[j] == v {
			continue
		}
		out = append(out, v)
	}
	return out
}

func (d *fountainDecoder) receive(p *part) error {
	if d.result != nil || d.failed != nil {
		return d.failed
	}
	if d.chooser == nil {
		d.seqLen, d.messageLen, d.fragLen, d.checksum = p.seqLen, p.messageLen, len(p.data), p.checksum
		d.chooser = newChooser(p.seqLen, p.checksum)
		d.simple = make([][]byte, p.seqLen)
		d.mixed = map[string]*mixedPart{}
	} else if p.seqLen != d.seqLen || p.messageLen != d.messageLen || p.checksum != d.checksum || len(p.data) != d.fragLen {
		return ErrInconsistent
	}
	queue := []*mixedPart{{d.chooser.choose(p.seqNum), p.data}}
	for len(queue) > 0 && d.result == nil && d.failed == nil {
		m := queue[0]
		queue = queue[1:]
		// Remove fragments that are already known.
		var unknown []int
		for _, i := range m.indexes {
			if d.simple[i] != nil {
				xorInto(m.data, d.simple[i])
			} else {
				unknown = append(unknown, i)
			}
		}
		m.indexes = unknown
		if len(m.indexes) == 0 {
			continue
		}
		// Reduce by stored mixed parts that are strict subsets.
		for changed := true; changed && len(m.indexes) > 1; {
			changed = false
			for _, o := range d.mixed {
				if isStrictSubset(o.indexes, m.indexes) {
					xorInto(m.data, o.data)
					m.indexes = difference(m.indexes, o.indexes)
					changed = true
				}
			}
		}
		if len(m.indexes) == 1 {
			i := m.indexes[0]
			if d.simple[i] != nil {
				continue
			}
			d.simple[i] = m.data
			d.have++
			if d.have == d.seqLen {
				d.finish()
				break
			}
			for k, o := range d.mixed {
				if pos := sort.SearchInts(o.indexes, i); pos < len(o.indexes) && o.indexes[pos] == i {
					delete(d.mixed, k)
					queue = append(queue, o)
				}
			}
			continue
		}
		key := indexKey(m.indexes)
		if _, dup := d.mixed[key]; dup {
			continue
		}
		// Use the new part to reduce stored supersets.
		for k, o := range d.mixed {
			if isStrictSubset(m.indexes, o.indexes) {
				delete(d.mixed, k)
				xorInto(o.data, m.data)
				o.indexes = difference(o.indexes, m.indexes)
				queue = append(queue, o)
			}
		}
		if len(d.mixed) < maxMixedParts {
			d.mixed[key] = m
		}
	}
	return d.failed
}

func (d *fountainDecoder) finish() {
	msg := make([]byte, 0, d.seqLen*d.fragLen)
	for _, f := range d.simple {
		msg = append(msg, f...)
	}
	msg = msg[:d.messageLen]
	if crc32.ChecksumIEEE(msg) != d.checksum {
		d.failed = ErrChecksum
		return
	}
	d.result = msg
	d.mixed = nil
}

func (d *fountainDecoder) progress() float64 {
	if d.result != nil {
		return 1
	}
	if d.seqLen == 0 {
		return 0
	}
	// Mixed parts carry partial information; count them at a discount and
	// never report completion before the message is actually reassembled.
	est := (float64(d.have) + 0.5*float64(len(d.mixed))) / float64(d.seqLen)
	return math.Min(est, 0.99)
}
