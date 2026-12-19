package ur

import (
	"errors"
	"fmt"
	"strconv"
	"strings"
)

var (
	ErrFormat = errors.New("ur: not a valid UR")
	ErrType   = errors.New("ur: unexpected UR type")
)

func validType(t string) bool {
	if t == "" || len(t) > 32 {
		return false
	}
	for i := 0; i < len(t); i++ {
		c := t[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return true
}

// Encoder produces the QR strings for one message. A message that fits in
// maxFragmentLen bytes is a single static part; larger ones become an endless
// fountain-coded stream.
type Encoder struct {
	urType string
	single string
	f      *fountainEncoder
}

// NewEncoder creates an encoder. Output is uppercase so QR codes can use the
// denser alphanumeric mode.
func NewEncoder(urType string, cbor []byte, maxFragmentLen int) (*Encoder, error) {
	if !validType(urType) || len(cbor) == 0 {
		return nil, ErrFormat
	}
	if len(cbor) > MaxMessageLen {
		return nil, ErrTooLarge
	}
	if maxFragmentLen < 10 {
		maxFragmentLen = 10
	}
	if maxFragmentLen > maxFragmentLen0 {
		maxFragmentLen = maxFragmentLen0
	}
	e := &Encoder{urType: urType}
	if len(cbor) <= maxFragmentLen {
		e.single = strings.ToUpper("ur:" + urType + "/" + EncodeMinimal(cbor))
	} else {
		e.f = newFountainEncoder(cbor, maxFragmentLen)
	}
	return e, nil
}

const maxFragmentLen0 = maxFragmentLen

// IsSinglePart reports whether the message fits in one static QR code.
func (e *Encoder) IsSinglePart() bool { return e.f == nil }

// FragmentCount is the number of distinct fragments (1 for single part).
func (e *Encoder) FragmentCount() int {
	if e.f == nil {
		return 1
	}
	return len(e.f.fragments)
}

// NextPart returns the next QR string.
func (e *Encoder) NextPart() string {
	if e.f == nil {
		return e.single
	}
	p := e.f.next()
	return strings.ToUpper(fmt.Sprintf("ur:%s/%d-%d/%s", e.urType, p.seqNum, p.seqLen, EncodeMinimal(p.cbor())))
}

// Decoder reassembles one message from scanned QR strings in any order.
type Decoder struct {
	urType string
	f      fountainDecoder
	result []byte
}

// Receive feeds one scanned string. Unreadable or foreign parts return an
// error and leave the decoder state untouched.
func (d *Decoder) Receive(s string) error {
	if d.result != nil {
		return nil
	}
	s = strings.ToLower(strings.TrimSpace(s))
	if !strings.HasPrefix(s, "ur:") || len(s) > 3*maxFragmentLen {
		return ErrFormat
	}
	segs := strings.Split(s[3:], "/")
	if len(segs) < 2 || len(segs) > 3 || !validType(segs[0]) {
		return ErrFormat
	}
	if d.urType != "" && segs[0] != d.urType {
		return ErrInconsistent
	}
	body, err := DecodeMinimal(segs[len(segs)-1])
	if err != nil {
		return err
	}
	if len(segs) == 2 {
		if d.urType != "" {
			return ErrInconsistent
		}
		if len(body) == 0 {
			return ErrFormat
		}
		if len(body) > MaxMessageLen {
			return ErrTooLarge
		}
		d.urType, d.result = segs[0], body
		return nil
	}
	seq := strings.Split(segs[1], "-")
	if len(seq) != 2 {
		return ErrFormat
	}
	num, err1 := strconv.ParseUint(seq[0], 10, 32)
	total, err2 := strconv.ParseUint(seq[1], 10, 32)
	p, err := parsePart(body)
	if err != nil {
		return err
	}
	if err1 != nil || err2 != nil || uint32(num) != p.seqNum || int(total) != p.seqLen {
		return ErrFormat
	}
	if err := d.f.receive(p); err != nil {
		return err
	}
	d.urType = segs[0]
	d.result = d.f.result
	return nil
}

// IsComplete reports whether the whole message has been received.
func (d *Decoder) IsComplete() bool { return d.result != nil }

// Progress is an estimate in [0,1]; it reaches 1 only on completion.
func (d *Decoder) Progress() float64 {
	if d.result != nil {
		return 1
	}
	return d.f.progress()
}

// Type is the UR type, known after the first accepted part.
func (d *Decoder) Type() string { return d.urType }

// Message returns the reassembled CBOR, or nil if incomplete.
func (d *Decoder) Message() []byte { return d.result }
