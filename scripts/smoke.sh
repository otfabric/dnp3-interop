#!/usr/bin/env bash
# Container-contract smoke test for one adapter image.
#
# Usage: smoke.sh <adapter>          e.g. smoke.sh opendnp3
#
# Checks the parts of docs/CONTAINER_CONTRACT.md that do not need a second
# adapter: the command surface, capabilities, the baked fixture, readiness,
# the server event stream, exit codes and a clean stop on SIGTERM.
#
# An adapter without the server role is checked against the server of
# SMOKE_SERVER (default opendnp3), and its "server" command must exit 2.
#
# Environment: REGISTRY, VERSION (image tag, default dev), VERBOSE=1,
#              REPORT_DIR (keeps the capability document when set),
#              SMOKE_SERVER, SMOKE_SERVER_FIXTURE (the fixture SMOKE_SERVER
#              serves, default baseline).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

ADAPTER="${1:?usage: smoke.sh <adapter>}"
IMAGE="$(image_of "${ADAPTER}")"
require_tools
trap cleanup EXIT
network_up
log "${IMAGE}"

expect_exit() {  # expect_exit <code> <label> <docker run args...>
    local want="$1" label="$2"; shift 2
    docker run --rm --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" "$@" >/dev/null 2>&1
    local got=$?
    if [[ "${got}" == "${want}" ]]; then ok "${label}: exit ${got}"; else fail "${label}: exit ${got}, want ${want}"; fi
}

# ---- capabilities ----
caps=$(docker run --rm "${IMAGE}" print-capabilities 2>/dev/null)
if [[ -n "${REPORT_DIR:-}" ]]; then
    mkdir -p "${REPORT_DIR}"
    RESULTS_FILE="${REPORT_DIR}/results-smoke-${ADAPTER}.tsv"
    : > "${RESULTS_FILE}"
    printf '%s\n' "${caps}" > "${REPORT_DIR}/capabilities-${ADAPTER}.json"
fi
if jq -e --arg a "${ADAPTER}" '
        .schemaVersion == "1.0" and .adapter == $a and .protocol == "dnp3"
        and (.adapterVersion | type == "string") and (.upstream.name | type == "string")
        and (.upstream.version | type == "string") and (.upstream.license | type == "string")
        and (.upstream.independentEngine | type == "boolean")
        and (.roles.server | type == "boolean") and (.roles.client | type == "boolean")
        and (.features | type == "object") and ([.features[] | type == "boolean"] | all)
        and (.pointTypes | type == "array") and (.commandTypes | type == "array")
        and (.clientOperations | type == "array")' <<<"${caps}" >/dev/null 2>&1
then ok "print-capabilities"; else fail "print-capabilities is not a valid capability document: ${caps}"; fi
if [[ $(wc -l <<<"${caps}") -eq 1 ]]; then ok "print-capabilities is one line"; else fail "print-capabilities printed more than one line"; fi
serves=false
jq -e '.roles.server == true' <<<"${caps}" >/dev/null 2>&1 && serves=true
# The fixture the adapter's own server serves: the baseline, or (dnp3py) the
# dnp3py fixture when its point types do not cover the baseline's.
FIXTURE=baseline
if [[ "${serves}" == true ]] && ! jq -e '.pointTypes | index("doubleBitInputs") and index("octetStrings")' \
        <<<"${caps}" >/dev/null 2>&1; then
    FIXTURE=dnp3py
fi
FIXTURE_ARGS=(--fixture "/fixtures/${FIXTURE}/fixture.json")
SERVER_ADAPTER="${ADAPTER}"
if [[ "${serves}" == false ]]; then
    SERVER_ADAPTER="${SMOKE_SERVER:-opendnp3}"
    log "no server role: client checks against $(image_of "${SERVER_ADAPTER}")"
fi
version=$(docker run --rm "${IMAGE}" version 2>/dev/null)
if [[ "${version}" == "dnp3-interop ${ADAPTER} "* ]]; then ok "version"; else fail "version printed: ${version}"; fi

