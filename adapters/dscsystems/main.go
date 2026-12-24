// SPDX-License-Identifier: GPL-3.0-or-later

// Command dnp3-interop is the dnp3-interop adapter for DSC Systems go-dnp3.
//
// It implements the container contract in docs/CONTAINER_CONTRACT.md.
package main

import (
	"io"
	"log/slog"
	"os"
	"slices"
	"strings"
)

const (
	adapter          = "dscsystems"
	schemaVersion    = "1.0"
	defaultFixture   = "/fixtures/baseline/fixture.json"
	defaultReadyFile = "/run/dnp3-interop/ready"
	fixturesDir      = "/fixtures"
	// readyFileMode: the readiness file is empty and only its existence
	// counts (the health check is test -f), so only its owner needs access.
	readyFileMode = 0o600

	exitOK             = 0
	exitFailed         = 1
	exitUsage          = 2
	exitConnectFailed  = 3
	exitFixtureInvalid = 4
)

// Set by the linker; see the Dockerfile.
var (
	adapterVersion   = "dev"
	upstreamVersion  = "unknown"
	upstreamRevision = "unknown"
)

const usage = `usage: dnp3-interop <command>

  server [--fixture PATH] [--bind-address ADDR] [--port N] [--ready-file PATH]
         [--select-timeout-ms N] [--confirm-timeout-ms N] [--outstations N] [LINK] [TRANSPORT] [SA]
         [--tls-cert PATH --tls-key PATH --tls-ca PATH] [--udp-peer HOST:PORT]
         [--connect HOST:PORT [--tls-server-name NAME]] [--file-user U --file-password P] [--link-confirms]
         [--control-socket PATH] [--frozen-event-policy always]
  counter-increment --index N [--by D] [--control-socket PATH] [--timeout-ms N]
  client <operation> --host HOST [--port N] [--connect-timeout-ms N] [--timeout-ms N]
         [--collect-ms N] [--link-confirms] [--keep-alive-ms N] [--broadcast] [LINK] [TRANSPORT] [SA] [operation flags]
         [--tls --tls-ca PATH --tls-cert PATH --tls-key PATH [--tls-server-name NAME]]
         [--udp-local-port N] [--listen [--bind-address ADDR]]
      integrity-poll
      event-poll           [--classes 1,2,3]
      read                 --group G --variation V --start N --stop N   (or --group 60 --variation 1..4)
      operate              --type g12v1|g41v1..4 --index N [--mode direct|sbo|direct-no-ack]
                           g12v1: --code LATCH_ON|LATCH_OFF|PULSE_ON|PULSE_OFF|CLOSE|TRIP
                                  [--count N] [--on-ms N] [--off-ms N]
                           g41:   --value V
      time-sync            [--procedure lan|non-lan]
      restart              [--type cold|warm]
      enable-unsolicited   [--classes 1,2,3]
      disable-unsolicited  [--classes 1,2,3]
      freeze               [--clear] [--group 20|30] [--at immediately|+MS|EPOCH_MS [--interval-ms N]]
      monitor              [--duration-ms N]
      file-get             --name NAME
      file-put             --name NAME --content HEX
      file-ls              --name DIRECTORY
      file-info            --name NAME
      file-delete          --name NAME
                           file operations: [--file-user U --file-password P]
      file-authenticate    --file-user U --file-password P
      operate-multi        --controls g12v1:I:CODE,g41vN:I:VALUE,... [--mode direct|sbo]
      attribute-read       --set N [--variation V]
      attribute-write      --set N --variation V (--text S | --uint N | --int N | --float X | --octets HEX | --bits HEX | --time T)
      deadband-write       --deadbands INDEX:VALUE,...
  print-capabilities
  print-fixture [NAME]
  version

  LINK: [--local-addr N] [--remote-addr N]
  TRANSPORT: [--transport tcp|udp|serial]
             serial: --serial-device PATH [--baud N] [--data-bits 7|8] [--parity none|even|odd] [--stop-bits 1|2]
  SA: [--sa-update-key HEX [--sa-user N] [--sa-mac hmac-sha256-16]]
      server: [--sa-statistics-class 1|2|3] [--sa-statistics-threshold N]

See docs/CONTAINER_CONTRACT.md in https://github.com/otfabric/dnp3-interop
`

