# Capabilities

`print-capabilities` tells a consumer what an adapter image can do, so that a
test suite can skip what a stack does not support instead of failing on it.

A capability is declared `true` only when the self-tests of this repository
exercise it for that adapter. An upstream library having an API for something
is not enough.

## Document

One JSON object on one line ([schema](../schemas/capabilities.schema.json)):

```json
{
  "schemaVersion": "1.0",
  "adapter": "opendnp3",
  "adapterVersion": "v0.4.2",
  "protocol": "dnp3",
  "upstream": {
    "name": "opendnp3",
    "version": "3.1.2",
    "revision": "26b4c01e4839bbbda8866655e086471c4917ee53",
    "license": "Apache-2.0",
    "language": "C++",
    "independentEngine": true
  },
  "roles": { "server": true, "client": true },
  "features": { "integrityPoll": true, "...": false },
  "pointTypes": ["binaryInputs", "..."],
  "commandTypes": ["g12v1", "g41v1", "..."],
  "clientOperations": ["integrity-poll", "..."]
}
```

An image with the feature `secureAuthentication` adds (contract 1.1):

```json
"secureAuthentication": { "macAlgorithms": ["hmac-sha256-16"], "keyWrapAlgorithms": ["aes-128", "aes-256"],
                          "criticalFunctions": [2, 3, 4, 5, "..."], "aggressiveMode": false }
```

| Field | Meaning |
|-------|---------|
| `macAlgorithms` | Values of `--sa-mac` the image accepts |
| `keyWrapAlgorithms` | Key wrap algorithms, by the length of the update key |
| `criticalFunctions` | Function codes the outstation challenges |
| `aggressiveMode` | 1.6: whether the master can send aggressive mode requests (`client --sa-aggressive`) and the outstation accepts them. False in images of contract 1.5 and earlier |

| Field | Meaning |
|-------|---------|
| `adapter` | Adapter name; the image is `dnp3-interop-<adapter>` |
| `adapterVersion` | Release of this repository the image was built from (`dev` for a local build) |
| `upstream` | The implementation inside: name, exact version and revision, licence, language |
| `upstream.independentEngine` | `false` when the adapter wraps the protocol engine of another adapter, or is OT Fabric's own stack (`own/`). Results from such an adapter do not count as an additional independent implementation |
| `roles` | Which of `server` (outstation) and `client` (master) the image provides |
| `features` | See below; every value is a boolean. Every image of this release lists every feature of the table below; a consumer treats a feature absent from a document (an image of an older release) as false |
| `pointTypes` | Point arrays a fixture may use with this adapter as server |
| `commandTypes` | Control objects the adapter handles as server and sends as client |
| `clientOperations` | Operations of `client` |
| `serverFeatures` | Contract 1.2, optional: features whose value for the server role differs from `features`, which then holds the client role's. The self-tests read a `server:` need from here first |

## Features

A feature without a role in its name applies to both roles: the outstation
serves it and the master sends it.

