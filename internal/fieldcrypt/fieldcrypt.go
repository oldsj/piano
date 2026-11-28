// Package fieldcrypt encrypts single fields before they are stored: the few values that must stay
// unreadable to anyone holding only the database, its disk or a copy of it (an account number, a
// diagnosis, a credential for another service). AES-256-GCM; the key comes from a Secret through
// the environment and is never in the database.
//
// A sealed value is bound to where it is stored: Open succeeds only with the same context string
// Seal was given (the table, the column and the row's id), so a value copied into another row or
// column does not decrypt there.
//
//	keys, err := fieldcrypt.New(key)                                  // at start, from config
//	sealed, err := keys.Seal([]byte(number), fieldcrypt.Context("accounts", "number", id))
//	plain, err := keys.Open(sealed, fieldcrypt.Context("accounts", "number", id))
//
// Store the result in a bytea column. An encrypted column cannot be searched or sorted in SQL:
// encrypt what is only ever read back whole. To change the key, give New the new key first and
// the old ones after it: everything still opens, new values are sealed with the new key, and
// NeedsRekey says which stored values to open and seal again.
//
// This does not replace encrypting the database's disk and backups, which is the operator's
// job; it is for the fields that must not be readable even then.
package fieldcrypt

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"strings"
)

// KeySize is the size of a key in bytes: AES-256.
const KeySize = 32

var (
	// ErrKey: a key is not KeySize bytes, or (ParseKey) not base64.
	ErrKey = errors.New("fieldcrypt: a key must be 32 random bytes (base64 in the environment: openssl rand -base64 32)")
	// ErrOpen: the value cannot be opened: it was sealed with a key this keyring does not hold,
	// for another context, or it was changed. Deliberately one error, with no detail.
	ErrOpen = errors.New("fieldcrypt: the value cannot be opened")
)

const (
	version   = 1
	keyIDSize = 4
	nonceSize = 12
	headerLen = 1 + keyIDSize + nonceSize
)

// Keyring holds the key new values are sealed with and any older keys values may still be under.
type Keyring struct {
	current [keyIDSize]byte
	keys    map[[keyIDSize]byte]cipher.AEAD
}

// ParseKey decodes a key as it is kept in a Secret: 32 bytes, standard base64.
func ParseKey(s string) ([]byte, error) {
	k, err := base64.StdEncoding.DecodeString(strings.TrimSpace(s))
	if err != nil || len(k) != KeySize {
		return nil, ErrKey
	}
	return k, nil
}

// New makes a keyring. current seals new values; old keys only open.
func New(current []byte, old ...[]byte) (*Keyring, error) {
	k := &Keyring{keys: map[[keyIDSize]byte]cipher.AEAD{}}
	for i, key := range append([][]byte{current}, old...) {
		if len(key) != KeySize {
			return nil, ErrKey
		}
		block, err := aes.NewCipher(key)
		if err != nil {
			return nil, ErrKey
		}
		aead, err := cipher.NewGCM(block)
		if err != nil {
			return nil, ErrKey
		}
		id := keyID(key)
		k.keys[id] = aead
		if i == 0 {
			k.current = id
		}
	}
	return k, nil
}

// keyID names a key without revealing it: the first bytes of a hash of the key under a label.
func keyID(key []byte) [keyIDSize]byte {
	sum := sha256.Sum256(append([]byte("fieldcrypt key id\x00"), key...))
	return [keyIDSize]byte(sum[:keyIDSize])
}

// Context is the string that binds a sealed value to its place: the table, the column and the
// row's id. Seal and Open must be given the same one.
func Context(table, column, id string) string {
	return table + "." + column + ":" + id
}

// Seal encrypts plaintext for context with the current key. Each call gives a different result
// (a fresh random nonce), so equal plaintexts do not look equal when stored.
func (k *Keyring) Seal(plaintext []byte, context string) ([]byte, error) {
	out := make([]byte, headerLen, headerLen+len(plaintext)+16)
	out[0] = version
	copy(out[1:], k.current[:])
	if _, err := rand.Read(out[1+keyIDSize : headerLen]); err != nil {
		return nil, errors.New("fieldcrypt: no randomness")
	}
	return k.keys[k.current].Seal(out, out[1+keyIDSize:headerLen], plaintext, aad(out[:1+keyIDSize], context)), nil
}

// Open decrypts a value Seal made for the same context, with whichever of the keyring's keys
// sealed it.
func (k *Keyring) Open(sealed []byte, context string) ([]byte, error) {
	if len(sealed) < headerLen+16 || sealed[0] != version {
		return nil, ErrOpen
	}
	aead, ok := k.keys[[keyIDSize]byte(sealed[1:1+keyIDSize])]
	if !ok {
		return nil, ErrOpen
	}
	plain, err := aead.Open(nil, sealed[1+keyIDSize:headerLen], sealed[headerLen:], aad(sealed[:1+keyIDSize], context))
	if err != nil {
		return nil, ErrOpen
	}
	return plain, nil
}

// NeedsRekey reports whether sealed was made with a key other than the current one (or is not a
// sealed value at all): open it and seal it again.
func (k *Keyring) NeedsRekey(sealed []byte) bool {
	return len(sealed) < headerLen || sealed[0] != version || [keyIDSize]byte(sealed[1:1+keyIDSize]) != k.current
}

// aad authenticates the header and the context with the ciphertext.
func aad(header []byte, context string) []byte {
	return append(append([]byte{}, header...), context...)
}