# ---- the baked fixture is the repository's ----
for fixture in baseline dnp3py; do
    if diff -q <(docker run --rm "${IMAGE}" print-fixture "${fixture}" 2>/dev/null) "${ROOT}/fixtures/${fixture}/fixture.json" >/dev/null
    then ok "print-fixture ${fixture}"; else fail "print-fixture ${fixture} differs from fixtures/${fixture}/fixture.json"; fi
done
expect_exit 1 "print-fixture of an unknown name" "${IMAGE}" print-fixture no-such-fixture
expect_exit 2 "print-fixture of a name with a /" "${IMAGE}" print-fixture baseline/fixture.json
expect_exit 2 "print-fixture of a name with .." "${IMAGE}" print-fixture ..

# ---- usage errors never touch the network ----
# (Without a command the image runs "server": that is its default.)
expect_exit 2 "unknown command" "${IMAGE}" frobnicate
expect_exit 2 "client without --host" "${IMAGE}" client integrity-poll
expect_exit 2 "client with an unknown operation" "${IMAGE}" client frobnicate --host nowhere
expect_exit 2 "client with an unknown flag" "${IMAGE}" client integrity-poll --host nowhere --frobnicate 1
expect_exit 2 "operate without --index" "${IMAGE}" client operate --host nowhere --type g12v1 --code LATCH_ON
expect_exit 2 "operate with a bad code" "${IMAGE}" client operate --host nowhere --type g12v1 --index 0 --code ON
expect_exit 2 "operate with a value out of range" "${IMAGE}" client operate --host nowhere --type g41v2 --index 0 --value 99999
expect_exit 2 "event-poll of class 0" "${IMAGE}" client event-poll --host nowhere --classes 0
expect_exit 2 "a link address out of range" "${IMAGE}" client integrity-poll --host nowhere --remote-addr 65520
expect_exit 2 "server with an unknown flag" "${IMAGE}" server --frobnicate
expect_exit 2 "server with a link address out of range" "${IMAGE}" server --local-addr 70000

# ---- contract 1.1: flags that are wrong whatever the image has ----
expect_exit 2 "an unknown transport" "${IMAGE}" client integrity-poll --host nowhere --transport carrier-pigeon
expect_exit 2 "client --tls without certificates" "${IMAGE}" client integrity-poll --host nowhere --tls
expect_exit 2 "server --tls-cert without key and CA" "${IMAGE}" server --tls-cert /nowhere.pem
expect_exit 2 "TLS over UDP" "${IMAGE}" client integrity-poll --host nowhere --transport udp --tls \
    --tls-ca /a --tls-cert /b --tls-key /c
expect_exit 2 "serial without a device" "${IMAGE}" client integrity-poll --transport serial
expect_exit 2 "a file operation without --name" "${IMAGE}" client file-get --host nowhere
expect_exit 2 "--connect with --port" "${IMAGE}" server --connect master:20000 --port 20001
expect_exit 2 "--listen with --host" "${IMAGE}" client integrity-poll --listen --host nowhere
expect_exit 2 "freeze --interval-ms without --at" "${IMAGE}" client freeze --host nowhere --interval-ms 1000
expect_exit 2 "freeze --at with --clear" "${IMAGE}" client freeze --host nowhere --at immediately --clear
expect_exit 2 "counter-increment without --index" "${IMAGE}" counter-increment
expect_exit 2 "counter-increment with an unknown flag" "${IMAGE}" counter-increment --index 0 --frobnicate 1
expect_exit 2 "counter-increment by zero" "${IMAGE}" counter-increment --index 0 --by 0
# Without counterIncrementServer the command does not exist: a usage error.
if jq -e '.features.counterIncrementServer == true' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 3 "counter-increment without a server" "${IMAGE}" counter-increment --index 0
else
    expect_exit 2 "counter-increment on an image without counterIncrementServer" "${IMAGE}" counter-increment --index 0