| Feature | Meaning | opendnp3 | dscsystems | dnp3py ¹ | cbsigma ⁴⁵ | nfmdnp3 ⁴⁶ |
|---------|---------|:--------:|:----------:|:------:|:-------:|:-------:|
| `integrityPoll` | Class 1, 2, 3 and 0 in one READ | yes | yes | yes | yes | yes |
| `eventPoll` | READ of event classes | yes | yes | yes | yes | yes |
| `read` | READ of one group and variation, all objects or a range | yes | yes | yes | yes | yes |
| `readAllObjectsClient` | `read` of all objects of a group (qualifier 0x06), not only a range | yes | no ² | yes | yes | yes |
| `directOperate` | DIRECT OPERATE of g12v1 and g41v1..v4 | yes | yes | yes | yes | yes |
| `selectBeforeOperate` | SELECT, then OPERATE, and `selectRequired` points | yes | yes | yes | yes | yes |
| `parameterErrorWithNotSupported` | Server: the outstation sets IIN2.2 PARAMETER_ERROR with every NOT_SUPPORTED command status, not only for a point that does not exist. A behaviour, not a capability: cases name it either way | yes | no | no | no | no |
| `directOperateNoAckServer` | The outstation applies DIRECT OPERATE NO ACK | yes | yes | yes | yes | no |
| `directOperateNoAckClient` | `operate --mode direct-no-ack` | no ³ | yes | yes | yes | yes |
| `timeSyncLan` | RECORD CURRENT TIME and WRITE g50v3 | yes | yes | yes | yes | yes |
| `timeSyncNonLan` | DELAY MEASURE and WRITE g50v1 | yes | yes | yes | yes | yes |
| `timeSyncOnDemand` | The master synchronizes whether or not the outstation sets NEED_TIME | no ⁴ | yes | yes | yes | yes |
| `restart` | COLD RESTART and WARM RESTART with the delay | yes | yes | yes | yes | yes |
| `restartDelayClient` | `restart` reports the announced delay in `restartDelayMs` | yes | no ⁵ | yes | yes | yes |
| `unsolicited` | ENABLE and DISABLE UNSOLICITED, and events in unsolicited responses | yes | yes | yes | yes | yes |
| `assignClassServer` | The outstation applies ASSIGN CLASS | yes | yes | no | yes | no |
| `assignClassClient` | `assign-class` | yes | no ⁶ | yes | yes | yes |
| `freeze` | IMMEDIATE FREEZE and FREEZE AND CLEAR of g20v0 | yes | yes ⁷ | yes | yes | yes |
| `freezeNoAckServer` | The outstation applies the `_NR` freezes | yes | yes | yes | yes | no |
| `freezeNoAckClient` | `freeze --no-ack` | yes ³⁹ | no ⁸ | yes | yes | yes |
| `octetStrings` | g110 in class 0 and reads | yes | yes | yes | yes | no |
| `tcp` | DNP3 over TCP | yes | yes | yes | yes | yes |
| `udp` | DNP3 over UDP (1.1) | yes ⁹ | yes ¹⁰ | no ¹¹ | yes | no |
| `tls` | DNP3 over TLS (IEC 62351-3), mutual authentication (1.1) | yes ⁹ | yes | no ¹¹ | yes | no |
| `serial` | DNP3 over a serial line (1.1) | yes | yes | no ¹¹ | yes | no |
| `fileTransfer` | File transfer, group 70, in at least one role (`fileServer` or `fileClient`) | no ¹² | yes | yes ⁴⁰ | yes | no |
| `fileServer` | The outstation serves the files of its fixture (1.1) | no ¹² | yes | no | yes | no |
| `fileClient` | `file-get`, `file-put`, `file-ls`, `file-info` (1.1) | no ¹² | yes | yes ⁴⁰ | yes | no |
| `fileDeleteClient` | `file-delete` (1.1) | no ¹² | yes | yes ⁴⁰ | yes | no |
| `fileAppendServer` | The outstation opens a file for appending (1.3) | no ¹² | yes | no ¹¹ | yes | no |
| `fileAppendClient` | `file-put --append` (1.3) | no ¹² | no ¹³ | yes ⁴⁰ | yes | no |
| `fileAuthServer` | The outstation requires AUTHENTICATE_FILE with `--file-user` (1.3) | no ¹² | yes | no ¹¹ | yes | no |
| `fileAuthClient` | `file-authenticate`, `--file-user`, `--file-password` (1.3) | no ¹² | yes | yes ⁴⁰ | yes | no |
| `secureAuthentication` | Secure authentication v5, group 120, in every role of the image (1.1) | no ¹² | yes ¹⁴ | no ¹¹ | yes | no |
| `commandEventsServer` | The outstation records command events (g13, g43) of outputs with a `commandEventClass` (1.2) | no ¹⁵ | yes | no | no | no |
| `commandEventsClient` | The master reports g13 and g43 objects (1.2) | yes | yes | yes ¹⁶ | yes | no |
| `frozenAnalogInputsClient` | The master reports g31 and g33 objects (1.2) | no ¹⁵ | yes | yes ¹⁶ | yes | yes |
| `timeAndIntervalClient` | The master reports g50v4 objects (1.2) | yes | no ¹⁷ | yes ¹⁶ | yes | no |
| `dualEndpointServer` | `server --connect`: the outstation dials (TCP, and TLS where `tls`) (1.2) | yes | yes | yes ⁴¹ | yes | no |
| `dualEndpointClient` | `client --listen`: the master listens, over TCP (1.2) | yes | yes | yes ⁴¹ | yes | no |
| `dualEndpointClientTls` | `client --listen --tls` (1.2) | yes | yes | no ¹¹ | yes | no |
| `securityStatisticsServer` | With secure authentication on, the outstation serves g121 and raises g122 events (1.2) | no ¹² | yes | no | no | no |
| `securityStatisticsClient` | The master reports g121 and g122 objects (1.2) | no ¹² | yes ¹⁸ | no ¹¹ | yes | no |
| `deviceAttributesServer` | The outstation serves the `deviceAttributes` of its fixture (1.3) | no ¹⁹ | yes | no | no | no |
| `deviceAttributesClient` | `attribute-read`, `attribute-write` (1.3) | no ¹⁹ | yes | yes ⁴² | yes | no |
| `multipleControlsClient` | `operate-multi` (1.3) | yes | yes | yes | yes | no |
| `maxControlsServer` | The outstation applies the fixture's `maxControlsPerRequest` (1.3) | yes | yes | no ²⁰ | yes | no |
| `linkConfirmsServer` | `server --link-confirms` (1.3) | no ²¹ | yes | no ²² | no | no |
| `linkConfirmsClient` | `client --link-confirms` (1.3) | no ²¹ | yes | no ²² | yes | no |
| `keepAliveClient` | `client --keep-alive-ms` (1.3) | yes | yes | yes ²² | yes | no |
| `linkStatusEventServer` | The server event `link-status` (1.3) | no ²³ | yes ²³ | no ²³ | yes | no |
| `multipleOutstationsServer` | `server --outstations N` (1.3) | yes | yes ²⁴ | no | yes | no |
| `manageServer` | The outstation accepts the management functions (1.3) | no | yes | no | no | no |
| `manageClient` | `manage` (1.3) | yes | no ²⁵ | yes | yes | yes |
| `broadcastServer` | The outstation carries out a broadcast request and sets IIN1.0 (1.3) | yes | yes | no ²⁶ | yes | no |
| `broadcastEventServer` | The server event `broadcast` (1.3) | no ²⁷ | yes ²³ | no ²⁶ | yes | no |
| `broadcastClient` | `operate --broadcast` (1.3) | no ³ | yes | yes ²⁶ | yes | no |
| `eventBufferServer` | The outstation applies the fixture's `eventBufferSize` and sets IIN2.3 when it overflows (1.3) | yes | yes ²⁸ | yes ²⁸ | yes | no |
| `freezeAtTimeServer` | The outstation applies FREEZE AT TIME (1.3) | no ²⁹ | yes ³⁰ | no ²⁹ | yes | no |
| `freezeAtTimeClient` | `freeze --at` (1.3) | no ³¹ | yes | yes | yes | yes |
| `analogFreezeServer` | The outstation freezes analog inputs into frozen analog inputs (1.3) | no ³² | yes | no ³² | no | no |
| `analogFreezeClient` | `freeze --group 30` (1.3) | yes | no ³³ | yes | yes | yes |
| `deadbandWriteServer` | The outstation applies a deadband written (g34) (1.3) | no ³⁴ | yes | no ³⁴ | yes | no |
| `deadbandWriteClient` | `deadband-write` (1.3) | no ³⁵ | yes | yes | yes | yes |
| `deadbandReadServer` | The outstation serves a read of g34 (1.3) | no ³⁴ | no ³⁶ | no ³⁴ | no | no |
| `deadbandReadClient` | A read of g34 comes back as objects (1.3) | no ³⁵ | no ³⁶ | no ³⁵ | no | no |
| `counterIncrementServer` | `counter-increment` changes a counter of the running server (1.4) | yes ³⁷ | yes | yes | yes | no |
| `frozenCounterEventsServer` | The outstation raises frozen counter events, with g23v5 and g23v6 when asked (1.4) | yes | yes | no ³⁸ | yes | no |
| `frozenCounterEventTimeClient` | The master reports the time of g23v5 and g23v6 (1.4) | yes | yes | yes | yes | no |
| `activateConfigServer` | The outstation answers ACTIVATE_CONFIG with g91v1 and the `manage` event (1.5) | no ⁴³ | yes | no ⁴³ | yes | no |
| `activateConfigClient` | `manage --function activate-config` (1.5) | no ⁴³ | no ²⁵ | yes | yes | no |
| `operateDelayClient` | `operate --mode sbo --operate-delay-ms` (1.5) | no ⁴⁴ | no ⁴⁴ | yes | yes | yes |
| `noConfirmClient` | `client --no-confirm` (1.5) | no ⁴⁴ | no ⁴⁴ | yes | no | no |
| `operateWithoutSelectClient` | `operate --mode operate` (1.5) | no ⁴⁴ | no ⁴⁴ | yes | yes | yes |
| `noUnsolicitedConfirmClient` | `monitor --no-unsolicited-confirm` (1.5) | no ⁴⁴ | no ⁴⁴ | yes | no | no |
| `indexReadServer` | The outstation answers a READ of listed indexes (qualifiers 0x17 and 0x28) with those points (1.6) | yes | yes | no ⁴⁷ | yes | no |
| `indexReadClient` | `read --indexes` (1.6) | no ⁴⁸ | no ⁴⁸ | yes | yes | yes ⁴⁹ |
| `operateMismatchClient` | `operate --mode sbo --operate-code` and `--operate-value` (1.6) | no ⁴⁴ | no ⁴⁴ | no | yes | no |

