// SPDX-License-Identifier: GPL-3.0-or-later

package main

import (
	"os"

	"github.com/dscsystems/go-dnp3/secevent"
)

// masterPolicy has an outstation serve its own master only, as the contract
// asks (docs/CONTAINER_CONTRACT.md, "--remote-addr": a request from any other
// master address is not answered). DSC go-dnp3 answers whichever master
// addresses it unless its security policy lists the allowed masters, which it
// can since v0.9.1 (secevent.Policy.AllowedMasters with
// RejectUnexpectedMaster): a primary frame from another source is then dropped
// before the link layer acts on it, so it is neither answered nor resets the
// link.
//
// That is the only part of the policy that changes what goes on the wire;
// everything else it turns on only reports (FloodAction stays Observed). The
// MAC lookup is off: a container has no neighbour table worth reading. With
// DNP3_INTEROP_DEBUG=1 the reports go to stderr with the library's log.
func masterPolicy(master uint16) *secevent.Policy {
	debug := os.Getenv("DNP3_INTEROP_DEBUG") == "1"
	p := secevent.DefaultPolicy(secevent.SinkFunc(func(e secevent.Event) {
		if debug {
			logf("security event: %s", e)
		}
	}))
	p.DisableMACLookup = true
	p.AllowedMasters = []uint16{master}
	p.RejectUnexpectedMaster = true
	return p
}
