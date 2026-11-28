package backup

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"testing"
)

// fuzzKey seals the fuzz inputs. Fuzzing the sealed bytes would stop at the first authentication
// check; fuzzing what is inside them reaches the parser.
var fuzzKey = bytes.Repeat([]byte{7}, KeySize)

func sealed(t testing.TB, plain []byte) []byte {
	t.Helper()
	var out bytes.Buffer
	w, err := newSealWriter(&out, fuzzKey)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(plain); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	return out.Bytes()
}

// wholeBackup is the inside of a small, valid backup: the header, then for each table one row of
// two fields (the second NULL) in PostgreSQL's binary COPY format.
func wholeBackup(t testing.TB) []byte {
	t.Helper()
	var plain bytes.Buffer
	names, _ := Tables()
	h, err := json.Marshal(header{Format: 1, Schema: 3, Tables: names})
	if err != nil {
		t.Fatal(err)
	}
	_ = writeRecord(&plain, recHeader, h)
	row := append(append([]byte{}, copySignature...), 0, 0, 0, 0, 0, 0, 0, 0) // flags, no header extension
	row = append(row, 0, 2)                                                   // two fields
	row = append(row, 0, 0, 0, 3, 'a', 'b', 'c')                              // a field of three bytes
	row = append(row, 0xff, 0xff, 0xff, 0xff)                                 // NULL
	row = append(row, 0xff, 0xff)                                             // the trailer
	one := make([]byte, 8)
	binary.BigEndian.PutUint64(one, 1)
	for _, name := range names {
		_ = writeRecord(&plain, recTable, []byte(name))
		_ = writeRecord(&plain, recData, row[:10]) // in two records, as COPY may send it
		_ = writeRecord(&plain, recData, row[10:])
		_ = writeRecord(&plain, recEnd, one)
	}
	return plain.Bytes()
}

// FuzzVerify gives the backup file's parser arbitrary contents under a valid seal: it must never
// panic or read without end, must refuse what is not a whole backup with ErrUnreadable and
// nothing else, and when it accepts a file, the file holds every table. `go test` runs the seeds;
// `make fuzz` searches for more (never in CI: a pull request's run stays short).
func FuzzVerify(f *testing.F) {
	whole := wholeBackup(f)
	f.Add(whole)
	f.Add(whole[:len(whole)-9]) // no end record for the last table
	f.Add(whole[:20])
	f.Add([]byte{recHeader, 0, 0, 0, 2, '{', '}'})
	f.Add([]byte{})
	f.Fuzz(func(t *testing.T, plain []byte) {
		stats, err := Verify(fuzzKey, bytes.NewReader(sealed(t, plain)))
		if err != nil {
			if !errors.Is(err, ErrUnreadable) || stats != (Stats{}) {
				t.Fatalf("Verify: %+v, %v; want ErrUnreadable and nothing", stats, err)
			}
			return
		}
		if names, _ := Tables(); stats.Tables != len(names) || stats.Rows < 0 {
			t.Fatalf("Verify accepted a file with %+v", stats)
		}
		// The same bytes without the seal are not a backup.
		if _, err := Verify(fuzzKey, bytes.NewReader(plain)); !errors.Is(err, ErrUnreadable) {
			t.Fatalf("unsealed contents were accepted: %v", err)
		}
	})
}

// The seed that is a whole backup is accepted, with one row per table: the fuzz target's
// accepting path is exercised, and Verify counts rows.
func TestVerifyCountsRows(t *testing.T) {
	names, _ := Tables()
	stats, err := Verify(fuzzKey, bytes.NewReader(sealed(t, wholeBackup(t))))
	if err != nil || stats.Tables != len(names) || stats.Rows != int64(len(names)) {
		t.Fatalf("Verify of a whole backup: %+v, %v", stats, err)
	}
}