¹ dnp3py's outstation cannot serve the baseline fixture (no double-bit
inputs, octet strings or per-point variations); it serves the `dnp3py`
fixture (FIXTURES.md). Its `serverFeatures` turn `read` (it ignores ranges and
specific variations), `unsolicited` and `octetStrings` off for the server
role. The adapter builds the requests its master has no call for (everything
but the polls) with dnp3py's application-layer types, and decodes responses
with its decoders.

² The dscsystems adapter reads start-stop ranges and classes, not all objects of a
group (the library can since v0.11.0: COMPATIBILITY.md); `read --group 60 --variation 1..4` works, as a class read.

³ The library's master has no way to send it: opendnp3 has no
direct-operate-no-ack mode, and a request to the broadcast address is not one
its master builds. The flag is a usage error (exit 2).

⁴ opendnp3's master synchronizes only on NEED_TIME and offers no call to do
it on request. The adapter reads the IIN first and fails with `failed` when
NEED_TIME is clear. The baseline outstation sets NEED_TIME until its time is
written, so the operation works against it.

⁵ The dscsystems adapter's `Restart` returns no delay (the library can report
it since v0.11.0); `restartDelayMs` is
null.

⁶ The dscsystems adapter sends no ASSIGN CLASS (the library can since v0.11.0).

