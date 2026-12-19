// Package ur implements Blockchain Commons Uniform Resources (BCR-2020-005),
// minimal Bytewords (BCR-2020-012) and the multipart fountain code
// (BCR-2024-001), written from the specifications.
package ur

import (
	"encoding/binary"
	"errors"
	"hash/crc32"
)

const words = "ableacidalsoapexaquaarchatomauntawayaxisbackbaldbarnbeltbetabiasbluebodybragbrewbulbbuzzcalmcashcatschefcityclawcodecolacookcostcruxcurlcuspcyandarkdatadaysdelidicedietdoordowndrawdropdrumdulldutyeacheasyechoedgeepicevenexamexiteyesfactfairfernfigsfilmfishfizzflapflewfluxfoxyfreefrogfuelfundgalagamegeargemsgiftgirlglowgoodgraygrimgurugushgyrohalfhanghardhawkheathelphighhillholyhopehornhutsicedideaidleinchinkyintoirisironitemjadejazzjoinjoltjowljudojugsjumpjunkjurykeepkenokeptkeyskickkilnkingkitekiwiknoblamblavalazyleaflegsliarlimplionlistlogoloudloveluaulucklungmainmanymathmazememomenumeowmildmintmissmonknailnavyneednewsnextnoonnotenumbobeyoboeomitonyxopenovalowlspaidpartpeckplaypluspoempoolposepuffpumapurrquadquizraceramprealredorichroadrockroofrubyruinrunsrustsafesagascarsetssilkskewslotsoapsolosongstubsurfswantacotasktaxitenttiedtimetinytoiltombtoystriptunatwinuglyundouniturgeuservastveryvetovialvibeviewvisavoidvowswallwandwarmwaspwavewaxywebswhatwhenwhizwolfworkyankyawnyellyogayurtzapszerozestzinczonezoom"

var minimalLookup [26 * 26]int16

func init() {
	for i := range minimalLookup {
		minimalLookup[i] = -1
	}
	for b := 0; b < 256; b++ {
		f, l := words[b*4], words[b*4+3]
		minimalLookup[int(f-'a')*26+int(l-'a')] = int16(b)
	}
}

// ErrBytewords is returned for malformed or corrupted Bytewords input.
var ErrBytewords = errors.New("ur: invalid bytewords")

// EncodeMinimal encodes data plus its CRC-32 as minimal Bytewords (lowercase).
func EncodeMinimal(data []byte) string {
	var crc [4]byte
	binary.BigEndian.PutUint32(crc[:], crc32.ChecksumIEEE(data))
	out := make([]byte, 0, (len(data)+4)*2)
	for _, src := range [][]byte{data, crc[:]} {
		for _, b := range src {
			out = append(out, words[int(b)*4], words[int(b)*4+3])
		}
	}
	return string(out)
}

// DecodeMinimal decodes minimal Bytewords (either case) and verifies the CRC-32.
func DecodeMinimal(s string) ([]byte, error) {
	if len(s) < 8 || len(s)%2 != 0 {
		return nil, ErrBytewords
	}
	buf := make([]byte, len(s)/2)
	for i := range buf {
		f, l := lower(s[2*i]), lower(s[2*i+1])
		if f < 'a' || f > 'z' || l < 'a' || l > 'z' {
			return nil, ErrBytewords
		}
		v := minimalLookup[int(f-'a')*26+int(l-'a')]
		if v < 0 {
			return nil, ErrBytewords
		}
		buf[i] = byte(v)
	}
	body, sum := buf[:len(buf)-4], buf[len(buf)-4:]
	if crc32.ChecksumIEEE(body) != binary.BigEndian.Uint32(sum) {
		return nil, ErrBytewords
	}
	return body, nil
}

func lower(c byte) byte {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}