// libraryLog sends the library's log to stderr: warnings, or everything with
// DNP3_INTEROP_DEBUG=1.
func libraryLog() *slog.Logger {
	level := slog.LevelWarn
	if os.Getenv("DNP3_INTEROP_DEBUG") == "1" {
		level = slog.LevelDebug
	}
	return slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: level}))
}

func printCapabilities() int {
	emit(object{
		{"schemaVersion", schemaVersion},
		{"adapter", adapter},
		{"adapterVersion", adapterVersion},
		{"protocol", "dnp3"},
		{"upstream", object{
			{"name", "DSC Systems go-dnp3"},
			{"version", upstreamVersion},
			{"revision", upstreamRevision},
			{"license", "GPL-3.0-or-later"},
			{"language", "Go"},
			{"independentEngine", true},
		}},
		{"roles", object{{"server", true}, {"client", true}}},
		{"features", object{
			{"integrityPoll", true},
			{"eventPoll", true},
			{"read", true},
			// The master reads start-stop ranges and classes only.
			{"readAllObjectsClient", false},
			{"directOperate", true},
			{"selectBeforeOperate", true},
			// The outstation sets IIN2.2 only for a control of a point that
			// does not exist.
			{"parameterErrorWithNotSupported", false},
			{"directOperateNoAckServer", true},
			{"directOperateNoAckClient", true},
			{"timeSyncLan", true},
			{"timeSyncNonLan", true},
			{"timeSyncOnDemand", true},
			{"restart", true},
			// The master does not hand the announced delay to the caller.
			{"restartDelayClient", false},
			{"unsolicited", true},
			{"assignClassServer", true},
			// The master has no call for ASSIGN CLASS.
			{"assignClassClient", false},
			{"freeze", true},
			{"freezeNoAckServer", true},
			{"freezeNoAckClient", false},
			{"octetStrings", true},
			{"tcp", true},
			{"udp", true},
			{"tls", true},
			{"serial", true},
			{"fileTransfer", true},
			{"fileServer", true},
			{"fileClient", true},
			{"fileDeleteClient", true},
			// Contract 1.3. AUTHENTICATE_FILE both ways; the outstation
			// appends, the master has no way to open a file for appending.
			{"fileAuthServer", true},
			{"fileAuthClient", true},
			{"fileAppendServer", true},
			{"fileAppendClient", false},
			{"secureAuthentication", true},
			// Contract 1.2. The outstation records command events (g13, g43)
			// when a control reaches the control handler; the master
			// decodes them and frozen analogs, but drops g50v4.
			{"commandEventsServer", true},
			{"commandEventsClient", true},
			{"frozenAnalogInputsClient", true},
			{"timeAndIntervalClient", false},
			// Dual end point: the outstation dials, the master listens, both
			// also over TLS.
			{"dualEndpointServer", true},
			{"dualEndpointClient", true},
			{"dualEndpointClientTls", true},
			// Security statistics: served with secure authentication on;
			// the adapter decodes g121/g122 itself (the library drops them).
			{"securityStatisticsServer", true},
			{"securityStatisticsClient", true},
			// Contract 1.3: device attributes, both roles.
			{"deviceAttributesServer", true},
			{"deviceAttributesClient", true},
			// Several controls in one request, a status for each; the
			// fixture's maxControlsPerRequest.
			{"multipleControlsClient", true},
			{"maxControlsServer", true},
			// Contract 1.3: the fixture's eventBufferSize, and IIN2.3 when it overflows. The library has one buffer for all types.
			{"eventBufferServer", true},
			// Contract 1.3: link-layer confirms both ways, keep-alives from
			// the master, and the server's link-status event (read off the
			// wire).
			{"linkConfirmsServer", true},
			{"linkConfirmsClient", true},
			{"keepAliveClient", true},
			{"linkStatusEventServer", true},
			// Contract 1.3: broadcast both ways (operate --mode
			// direct-no-ack --broadcast); the adapter reads it off the wire.
			{"broadcastServer", true},
			{"broadcastEventServer", true},
			{"broadcastClient", true},
			// Contract 1.3: the outstation accepts the management functions
			// and reports them; the master does not send them.
			{"manageServer", true},
			{"manageClient", false},
			// Contract 1.3: server --outstations N, on a multidrop bus.
			{"multipleOutstationsServer", true},
			// FREEZE AT TIME both ways; the outstation also freezes analog
			// inputs (g30 in a freeze), the master counters only.
			{"freezeAtTimeServer", true},
			{"freezeAtTimeClient", true},
			{"analogFreezeServer", true},
			{"analogFreezeClient", false},
			// Analog deadbands (g34v3): written both ways. The library reads
			// g34 both ways since v0.11.0; the adapter does not use it yet.
			{"deadbandWriteServer", true},
			{"deadbandWriteClient", true},
			{"deadbandReadServer", false},
			{"deadbandReadClient", false},
			// Contract 1.4.
			{"counterIncrementServer", true},
			{"frozenCounterEventsServer", true},
			{"frozenCounterEventTimeClient", true},
			// Contract 1.5: the outstation answers ACTIVATE_CONFIG through the
			// library's ActivateConfig; the master sends neither it, nor an
			// OPERATE apart from its SELECT, and always confirms.
			{"activateConfigServer", true},
			{"activateConfigClient", false},
			{"operateDelayClient", false},
			{"operateWithoutSelectClient", false},
			{"noConfirmClient", false},
			{"noUnsolicitedConfirmClient", false},
			// Contract 1.6: the outstation reads the listed indexes
			// (response.go forEachPointRun); the master reads ranges only.
			{"indexReadServer", true},
			{"indexReadClient", false},
		}},
		// A freeze always raises its event, by the library's design.
		{"frozenEventPolicies", []string{"always"}},
		// Every event stays buffered until confirmed.
		{"frozenEventRetention", "all"},
		{"pointTypes", append(slices.Clone(pointTypes), "timeAndIntervals")},
		{"commandTypes", []string{"g12v1", "g41v1", "g41v2", "g41v3", "g41v4"}},
		{"clientOperations", []string{"integrity-poll", "event-poll", "read", "operate", "time-sync", "restart",
			"enable-unsolicited", "disable-unsolicited", "freeze", "monitor",
			"file-get", "file-put", "file-ls", "file-info", "file-delete", "file-authenticate", "attribute-read", "attribute-write", "operate-multi", "deadband-write"}},
		{"secureAuthentication", object{
			{"macAlgorithms", supportedMACs},
			{"keyWrapAlgorithms", keyWrap},
			{"criticalFunctions", criticalRequest},
			{"aggressiveMode", false},
		}},
	})
	return exitOK
}