⁷ Up to v0.9.1 DSC go-dnp3's FREEZE AND CLEAR left counters without a frozen
counter uncleared; v0.11.0 clears them.

⁸ The dscsystems adapter has no freeze without response: `--no-ack` is a
usage error (exit 2). The library can send one since v0.11.0.

⁹ opendnp3's UDP socket is connected to one peer: its outstation needs
`--udp-peer` (exit 2 without it). Its TLS master does not check the name in
the outstation's certificate, only that the CA signed it.

¹⁰ DSC go-dnp3's UDP outstation answers each datagram to its sender since
v0.11.0 (COMPATIBILITY.md).

¹¹ dnp3py 0.6.0 has TCP only, no file transfer and no secure
authentication.

¹² Not in the library: opendnp3 3.x removed secure authentication and has no
file transfer.

¹³ The dscsystems adapter opens files for writing only (the library can append
since v0.11.0).

¹⁴ DSC go-dnp3's SAv5 is a subset: challenge-reply with MAC algorithm 4
(HMAC-SHA-256, 16 octets), AES-128 or AES-256 key wrap, no aggressive mode
(its outstation refuses an aggressive mode request with error 4), no remote
key management, unsolicited responses not authenticated. The capability
document says so in `secureAuthentication`.

¹⁵ Not in the library: opendnp3's outstation has no command events and no
frozen analogs (opendnp3 does not even parse groups 31 and 33, so a response
with them fails as a whole). Its `pointTypes` say what it serves: the
adapter serves g50v4 (`timeAndIntervals`), read by range and kept out of
class 0 (`typesAllowedInClass0`), as FIXTURES.md has it.

¹⁶ dnp3py's analog decoder takes g31 and g33; its parser frames g13 and g43
and the adapter decodes them. The parser cannot frame g50v4 (it stops at the
block with "unknown_width"), so the adapter frames and decodes that block from
the fragment.

¹⁷ The dscsystems adapter does not report g50v4 objects (the library has a
handler for the type since v0.11.0). DSC go-dnp3's outstation serves them.

