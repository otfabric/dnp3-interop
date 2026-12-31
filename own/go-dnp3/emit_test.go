// SPDX-License-Identifier: MIT

package main

import (
	"encoding/json"
	"math"
	"testing"
)

// TestEmitNoJSON: a document with a value JSON cannot carry (NaN, an
// infinity) is not printed, emit says so, and the result in its place is a
// failure document of the contract, never a success without a document.
func TestEmitNoJSON(t *testing.T) {
	for _, v := range []float64{math.NaN(), math.Inf(1), math.Inf(-1)} {
		if emit(object{{"value", number(v)}}) {
			t.Errorf("%v: emit printed a document", v)
		}
	}
	line, err := marshal(unencodable("read", true, 12))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Operation string `json:"operation"`
		OK        bool   `json:"ok"`
		Error     struct {
			Code string `json:"code"`
		} `json:"error"`
		Connected bool  `json:"connected"`
		Objects   []any `json:"objects"`
		ElapsedMs int64 `json:"elapsedMs"`
	}
	if err := json.Unmarshal(line, &doc); err != nil {
		t.Fatalf("%s: %v", line, err)
	}
	if doc.OK || doc.Error.Code != "failed" || doc.Operation != "read" || !doc.Connected || doc.Objects == nil || doc.ElapsedMs != 12 {
		t.Errorf("unencodable: %s", line)
	}
}