fi
for policy in on-change always; do
    jq -e --arg p "${policy}" '.frozenEventPolicies | index($p)' <<<"${caps}" >/dev/null 2>&1 \
        || expect_exit 2 "--frozen-event-policy ${policy}, which the outstation does not have" "${IMAGE}" server --frozen-event-policy "${policy}"
done
expect_exit 2 "operate-multi with a malformed control" "${IMAGE}" client operate-multi --host nowhere --controls g12v1:0
expect_exit 2 "an update key of the wrong length" "${IMAGE}" client integrity-poll --host nowhere --sa-update-key 0011
if ! jq -e '.features.secureAuthentication' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "secure authentication without the feature" "${IMAGE}" client integrity-poll --host nowhere \
        --sa-update-key 000102030405060708090a0b0c0d0e0f
fi
if jq -e '.features.multipleOutstationsServer' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--outstations that take in the master's address" "${IMAGE}" server --outstations 2 --remote-addr 1025
fi
if jq -e '.features.secureAuthentication' <<<"${caps}" >/dev/null 2>&1; then
    # A MAC algorithm of the contract that the image does not list is a usage error.
    for mac in hmac-sha1-4 hmac-sha1-8 hmac-sha1-10 hmac-sha256-8 hmac-sha256-16 aes-gmac; do
        jq -e --arg m "${mac}" '.secureAuthentication.macAlgorithms | index($m)' <<<"${caps}" >/dev/null 2>&1 && continue
        expect_exit 2 "--sa-mac ${mac}, which the image does not list" "${IMAGE}" client integrity-poll --host nowhere \
            --sa-update-key 000102030405060708090a0b0c0d0e0f --sa-mac "${mac}"
        break
    done
    expect_exit 2 "an unknown --sa-mac" "${IMAGE}" client integrity-poll --host nowhere \
        --sa-update-key 000102030405060708090a0b0c0d0e0f --sa-mac hmac-md5
fi
if jq -e '.features.operateDelayClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--operate-delay-ms without --mode sbo" "${IMAGE}" client operate --host nowhere --type g41v1 --index 0 --value 1 --operate-delay-ms 10
fi
if ! jq -e '.features.operateWithoutSelectClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--mode operate, which the image does not declare" "${IMAGE}" client operate --host nowhere --type g41v1 --index 0 --value 1 --mode operate
fi
if jq -e '.features.indexReadClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "read --indexes with --start" "${IMAGE}" client read --host nowhere --group 1 --variation 0 --indexes 1 --start 0 --stop 1
    expect_exit 2 "read --indexes with an index above 65535" "${IMAGE}" client read --host nowhere --group 1 --variation 0 --indexes 65536
fi
if jq -e '.secureAuthentication.aggressiveMode' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--sa-aggressive without --sa-update-key" "${IMAGE}" client operate --host nowhere --type g12v1 --index 0 --code LATCH_ON --sa-aggressive
fi
if jq -e '.features.activateConfigClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "manage --spec without activate-config" "${IMAGE}" client manage --host nowhere --function save-configuration --spec a
fi
if jq -e '.features.fileAuthClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "file-info with credentials" "${IMAGE}" client file-info --host nowhere --name /a --file-user u --file-password p
fi
if jq -e '.features.manageClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "manage with an unknown function" "${IMAGE}" client manage --host nowhere --function reboot
fi
if jq -e '.features.broadcastClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--broadcast without --mode direct-no-ack" "${IMAGE}" client operate --host nowhere --type g41v1 --index 0 --value 1 --broadcast
fi
if jq -e '.features.deadbandWriteClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "deadband-write with a negative deadband" "${IMAGE}" client deadband-write --host nowhere --deadbands 4:-1
fi
if jq -e '.features.fileAuthClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--file-user without --file-password" "${IMAGE}" client file-get --host nowhere --name /a --file-user u
fi
if ! jq -e '.features.fileClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "a file operation without the feature" "${IMAGE}" client file-get --host nowhere --name /a
fi
for feature in udp serial; do
    if ! jq -e --arg f "${feature}" '.features[$f]' <<<"${caps}" >/dev/null 2>&1; then
        expect_exit 2 "--transport ${feature} without the feature" "${IMAGE}" client integrity-poll --host nowhere \
            --transport "${feature}"
    fi