¹⁸ The dscsystems adapter reads groups 121 and 122 off the
wire, from responses that hold only them (CONTAINER_CONTRACT.md).

¹⁹ opendnp3 3.x knows no group 0: its outstation answers OBJECT_UNKNOWN and its
master cannot parse it.

²⁰ dnp3py's outstation carries out every control of a request whatever its
`max_controls_per_request`.

²¹ opendnp3 3.x dropped link-layer confirms; it acknowledges them.

²² dnp3py's link layer has no settings. It has the REQUEST_LINK_STATUS frame
builder, which its runner never uses: the adapter writes that frame on the
runner's channel when `--keep-alive-ms` passes, and the runner skips the
answer.

²³ The library answers REQUEST_LINK_STATUS without telling the application;
DSC go-dnp3's does the same with a broadcast request. The DSC go-dnp3 adapter
reads both off the wire.

²⁴ On the library's multidrop bus; the adapter holds the first read of each
connection until every outstation's session has re-attached, which the bus
does not wait for (COMPATIBILITY.md).

²⁵ The dscsystems adapter sends none of the management functions (the library
can since v0.11.0).

²⁶ dnp3py's outstation ignores broadcast addresses. Its master accepts 0xFFFF
as the outstation address (`MasterConfig` allows up to 65535) and sends to it.

²⁷ opendnp3 carries out a broadcast without telling the application.

²⁸ DSC go-dnp3 counts the size over all types; dnp3py per type and class, so a
class holds three times it (FIXTURES.md).

²⁹ opendnp3 and dnp3py answer FREEZE AT TIME with NO_FUNC_CODE_SUPPORT.

³⁰ Up to v0.9.1 DSC go-dnp3 refused time 0 with interval 0 (PARAMETER_ERROR);
v0.11.0 freezes at once (COMPATIBILITY.md).

³¹ opendnp3's master cannot carry the g50v2 of FREEZE AT TIME
(`PerformFunction` headers have no object data).

³² The opendnp3 and dnp3py outstations freeze counters only.

³³ The dscsystems adapter's master freezes counters only (the library can freeze
analog inputs since v0.11.0).

³⁴ opendnp3 answers a write of g34 with an error; dnp3py's outstation has no
deadband to write or read.

³⁵ The library's master cannot write group 34 or decode it.

³⁶ DSC go-dnp3 serves and reports a read of g34 since v0.11.0; the adapter does
not declare it yet.