func printFixture(name string) int {
	if name == "" || strings.ContainsAny(name, "/\\") || strings.Contains(name, "..") {
		logf("print-fixture: '%s' is not a fixture name", name)
		return exitUsage
	}
	// The name is opened in an os.Root of the fixtures: it cannot leave them.
	root, err := os.OpenRoot(fixturesDir)
	if err != nil {
		logf("print-fixture: no fixtures: %v", err)
		return exitFailed
	}
	defer func() { _ = root.Close() }()
	f, err := root.Open(name + "/fixture.json")
	if err != nil {
		logf("print-fixture: no fixture '%s'", name)
		return exitFailed
	}
	_, copyErr := io.Copy(os.Stdout, f)
	if err := f.Close(); err != nil && copyErr == nil {
		copyErr = err
	}
	if copyErr != nil {
		logf("print-fixture: %v", copyErr)
		return exitFailed
	}
	return exitOK
}

func main() {
	args := os.Args[1:]
	command := "server"
	if len(args) > 0 {
		command, args = args[0], args[1:]
	}
	code := exitUsage
	switch {
	case command == "server":
		code = runServer(args)
	case command == "client":
		code = runClient(args)
	case command == "counter-increment":
		code = runCounterIncrement(args)
	case command == "print-capabilities" && len(args) == 0:
		code = printCapabilities()
	case command == "print-fixture" && len(args) <= 1:
		name := "baseline"
		if len(args) == 1 {
			name = args[0]
		}
		code = printFixture(name)
	case command == "version" && len(args) == 0:
		_, _ = os.Stdout.WriteString("dnp3-interop " + adapter + " " + adapterVersion + " (go-dnp3 " + upstreamVersion + ", " + upstreamRevision + ")\n")
		code = exitOK
	case command == "help" || command == "--help" || command == "-h":
		_, _ = os.Stdout.WriteString(usage)
		code = exitOK
	default:
		_, _ = os.Stderr.WriteString(usage)
	}
	os.Exit(code)
}