done
# Every operation of the contract that the image does not list, and every
# flag whose feature it declares false, is a usage error: never a fake success
# and never a request on the wire (AGENTS.md, rule 3).
for op in integrity-poll event-poll read operate operate-multi time-sync restart enable-unsolicited \
        disable-unsolicited assign-class freeze monitor manage deadband-write file-get file-put file-ls \
        file-info file-delete file-authenticate attribute-read attribute-write; do
    jq -e --arg o "${op}" '.clientOperations | index($o)' <<<"${caps}" >/dev/null 2>&1 \
        || expect_exit 2 "${op}, which the image does not list" "${IMAGE}" client "${op}" --host nowhere
done
declared_false() { jq -e --arg f "$1" '.features[$f] == false' <<<"${caps}" >/dev/null 2>&1; }
declared_false directOperateNoAckClient && expect_exit 2 "--mode direct-no-ack without the feature" "${IMAGE}" \
    client operate --host nowhere --type g41v1 --index 0 --value 1 --mode direct-no-ack
declared_false freezeNoAckClient && expect_exit 2 "freeze --no-ack without the feature" "${IMAGE}" \
    client freeze --host nowhere --no-ack
declared_false freezeAtTimeClient && expect_exit 2 "freeze --at without the feature" "${IMAGE}" \
    client freeze --host nowhere --at immediately
declared_false analogFreezeClient && expect_exit 2 "freeze --group 30 without the feature" "${IMAGE}" \
    client freeze --host nowhere --group 30
declared_false readAllObjectsClient && expect_exit 2 "read of all objects without the feature" "${IMAGE}" \
    client read --host nowhere --group 1 --variation 0
# A variation other than 0 and, for --broadcast, a mode the image has: the
# only reason left for a usage error is the missing feature.
declared_false indexReadClient && expect_exit 2 "read --indexes without the feature" "${IMAGE}" \
    client read --host nowhere --group 1 --variation 2 --indexes 1
if declared_false broadcastClient && jq -e '.features.directOperateNoAckClient' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--broadcast without the feature" "${IMAGE}" \
        client operate --host nowhere --type g41v1 --index 0 --value 1 --mode direct-no-ack --broadcast
fi
declared_false operateDelayClient && expect_exit 2 "--operate-delay-ms without the feature" "${IMAGE}" \
    client operate --host nowhere --type g41v1 --index 0 --value 1 --mode sbo --operate-delay-ms 10
declared_false operateMismatchClient && expect_exit 2 "--operate-code without the feature" "${IMAGE}" \
    client operate --host nowhere --type g12v1 --index 0 --code LATCH_ON --mode sbo --operate-code LATCH_OFF
declared_false operateMismatchClient && expect_exit 2 "--operate-value without the feature" "${IMAGE}" \
    client operate --host nowhere --type g41v1 --index 0 --value 1 --mode sbo --operate-value 2
declared_false noConfirmClient && expect_exit 2 "--no-confirm without the feature" "${IMAGE}" \
    client integrity-poll --host nowhere --no-confirm
declared_false noUnsolicitedConfirmClient && expect_exit 2 "--no-unsolicited-confirm without the feature" "${IMAGE}" \
    client monitor --host nowhere --no-unsolicited-confirm
declared_false linkConfirmsClient && expect_exit 2 "--link-confirms without the feature" "${IMAGE}" \
    client integrity-poll --host nowhere --link-confirms