³⁷ opendnp3 has no read of its database: the adapter holds each counter's
value, and takes every FREEZE AND CLEAR for one of all counters
([contract](CONTAINER_CONTRACT.md#counters-that-change)).

³⁸ dnp3py's outstation has no frozen counter event: its encoder would report
one as a counter event of group 22, so the adapter refuses a class on a frozen
counter. `unsupportedReasons.frozenCounterEventsServer` says so, and the
self-test reports g23v5, g23v6 and the policy as unsupported on it; a change of
a counter, its g22 event and the frozen value are tested all the same.

³⁹ opendnp3 sends IMMED_FREEZE_NR and FREEZE_CLEAR_NR through `PerformFunction`,
whose task then waits for a response that does not come. The adapter shortens
that wait to at most 1 s and takes its response timeout as "sent"; the freeze
is checked by the values it leaves (interop and features).

⁴⁰ dnp3py has the file function codes and frames free-format blocks, but no
group 70 objects: the adapter encodes and decodes g70v2..v7 itself and runs
the open, read or write, close sequence (and AUTHENTICATE_FILE first, with
credentials). Its outstation has no file transfer.

⁴¹ Over TCP, through the runners' own channel injection: the master's
`channel` parameter takes the connection the adapter accepted, the
outstation's connection handler the one it dialled. dnp3py has no TLS, so no
`dualEndpointClientTls`.

⁴² dnp3py's parser frames group 0 (type, length, value per attribute); the
adapter decodes and encodes the values.

⁴³ Not in the library (opendnp3: no function code 31; dnp3py: not in its
`FunctionCode`, and no outstation handler). The dnp3py adapter sends 31 with
an adapter-built g70v8.

⁴⁴ The library's master operates only right after a successful select, and
confirms every response and unsolicited response that asks for it; none of
this can be changed.

⁴⁵ cB-Sigma dnp3 v0.3.2. Each "no" has its reason in the image's
`unsupportedReasons` (`print-capabilities`). In short: the outstation records no
command events (so it cannot serve the `extended` fixture, which also rules out
testing the analog freeze it can do), answers a READ of g34 OBJECT_UNKNOWN,
serves device attribute set 0 only, sends only UNCONFIRMED_USER_DATA, sends g122
events at the fixed thresholds of IEEE 1815-2012 table 7-6, and answers
INITIALIZE_DATA and SAVE_CONFIGURATION with NO_FUNC_CODE_SUPPORT; the master
always confirms. Its known bugs are in [tests/known-bugs.tsv](../tests/known-bugs.tsv).

⁴⁶ nfm-dnp3 1.0.1, a master over TCP only (no server role). The adapter sends
requests through the library and decodes only what the library decodes; each
"no" has its reason in `unsupportedReasons`. Several "yes" features fail
against outstations that ask for confirmations, because of the library's data
link and application layer defects: see
[tests/known-bugs.tsv](../tests/known-bugs.tsv).

⁴⁷ dnp3py's outstation ignores the range of a READ and returns every point of
the type (known bug `dnp3py-read-range-ignored`).

⁴⁸ The library's master builds no READ of listed indexes: opendnp3's `Header`
and DSC go-dnp3's scans take ranges and classes only.

⁴⁹ nfm-dnp3 1.0.1 writes qualifier 0x28 with a one-octet count, so a read of
indexes above 255 is misframed (known bug `nfmdnp3-qualifier-28-index-read`);
up to 255 the adapter sends 0x17, which the library writes correctly.

The own image (`own/go-dnp3`, adapter `otfabric`) is not in this table: its
capabilities are in its image and in [own/go-dnp3/README.md](../own/go-dnp3/README.md).

A capability is a property of the adapter and of the upstream version in the
image. The self-tests read it from the image and skip what a pairing lacks
(the `needs` column of [tests/cases.tsv](../tests/cases.tsv)), so "no" here
means "not tested", never "tested and failing".

## Point types and variations

opendnp3 and dscsystems serve all eight point arrays of the
fixture format, with the static and event variations
[FIXTURES.md](FIXTURES.md#points) lists; dscsystems also serves
`frozenAnalogInputs` and `timeAndIntervals`, opendnp3 `timeAndIntervals`. dnp3py serves the `dnp3py`
fixture (footnote ¹). Every adapter handles and sends all five control objects
(`g12v1`, `g41v1`..`g41v4`). cbsigma serves the eight arrays,
`frozenAnalogInputs` and `timeAndIntervals`; nfmdnp3 has no server role.

The dscsystems server has two limits of its library: the indexes of each
point type must run from 0 without gaps, and `outstation.needTime` must be
true (DSC go-dnp3 asserts NEED_TIME until a master writes the time). It refuses
other fixtures with exit 4.

## Frozen event policy

*Contract 1.4.* `frozenEventPolicies` lists what an outstation does for a
freeze that leaves a frozen value as it was, its default first
([contract](CONTAINER_CONTRACT.md#frozen-event-policy)).

| Outstation | `frozenEventPolicies` | Why |
|------------|-----------------------|-----|
| opendnp3 | `on-change` | The library does the freeze itself with event detection (`FreezeRequestHandler`, `EventMode::Detect`), and tells the application nothing that would allow another mode |
| dscsystems | `always` | The library does the freeze itself and always raises the event (`setFrozen` with `freeze` true), with no setting |
| dnp3py | none | No frozen counter events |
| cbsigma | `on-change` | The library updates the frozen counter with change detection, so an unchanged frozen value raises no event |

A policy that can be set is tested both ways; a fixed one as declared, and for
being the same across freezes and masters.

`frozenEventRetention` is a separate matter: what the outstation keeps of a
point's frozen counter events until a master confirms them, `all` or
`most-recent`. opendnp3 and dscsystems declare `all`, neither of them has a
setting for it, and the self-test holds each to it. cbsigma declares `all`.
dnp3py has no such field: it raises none.

## Rules for consumers

- Read the capabilities from the image under test, not from this page.
- Skip, do not fail, a scenario that needs a feature the adapter declares
  `false`.
- Count independent implementations by `upstream.independentEngine`.
