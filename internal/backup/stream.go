package backup

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"io"
)

// The file: the magic line, a random 4-byte nonce prefix, then chunks. A chunk is one byte (1 for
// the last chunk, 0 otherwise), a 4-byte length, and that many bytes of AES-256-GCM output. Each
// chunk's nonce is the prefix and the chunk's number, and its authenticated data is the magic
// and the last-chunk byte: a file that was cut short, reordered, spliced from two backups or
// changed anywhere does not open.
const (
	magic     = "APP-BACKUP-1\n"
	chunkSize = 64 << 10
	tagSize   = 16
)

func newAEAD(key []byte) (cipher.AEAD, error) {
	if len(key) != KeySize {
		return nil, ErrKey
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, ErrKey
	}
	return cipher.NewGCM(block)
}

func nonce(prefix [4]byte, n uint64) []byte {
	out := make([]byte, 12)
	copy(out, prefix[:])
	binary.BigEndian.PutUint64(out[4:], n)
	return out
}

// sealWriter encrypts what is written to it, in chunks. Close writes the last chunk: a file
// without one is not a backup.
type sealWriter struct {
	w      io.Writer
	aead   cipher.AEAD
	prefix [4]byte
	n      uint64
	buf    []byte
	total  int64 // bytes written to w
}

func newSealWriter(w io.Writer, key []byte) (*sealWriter, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return nil, err
	}
	s := &sealWriter{w: w, aead: aead, buf: make([]byte, 0, chunkSize)}
	if _, err := rand.Read(s.prefix[:]); err != nil {
		return nil, errors.New("backup: no randomness")
	}
	n, err := w.Write(append([]byte(magic), s.prefix[:]...))
	s.total += int64(n)
	return s, err
}

func (s *sealWriter) Write(p []byte) (int, error) {
	written := 0
	for len(p) > 0 {
		n := min(len(p), chunkSize-len(s.buf))
		s.buf = append(s.buf, p[:n]...)
		p, written = p[n:], written+n
		if len(s.buf) == chunkSize {
			if err := s.flush(false); err != nil {
				return written, err
			}
		}
	}
	return written, nil
}

func (s *sealWriter) flush(last bool) error {
	head := []byte{0, 0, 0, 0, 0}
	if last {
		head[0] = 1
	}
	sealed := s.aead.Seal(nil, nonce(s.prefix, s.n), s.buf, append([]byte(magic), head[0]))
	binary.BigEndian.PutUint32(head[1:], uint32(len(sealed))) //nolint:gosec // G115: at most chunkSize plus the tag
	s.n++
	s.buf = s.buf[:0]
	n, err := s.w.Write(append(head, sealed...))
	s.total += int64(n)
	return err
}

// Close writes the last chunk. It does not close the underlying writer.
func (s *sealWriter) Close() error { return s.flush(true) }

// openReader decrypts what sealWriter wrote. Any damage, a wrong key or a missing last chunk is
// ErrUnreadable; no partial plaintext of a bad chunk is returned.
type openReader struct {
	r      io.Reader
	aead   cipher.AEAD
	prefix [4]byte
	n      uint64
	buf    []byte
	last   bool
}

func newOpenReader(r io.Reader, key []byte) (*openReader, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return nil, err
	}
	head := make([]byte, len(magic)+4)
	if _, err := io.ReadFull(r, head); err != nil || string(head[:len(magic)]) != magic {
		return nil, ErrUnreadable
	}
	o := &openReader{r: r, aead: aead}
	copy(o.prefix[:], head[len(magic):])
	return o, nil
}

func (o *openReader) Read(p []byte) (int, error) {
	for len(o.buf) == 0 {
		if o.last {
			return 0, io.EOF
		}
		head := make([]byte, 5)
		if _, err := io.ReadFull(o.r, head); err != nil {
			return 0, ErrUnreadable // the file ends without its last chunk
		}
		size := binary.BigEndian.Uint32(head[1:])
		if head[0] > 1 || size < tagSize || size > chunkSize+tagSize {
			return 0, ErrUnreadable
		}
		sealed := make([]byte, size)
		if _, err := io.ReadFull(o.r, sealed); err != nil {
			return 0, ErrUnreadable
		}
		plain, err := o.aead.Open(nil, nonce(o.prefix, o.n), sealed, append([]byte(magic), head[0]))
		if err != nil {
			return 0, ErrUnreadable
		}
		o.n++
		o.buf, o.last = plain, head[0] == 1
	}
	n := copy(p, o.buf)
	o.buf = o.buf[n:]
	return n, nil
}