declared_false keepAliveClient && expect_exit 2 "--keep-alive-ms without the feature" "${IMAGE}" \
    client integrity-poll --host nowhere --keep-alive-ms 1000
declared_false tls && expect_exit 2 "--tls without the feature" "${IMAGE}" \
    client integrity-poll --host nowhere --tls --tls-cert /a --tls-key /b --tls-ca /c
declared_false dualEndpointClient && expect_exit 2 "--listen without the feature" "${IMAGE}" \
    client integrity-poll --listen
if jq -e '.features.dualEndpointClient and .features.dualEndpointClientTls == false' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--listen --tls without the feature" "${IMAGE}" \
        client integrity-poll --listen --tls --tls-cert /a --tls-key /b --tls-ca /c
fi
if jq -e '.features.fileClient and .features.fileAppendClient == false' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "file-put --append without the feature" "${IMAGE}" client file-put --host nowhere --name /a --content 00 --append
fi
if jq -e '.clientOperations | index("manage")' <<<"${caps}" >/dev/null 2>&1 && declared_false activateConfigClient; then
    expect_exit 2 "activate-config without the feature" "${IMAGE}" client manage --host nowhere --function activate-config
fi
if jq -e '.features.secureAuthentication and .secureAuthentication.aggressiveMode != true' <<<"${caps}" >/dev/null 2>&1; then
    expect_exit 2 "--sa-aggressive without aggressive mode" "${IMAGE}" client operate --host nowhere --type g12v1 --index 0 \
        --code LATCH_ON --sa-update-key 000102030405060708090a0b0c0d0e0f --sa-aggressive
fi
for fixture in files extended attributes controls events; do
    if diff -q <(docker run --rm "${IMAGE}" print-fixture "${fixture}" 2>/dev/null) "${ROOT}/fixtures/${fixture}/fixture.json" >/dev/null
    then ok "print-fixture ${fixture}"; else fail "print-fixture ${fixture} differs from fixtures/${fixture}/fixture.json"; fi
done

if [[ "${serves}" == true ]]; then
    # ---- an invalid fixture stops the server before it listens ----
    bad=$(mktemp -d)
    trap 'rm -rf "${bad}"; cleanup' EXIT
    chmod 755 "${bad}"
    jq '.binaryOutputs[0].target = 9' "${ROOT}/fixtures/${FIXTURE}/fixture.json" > "${bad}/fixture.json"
    chmod 644 "${bad}/fixture.json"
    expect_exit 4 "server with an invalid fixture" -v "${bad}:/bad:ro" "${IMAGE}" server --fixture /bad/fixture.json
    expect_exit 4 "server with a missing fixture" "${IMAGE}" server --fixture /no/such/fixture.json
    # A fixture with files needs the feature fileServer (contract 1.1).
    if jq -e '.features.fileServer' <<<"${caps}" >/dev/null 2>&1; then
        name=$(start_server "${ADAPTER}" --fixture /fixtures/files/fixture.json)
        if wait_ready "${name}"; then ok "server serves the files fixture"; else fail "server does not serve the files fixture"; fi
        stop_server "${name}"
    else
        expect_exit 4 "server without file transfer refuses the files fixture" "${IMAGE}" server \
            --fixture /fixtures/files/fixture.json
    fi
    # The extended fixture needs frozen analogs, g50v4 and command events (1.2).
    if jq -e '.features.commandEventsServer and (.pointTypes | index("frozenAnalogInputs") and index("timeAndIntervals"))' \
            <<<"${caps}" >/dev/null 2>&1; then
        name=$(start_server "${ADAPTER}" --fixture /fixtures/extended/fixture.json)
        if wait_ready "${name}"; then ok "server serves the extended fixture"; else fail "server does not serve the extended fixture"; fi
        stop_server "${name}"
    else
        expect_exit 4 "server refuses the extended fixture" "${IMAGE}" server --fixture /fixtures/extended/fixture.json
    fi
    # The attributes fixture needs device attributes (1.3).
    if jq -e '.features.deviceAttributesServer' <<<"${caps}" >/dev/null 2>&1; then
        name=$(start_server "${ADAPTER}" --fixture /fixtures/attributes/fixture.json)
        if wait_ready "${name}"; then ok "server serves the attributes fixture"; else fail "server does not serve the attributes fixture"; fi
        stop_server "${name}"
    else
        expect_exit 4 "server refuses the attributes fixture" "${IMAGE}" server --fixture /fixtures/attributes/fixture.json
    fi
