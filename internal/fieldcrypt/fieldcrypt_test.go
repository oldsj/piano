package fieldcrypt_test

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"strings"
	"testing"

	"app/internal/fieldcrypt"
)

func key(t testing.TB) []byte {
	t.Helper()
	k := make([]byte, fieldcrypt.KeySize)
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	return k
}

func ring(t testing.TB, current []byte, old ...[]byte) *fieldcrypt.Keyring {
	t.Helper()
	k, err := fieldcrypt.New(current, old...)
	if err != nil {
		t.Fatal(err)
	}
	return k
}

// A value comes back only with the key that sealed it and the context it was sealed for; the
// stored bytes show nothing of it, and two seals of one value differ.
func TestSealAndOpen(t *testing.T) {
	k := ring(t, key(t))
	const secret = "QF-7719-0412 Zephyrine Marrowgate"
	ctx := fieldcrypt.Context("accounts", "number", "0198c0de-0000-7000-8000-000000000001")
	sealed, err := k.Seal([]byte(secret), ctx)
	if err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(sealed, []byte("QF-7719")) || bytes.Contains(sealed, []byte("Zephyrine")) {
		t.Error("the sealed value holds part of the plaintext")
	}
	got, err := k.Open(sealed, ctx)
	if err != nil || string(got) != secret {
		t.Fatalf("Open = %q, %v", got, err)
	}
	again, _ := k.Seal([]byte(secret), ctx)
	if bytes.Equal(sealed, again) {
		t.Error("two seals of the same value are equal: equal values would show in the database")
	}
	if empty, err := k.Seal(nil, ctx); err != nil {
		t.Errorf("an empty value: %v", err)
	} else if got, err := k.Open(empty, ctx); err != nil || len(got) != 0 {
		t.Errorf("an empty value comes back as %q, %v", got, err)
	}

	for name, try := range map[string]func() ([]byte, error){
		"another key": func() ([]byte, error) { return ring(t, key(t)).Open(sealed, ctx) },
		"another row": func() ([]byte, error) { return k.Open(sealed, fieldcrypt.Context("accounts", "number", "another-id")) },
		"another column": func() ([]byte, error) {
			return k.Open(sealed, fieldcrypt.Context("accounts", "name", "0198c0de-0000-7000-8000-000000000001"))
		},
		"cut short":  func() ([]byte, error) { return k.Open(sealed[:len(sealed)-1], ctx) },
		"nothing":    func() ([]byte, error) { return k.Open(nil, ctx) },
		"plain text": func() ([]byte, error) { return k.Open([]byte(secret), ctx) },
	} {
		got, err := try()
		if !errors.Is(err, fieldcrypt.ErrOpen) || got != nil {
			t.Errorf("%s: %q, %v; want ErrOpen and nothing", name, got, err)
		}
		if err != nil && (strings.Contains(err.Error(), "QF-") || strings.Contains(err.Error(), "accounts")) {
			t.Errorf("%s: the error says too much: %v", name, err)
		}
	}
	// Any changed byte, anywhere (version, key id, nonce, ciphertext, tag), is refused.
	for i := range sealed {
		changed := bytes.Clone(sealed)
		changed[i] ^= 0x01
		if _, err := k.Open(changed, ctx); !errors.Is(err, fieldcrypt.ErrOpen) {
			t.Fatalf("a change at byte %d was accepted", i)
		}
	}
}

// Changing the key: the new keyring opens what the old key sealed, seals with the new key, and
// says which stored values still need sealing again. Without the old key they do not open.
func TestKeyRotation(t *testing.T) {
	oldKey, newKey := key(t), key(t)
	ctx := fieldcrypt.Context("notes", "body", "1")
	before, err := ring(t, oldKey).Seal([]byte("kept"), ctx)
	if err != nil {
		t.Fatal(err)
	}
	rotated := ring(t, newKey, oldKey)
	got, err := rotated.Open(before, ctx)
	if err != nil || string(got) != "kept" {
		t.Fatalf("after rotation the old value opens as %q, %v", got, err)
	}
	if !rotated.NeedsRekey(before) {
		t.Error("a value under the old key is not reported for sealing again")
	}
	after, _ := rotated.Seal(got, ctx)
	if rotated.NeedsRekey(after) {
		t.Error("a value just sealed is reported for sealing again")
	}
	if _, err := ring(t, newKey).Open(before, ctx); !errors.Is(err, fieldcrypt.ErrOpen) {
		t.Errorf("without the old key the old value: %v", err)
	}
	if _, err := ring(t, oldKey).Open(after, ctx); !errors.Is(err, fieldcrypt.ErrOpen) {
		t.Errorf("the old key opens a value sealed with the new one: %v", err)
	}
	if !rotated.NeedsRekey([]byte("never sealed")) || !rotated.NeedsRekey(nil) {
		t.Error("a value that was never sealed is not reported")
	}
}

func TestKeysMustBe32Bytes(t *testing.T) {
	for _, n := range []int{0, 16, 31, 33, 64} {
		if _, err := fieldcrypt.New(make([]byte, n)); !errors.Is(err, fieldcrypt.ErrKey) {
			t.Errorf("a %d-byte key: %v", n, err)
		}
	}
	if _, err := fieldcrypt.New(key(t), make([]byte, 16)); !errors.Is(err, fieldcrypt.ErrKey) {
		t.Errorf("a short old key: %v", err)
	}
	good := base64.StdEncoding.EncodeToString(key(t))
	if k, err := fieldcrypt.ParseKey(" " + good + "\n"); err != nil || len(k) != fieldcrypt.KeySize {
		t.Errorf("ParseKey of a key with a newline, as a Secret file has: %v", err)
	}
	for name, s := range map[string]string{
		"empty": "", "not base64": "not base64 at all!", "16 bytes": base64.StdEncoding.EncodeToString(make([]byte, 16)),
		"hex": strings.Repeat("ab", 32),
	} {
		_, err := fieldcrypt.ParseKey(s)
		if !errors.Is(err, fieldcrypt.ErrKey) {
			t.Errorf("ParseKey(%s): %v", name, err)
		}
		if err != nil && s != "" && strings.Contains(err.Error(), s) {
			t.Errorf("ParseKey(%s): the error repeats the key", name)
		}
	}
}
