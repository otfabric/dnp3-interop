// SPDX-License-Identifier: MIT

package main

import (
	"bytes"
	"strings"
	"testing"
)

// TestIndexList: read --indexes builds a READ header of the listed indexes,
// qualifier 0x17 when every index fits one octet and 0x28 with a two-octet
// count and indexes otherwise (contract 1.6, IEEE 1815-2012 4.2.2.7.3.2).
func TestIndexList(t *testing.T) {
	for _, c := range []struct {
		indexes string
		want    []byte
	}{
		{"3,17,200", []byte{30, 0, 0x17, 3, 3, 17, 200}},
		{"0, 256,299", []byte{1, 0, 0x28, 3, 0, 0, 0, 0, 1, 43, 1}},
		// 255 indexes, the most: the count still fits its octet.
		{strings.TrimSuffix(strings.Repeat("7,", 255), ","),
			append([]byte{2, 0, 0x17, 255}, bytes.Repeat([]byte{7}, 255)...)},
		{"256" + strings.Repeat(",7", 254),
			append([]byte{3, 0, 0x28, 255, 0, 0, 1}, bytes.Repeat([]byte{7, 0}, 254)...)},
	} {
		g := c.want[0]
		got, err := indexList(g, 0, args{"indexes": c.indexes})
		if err != nil {
			t.Fatalf("%s: %v", c.indexes, err)
		}
		if !bytes.Equal(got, c.want) {
			t.Errorf("%s: % x, want % x", c.indexes, got, c.want)
		}
	}
	for _, a := range []args{
		{"indexes": ""},
		{"indexes": "65536"},
		{"indexes": "1,x"},
		{"indexes": "1", "start": "0", "stop": "1"},
		{"indexes": string(bytes.Repeat([]byte("1,"), 255)) + "1"},
	} {
		if _, err := indexList(1, 0, a); err == nil {
			t.Errorf("%v: accepted", a)
		}
	}
}

// TestOperateMismatchUsage: --operate-code and --operate-value need --mode sbo
// and the type they belong to (contract 1.6).
func TestOperateMismatchUsage(t *testing.T) {
	for _, a := range []args{
		{"type": "g12v1", "index": "0", "code": "LATCH_ON", "operate-code": "LATCH_OFF"},
		{"type": "g12v1", "index": "0", "code": "LATCH_ON", "operate-code": "NOPE", "mode": "sbo"},
		{"type": "g12v1", "index": "0", "code": "LATCH_ON", "operate-value": "1", "mode": "sbo"},
		{"type": "g41v1", "index": "0", "value": "1", "operate-code": "LATCH_ON", "mode": "sbo"},
		{"type": "g41v2", "index": "0", "value": "1", "operate-value": "70000", "mode": "sbo"},
	} {
		if _, err := parseOperate(a); err == nil {
			t.Errorf("%v: accepted", a)
		}
	}
	for _, a := range []args{
		{"type": "g12v1", "index": "0", "code": "LATCH_ON", "operate-code": "LATCH_OFF", "mode": "sbo"},
		{"type": "g41v1", "index": "0", "value": "9", "operate-value": "10", "mode": "sbo"},
	} {
		if _, err := parseOperate(a); err != nil {
			t.Errorf("%v: %v", a, err)
		}
	}
}

// TestAggressiveNeedsKey: --sa-aggressive without --sa-update-key is a usage
// error, and with it the master is set up for aggressive mode.
func TestAggressiveNeedsKey(t *testing.T) {
	if _, err := parseSecurity(args{"sa-aggressive": "true"}, false); err == nil {
		t.Error("--sa-aggressive without --sa-update-key accepted")
	}
	s, err := parseSecurity(args{"sa-aggressive": "true", "sa-update-key": "000102030405060708090a0b0c0d0e0f", "sa-mac": "hmac-sha1-10"}, false)
	if err != nil || !s.aggressive {
		t.Fatalf("security %+v, %v", s, err)
	}
	if _, err := s.master(); err != nil {
		t.Error(err)
	}
}
