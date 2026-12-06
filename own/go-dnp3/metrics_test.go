// SPDX-License-Identifier: MIT

package main

import (
	"testing"

	"github.com/otfabric/go-dnp3/app"
)

func fragment(fc app.FunctionCode, seq uint8, iin app.IIN) *app.Fragment {
	return &app.Fragment{Control: app.Control{FIR: true, FIN: true, Seq: seq}, Function: fc, IIN: iin}
}

// The library can report a response after the end of its request: the
// response to the last control request is found by its sequence number,
// whenever it comes.
func TestControlResponseAfterTheEndOfItsRequest(t *testing.T) {
	m := newClientMetrics()
	m.OnFragmentSent(nil, fragment(app.FuncSelect, 3, 0), 0)
	m.OnFragmentReceived(nil, fragment(app.FuncResponse, 3, 0), 0)
	m.OnFragmentSent(nil, fragment(app.FuncOperate, 4, 0), 0)
	m.OnRequestDone(nil, 1024, app.FuncOperate, 0, nil)
	// An automatic WRITE after it, answered before the control's
	// response is reported.
	m.OnFragmentSent(nil, fragment(app.FuncWrite, 5, 0), 0)
	m.OnFragmentReceived(nil, fragment(app.FuncResponse, 5, 0), 0)
	m.OnRequestDone(nil, 1024, app.FuncWrite, 0, nil)
	if iin, ok := m.waitControls(1, 0); ok {
		t.Fatalf("waitControls before the response: %v", iin)
	}
	m.OnFragmentReceived(nil, fragment(app.FuncResponse, 4, 0x0400), 0)
	iin, ok := m.waitControls(1, 0)
	if !ok || iin == nil || *iin != 0x0400 {
		t.Fatalf("waitControls = %v, %v; want the IIN of the OPERATE's response", iin, ok)
	}
}

// waitControls waits for the end of each control request, after the
// response to the last one.
func TestControlRequestEndAfterItsResponse(t *testing.T) {
	m := newClientMetrics()
	m.OnFragmentSent(nil, fragment(app.FuncDirectOperate, 0, 0), 0)
	m.OnFragmentReceived(nil, fragment(app.FuncResponse, 0, 0x0004), 0)
	if _, ok := m.waitControls(1, 0); ok {
		t.Fatal("waitControls before the end of the request")
	}
	m.OnRequestDone(nil, 1024, app.FuncDirectOperate, 0, nil)
	if iin, ok := m.waitControls(1, 0); !ok || iin == nil || *iin != 0x0004 {
		t.Fatalf("waitControls = %v, %v", iin, ok)
	}
}

// A control that asks for no response, and a run that sent no control,
// have no IIN to wait for.
func TestControlWithoutResponse(t *testing.T) {
	m := newClientMetrics()
	if iin, ok := m.waitControls(0, 0); !ok || iin != nil {
		t.Fatalf("no control: %v, %v", iin, ok)
	}
	m.OnRequest(nil, 1024, app.FuncDirectOperateNoAck)
	m.OnFragmentSent(nil, fragment(app.FuncDirectOperateNoAck, 1, 0), 0)
	m.OnRetry(nil, 1024, app.FuncDirectOperateNoAck, 1, nil)
	m.OnRequestDone(nil, 1024, app.FuncDirectOperateNoAck, 0, nil)
	if iin, ok := m.waitControls(1, 0); !ok || iin != nil {
		t.Fatalf("no ack: %v, %v", iin, ok)
	}
}