else
    expect_exit 2 "server of an adapter without the server role" "${IMAGE}" server
fi

# ---- a connection that cannot be made ----
doc=$(run_client "${ADAPTER}" integrity-poll --host "no-such-host-${RUN_ID}" --connect-timeout-ms 1500); CLIENT_EXIT=$?
if [[ "${CLIENT_EXIT}" == 3 ]] && jq -e '.ok == false and .error.code == "connect-failed" and .connected == false' <<<"${doc}" >/dev/null 2>&1
then ok "connect failure: exit 3 and a result document"; else fail "connect failure: exit ${CLIENT_EXIT}, ${doc}"; fi

# ---- a value JSON cannot carry is a failure, never a silent success ----
# scripts/nan-outstation.py answers a READ with a g30v5 point whose value is
# NaN. The master must print one valid result document with ok false and exit
# 1: not exit 0 with no document, a NaN token or null for the value. It runs
# in the pinned Python image of the tooling (versions.yaml), its source passed
# on the command line, so nothing is mounted. Adapters before v0.13.4 print
# such a value in other ways (RELEASE.md, v0.13.4): an image of an earlier
# release, as a re-qualification tests, is not tested here and says so.
nan_tested=true
adapter_version="$(jq -r '.adapterVersion' <<<"${caps}" 2>/dev/null)"
if [[ "${adapter_version}" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] \
    && (( BASH_REMATCH[1] * 1000000 + BASH_REMATCH[2] * 1000 + BASH_REMATCH[3] < 13004 )); then
    nan_tested=false
    record skip "a NaN value: not tested, adapter ${adapter_version} is older than v0.13.4"
    log "skip: a NaN value: not tested, adapter ${adapter_version} is older than v0.13.4"
fi
if [[ "${nan_tested}" == true ]] && jq -e '.roles.client == true' <<<"${caps}" >/dev/null 2>&1; then
    nan_image="${PYTHON_IMAGE:-${TOOLS_REGISTRY:-docker.io}/$(sed -nE 's|^  python: "([^"]+)".*$|\1|p' "${ROOT}/versions.yaml")}"
    nan_name="nan-${ADAPTER}-${RUN_ID}"
    docker run -d --name "${nan_name}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" \
        "${nan_image}" python3 -I -c "$(cat "${ROOT}/scripts/nan-outstation.py")" >/dev/null
    if wait_for 30 docker exec "${nan_name}" python3 -c 'import socket; socket.create_connection(("127.0.0.1", 20000), 1).close()'; then
        doc=$(run_client "${ADAPTER}" integrity-poll --host "${nan_name}" --timeout-ms 5000); CLIENT_EXIT=$?
        if [[ "${CLIENT_EXIT}" == 1 ]] && [[ $(wc -l <<<"${doc}") -eq 1 ]] \
            && jq -e '.ok == false and .error.code == "failed" and .connected == true
                and (.error.message | test("NaN or infinite"))' <<<"${doc}" >/dev/null 2>&1
        then ok "a NaN value: exit 1 and a failure document"; else fail "a NaN value: exit ${CLIENT_EXIT}, ${doc}"; fi
    else
        fail "the NaN outstation did not start"
    fi
    docker rm -f "${nan_name}" >/dev/null 2>&1
fi

# ---- server: readiness, events, operations, clean stop ----
SERVER_FIXTURE_ARGS=()
[[ "${SERVER_ADAPTER}" == "${ADAPTER}" ]] && SERVER_FIXTURE_ARGS=("${FIXTURE_ARGS[@]}")
SERVER_FIXTURE="${SMOKE_SERVER_FIXTURE:-baseline}"
[[ "${SERVER_ADAPTER}" == "${ADAPTER}" ]] && SERVER_FIXTURE="${FIXTURE}"
[[ "${SERVER_FIXTURE}" != baseline && "${SERVER_ADAPTER}" != "${ADAPTER}" ]] \
    && SERVER_FIXTURE_ARGS=(--fixture "/fixtures/${SERVER_FIXTURE}/fixture.json")
name=$(start_server "${SERVER_ADAPTER}" "${SERVER_FIXTURE_ARGS[@]}")
if wait_ready "${name}"; then ok "server becomes ready"; else fail "server did not become ready"; finish; exit 1; fi
first=$(docker logs "${name}" 2>/dev/null | head -1)
if jq -e --arg a "${SERVER_ADAPTER}" --arg f "${SERVER_FIXTURE}" '.event == "ready" and .adapter == $a and .fixture == $f
        and .linkAddress == 1024 and .masterAddress == 1 and (.address | type == "string")' <<<"${first}" >/dev/null 2>&1
then ok "ready event"; else fail "first stdout line is not the ready event: ${first}"; fi

doc=$(run_client "${ADAPTER}" integrity-poll --host "${name}"); CLIENT_EXIT=$?
if [[ "${CLIENT_EXIT}" == 0 ]] && jq -e --arg a "${ADAPTER}" '
        .schemaVersion == "1.0" and .adapter == $a and .operation == "integrity-poll" and .ok == true
        and .error == null and .connected and (.iin | type == "array") and (.iin | index("NEED_TIME") != null)
        and (.elapsedMs | type == "number") and (.objects | length) > 0
        and ([.objects[] | (.group, .variation, .index, .value, .unsolicited) != null] | all)' <<<"${doc}" >/dev/null 2>&1
then ok "client result document"; else fail "integrity-poll: exit ${CLIENT_EXIT}, ${doc}"; fi
if [[ $(wc -l <<<"${doc}") -eq 1 ]]; then ok "client result is one line"; else fail "client printed more than one line on stdout"; fi

run_client "${ADAPTER}" operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" >/dev/null
run_client "${ADAPTER}" time-sync --host "${name}" >/dev/null
run_client "${ADAPTER}" restart --type warm --host "${name}" >/dev/null
sleep 0.3
events=$(docker logs "${name}" 2>/dev/null)
if grep -v '^{' <<<"${events}" | grep -q .; then fail "server stdout has lines that are not JSON"; else ok "server stdout is JSON Lines only"; fi
for want in \
    '.event == "connection-opened"' \
    '.event == "command" and .function == "direct-operate" and .type == "g12v1" and .index == 0 and .code == 3 and .count == 1 and .status == "SUCCESS"' \
    '.event == "time-sync" and (.time | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}\\.[0-9]{3}Z$"))' \
    '.event == "restart" and .type == "warm"' \
    '.event == "connection-closed"'
do
    if jq -e -s "map(select(${want})) | length > 0" <<<"${events}" >/dev/null 2>&1; then ok "event: ${want}"; else fail "no server event with ${want}"; fi
done

if [[ "${serves}" == false ]]; then
    stop_server "${name}"
    finish
    exit
fi

docker stop -t 10 "${name}" >/dev/null
code=$(docker inspect --format '{{.State.ExitCode}}' "${name}")
last=$(docker logs "${name}" 2>/dev/null | tail -1)
if [[ "${code}" == 0 ]]; then ok "SIGTERM: exit 0"; else fail "SIGTERM: exit ${code}"; fi
if jq -e '.event == "stopped"' <<<"${last}" >/dev/null 2>&1; then ok "stopped event"; else fail "last stdout line is not the stopped event: ${last}"; fi
stop_server "${name}"

# ---- another address and port ----
name=$(start_server "${ADAPTER}" "${FIXTURE_ARGS[@]}" --bind-address 0.0.0.0 --port 20002)
if wait_ready "${name}"; then
    first=$(docker logs "${name}" 2>/dev/null | head -1)
    if jq -e '.address == "0.0.0.0:20002"' <<<"${first}" >/dev/null 2>&1; then ok "ready event of --bind-address and --port"
    else fail "--bind-address 0.0.0.0 --port 20002: ready event ${first}"; fi
    doc=$(run_client "${ADAPTER}" integrity-poll --host "${name}" --port 20002)
    if jq -e '.ok' <<<"${doc}" >/dev/null 2>&1; then ok "client on --port 20002"; else fail "client on --port 20002: ${doc}"; fi
else
    fail "server with --bind-address and --port did not become ready"
fi
stop_server "${name}"

# ---- a port that is already taken ----
name=$(start_server "${ADAPTER}" "${FIXTURE_ARGS[@]}"); wait_ready "${name}"
docker exec "${name}" /usr/local/bin/dnp3-interop server --ready-file /tmp/second "${FIXTURE_ARGS[@]}" >/dev/null 2>&1
code=$?
if [[ "${code}" != 0 ]]; then ok "second server on a busy port fails (exit ${code})"; else fail "second server on a busy port exited 0"; fi
stop_server "${name}"

# ---- faults: what a broken or vanished master leaves behind ----
# Three connections from inside the server's container (bash's /dev/tcp, so
# nothing but the image is needed), one after the other, each closed before
# the next opens: line noise and a frame whose header CRC is wrong; a frame
# that stops in the middle of its user data; a REQUEST_LINK_STATUS whose
# answer is left unread, so that the close is a TCP reset rather than a FIN
# (when the outstation answers; otherwise a FIN after the read times out).
# Afterwards the outstation must still run and answer an integrity poll on a
# new connection. The frames are to the baseline's outstation 1024 from
# master 1 (IEEE 1815-2012 clause 9.2: 0x0564, length, control, destination,
# source, CRC).
name=$(start_server "${ADAPTER}" "${FIXTURE_ARGS[@]}")
if wait_ready "${name}"; then
    # shellcheck disable=SC2016 # expanded by the bash of the container
    docker exec "${name}" bash -c '
        send() { exec 3<>/dev/tcp/127.0.0.1/20000 || exit 1; printf "$1" >&3; }
        send "\x00\xff\x05\x05\x64\x05\xc9\x00\x04\x01\x00\x00\x00\x05\x64"; sleep 0.3; exec 3>&-
        send "\x05\x64\x14\xc4\x00\x04\x01\x00\xe9\xb6\xc0\xc1\x01\x3c\x02"; sleep 0.3; exec 3>&-
        send "\x05\x64\x05\xc9\x00\x04\x01\x00\x98\x81"; read -r -t 3 -N 1 _ <&3; exec 3>&-
        exit 0' >/dev/null 2>&1
    sent=$?
    if [[ "${sent}" == 0 ]]; then ok "faults: the three connections were made"; else fail "faults: could not connect from inside the server (exit ${sent})"; fi
    state=$(docker inspect --format '{{.State.Status}}' "${name}" 2>/dev/null)
    if [[ "${state}" == running ]]; then ok "faults: the server still runs"; else fail "faults: the server is ${state} after the faults"; fi
    doc=$(run_client "${ADAPTER}" integrity-poll --host "${name}")
    if jq -e '.ok' <<<"${doc}" >/dev/null 2>&1; then ok "faults: an integrity poll afterwards succeeds"
    else fail "faults: an integrity poll after the faults: ${doc}"; docker logs --tail 20 "${name}" >&2 2>/dev/null; fi
else
    fail "faults: the server did not become ready"
fi
stop_server "${name}"

finish
