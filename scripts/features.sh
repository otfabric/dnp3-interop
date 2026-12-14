#!/usr/bin/env bash
# Cross-stack self-test of the parts of container contract 1.1: the
# transports (TLS, UDP, serial), file transfer and secure authentication.
#
# Usage: features.sh <adapter> [<adapter> ...]
#
# For every client/server pairing that declares a feature in
# print-capabilities:
#   tls     an integrity poll, a control and its events over TLS; a master
#           that does not trust the outstation's certificate cannot connect;
#           an outstation does not serve a master whose certificate it does
#           not trust
#   udp     an integrity poll, a control and its events over UDP
#   serial  the same over a pseudo-terminal line bridged by socat
#   files   reading, listing, describing, writing and deleting files of the
#           files fixture; the refusal of a file that does not exist; the
#           server's file events; the same listing and descriptors for
#           every master; (contract 1.3) appending to a file, and an
#           outstation that requires AUTHENTICATE_FILE: refusal without
#           credentials and with a wrong password, reads and writes with them
#   sa-aggressive, sa-sha1 (contract 1.6) aggressive mode after a
#           challenged SELECT, and HMAC-SHA-1 truncated to 10 octets
#   sa      secure authentication: reads and controls with the shared update
#           key, the server's auth events, refusal of a wrong key, of a wrong
#           user and of a master without authentication
#   reverse (contract 1.2) dual end point: the outstation dials a master
#           that listens, over TCP and, where declared, TLS
#   stats   (contract 1.2) security statistics: g121 by read and g122 events
#           from an outstation with secure authentication on
#   attributes (contract 1.3) device attributes of the attributes fixture:
#           read all of a set and one, write the writable ones and read them
#           back, refusal of a read-only one, the server's events
#   controls (contract 1.3) several controls in one request, direct and
#           select-before-operate, a refused one among them, and the limit
#           of the controls fixture (two per request)
#   freeze  (contract 1.3) FREEZE AT TIME, at once and scheduled, and the
#           freeze of analog inputs into frozen analog inputs
#   deadbands (contract 1.3) an analog deadband written (g34v3) holds back
#           an event of a smaller change and lets a larger one through, and
#           reads back (g34) where declared
#   outstations (contract 1.3) two outstations on one port: each reached by
#           its link address with its own database, no answer from a third
#   manage  (contract 1.3) the management functions 15..19: accepted and
#           reported where declared, refused elsewhere
#   broadcast (contract 1.3) a DIRECT OPERATE NO ACK to 0xFFFF: carried out,
#           IIN1.0 in the next response, the server's broadcast event
#   link    (contract 1.3) link-layer confirms from the master and from the
#           outstation, and keep-alives (REQUEST_LINK_STATUS) on an idle link
#           with the server's link-status events where it reports them
#   events  (contract 1.3) the events fixture's buffer of three overflows:
#           IIN2.3, the events that did not fit lost, and IIN2.3 cleared
#           once the master has confirmed what was reported
#   points  (contract 1.2) the extended fixture: frozen analog inputs (g31),
#           command events of the outputs (g13, g43) with the status of the
#           control, and a time and interval object (g50v4)
#   large   the large fixture: an integrity poll whose class 0 response
#           takes several fragments of 2048 octets (IEEE 1815-2012 4.3,
#           Rules 5 to 10) returns every point, and reads of ranges above
#           index 255 (2-octet start and stop, 4.2.2.7.3) return theirs
#   counters (contract 1.4) the counters fixture: counters that really change
#           (counter-increment), their events, the frozen values, frozen
#           counter events with their real time (g23v5, g23v6), and, for each
#           frozen event policy of the outstation (--frozen-event-policy where
#           it can be set), what a freeze of an unchanged counter does, the
#           static time of freeze (g21v5) whether or not an event was raised,
#           and what the outstation keeps of events not yet polled
#
# One suite per server adapter, all at the same time, as in interop.sh.
#
# This tests the reference adapters against each other. It says nothing about
# any library that consumes the images.
#
# Environment: REGISTRY, VERSION (image tag, default dev), VERBOSE=1,
#              REPORT_DIR (keeps the outcome of every check when set, and adds
#              them to results.json, interop-result-v1),
#              EXTRA_KNOWN_BUGS (a further table of known bugs in the format
#              of tests/known-bugs.tsv, for an image outside the release),
#              ONLY=counters or ONLY=large (runs those checks alone, for
#              working on them; a release runs everything).

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${SCRIPT_DIR}/lib.sh"

[[ $# -ge 1 ]] || { echo "usage: features.sh <adapter> [<adapter> ...]" >&2; exit 2; }
ADAPTERS=("$@")
FILES_FIXTURE="${ROOT}/fixtures/files/fixture.json"
require_tools
command -v openssl >/dev/null || { log "missing required tool: openssl"; exit 2; }
WORK=$(mktemp -d)
trap 'results_abort; rm -rf "${WORK}"; cleanup' EXIT
results_open features "${REPORT_DIR:-${WORK}}" "VERSION=${VERSION} scripts/features.sh $*"

# UDP endpoints are fixed addresses, so the network needs a subnet of its own.
for _ in 1 2 3 4 5 6 7 8; do
    SUBNET_PREFIX="10.$(( (RANDOM % 200) + 30 )).$(( RANDOM % 250 ))"
    docker network create --subnet "${SUBNET_PREFIX}.0/24" "${NETWORK}" >/dev/null 2>&1 && break
    SUBNET_PREFIX=""
done
[[ -n "${SUBNET_PREFIX}" ]] || { log "cannot create a network with a free subnet"; exit 1; }

# Test certificates, readable by the images' user.
PKI="${WORK}/pki"
"${SCRIPT_DIR}/test-pki.sh" "${PKI}" dnp3-interop-server || { log "cannot make the test PKI"; exit 1; }
chmod 755 "${WORK}" "${PKI}"
SERVER_TLS=(--tls-cert /pki/server.pem --tls-key /pki/server.key --tls-ca /pki/ca.pem)
CLIENT_TLS=(--tls --tls-ca /pki/ca.pem --tls-cert /pki/client.pem --tls-key /pki/client.key --tls-server-name dnp3-interop-server)
SA_KEY=000102030405060708090a0b0c0d0e0f
SA=(--sa-update-key "${SA_KEY}" --sa-user 3)
SA_KEY_256=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
# aggressive <adapter>: the adapter's secure authentication has aggressive mode.
aggressive() { jq -e '.secureAuthentication.aggressiveMode == true' "${WORK}/caps-$1.json" >/dev/null 2>&1; }
# mac <adapter> <algorithm>: the adapter's secure authentication has the MAC algorithm.
mac() { jq -e --arg m "$2" '.secureAuthentication.macAlgorithms // [] | index($m) != null' "${WORK}/caps-$1.json" >/dev/null 2>&1; }
# key_wrap <adapter> <algorithm>: the adapter's secure authentication has the key wrap.
key_wrap() { jq -e --arg k "$2" '.secureAuthentication.keyWrapAlgorithms // [] | index($k) != null' "${WORK}/caps-$1.json" >/dev/null 2>&1; }

# Known upstream bugs of the versions under test: the entries of
# tests/known-bugs.tsv whose fifth column is "features".
: > "${WORK}/active"
: > "${WORK}/reproduced"
for adapter in "${ADAPTERS[@]}"; do
    docker run --rm "$(image_of "${adapter}")" print-capabilities > "${WORK}/caps-${adapter}.json" 2>/dev/null
    implementation "${adapter}" "${WORK}/caps-${adapter}.json"
    version=$(jq -r '.upstream.version' "${WORK}/caps-${adapter}.json")
    while IFS=$'\t' read -r bug_adapter bug_version bug_regex bug_text bug_fixture bug_id bug_url; do
        [[ -z "${bug_adapter}" || "${bug_adapter}" == \#* || "${bug_fixture:-}" != features ]] && continue
        if [[ "${bug_adapter%%:*}" == "${adapter}" && "${bug_version}" == "${version}" ]]; then
            printf '%s\t%s\t%s\t%s\t%s\n' "${bug_adapter}" "${bug_regex}" "${bug_text}" "${bug_id}" "${bug_url}" >> "${WORK}/active"
            log "known bug in ${adapter} ${version}: ${bug_text}"
        fi
    done < <(cat "${ROOT}/tests/known-bugs.tsv" ${EXTRA_KNOWN_BUGS:+"${EXTRA_KNOWN_BUGS}"})
done
has() { jq -e --arg f "$2" '.features[$f] == true' "${WORK}/caps-$1.json" >/dev/null 2>&1; }
has_role() { jq -e --arg r "$2" '.roles[$r] == true' "${WORK}/caps-$1.json" >/dev/null 2>&1; }
# serves_extended <adapter>: its outstation serves the extended fixture.
serves_extended() {
    has_role "$1" server && has "$1" commandEventsServer \
        && jq -e '.pointTypes | index("frozenAnalogInputs") and index("timeAndIntervals")' "${WORK}/caps-$1.json" >/dev/null 2>&1
}
# objects of a document with the status of command events and the units of
# g50v4, as "g13v2:0=true/SUCCESS".
detail() {
    jq -r '[.objects[]? | "g\(.group)v\(.variation):\(.index)=\(.value|tostring)\(if .status then "/\(.status)" else "" end)\(if .units then "/\(.time)/\(.units)" else "" end)"] | sort | join(" ")' <<<"$1" 2>/dev/null
}

SKIPPED=0
skip() { SKIPPED=$((SKIPPED + 1)); record skip "$*"; result unsupported "$*"; [[ -n "${VERBOSE:-}" ]] && log "skip: $*"; return 0; }

# check <label> <want> <got>
# known_bug <pair> <label>: the description of a known bug of the pairing
# whose regular expression matches the label, if there is one.
known_bug() {
    local client="${1%%->*}" server="${1#*->}" bug_adapter bug_regex bug_text
    while IFS=$'\t' read -r bug_adapter bug_regex bug_text _; do
        if [[ "${bug_adapter}" == "${client}" || "${bug_adapter}" == "${server}" || "${bug_adapter}" == "${client}:client" \
              || "${bug_adapter}" == "${server}:server" ]] && [[ "$2" =~ ${bug_regex} ]]; then
            echo "${bug_text}"
            return 0
        fi
    done < "${WORK}/active"
    return 1
}

# check <label> <want> <got>: the label starts with the pairing.
check() {
    local bug
    if [[ "$3" == "$2" ]]; then ok "$1"; return 0; fi
    if bug=$(known_bug "${1%%: *}" "${1#*: }"); then
        KNOWN=$((KNOWN + 1)); record known "$1 -- ${bug}"; echo "${bug}" >> "${WORK}/reproduced"
        result known-difference "$1: ${bug}" "$(waiver_id "${bug}")"
        return 1
    fi
    fail "$1"; log "    want ${2:-<nothing>}"; log "    got  ${3:-<nothing>}"
    if [[ -n "${name:-}" ]] && docker inspect "${name}" >/dev/null 2>&1; then
        log "    log of ${name}:"
        docker logs --tail 40 "${name}" 2>&1 | sed 's/^/        /' >&2
    fi
    return 1
}

objects() {
    jq -r '[.objects[]? | "g\(.group)v\(.variation)\(if .unsolicited then "u" else "" end):\(.index)=\(.value|tostring)"] | sort | join(" ")' <<<"$1" 2>/dev/null
}
outcome() { jq -r '"ok=\(.ok) error=\(.error.code // "-")"' <<<"$1" 2>/dev/null; }

# The integrity poll of the baseline fixture, as tests/cases.tsv states it.
WANT_POLL=$(awk -F'\t' '$6 == "integrity-poll" { print $4; exit }' "${ROOT}/tests/cases.tsv")

# start <adapter> <container name> [docker args] -- [server args]: a server
# container, not waited for.
start() {
    local adapter="$1" cname="$2"; shift 2
    local dargs=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do dargs+=("$1"); shift; done
    [[ "${1:-}" == "--" ]] && shift
    docker rm -f "${cname}" >/dev/null 2>&1
    run_fixed_ip docker run -d --name "${cname}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" \
        -e "DNP3_INTEROP_DEBUG=${SERVER_DEBUG:-1}" -v "${PKI}:/pki:ro" ${dargs[@]+"${dargs[@]}"} \
        "$(image_of "${adapter}")" server "$@" >/dev/null
}

# run_fixed_ip <docker run ...>: runs it again, up to five times, while the
# daemon answers "Address already in use". The UDP checks give containers
# fixed addresses (--ip), and the address of a container just removed can be
# released a moment after "docker rm" or "docker run --rm" has returned.
# Any other failure is returned at once, with its message on stderr. The
# daemon has created a named container before it fails to start it, so that
# container is removed before the next attempt.
run_fixed_ip() {
    local err rc attempt arg name="" prev=""
    for arg in "$@"; do
        [[ "${prev}" == "--name" ]] && name="${arg}"
        prev="${arg}"
    done
    err=$(mktemp)
    for attempt in 1 2 3 4 5; do
        "$@" 2>"${err}"; rc=$?
        if [[ ${rc} -eq 0 ]] || ! grep -q 'Address already in use' "${err}"; then break; fi
        log "address in use, attempt ${attempt}: $*"
        [[ -n "${name}" ]] && docker rm -f "${name}" >/dev/null 2>&1
        sleep 1
    done
    cat "${err}" >&2; rm -f "${err}"
    return "${rc}"
}

# client <adapter> [docker args] -- <client args>: the result document.
client() {
    local adapter="$1"; shift
    local dargs=()
    while [[ $# -gt 0 && "$1" != "--" ]]; do dargs+=("$1"); shift; done
    [[ "${1:-}" == "--" ]] && shift
    run_fixed_ip docker run --rm --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" -v "${PKI}:/pki:ro" \
        ${dargs[@]+"${dargs[@]}"} "$(image_of "${adapter}")" client "$@" 2>/dev/null | keep
}

# keep: passes a result document through, and keeps it in REPORT_DIR, when
# set, for scripts/validate-documents.py.
keep() {
    [[ -n "${REPORT_DIR:-}" ]] || { cat; return; }
    # A file of its own for every document, also from the subshells of a
    # pipeline: mktemp, not $BASHPID (bash 4; macOS's /bin/bash is 3.2). BSD
    # mktemp takes no suffix, so .json is added after.
    local file
    file=$(mktemp "${REPORT_DIR}/feature-XXXXXXXXXX") || { cat; return; }
    tee "${file}"
    mv "${file}" "${file}.json"
}

# ---- counters that really change (contract 1.4) ----
# increment <container> <index> <by>: counter-increment in the server's
# container; the result document.
increment() {
    docker exec "$1" dnp3-interop counter-increment --index "$2" --by "$3" 2>/dev/null | keep
}
# event_time_faults <document> <from> <to> [<group>]: the frozen counter events
# (or the objects of another group) whose time is missing or outside from..to,
# ms since the epoch, a second of slack either way. Nothing here takes a time
# stamp for granted: the time must be the time of the freeze.
event_time_faults() {
    jq -r --argjson from "$2" --argjson to "$3" --argjson g "${4:-23}" '
        def ms: (.[0:19] + "Z" | fromdate) * 1000 + (.[20:23] | tonumber);
        [.objects[]? | select(.group == $g)
         | select(if (.time // "" | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]+[.][0-9]{3}Z$") | not) then true
                  else (.time | ms) as $t | ($t < $from - 1000 or $t > $to + 1000) end)
         | "g\(.group)v\(.variation):\(.index) time=\(.time)"] | join(" ")' <<<"$1" 2>/dev/null
}
# event_time <document> <index>: the time of the frozen counter event of a point, ms.
event_time() {
    jq -r --argjson i "$2" '
        def ms: (.[0:19] + "Z" | fromdate) * 1000 + (.[20:23] | tonumber);
        [.objects[]? | select(.group == 23 and .index == $i) | .time | ms] | last // 0' <<<"$1" 2>/dev/null
}
# frozen_time_read <client> <container>: the frozen counters with their time
# of freeze (g21v5), whatever the fixture's own static variation.
frozen_time_read() { client "$1" -- read --group 21 --variation 5 --start 0 --stop 1 --host "$2"; }
# frozen_read, counter_read <client> <container>: the static values.
frozen_read() { objects "$(client "$1" -- read --group 21 --variation 0 --start 0 --stop 1 --host "$2")"; }
counter_read() { objects "$(client "$1" -- read --group 20 --variation 0 --start 0 --stop 1 --host "$2")"; }

# counter_policy <client> <server> <pair> <policy>: on a fresh outstation with
# the frozen event policy, real changes of a counter, and freezes with and
# without one. The values are hard checks under either policy; the events
# differ only for a frozen value that stayed the same. Every g23 here is a
# variation with a time stamp, which must be the time of that freeze.
counter_policy() {
    local client="$1" server="$2" pair="$3" policy="$4" label="[counters ${4}]" id="counters.${4}" name doc from to first second
    local args=(--fixture /fixtures/counters/fixture.json)
    # A policy the outstation cannot be set to is not asked for; the one it
    # has is its default, and is checked as declared.
    [[ $(jq '.frozenEventPolicies | length' "${WORK}/caps-${server}.json") -gt 1 ]] && args+=(--frozen-event-policy "${policy}")
    name="fc-${server}-${RUN_ID}"
    start "${server}" "${name}" -- "${args[@]}"
    if ! wait_ready "${name}"; then
        at_pair "${id}.server-start" "${pair}"
        fail "${pair}: ${label} server did not start"
        stop_server "${name}"
        return
    fi

    # The first freeze changes the frozen values: an event under any policy.
    from=$(clock_ms "${name}")
    client "${client}" -- freeze --host "${name}" >/dev/null
    to=$(clock_ms "${name}")
    at_pair "${id}.first-freeze-copies-the-counters" "${pair}"
    check "${pair}: ${label} a first freeze copies the counters" "g21v1:0=100 g21v2:1=200" "$(frozen_read "${client}" "${name}")"
    doc=$(client "${client}" -- event-poll --classes 3 --host "${name}")
    at_pair "${id}.first-freeze-g23v5-g23v6" "${pair}"
    check "${pair}: ${label} a first freeze raises g23v5 and g23v6" "g23v5:0=100 g23v6:1=200" "$(objects "${doc}")"
    at_pair "${id}.first-freeze-event-times" "${pair}"
    check "${pair}: ${label} their time is the time of the freeze" "" "$(event_time_faults "${doc}" "${from}" "${to}")"
    first=$(event_time "${doc}" 1)

    # A freeze with no change in between.
    from=$(clock_ms "${name}")
    client "${client}" -- freeze --host "${name}" >/dev/null
    to=$(clock_ms "${name}")
    at_pair "${id}.unchanged-freeze-keeps-the-values" "${pair}"
    check "${pair}: ${label} a freeze of unchanged counters keeps the frozen values" "g21v1:0=100 g21v2:1=200" "$(frozen_read "${client}" "${name}")"
    # The snapshot is new whatever the policy: an event that is held back
    # does not hold back the time of freeze of the static object.
    doc=$(frozen_time_read "${client}" "${name}")
    at_pair "${id}.unchanged-freeze-static-values" "${pair}"
    check "${pair}: ${label} g21v5 reports the frozen values" "g21v5:0=100 g21v5:1=200" "$(objects "${doc}")"
    at_pair "${id}.unchanged-freeze-static-time" "${pair}"
    check "${pair}: ${label} with the time of the newer freeze" "" "$(event_time_faults "${doc}" "${from}" "${to}" 21)"
    doc=$(client "${client}" -- event-poll --classes 3 --host "${name}")
    at_pair "${id}.unchanged-freeze-events" "${pair}"
    if [[ "${policy}" == always ]]; then
        check "${pair}: ${label} a freeze of unchanged counters raises their events" "g23v5:0=100 g23v6:1=200" "$(objects "${doc}")"
        at_pair "${id}.unchanged-freeze-event-times" "${pair}"
        check "${pair}: ${label} with the time of this freeze" "" "$(event_time_faults "${doc}" "${from}" "${to}")"
        second=$(event_time "${doc}" 1)
        at_pair "${id}.unchanged-freeze-later-time" "${pair}"
        check "${pair}: ${label} later than the first freeze" "later" "$([[ "${second}" -gt "${first}" ]] && echo later || echo "${second} after ${first}")"
    else
        check "${pair}: ${label} a freeze of unchanged counters raises no event" "" "$(objects "${doc}")"
    fi

    # A real change of one counter: it counts, it raises its event, and the
    # frozen value holds until a freeze.
    doc=$(increment "${name}" 0 5)
    at_pair "${id}.increment-answers-the-value" "${pair}"
    check "${pair}: ${label} counter-increment answers the new value" "true 105" "$(jq -r '"\(.ok) \(.value)"' <<<"${doc}" 2>/dev/null)"
    at_pair "${id}.increment-changes-the-counter" "${pair}"
    check "${pair}: ${label} the counter changed, the other did not" "g20v1:0=105 g20v2:1=200" "$(counter_read "${client}" "${name}")"
    at_pair "${id}.increment-keeps-the-frozen-value" "${pair}"
    check "${pair}: ${label} the frozen value holds until a freeze" "g21v1:0=100 g21v2:1=200" "$(frozen_read "${client}" "${name}")"
    at_pair "${id}.increment-raises-a-counter-event" "${pair}"
    check "${pair}: ${label} the change raises a counter event" "g22v1:0=105" "$(objects "$(client "${client}" -- event-poll --classes 2 --host "${name}")")"
    at_pair "${id}.increment-raises-no-frozen-event" "${pair}"
    check "${pair}: ${label} and no frozen counter event" "" "$(objects "$(client "${client}" -- event-poll --classes 3 --host "${name}")")"

    # The freeze after the change: only the changed point differs by policy.
    from=$(clock_ms "${name}")
    client "${client}" -- freeze --host "${name}" >/dev/null
    to=$(clock_ms "${name}")
    at_pair "${id}.freeze-after-change-updates" "${pair}"
    check "${pair}: ${label} a freeze after the change updates the frozen value" "g21v1:0=105 g21v2:1=200" "$(frozen_read "${client}" "${name}")"
    doc=$(client "${client}" -- event-poll --classes 3 --host "${name}")
    at_pair "${id}.freeze-after-change-events" "${pair}"
    if [[ "${policy}" == always ]]; then
        check "${pair}: ${label} a freeze after the change raises every event" "g23v5:0=105 g23v6:1=200" "$(objects "${doc}")"
    else
        check "${pair}: ${label} a freeze after the change raises the changed point's event" "g23v5:0=105" "$(objects "${doc}")"
    fi
    at_pair "${id}.freeze-after-change-event-times" "${pair}"
    check "${pair}: ${label} with the time of this freeze" "" "$(event_time_faults "${doc}" "${from}" "${to}")"

    # A change after FREEZE AND CLEAR counts from zero.
    client "${client}" -- freeze --clear --host "${name}" >/dev/null
    at_pair "${id}.clear-freezes-before-it-clears" "${pair}"
    check "${pair}: ${label} freeze and clear freezes, then clears" "g20v1:0=0 g20v2:1=0 g21v1:0=105 g21v2:1=200" \
        "$(counter_read "${client}" "${name}") $(frozen_read "${client}" "${name}")"
    client "${client}" -- event-poll --host "${name}" >/dev/null
    doc=$(increment "${name}" 0 3)
    at_pair "${id}.increment-after-clear" "${pair}"
    check "${pair}: ${label} an increment after a clear counts from zero" "true 3 g20v1:0=3 g20v2:1=0" \
        "$(jq -r '"\(.ok) \(.value)"' <<<"${doc}" 2>/dev/null) $(counter_read "${client}" "${name}")"
    client "${client}" -- freeze --host "${name}" >/dev/null
    at_pair "${id}.freeze-after-clear-and-change" "${pair}"
    check "${pair}: ${label} the next freeze reports it" "g23v5:0=3 g23v6:1=0" \
        "$(objects "$(client "${client}" -- event-poll --classes 3 --host "${name}")")"

    # An index the fixture does not have changes nothing.
    doc=$(increment "${name}" 9 1)
    at_pair "${id}.increment-of-no-counter" "${pair}"
    check "${pair}: ${label} an increment of no counter fails" "false failed null" "$(jq -r '"\(.ok) \(.error.code) \(.value)"' <<<"${doc}" 2>/dev/null)"
    stop_server "${name}"

    # Retention, apart from the policy: two freezes that change a point, and
    # no poll between them.
    start "${server}" "${name}" -- "${args[@]}"
    if ! wait_ready "${name}"; then
        at_pair "${id}.retention-server-start" "${pair}"
        fail "${pair}: ${label} server did not start"
        stop_server "${name}"
        return
    fi
    client "${client}" -- freeze --host "${name}" >/dev/null
    increment "${name}" 0 5 >/dev/null
    client "${client}" -- freeze --host "${name}" >/dev/null
    local want="g23v5:0=100 g23v5:0=105 g23v6:1=200"
    [[ "${policy}" == always ]] && want="${want} g23v6:1=200"
    if [[ $(jq -r .frozenEventRetention "${WORK}/caps-${server}.json") == most-recent ]]; then
        want="g23v5:0=105 g23v6:1=200"
    fi
    at_pair "${id}.retention-as-declared" "${pair}"
    check "${pair}: ${label} unpolled frozen counter events are kept as declared" "${want}" \
        "$(objects "$(client "${client}" -- event-poll --classes 3 --host "${name}")")"
    stop_server "${name}"
}

# counter_plain <client> <server> <pair>: an outstation without frozen counter
# events (the dnp3py fixture): the change, its event and the frozen values.
counter_plain() {
    local client="$1" server="$2" pair="$3" label="[counters]" id="counters.plain" name doc
    name="fc-${server}-${RUN_ID}"
    start "${server}" "${name}" -- --fixture /fixtures/dnp3py/fixture.json
    if ! wait_ready "${name}"; then
        at_pair "${id}.server-start" "${pair}"
        fail "${pair}: ${label} server did not start"
        stop_server "${name}"
        return
    fi
    doc=$(increment "${name}" 0 5)
    at_pair "${id}.increment-answers-the-value" "${pair}"
    check "${pair}: ${label} counter-increment answers the new value" "true 123461" "$(jq -r '"\(.ok) \(.value)"' <<<"${doc}" 2>/dev/null)"
    at_pair "${id}.increment-raises-a-counter-event" "${pair}"
    check "${pair}: ${label} the change raises a counter event" "g22v5:0=123461" "$(objects "$(client "${client}" -- event-poll --classes 3 --host "${name}")")"
    client "${client}" -- freeze --host "${name}" >/dev/null
    at_pair "${id}.freeze-copies-the-change" "${pair}"
    check "${pair}: ${label} a freeze copies the change" "g21v1:0=123461 g21v1:1=65535" "$(frozen_read "${client}" "${name}")"
    at_pair "${id}.freeze-raises-no-event" "${pair}"
    check "${pair}: ${label} and raises no event: the outstation has no frozen counter events" "" \
        "$(objects "$(client "${client}" -- event-poll --classes 3 --host "${name}")")"
    doc=$(increment "${name}" 9 1)
    at_pair "${id}.increment-of-no-counter" "${pair}"
    check "${pair}: ${label} an increment of no counter fails" "false failed null" "$(jq -r '"\(.ok) \(.error.code) \(.value)"' <<<"${doc}" 2>/dev/null)"
    stop_server "${name}"
}

# counter_checks <client> <server> <pair>
counter_checks() {
    local client="$1" server="$2" pair="$3" policy reason
    if ! has "${server}" counterIncrementServer; then
        at_pair "skipped.counter-increment" "${pair}"
        skip "${pair}: counters that change (server: counterIncrementServer is false)"
        return
    fi
    if ! has "${server}" frozenCounterEventsServer; then
        reason=$(jq -r '.unsupportedReasons.frozenCounterEventsServer // "no reason declared"' "${WORK}/caps-${server}.json")
        at_pair "skipped.frozen-counter-event-time-server" "${pair}"
        skip "${pair}: g23v5/g23v6 and the frozen event policy (server: ${reason})"
        counter_plain "${client}" "${server}" "${pair}"
        return
    fi
    if ! has "${client}" frozenCounterEventTimeClient; then
        reason=$(jq -r '.unsupportedReasons.frozenCounterEventTimeClient // "no reason declared"' "${WORK}/caps-${client}.json")
        at_pair "skipped.frozen-counter-event-time-client" "${pair}"
        skip "${pair}: g23v5/g23v6 (client: ${reason})"
        return
    fi
    for policy in $(jq -r '.frozenEventPolicies[]' "${WORK}/caps-${server}.json"); do
        counter_policy "${client}" "${server}" "${pair}" "${policy}"
    done
}

# The serial line: the outstation holds one end of a pseudo-terminal pair,
# masters attach to the other end over TCP (docs/CONTAINER_CONTRACT.md).
SERIAL_SERVER='socat pty,link=/tmp/ttyDNP3,raw,echo=0 pty,link=/tmp/ttyLINE,raw,echo=0 &
while [ ! -e /tmp/ttyDNP3 ] || [ ! -e /tmp/ttyLINE ]; do sleep 0.05; done
socat -t 0.05 tcp-listen:20001,reuseaddr,fork file:/tmp/ttyLINE,raw,echo=0 &
exec dnp3-interop server --transport serial --serial-device /tmp/ttyDNP3 "$@"'
# SERIAL_LINE: the line settings both ends use (b13: non-default ones).
SERIAL_LINE=()
serial_client() {  # serial_client <adapter> <server container> <client args>
    local adapter="$1" server="$2"; shift 2
    docker run --rm --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" --entrypoint /bin/sh \
        "$(image_of "${adapter}")" -c "socat pty,link=/tmp/ttyDNP3,raw,echo=0 tcp:${server}:20001 &
while [ ! -e /tmp/ttyDNP3 ]; do sleep 0.05; done
exec dnp3-interop client \"\$@\" --transport serial --serial-device /tmp/ttyDNP3" sh "$@" ${SERIAL_LINE[@]+"${SERIAL_LINE[@]}"} 2>/dev/null | keep
}

# basics <pair> <tag> <run>: the integrity poll, a control and its events,
# where <run> runs one client operation (its arguments follow).
basics() {
    local pair="$1" tag="$2" run="$3" doc from
    doc=$(${run} integrity-poll)
    at_pair "${tag}.integrity-poll" "${pair}"
    check "${pair}: [${tag}] integrity-poll" "${WANT_POLL}" "$(jq -r "${SUMMARY}" <<<"${doc}" 2>/dev/null)"
    # The outstation's time is unsynchronized here: see class_poll_objects.
    from=$(clock_ms "${name}")
    doc=$(${run} operate --type g12v1 --index 0 --code LATCH_ON)
    at_pair "${tag}.operate" "${pair}"
    check "${pair}: [${tag}] operate" "SUCCESS" "$(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
    doc=$(${run} event-poll --classes 1)
    at_pair "${tag}.control-produces-class-1-events" "${pair}"
    check "${pair}: [${tag}] the control produces class 1 events" "g11v2:0=true g2v2:1=true" \
        "$(class_poll_objects "${doc}" "${from}" "$(clock_ms "${name}")")"
    at_pair "${tag}.confirmed-events-are-gone" "${pair}"
    check "${pair}: [${tag}] confirmed events are gone" "" "$(objects "$(${run} event-poll)")"
}

# without_statistic_events: a result document without its security statistic
# events (g122); anything that is not one goes through as it is.
without_statistic_events() {
    local doc
    doc=$(cat)
    jq -c 'if (.objects | type) == "array" then .objects |= map(select(.group != 122)) else . end' <<<"${doc}" 2>/dev/null \
        || printf '%s\n' "${doc}"
}

# ready_transport <container>: the transport of the ready event.
ready_transport() { docker logs "$1" 2>&1 | jq -Rr 'fromjson? | select(.event? == "ready") | .transport' 2>/dev/null | head -1; }

# Fixture values the file checks expect.
README_HEX=$(jq -r '.files[] | select(.name == "/readme.txt") | .content' "${FILES_FIXTURE}")
BLOCKS_HEX=$(jq -r '.files[] | select(.name == "/data/blocks.bin") | .content' "${FILES_FIXTURE}")
# A result document without what differs from run to run. The name of a
# file-info answer is kept as it is: every master reports the name of the
# descriptor the outstation sent, so the masters of one outstation agree.
NORMALIZE_FILES='del(.adapter, .elapsedMs, .error.message?) | (.file?.time?) |= empty | (.files[]?.time?) |= empty
  | (if .files then .files |= sort_by(.name) else . end)'

# reverse_op <server> <client> <tag> <client args...>: one operation with the
# roles of the connection reversed; prints the master's result document. The
# master listens under the name the outstation dials; the outstation is
# started for the operation and stopped after it.
reverse_op() {
    local server="$1" client="$2" tag="$3"; shift 3
    local listener="fr-${server}-${client}-${RUN_ID}" outst="fo-${server}-${client}-${RUN_ID}"
    local ctls=() stls=()
    if [[ "${tag}" == tls ]]; then
        # The master is the TLS server now: it shows the server certificate.
        ctls=(--tls --tls-ca /pki/ca.pem --tls-cert /pki/server.pem --tls-key /pki/server.key)
        stls=(--tls-cert /pki/client.pem --tls-key /pki/client.key --tls-ca /pki/ca.pem --tls-server-name dnp3-interop-server)
    fi
    docker rm -f "${listener}" "${outst}" >/dev/null 2>&1
    docker run -d --name "${listener}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" -v "${PKI}:/pki:ro" \
        "$(image_of "${client}")" client "$@" --listen --connect-timeout-ms 30000 ${ctls[@]+"${ctls[@]}"} >/dev/null
    # shellcheck disable=SC2046 # the fixture flag, or nothing
    start "${server}" "${outst}" -- --connect "${listener}:20000" $(reverse_fixture "${server}") ${stls[@]+"${stls[@]}"}
    docker wait "${listener}" >/dev/null 2>&1
    docker logs "${listener}" 2>/dev/null | keep
    # The caller runs this in a subshell: the outstation's events go to a file.
    docker logs "${outst}" 2>/dev/null > "${WORK}/events-${outst}"
    docker rm -f "${listener}" "${outst}" >/dev/null 2>&1
}

# reverse_fixture <server>: the fixture flag of an outstation that cannot
# serve the baseline (no double-bit inputs or octet strings): the dnp3py one.
serves_baseline() { jq -e '.pointTypes | index("doubleBitInputs") and index("octetStrings")' "${WORK}/caps-$1.json" >/dev/null 2>&1; }
reverse_fixture() { serves_baseline "$1" || echo "--fixture /fixtures/dnp3py/fixture.json"; }

# reverse <server> <client> <pair> <tcp|tls>
reverse() {
    local server="$1" client="$2" pair="$3" tag="$4" doc want="${WANT_POLL}"
    serves_baseline "${server}" || want=$(awk -F'\t' '$6 == "integrity-poll" { print $4; exit }' "${ROOT}/tests/cases-dnp3py.tsv")
    doc=$(reverse_op "${server}" "${client}" "${tag}" integrity-poll)
    at_pair "reverse.${tag}.integrity-poll" "${pair}"
    check "${pair}: [reverse ${tag}] integrity-poll" "${want}" "$(jq -r "${SUMMARY}" <<<"${doc}" 2>/dev/null)"
    at_pair "reverse.${tag}.outstation-dialled" "${pair}"
    check "${pair}: [reverse ${tag}] the outstation dialled" "true ${tag} true" \
        "$(jq -rs '(map(select(.event == "ready")) | .[0]) as $r | "\($r.dial) \($r.transport) \(any(.[]; .event == "connection-opened"))"' \
            "${WORK}/events-fo-${server}-${client}-${RUN_ID}" 2>/dev/null)"
    doc=$(reverse_op "${server}" "${client}" "${tag}" operate --type g12v1 --index 0 --code LATCH_ON)
    at_pair "reverse.${tag}.operate" "${pair}"
    check "${pair}: [reverse ${tag}] operate" "SUCCESS" "$(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
}

# multi_op <server> <client> <args>: operate-multi against a fresh outstation
# of the controls fixture; prints the result, then the binary and analog
# output values ("bo=... ao=...") on a second line.
multi_op() {
    local server="$1" client="$2"; shift 2
    local name="fm-${server}-${RUN_ID}" doc
    start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json
    wait_ready "${name}" || { echo "{}"; echo "server did not start"; return; }
    client "${client}" -- operate-multi "$@" --host "${name}" | jq -c '{error: .error.code, commandStatus, commandStatuses}'
    echo "bo=$(client dscsystems -- read --group 10 --variation 2 --start 0 --stop 2 --host "${name}" | jq -c '[.objects[].value]') ao=$(client dscsystems -- read --group 40 --variation 1 --start 0 --stop 1 --host "${name}" | jq -c '[.objects[].value]')"
    stop_server "${name}"
}

# multi <server> <client> <pair>
multi() {
    local server="$1" client="$2" pair="$3" out
    # statuses <want>: the per-control statuses, or null where the master does
    # not report them.
    statuses() { jq -c '.commandStatuses' <<<"${out%%$'\n'*}" | grep -qx "null" && echo null || echo "$1"; }
    out=$(multi_op "${server}" "${client}" --controls g12v1:0:LATCH_ON,g41v1:0:5)
    at_pair "controls.two-controls" "${pair}"
    check "${pair}: [controls] two controls" \
        "{\"error\":null,\"commandStatus\":\"SUCCESS\",\"commandStatuses\":$(statuses '["SUCCESS","SUCCESS"]')}" "${out%%$'\n'*}"
    at_pair "controls.both-carried-out" "${pair}"
    check "${pair}: [controls] both carried out" "bo=[true,false,false] ao=[5,0]" "${out#*$'\n'}"
    out=$(multi_op "${server}" "${client}" --controls g41v1:0:5,g41v1:1:500)
    at_pair "controls.refused-control-among-them" "${pair}"
    check "${pair}: [controls] a refused control among them" \
        "{\"error\":\"command-failed\",\"commandStatus\":\"OUT_OF_RANGE\",\"commandStatuses\":$(statuses '["SUCCESS","OUT_OF_RANGE"]')}" "${out%%$'\n'*}"
    at_pair "controls.other-is-carried-out" "${pair}"
    check "${pair}: [controls] the other is carried out" "bo=[false,false,false] ao=[5,0]" "${out#*$'\n'}"
    out=$(multi_op "${server}" "${client}" --controls g12v1:0:LATCH_ON,g41v1:1:7 --mode sbo)
    at_pair "controls.select-before-operate-of-two" "${pair}"
    check "${pair}: [controls] select-before-operate of two" \
        "{\"error\":null,\"commandStatus\":\"SUCCESS\",\"commandStatuses\":$(statuses '["SUCCESS","SUCCESS"]')}" "${out%%$'\n'*}"
    at_pair "controls.both-operated" "${pair}"
    check "${pair}: [controls] both operated" "bo=[true,false,false] ao=[0,7]" "${out#*$'\n'}"
    if has "${server}" maxControlsServer; then
        out=$(multi_op "${server}" "${client}" --controls g12v1:0:LATCH_ON,g12v1:1:LATCH_ON,g12v1:2:LATCH_ON)
        at_pair "controls.third-of-three-is-one-too-many" "${pair}"
        check "${pair}: [controls] the third of three is one too many" \
            "{\"error\":\"command-failed\",\"commandStatus\":\"TOO_MANY_OPS\",\"commandStatuses\":$(statuses '["SUCCESS","SUCCESS","TOO_MANY_OPS"]')}" "${out%%$'\n'*}"
        at_pair "controls.two-within-the-limit-are-carried-out" "${pair}"
        check "${pair}: [controls] the two within the limit are carried out" "bo=[true,true,false] ao=[0,0]" "${out#*$'\n'}"
    else
        at_pair "skipped.control-limit" "${pair}"
        skip "${pair}: control limit (needs server:maxControlsServer)"
    fi
}

# has_server <adapter> <feature>: the feature as its server role has it
# (serverFeatures overrides features, contract 1.2).
has_server() {
    jq -e --arg f "$2" 'if (.serverFeatures // {}) | has($f) then .serverFeatures[$f] == true else .features[$f] == true end' \
        "${WORK}/caps-$1.json" >/dev/null 2>&1
}
# present <adapter>: the adapter is one of this run's.
present() { [[ " ${ADAPTERS[*]} " == *" $1 "* ]]; }
# at_index <document> <group> <index>: the value of one point, whatever else came.
at_index() { jq -r --argjson g "$2" --argjson i "$3" '[.objects[]? | select(.group == $g and .index == $i) | .value] | if length == 0 then "-" else last | tostring end' <<<"$1" 2>/dev/null; }
# command_events <container>: the server's command events, one line each.
command_events() {
    docker logs "$1" 2>/dev/null | jq -r 'select(.event == "command")
        | "\(.function):\(.type):\(.index):\(.code // (.value | if type == "number" then . + 0 else . end)):\(.count // "-")/\(.onMs // "-")/\(.offMs // "-"):\(.status)"' | paste -sd' ' -
}
CONTROLS=/fixtures/controls/fixture.json

# coverage <client> <server> <pair>: the checks of the coverage additions:
# command event fields, select and confirm timeouts, restart, a control from
# another master, connection replacement, DISABLE UNSOLICITED by value,
# counter wrap, ACTIVATE_CONFIG.
coverage() {
    local client="$1" server="$2" pair="$3" name doc a b
    has_role "${server}" server || return 0

    # ---- command event fields (contract 1.0) ----
    name="gc-${server}-${RUN_ID}"
    start "${server}" "${name}" -- --fixture "${CONTROLS}"
    if wait_ready "${name}"; then
        local want="direct-operate:g41v1:0:5:-/-/-:SUCCESS direct-operate:g41v1:0:5000:-/-/-:OUT_OF_RANGE"
        client "${client}" -- operate --type g41v1 --index 0 --value 5 --host "${name}" >/dev/null
        client "${client}" -- operate --type g41v1 --index 0 --value 5000 --host "${name}" >/dev/null
        if has "${client}" selectBeforeOperate && has "${server}" selectBeforeOperate; then
            client "${client}" -- operate --type g12v1 --index 1 --code LATCH_ON --mode sbo --host "${name}" >/dev/null
            want+=" select:g12v1:1:3:1/100/100:SUCCESS operate:g12v1:1:3:1/100/100:SUCCESS"
        fi
        # Pulses are refused (FIXTURES.md); the event still carries count, on and off.
        doc=$(client "${client}" -- operate --type g12v1 --index 0 --code PULSE_ON --count 3 --on-ms 250 --off-ms 750 --host "${name}")
        # Refused with NOT_SUPPORTED; opendnp3 adds PARAMETER_ERROR (rejected).
        at_pair "coverage.pulse-on-is-refused" "${pair}"
        check "${pair}: [commands] PULSE_ON is refused" "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
        doc=$(client "${client}" -- operate --type g12v1 --index 0 --code PULSE_OFF --host "${name}")
        at_pair "coverage.pulse-off-is-refused" "${pair}"
        check "${pair}: [commands] PULSE_OFF is refused" "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
        want+=" direct-operate:g12v1:0:1:3/250/750:NOT_SUPPORTED direct-operate:g12v1:0:2:1/100/100:NOT_SUPPORTED"
        # Output 2 accepts pulses (contract 1.5): SUCCESS, and the value stays.
        doc=$(client "${client}" -- operate --type g12v1 --index 2 --code PULSE_ON --count 2 --on-ms 300 --off-ms 400 --host "${name}")
        at_pair "coverage.pulse-on-succeeds" "${pair}"
        check "${pair}: [commands] PULSE_ON of a pulse output succeeds" "ok=true error=- SUCCESS" \
            "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
        doc=$(client "${client}" -- operate --type g12v1 --index 2 --code PULSE_OFF --on-ms 150 --off-ms 250 --host "${name}")
        at_pair "coverage.pulse-off-succeeds" "${pair}"
        check "${pair}: [commands] PULSE_OFF of a pulse output succeeds" "ok=true error=- SUCCESS" \
            "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
        at_pair "coverage.pulse-keeps-the-value" "${pair}"
        check "${pair}: [commands] a pulse output keeps its value" "false" \
            "$(at_index "$(client "${client}" -- read --group 10 --variation 0 --start 2 --stop 2 --host "${name}")" 10 2)"
        want+=" direct-operate:g12v1:2:1:2/300/400:SUCCESS direct-operate:g12v1:2:2:1/150/250:SUCCESS"
        if has "${client}" directOperateNoAckClient && has "${server}" directOperateNoAckServer; then
            client "${client}" -- operate --type g41v1 --index 1 --value 7 --mode direct-no-ack --host "${name}" >/dev/null
            want+=" direct-operate-no-ack:g41v1:1:7:-/-/-:SUCCESS"
        fi
        wait_log "${name}" '.event == "command"' "$(wc -w <<<"${want}" | tr -d ' ')"
        at_pair "coverage.command-event-fields" "${pair}"
        check "${pair}: [commands] the server's command events" "${want}" "$(command_events "${name}")"
    else
        at_pair "coverage.server-start" "${pair}"
        fail "${pair}: [commands] server did not start"
    fi
    stop_server "${name}"

    # ---- an OPERATE after the select timed out (contract 1.0, 1.5) ----
    if has "${client}" operateDelayClient && has "${server}" selectBeforeOperate; then
        name="gs-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture "${CONTROLS}" --select-timeout-ms 500
        if wait_ready "${name}"; then
            doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --mode sbo --operate-delay-ms 1500 --host "${name}")
            at_pair "coverage.operate-after-the-select-timeout" "${pair}"
            check "${pair}: [select] an OPERATE after the select timeout" "ok=false error=command-failed TIMEOUT" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
            at_pair "coverage.is-not-carried-out" "${pair}"
            check "${pair}: [select] is not carried out" "false" \
                "$(at_index "$(client "${client}" -- read --group 10 --variation 0 --start 0 --stop 0 --host "${name}")" 10 0)"
            doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --mode sbo --operate-delay-ms 100 --host "${name}")
            at_pair "coverage.operate-within-the-select-timeout" "${pair}"
            check "${pair}: [select] an OPERATE within the select timeout" "ok=true error=- SUCCESS" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.select-timeout" "${pair}"
        skip "${pair}: select timeout (needs client:operateDelayClient,server:selectBeforeOperate)"
    fi

    # ---- an OPERATE without a SELECT (contract 1.0, 1.5) ----
    if has "${client}" operateWithoutSelectClient && has "${server}" selectBeforeOperate; then
        name="go-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture "${CONTROLS}"
        if wait_ready "${name}"; then
            doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --mode operate --host "${name}")
            at_pair "coverage.operate-without-select" "${pair}"
            check "${pair}: [select] an OPERATE without a SELECT" "ok=false error=command-failed NO_SELECT" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
            doc=$(client "${client}" -- operate --type g41v1 --index 0 --value 9 --mode operate --host "${name}")
            at_pair "coverage.analog-operate-without-select" "${pair}"
            check "${pair}: [select] an analog OPERATE without a SELECT" "ok=false error=command-failed NO_SELECT" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
            at_pair "coverage.operate-without-select-is-not-carried-out" "${pair}"
            check "${pair}: [select] the OPERATE without a SELECT is not carried out" "false 0" \
                "$(at_index "$(client "${client}" -- read --group 10 --variation 0 --start 0 --stop 0 --host "${name}")" 10 0) $(at_index "$(client "${client}" -- read --group 40 --variation 0 --start 0 --stop 0 --host "${name}")" 40 0)"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.operate-without-select" "${pair}"
        skip "${pair}: OPERATE without a SELECT (needs client:operateWithoutSelectClient,server:selectBeforeOperate)"
    fi

    # ---- an OPERATE that differs from its SELECT (contract 1.6) ----
    # The OPERATE must match the SELECT octet for octet; one that does not
    # matches no SELECT and is answered NO_SELECT (IEEE 1815-2012 4.4.4.3,
    # Table 11-7).
    if has "${client}" operateMismatchClient && has "${server}" selectBeforeOperate; then
        name="gm-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture "${CONTROLS}"
        if wait_ready "${name}"; then
            # The OPERATE would change the output (LATCH_ON on an output that
            # starts off, 10 on an analog output that starts at 0), so a
            # carried-out OPERATE shows in the read back.
            doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_OFF --operate-code LATCH_ON --mode sbo --host "${name}")
            at_pair "coverage.operate-differs-from-select" "${pair}"
            check "${pair}: [select] an OPERATE with another code than its SELECT" "ok=false error=command-failed NO_SELECT" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
            doc=$(client "${client}" -- operate --type g41v1 --index 0 --value 9 --operate-value 10 --mode sbo --host "${name}")
            at_pair "coverage.analog-operate-differs-from-select" "${pair}"
            check "${pair}: [select] an analog OPERATE with another value than its SELECT" "ok=false error=command-failed NO_SELECT" \
                "$(outcome "${doc}") $(jq -r '.commandStatus' <<<"${doc}" 2>/dev/null)"
            at_pair "coverage.operate-differing-from-select-is-not-carried-out" "${pair}"
            check "${pair}: [select] neither control is carried out" "false 0" \
                "$(at_index "$(client "${client}" -- read --group 10 --variation 0 --start 0 --stop 0 --host "${name}")" 10 0) $(at_index "$(client "${client}" -- read --group 40 --variation 0 --start 0 --stop 0 --host "${name}")" 40 0)"
            # No command event of an OPERATE that succeeded: the control
            # handler carried neither out.
            at_pair "coverage.operate-differing-from-select-no-operate-event" "${pair}"
            check "${pair}: [select] the server reports no OPERATE carried out" "0" \
                "$(docker logs "${name}" 2>/dev/null | jq -s '[.[] | select(.event == "command" and .function == "operate" and .status == "SUCCESS")] | length')"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.operate-differs-from-select" "${pair}"
        skip "${pair}: OPERATE that differs from its SELECT (needs client:operateMismatchClient,server:selectBeforeOperate)"
    fi

    # ---- events the master does not confirm (contract 1.0, 1.5) ----
    if has "${client}" noConfirmClient; then
        name="gk-${server}-${RUN_ID}"
        # shellcheck disable=SC2046 # the fixture flag, or nothing
        start "${server}" "${name}" -- $(reverse_fixture "${server}") --confirm-timeout-ms 500
        if wait_ready "${name}"; then
            client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" >/dev/null
            a=$(objects "$(client "${client}" -- event-poll --classes 1,2,3 --no-confirm --host "${name}")")
            sleep 1
            b=$(objects "$(client "${client}" -- event-poll --classes 1,2,3 --host "${name}")")
            at_pair "coverage.unconfirmed-events-are-sent-again" "${pair}"
            check "${pair}: [confirm] unconfirmed events are sent again" "${a:-<events>}" "${b}"
            at_pair "coverage.confirmed-events-are-not" "${pair}"
            check "${pair}: [confirm] confirmed events are not" "" "$(objects "$(client "${client}" -- event-poll --host "${name}")")"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.confirm-timeout" "${pair}"
        skip "${pair}: confirm timeout (needs client:noConfirmClient)"
    fi

    # ---- an event READ of one group (contract 1.0) ----
    # A control changes a binary input (class 1, g2) and an analog input
    # (class 2, g32). A READ of g32 variation 0 returns the analog input
    # events only; the binary input events stay buffered for the next event
    # poll (IEEE 1815-2012 clause 4: an event read names the object group).
    if has "${client}" readAllObjectsClient; then
        name="gr-${server}-${RUN_ID}"
        read -ra fixture_args <<< "$(reverse_fixture "${server}")"
        start "${server}" "${name}" -- ${fixture_args[@]+"${fixture_args[@]}"}
        if wait_ready "${name}"; then
            client "${client}" -- event-poll --classes 1,2,3 --host "${name}" >/dev/null
            client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" >/dev/null
            client "${client}" -- operate --type g41v2 --index 0 --value 7 --host "${name}" >/dev/null
            at_pair "coverage.event-read-by-group" "${pair}"
            check "${pair}: [event read] a READ of g32 returns only g32" "32" \
                "$(client "${client}" -- read --group 32 --variation 0 --host "${name}" | jq -r '[.objects[]?.group] | unique | join(",")')"
            at_pair "coverage.event-read-by-group-keeps-others" "${pair}"
            check "${pair}: [event read] the binary input events stay buffered" "true" \
                "$(client "${client}" -- event-poll --classes 1,2,3 --host "${name}" | jq -r '[.objects[]?.group] | (index(2) != null and index(32) == null)')"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.event-read-by-group" "${pair}"
        skip "${pair}: event read by group (needs client:readAllObjectsClient)"
    fi

    # ---- restart: the event, and DEVICE_RESTART until a master clears it (contract 1.0) ----
    if has "${client}" restart && has "${server}" restart; then
        name="gr-${server}-${RUN_ID}"
        # shellcheck disable=SC2046 # the fixture flag, or nothing
        start "${server}" "${name}" -- $(reverse_fixture "${server}")
        if wait_ready "${name}"; then
            if present dnp3py && [[ "${client}" != dnp3py ]]; then
                # dnp3py's master never clears IIN1.7, so it reads it as it is.
                at_pair "coverage.device-restart-at-start" "${pair}"
                check "${pair}: [restart] DEVICE_RESTART at start" "true" \
                    "$(client dnp3py -- integrity-poll --host "${name}" | jq -r '.iin | index("DEVICE_RESTART") != null')"
                client "${client}" -- integrity-poll --host "${name}" >/dev/null
                at_pair "coverage.device-restart-cleared-by-the-master" "${pair}"
                check "${pair}: [restart] cleared by the master" "false" \
                    "$(client dnp3py -- integrity-poll --host "${name}" | jq -r '.iin | index("DEVICE_RESTART") != null')"
            fi
            client "${client}" -- restart --type cold --host "${name}" >/dev/null
            wait_log "${name}" '.event == "restart"'
            at_pair "coverage.cold-restart-event" "${pair}"
            check "${pair}: [restart] the cold restart event" "cold" \
                "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "restart") | .type' | paste -sd' ' -)"
        fi
        stop_server "${name}"
    fi

    # ---- assign-class: the server event (contract 1.0; opendnp3 only) ----
    if has "${client}" assignClassClient && has "${server}" assignClassServer && [[ "${server}" == opendnp3 ]]; then
        name="ga-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture "${CONTROLS}"
        if wait_ready "${name}"; then
            client "${client}" -- assign-class --class 2 --group 30 --start 0 --stop 1 --host "${name}" >/dev/null
            wait_log "${name}" '.event == "assign-class"'
            at_pair "coverage.assign-class-event" "${pair}"
            check "${pair}: [assign-class] the server event" "analogInputs:2:0:1" \
                "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "assign-class") | "\(.pointType):\(.class):\(.start):\(.stop)"' | paste -sd' ' -)"
        fi
        stop_server "${name}"
    fi

    # ---- a control from another master (contract 1.0) ----
    name="gw-${server}-${RUN_ID}"
    start "${server}" "${name}" -- --fixture "${CONTROLS}"
    if wait_ready "${name}"; then
        client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --local-addr 7 --timeout-ms 1500 --host "${name}" >/dev/null
        at_pair "coverage.control-from-another-master" "${pair}"
        check "${pair}: [address] a control from another master is not carried out" "false" \
            "$(at_index "$(client "${client}" -- read --group 10 --variation 0 --start 0 --stop 0 --host "${name}")" 10 0)"
    fi
    stop_server "${name}"

    # ---- a new connection replaces the current one (contract 1.0) ----
    # The first connection is dnp3py's master, which does not dial again
    # (opendnp3's channel would, and take the outstation back).
    name="gn-${server}-${RUN_ID}"
    present dnp3py && start "${server}" "${name}" -- --fixture "${CONTROLS}"
    if present dnp3py && wait_ready "${name}"; then
        docker rm -f "gm-${server}-${RUN_ID}" >/dev/null 2>&1
        docker run -d --name "gm-${server}-${RUN_ID}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" \
            "$(image_of dnp3py)" client monitor --duration-ms 5000 --host "${name}" >/dev/null
        # The poll is the second connection only once the monitor's is open.
        wait_log "${name}" '.event == "connection-opened"'
        doc=$(client "${client}" -- integrity-poll --host "${name}")
        at_pair "coverage.second-connection-is-served" "${pair}"
        check "${pair}: [connection] a second connection is served" "ok=true error=-" "$(outcome "${doc}")"
        docker wait "gm-${server}-${RUN_ID}" >/dev/null 2>&1
        at_pair "coverage.first-connection-is-closed" "${pair}"
        check "${pair}: [connection] the first is closed" "ok=false error=connection-lost" \
            "$(outcome "$(docker logs "gm-${server}-${RUN_ID}" 2>/dev/null | keep)")"
        docker rm -f "gm-${server}-${RUN_ID}" >/dev/null 2>&1
    fi
    stop_server "${name}"

    # ---- DISABLE UNSOLICITED, by value (contract 1.0) ----
    if has "${client}" unsolicited && has_server "${server}" unsolicited; then
        name="gu-${server}-${RUN_ID}"
        start "${server}" "${name}" --
        if wait_ready "${name}"; then
            client "${client}" -- disable-unsolicited --host "${name}" >/dev/null
            # The outstation's time is unsynchronized here: see class_poll_objects.
            local from to
            from=$(clock_ms "${name}")
            client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" >/dev/null
            to=$(clock_ms "${name}")
            doc=$(client "${client}" -- monitor --duration-ms 2000 --host "${name}")
            at_pair "coverage.no-unsolicited-responses-after-a-disable" "${pair}"
            check "${pair}: [unsolicited] none after DISABLE UNSOLICITED" "" \
                "$(jq -r '[.objects[]? | select(.unsolicited)] | length | select(. > 0)' <<<"${doc}" 2>/dev/null)"
            at_pair "coverage.events-stay-in-the-buffer" "${pair}"
            check "${pair}: [unsolicited] the events stay in the buffer" "g11v2:0=true g2v2:1=true" \
                "$(class_poll_objects "$(client "${client}" -- event-poll --classes 1 --host "${name}")" "${from}" "${to}")"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.disable-unsolicited" "${pair}"
        skip "${pair}: DISABLE UNSOLICITED by value (needs client:unsolicited,server:unsolicited)"
    fi

    # ---- unsolicited responses the master does not confirm (contract 1.5) ----
    if has "${client}" noUnsolicitedConfirmClient && has_server "${server}" unsolicited; then
        name="gy-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --confirm-timeout-ms 500
        if wait_ready "${name}"; then
            # The null unsolicited response at start, never confirmed, comes
            # again after each confirm timeout.
            doc=$(client "${client}" -- monitor --duration-ms 3000 --no-unsolicited-confirm --host "${name}")
            at_pair "coverage.unconfirmed-unsolicited-is-sent-again" "${pair}"
            check "${pair}: [unsolicited] an unconfirmed unsolicited response is sent again" "true" \
                "$(jq -r '.unsolicitedFragments >= 3' <<<"${doc}" 2>/dev/null)"
        fi
        stop_server "${name}"
    else
        at_pair "skipped.unsolicited-retry" "${pair}"
        skip "${pair}: unsolicited retry (needs client:noUnsolicitedConfirmClient,server:unsolicited)"
    fi

    # ---- a counter wraps modulo 2^32 (contract 1.4) ----
    if has "${server}" counterIncrementServer; then
        name="gv-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture /fixtures/counters/fixture.json
        if wait_ready "${name}"; then
            a=$(at_index "$(client "${client}" -- read --group 20 --variation 0 --start 0 --stop 0 --host "${name}")" 20 0)
            doc=$(increment "${name}" 0 4294967295)
            at_pair "coverage.counter-wraps" "${pair}"
            check "${pair}: [counters] an increment of 2^32-1 wraps" "$((a - 1 < 0 ? 4294967295 : a - 1))" \
                "$(at_index "$(client "${client}" -- read --group 20 --variation 0 --start 0 --stop 0 --host "${name}")" 20 0)"
        fi
        stop_server "${name}"
    fi

    # ---- ACTIVATE_CONFIG (contract 1.5) ----
    if has "${client}" activateConfigClient; then
        name="gp-${server}-${RUN_ID}"
        start "${server}" "${name}" -- --fixture "${CONTROLS}"
        if wait_ready "${name}"; then
            doc=$(client "${client}" -- manage --function activate-config --spec config.xml --host "${name}")
            if has "${server}" activateConfigServer; then
                at_pair "coverage.activate-config" "${pair}"
                check "${pair}: [manage] ACTIVATE_CONFIG" "ok=true error=-" "$(outcome "${doc}")"
                wait_log "${name}" '.event == "manage"'
                at_pair "coverage.activate-config-event" "${pair}"
                check "${pair}: [manage] the server's ACTIVATE_CONFIG event" "31" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "manage") | .function' | paste -sd' ' -)"
            else
                at_pair "coverage.activate-config-refused" "${pair}"
                check "${pair}: [manage] an outstation without ACTIVATE_CONFIG refuses it" "ok=false error=rejected" "$(outcome "${doc}")"
            fi
        fi
        stop_server "${name}"
    else
        at_pair "skipped.activate-config" "${pair}"
        skip "${pair}: ACTIVATE_CONFIG (needs client:activateConfigClient)"
    fi
}

# ---- a response of several fragments, 2-octet indexes (the large fixture) ----
LARGE_FIXTURE="${ROOT}/fixtures/large/fixture.json"
# large_objects <document> [first] [last]: the binary and analog inputs of a
# document, or of the large fixture with <document> "-", as "g30:299=-10",
# sorted, whatever variation the outstation chose; with first and last only
# the indexes between them.
large_objects() {
    local filter="[.objects[]? | select((.group == 1 or .group == 30) and .index >= \$first and .index <= \$last)
        | \"g\\(.group):\\(.index)=\\(.value|tostring)\"] | sort | join(\" \")"
    if [[ "$1" == - ]]; then
        jq -r --argjson first "${2:-0}" --argjson last "${3:-65535}" \
            '{objects: ([.binaryInputs[] | {group: 1, index, value}] + [.analogInputs[] | {group: 30, index, value}])} | '"${filter}" \
            "${LARGE_FIXTURE}"
    else
        jq -r --argjson first "${2:-0}" --argjson last "${3:-65535}" "${filter}" <<<"$1" 2>/dev/null
    fi
}

# response_points <document>: every object of a response, whatever its
# group, as large_objects prints them, sorted.
response_points() {
    jq -r '[.objects[]? | "g\(.group):\(.index)=\(.value|tostring)"] | sort | join(" ")' <<<"$1" 2>/dev/null
}

# large_index_objects <group> <index>...: the points of the large fixture
# with the group and indexes, as large_objects prints them.
large_index_objects() {
    local g="$1"; shift
    large_objects - | tr ' ' '\n' | grep -E "^g${g}:($(IFS='|'; echo "$*"))=" | paste -sd' ' -
}

# large_checks <client> <server> <pair>: an integrity poll of the large
# fixture, whose class 0 response takes more than one fragment of 2048
# octets (IEEE 1815-2012 4.3, Rules 5 to 10), returns every point, and
# reads of ranges above index 255 (2-octet start and stop, 4.2.2.7.3)
# return those points.
large_checks() {
    local client="$1" server="$2" pair="$3" name doc
    if ! serves_baseline "${server}"; then
        at_pair "skipped.large" "${pair}"
        skip "${pair}: [large] the large fixture (the server serves only its own fixture)"
        return
    fi
    name="fl-${server}-${RUN_ID}"
    start "${server}" "${name}" -- --fixture /fixtures/large/fixture.json
    if wait_ready "${name}"; then
        doc=$(client "${client}" -- integrity-poll --host "${name}" --timeout-ms 10000)
        at_pair "large.integrity-poll-of-several-fragments-returns-every-point" "${pair}"
        # The fixture has no event classes, so the poll returns its static
        # points and nothing else; the whole response is compared.
        check "${pair}: [large] an integrity poll of several fragments returns every point and nothing else" \
            "ok=true error=- $(large_objects -)" "$(outcome "${doc}") $(response_points "${doc}")"
        # A read returns exactly the points asked for: the whole response is
        # compared, so a point outside the range fails the check.
        doc=$(client "${client}" -- read --group 30 --variation 0 --start 250 --stop 599 --host "${name}" --timeout-ms 10000)
        at_pair "large.read-of-analog-inputs-250-to-599" "${pair}"
        check "${pair}: [large] a read of analog inputs 250 to 599 returns them and nothing else" \
            "ok=true error=- $(large_objects - 250 599 | tr ' ' '\n' | grep '^g30:' | paste -sd' ' -)" "$(outcome "${doc}") $(response_points "${doc}")"
        doc=$(client "${client}" -- read --group 1 --variation 0 --start 256 --stop 299 --host "${name}" --timeout-ms 10000)
        at_pair "large.read-of-binary-inputs-256-to-299" "${pair}"
        check "${pair}: [large] a read of binary inputs 256 to 299 returns them and nothing else" \
            "ok=true error=- $(large_objects - 256 299 | tr ' ' '\n' | grep '^g1:' | paste -sd' ' -)" "$(outcome "${doc}") $(response_points "${doc}")"
        # A read of listed indexes (contract 1.6, IEEE 1815-2012 4.2.2.7.3.2):
        # qualifier 0x17 for indexes up to 255, 0x28 above. Only the listed
        # points come back.
        if has "${server}" indexReadServer && has "${client}" indexReadClient; then
            doc=$(client "${client}" -- read --group 30 --variation 0 --indexes 3,17,200 --host "${name}")
            at_pair "index-read.one-octet-indexes" "${pair}"
            check "${pair}: [index-read] a read of analog inputs 3, 17 and 200 (qualifier 0x17) returns them and nothing else" \
                "ok=true error=- $(large_index_objects 30 3 17 200)" "$(outcome "${doc}") $(response_points "${doc}")"
            doc=$(client "${client}" -- read --group 1 --variation 0 --indexes 0,256,299 --host "${name}")
            at_pair "index-read.two-octet-indexes" "${pair}"
            check "${pair}: [index-read] a read of binary inputs 0, 256 and 299 (qualifier 0x28) returns them and nothing else" \
                "ok=true error=- $(large_index_objects 1 0 256 299)" "$(outcome "${doc}") $(response_points "${doc}")"
        else
            at_pair "skipped.index-read" "${pair}"
            skip "${pair}: [index-read] read by index list (needs server:indexReadServer,client:indexReadClient)"
        fi
    else
        at_pair "large.server-start" "${pair}"
        fail "${pair}: [large] server did not start"
    fi
    stop_server "${name}"
}

suite() {
    local server="$1" k="$2" client pair name doc host run ip_server ip_client
    PASS=0 FAIL=0 SKIPPED=0 KNOWN=0
    if [[ -n "${REPORT_DIR:-}" ]]; then RESULTS_FILE="${REPORT_DIR}/results-features-${server}.tsv"; : > "${RESULTS_FILE}"; fi
    ip_server="${SUBNET_PREFIX}.$((10 + k))"
    ip_client="${SUBNET_PREFIX}.$((100 + k))"
    mkdir -p "${WORK}/agree-${server}"

    for client in "${ADAPTERS[@]}"; do
        has_role "${client}" client || continue
        pair="${client}->${server}"
        if [[ -z "${ONLY:-}" || "${ONLY}" == large ]]; then large_checks "${client}" "${server}" "${pair}"; fi
        [[ "${ONLY:-}" == large ]] && continue
        counter_checks "${client}" "${server}" "${pair}"
        [[ "${ONLY:-}" == counters ]] && continue

        # ---- TLS ----
        if has "${server}" tls && has "${client}" tls; then
            name="ft-${server}-${RUN_ID}"
            start "${server}" "${name}" -- "${SERVER_TLS[@]}"
            if wait_ready "${name}"; then
                at_pair "tls.ready-event" "${pair}"
                check "${pair}: [tls] ready event" "tls" "$(ready_transport "${name}")"
                host="${name}"
                run="tls_run ${client} ${host}"
                # shellcheck disable=SC2329 # called by basics, through its run argument
                tls_run() { local a="$1" h="$2"; shift 2; client "${a}" -- "$@" --host "${h}" "${CLIENT_TLS[@]}"; }
                basics "${pair}" tls "${run}"
                doc=$(client "${client}" -- integrity-poll --host "${host}" --connect-timeout-ms 2000 --tls \
                    --tls-ca /pki/other-ca.pem --tls-cert /pki/client.pem --tls-key /pki/client.key --tls-server-name dnp3-interop-server)
                at_pair "tls.master-that-does-not-trust-the-outstation-cannot-connect" "${pair}"
                check "${pair}: [tls] a master that does not trust the outstation cannot connect" \
                    "ok=false error=connect-failed" "$(outcome "${doc}")"
                doc=$(client "${client}" -- integrity-poll --host "${host}" --connect-timeout-ms 2000 --timeout-ms 2000 --tls \
                    --tls-ca /pki/ca.pem --tls-cert /pki/other-server.pem --tls-key /pki/other-server.key --tls-server-name dnp3-interop-server)
                at_pair "tls.outstation-does-not-serve-a-master-it-does-not-trust" "${pair}"
                check "${pair}: [tls] an outstation does not serve a master it does not trust" \
                    "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- integrity-poll --host "${host}" --connect-timeout-ms 2000 --timeout-ms 2000 --tls \
                    --tls-ca /pki/ca.pem --tls-cert /pki/client.pem --tls-key /pki/client.key --tls-server-name not-the-outstation)
                at_pair "tls.certificate-of-another-name-is-refused" "${pair}"
                check "${pair}: [tls] a certificate of another name is refused" \
                    "ok=false error=connect-failed" "$(outcome "${doc}")"
            else
                at_pair "tls.server-start" "${pair}"
                fail "${pair}: [tls] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.tls" "${pair}"
            skip "${pair}: tls (needs server:tls,client:tls)"
        fi

        # ---- UDP ----
        if has "${server}" udp && has "${client}" udp; then
            name="fu-${server}-${RUN_ID}"
            start "${server}" "${name}" --ip "${ip_server}" -- --transport udp --udp-peer "${ip_client}:20000"
            if wait_ready "${name}"; then
                at_pair "udp.ready-event" "${pair}"
                check "${pair}: [udp] ready event" "udp" "$(ready_transport "${name}")"
                # shellcheck disable=SC2329 # called by basics, through its run argument
                udp_run() { local a="$1" ipc="$2" ips="$3"; shift 3; client "${a}" --ip "${ipc}" -- "$@" --host "${ips}" --transport udp; }
                basics "${pair}" udp "udp_run ${client} ${ip_client} ${ip_server}"
            else
                at_pair "udp.server-start" "${pair}"
                fail "${pair}: [udp] server did not start"
            fi
            stop_server "${name}"
            # The master on another port of its own (--udp-local-port).
            start "${server}" "${name}" --ip "${ip_server}" -- --transport udp --udp-peer "${ip_client}:20007"
            if wait_ready "${name}"; then
                doc=$(client "${client}" --ip "${ip_client}" -- integrity-poll --host "${ip_server}" --transport udp --udp-local-port 20007)
                at_pair "udp.master-on-another-port" "${pair}"
                check "${pair}: [udp] a master on another port of its own" "${WANT_POLL}" "$(jq -r "${SUMMARY}" <<<"${doc}" 2>/dev/null)"
            else
                at_pair "udp.server-start" "${pair}"
                fail "${pair}: [udp] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.udp" "${pair}"
            skip "${pair}: udp (needs server:udp,client:udp)"
        fi

        # ---- serial ----
        if has "${server}" serial && has "${client}" serial; then
            name="fs-${server}-${RUN_ID}"
            docker rm -f "${name}" >/dev/null 2>&1
            docker run -d --name "${name}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" \
                -e "DNP3_INTEROP_DEBUG=${SERVER_DEBUG:-1}" --entrypoint /bin/sh \
                "$(image_of "${server}")" -c "${SERIAL_SERVER}" >/dev/null
            if wait_ready "${name}"; then
                at_pair "serial.ready-event" "${pair}"
                check "${pair}: [serial] ready event" "serial" "$(ready_transport "${name}")"
                basics "${pair}" serial "serial_client ${client} ${name}"
            else
                at_pair "serial.server-start" "${pair}"
                fail "${pair}: [serial] server did not start"
            fi
            stop_server "${name}"
            # Non-default line settings at both ends. A pseudo-terminal
            # carries the octets whatever they are: this checks that every
            # adapter takes the settings, not their timing. Eight data bits:
            # DNP3 octets do not fit in seven.
            SERIAL_LINE=(--baud 19200 --data-bits 8 --parity even --stop-bits 2)
            docker rm -f "${name}" >/dev/null 2>&1
            docker run -d --name "${name}" --network "${NETWORK}" --label "dnp3-interop.run=${RUN_ID}" \
                -e "DNP3_INTEROP_DEBUG=${SERVER_DEBUG:-1}" --entrypoint /bin/sh \
                "$(image_of "${server}")" -c "${SERIAL_SERVER}" sh "${SERIAL_LINE[@]}" >/dev/null
            if wait_ready "${name}"; then
                basics "${pair}" serial-settings "serial_client ${client} ${name}"
            else
                at_pair "serial-settings.server-start" "${pair}"
                fail "${pair}: [serial-settings] server did not start"
            fi
            stop_server "${name}"
            SERIAL_LINE=()
        else
            at_pair "skipped.serial" "${pair}"
            skip "${pair}: serial (needs server:serial,client:serial)"
        fi

        # ---- file transfer ----
        if has "${server}" fileServer && has "${client}" fileClient; then
            name="ff-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/files/fixture.json
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- file-get --name /readme.txt --host "${name}")
                at_pair "files.file-get-of-a-short-file" "${pair}"
                check "${pair}: [files] file-get of a short file" "${README_HEX}" "$(jq -r '.file.content' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-get --name /data/blocks.bin --host "${name}")
                at_pair "files.file-get-of-a-file-of-several-blocks" "${pair}"
                check "${pair}: [files] file-get of a file of several blocks" "${BLOCKS_HEX}" "$(jq -r '.file.content' <<<"${doc}" 2>/dev/null)"
                at_pair "files.file-get-reports-the-size" "${pair}"
                check "${pair}: [files] file-get reports the size" "3000" "$(jq -r '.file.size' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-ls --name / --host "${name}")
                at_pair "files.file-ls-of-the-root" "${pair}"
                check "${pair}: [files] file-ls of the root" "data:directory logs:directory readme.txt:file" \
                    "$(jq -r '[.files[]? | "\(.name):\(.type)"] | sort | join(" ")' <<<"${doc}" 2>/dev/null)"
                jq -cS "${NORMALIZE_FILES}" <<<"${doc}" > "${WORK}/agree-${server}/ls-${client}" 2>/dev/null
                doc=$(client "${client}" -- file-info --name /readme.txt --host "${name}")
                at_pair "files.file-info" "${pair}"
                # IEEE 1815-2012 4.4.18: the file name of the answer's
                # descriptor is the one of the request (/readme.txt).
                check "${pair}: [files] file-info" "/readme.txt file 43 rw-r--r--" \
                    "$(jq -r '"\(.file.name) \(.file.type) \(.file.size) \(.file.permissions)"' <<<"${doc}" 2>/dev/null)"
                jq -cS "${NORMALIZE_FILES}" <<<"${doc}" > "${WORK}/agree-${server}/info-${client}" 2>/dev/null
                doc=$(client "${client}" -- file-put --name /logs/new.txt --content 0001fe --host "${name}")
                at_pair "files.file-put" "${pair}"
                check "${pair}: [files] file-put" "ok=true error=- SUCCESS" "$(outcome "${doc}") $(jq -r '.fileStatus' <<<"${doc}" 2>/dev/null)"
                at_pair "files.written-file-reads-back" "${pair}"
                check "${pair}: [files] the written file reads back" "0001fe" \
                    "$(client "${client}" -- file-get --name /logs/new.txt --host "${name}" | jq -r '.file.content')"
                at_pair "files.written-file-is-listed" "${pair}"
                check "${pair}: [files] the written file is listed" "new.txt:3" \
                    "$(client "${client}" -- file-ls --name /logs --host "${name}" | jq -r '[.files[]? | "\(.name):\(.size)"] | join(" ")')"
                doc=$(client "${client}" -- file-get --name /no-such-file --host "${name}")
                at_pair "files.file-that-does-not-exist" "${pair}"
                check "${pair}: [files] a file that does not exist" "ok=false error=file-error FILE_NOT_FOUND" \
                    "$(outcome "${doc}") $(jq -r '.fileStatus' <<<"${doc}" 2>/dev/null)"
                if has "${client}" fileDeleteClient; then
                    doc=$(client "${client}" -- file-delete --name /logs/new.txt --host "${name}")
                    at_pair "files.file-delete" "${pair}"
                    check "${pair}: [files] file-delete" "ok=true error=-" "$(outcome "${doc}")"
                    at_pair "files.deleted-file-is-gone" "${pair}"
                    check "${pair}: [files] a deleted file is gone" "FILE_NOT_FOUND" \
                        "$(client "${client}" -- file-get --name /logs/new.txt --host "${name}" | jq -r '.fileStatus')"
                else
                    at_pair "skipped.file-delete" "${pair}"
                    skip "${pair}: file-delete (needs client:fileDeleteClient)"
                fi
                wait_log "${name}" '.event == "file"' 5
                has "${client}" fileDeleteClient && wait_log "${name}" '.event == "file" and .action == "delete"'
                at_pair "files.server-file-events" "${pair}"
                check "${pair}: [files] server file events" \
                    "read:/readme.txt:SUCCESS read:/data/blocks.bin:SUCCESS list:/:SUCCESS info:/readme.txt:SUCCESS write:/logs/new.txt:SUCCESS" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "file") | "\(.action):\(.name):\(.status)"' | head -5 | paste -sd' ' -)"
                if has "${client}" fileDeleteClient; then
                    at_pair "files.server-delete-event" "${pair}"
                    check "${pair}: [files] the server's delete event" "delete:/logs/new.txt:SUCCESS" \
                        "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "file" and .action == "delete") | "\(.action):\(.name):\(.status)"' | paste -sd' ' -)"
                fi
            else
                at_pair "files.server-start" "${pair}"
                fail "${pair}: [files] server did not start"
            fi
            stop_server "${name}"
        elif has "${client}" fileClient && ! has "${server}" fileServer && has_role "${server}" server; then
            # A server without files refuses the file transfer functions.
            name="ff-${server}-${RUN_ID}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- file-get --name /readme.txt --host "${name}")
                at_pair "files.outstation-without-file-transfer-refuses-it" "${pair}"
                check "${pair}: [files] an outstation without file transfer refuses it" "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.files" "${pair}"
            skip "${pair}: files (needs server:fileServer,client:fileClient)"
        fi

        # ---- file append and AUTHENTICATE_FILE (contract 1.3) ----
        if has "${server}" fileAppendServer && has "${client}" fileAppendClient; then
            name="fa-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/files/fixture.json
            if wait_ready "${name}"; then
                client "${client}" -- file-put --name /logs/a.txt --content 6162 --host "${name}" >/dev/null
                doc=$(client "${client}" -- file-put --name /logs/a.txt --content 6364 --append --host "${name}")
                at_pair "files.file-put-append" "${pair}"
                check "${pair}: [files] file-put --append" "ok=true error=-" "$(outcome "${doc}")"
                at_pair "files.adds-to-the-end-of-the-file" "${pair}"
                check "${pair}: [files] adds to the end of the file" "61626364" \
                    "$(client "${client}" -- file-get --name /logs/a.txt --host "${name}" | jq -r '.file.content')"
                wait_log "${name}" '.event == "file" and (.action == "write" or .action == "append")' 2
                at_pair "files.server-append-event" "${pair}"
                check "${pair}: [files] the server's append event" "write:/logs/a.txt:SUCCESS append:/logs/a.txt:SUCCESS" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "file" and (.action == "write" or .action == "append")) | "\(.action):\(.name):\(.status)"' | paste -sd' ' -)"
            else
                at_pair "files.server-start" "${pair}"
                fail "${pair}: [files] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.file-append" "${pair}"
            skip "${pair}: file append (needs server:fileAppendServer,client:fileAppendClient)"
        fi
        if has "${server}" fileAuthServer && has "${client}" fileAuthClient; then
            name="fu-${server}-${RUN_ID}"
            local creds=(--file-user operator --file-password s3cret)
            start "${server}" "${name}" -- --fixture /fixtures/files/fixture.json "${creds[@]}"
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- file-authenticate "${creds[@]}" --host "${name}")
                at_pair "files.file-authenticate" "${pair}"
                check "${pair}: [files] file-authenticate" "ok=true error=- SUCCESS" "$(outcome "${doc}") $(jq -r '.fileStatus' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-authenticate --file-user operator --file-password wrong --host "${name}")
                at_pair "files.wrong-password-is-refused" "${pair}"
                check "${pair}: [files] a wrong password is refused" "ok=false error=file-error PERMISSION_DENIED" \
                    "$(outcome "${doc}") $(jq -r '.fileStatus' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-get --name /readme.txt --host "${name}")
                at_pair "files.open-without-authentication-is-refused" "${pair}"
                check "${pair}: [files] an open without authentication is refused" "ok=false error=file-error PERMISSION_DENIED" \
                    "$(outcome "${doc}") $(jq -r '.fileStatus' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-get --name /readme.txt "${creds[@]}" --host "${name}")
                at_pair "files.file-get-with-credentials" "${pair}"
                check "${pair}: [files] file-get with credentials" "${README_HEX}" "$(jq -r '.file.content' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- file-put --name /logs/auth.txt --content 00 "${creds[@]}" --host "${name}")
                at_pair "files.file-put-with-credentials" "${pair}"
                check "${pair}: [files] file-put with credentials" "ok=true error=-" "$(outcome "${doc}")"
                wait_log "${name}" '.event == "file" and .action == "authenticate"' 2
                at_pair "files.server-authenticate-events" "${pair}"
                check "${pair}: [files] server authenticate events" \
                    "authenticate:operator:SUCCESS authenticate:operator:PERMISSION_DENIED" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "file" and .action == "authenticate") | "\(.action):\(.name):\(.status)"' | head -2 | paste -sd' ' -)"
            else
                at_pair "files.server-start" "${pair}"
                fail "${pair}: [files] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.file-authentication" "${pair}"
            skip "${pair}: file authentication (needs server:fileAuthServer,client:fileAuthClient)"
        fi

        # ---- dual end point: the outstation dials, the master listens (1.2) ----
        if has "${server}" dualEndpointServer && has "${client}" dualEndpointClient; then
            reverse "${server}" "${client}" "${pair}" tcp
            if has "${server}" tls && has "${client}" dualEndpointClientTls; then
                reverse "${server}" "${client}" "${pair}" tls
            else
                at_pair "skipped.dual-end-point-over-tls" "${pair}"
                skip "${pair}: dual end point over TLS (needs server:tls,client:dualEndpointClientTls)"
            fi
        else
            at_pair "skipped.dual-end-point" "${pair}"
            skip "${pair}: dual end point (needs server:dualEndpointServer,client:dualEndpointClient)"
        fi

        # ---- security statistics (contract 1.2) ----
        if has "${server}" securityStatisticsServer && has "${client}" securityStatisticsClient; then
            name="fx-${server}-${RUN_ID}"
            start "${server}" "${name}" -- "${SA[@]}" --sa-statistics-class 2 --sa-statistics-threshold 1
            if wait_ready "${name}"; then
                client "${client}" -- integrity-poll --host "${name}" "${SA[@]}" >/dev/null
                client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" \
                    --sa-update-key 0f0e0d0c0b0a09080706050403020100 --sa-user 3 >/dev/null
                doc=$(client "${client}" -- read --group 121 --variation 1 --start 0 --stop 17 --host "${name}" "${SA[@]}")
                # The association of a statistic: present, and one value for
                # all 18. Which value is the outstation's (DSC go-dnp3 reports
                # 0, OT Fabric go-dnp3 the master's address).
                at_pair "stats.g121-has-the-18-statistics-one-association" "${pair}"
                check "${pair}: [stats] g121 has the 18 statistics, of one association" "18 0-17 1 true" \
                    "$(jq -r '"\(.objects | length) \(.objects[0].index)-\(.objects[-1].index) \([.objects[].association] | unique | length) \(all(.objects[]; .association | type == "number"))"' <<<"${doc}" 2>/dev/null)"
                at_pair "stats.refused-key-change-is-counted-statistics-10-and-14" "${pair}"
                check "${pair}: [stats] a refused key change is counted (statistics 10 and 14)" "true true" \
                    "$(jq -r '"\(.objects[] | select(.index == 10) | .value > 0) \(.objects[] | select(.index == 14) | .value > 0)"' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- event-poll --classes 2 --host "${name}" "${SA[@]}")
                at_pair "stats.g122-events-in-the-configured-class" "${pair}"
                check "${pair}: [stats] g122 events in the configured class" "true true" \
                    "$(jq -r '"\((.objects | length) > 0 and all(.objects[]; .group == 122 and .variation == 2)) \(any(.objects[]; .index == 14))"' <<<"${doc}" 2>/dev/null)"
            else
                at_pair "stats.server-start" "${pair}"
                fail "${pair}: [stats] server did not start"
            fi
            stop_server "${name}"
            name="fy-${server}-${RUN_ID}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                at_pair "stats.without-secure-authentication-g121-is-refused" "${pair}"
                check "${pair}: [stats] without secure authentication g121 is refused" "ok=false error=rejected" \
                    "$(outcome "$(client "${client}" -- read --group 121 --variation 1 --start 0 --stop 17 --host "${name}")")"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.security-statistics" "${pair}"
            skip "${pair}: security statistics (needs server:securityStatisticsServer,client:securityStatisticsClient)"
        fi

        # ---- several controls in one request (contract 1.3) ----
        if has_role "${server}" server && has "${client}" multipleControlsClient; then
            multi "${server}" "${client}" "${pair}"
        else
            at_pair "skipped.several-controls" "${pair}"
            skip "${pair}: several controls (needs client:multipleControlsClient)"
        fi

        # ---- FREEZE AT TIME and the analog freeze (contract 1.3) ----
        if has "${server}" freezeAtTimeServer && has "${client}" freezeAtTimeClient; then
            name="fz-${server}-${RUN_ID}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- freeze --at immediately --host "${name}")
                at_pair "freeze.at-time-0-freezes-at-once" "${pair}"
                check "${pair}: [freeze] at time 0 freezes at once" "ok=true error=- g21v1:0=123456 g21v2:1=65535" \
                    "$(outcome "${doc}") $(objects "$(client "${client}" -- read --group 21 --variation 0 --start 0 --stop 1 --host "${name}")")"
            fi
            stop_server "${name}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- freeze --at +6000 --host "${name}")
                at_pair "freeze.freeze-in-6-s-is-accepted-not-done-yet" "${pair}"
                check "${pair}: [freeze] a freeze in 6 s is accepted, not done yet" "ok=true error=- g21v1:0=0 g21v2:1=0" \
                    "$(outcome "${doc}") $(objects "$(client "${client}" -- read --group 21 --variation 0 --start 0 --stop 1 --host "${name}")")"
                # A master stays connected meanwhile: DSC go-dnp3 runs scheduled
                # freezes only while one is (COMPATIBILITY.md).
                client "${client}" -- monitor --duration-ms 7000 --host "${name}" >/dev/null
                at_pair "freeze.and-done-at-its-time" "${pair}"
                check "${pair}: [freeze] and done at its time" "g21v1:0=123456 g21v2:1=65535" \
                    "$(objects "$(client "${client}" -- read --group 21 --variation 0 --start 0 --stop 1 --host "${name}")")"
            else
                at_pair "freeze.server-start" "${pair}"
                fail "${pair}: [freeze] server did not start"
            fi
            stop_server "${name}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- freeze --at 1000 --host "${name}")
                at_pair "freeze.time-already-past-is-refused" "${pair}"
                check "${pair}: [freeze] a time already past is refused" "ok=false error=rejected" "$(outcome "${doc}")"
                local noack=()
                has "${client}" freezeNoAckClient && noack=(--no-ack)
                doc=$(client "${client}" -- freeze --at +1000 --interval-ms 2500 ${noack[@]+"${noack[@]}"} --host "${name}")
                at_pair "freeze.at-time-with-an-interval" "${pair}"
                check "${pair}: [freeze] FREEZE AT TIME${noack[*]:+ NO ACK} with an interval" "ok=true error=-" "$(outcome "${doc}")"
                client "${client}" -- monitor --duration-ms 2000 --host "${name}" >/dev/null
                at_pair "freeze.first-of-the-repeating-freezes" "${pair}"
                check "${pair}: [freeze] the first of the repeating freezes" "g21v1:0=123456 g21v2:1=65535" \
                    "$(objects "$(client "${client}" -- read --group 21 --variation 0 --start 0 --stop 1 --host "${name}")")"
                increment "${name}" 0 5 >/dev/null
                client "${client}" -- monitor --duration-ms 2500 --host "${name}" >/dev/null
                at_pair "freeze.repeats-at-the-interval" "${pair}"
                check "${pair}: [freeze] repeats at the interval" "g21v1:0=123461 g21v2:1=65535" \
                    "$(objects "$(client "${client}" -- read --group 21 --variation 0 --start 0 --stop 1 --host "${name}")")"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.freeze-at-time" "${pair}"
            skip "${pair}: freeze at time (needs server:freezeAtTimeServer,client:freezeAtTimeClient)"
        fi
        if has "${server}" analogFreezeServer && has "${client}" analogFreezeClient && serves_extended "${server}"; then
            name="fy-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/extended/fixture.json
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- freeze --group 30 --host "${name}")
                at_pair "freeze.freeze-of-analog-inputs" "${pair}"
                check "${pair}: [freeze] a freeze of analog inputs" "ok=true error=-" "$(outcome "${doc}")"
                at_pair "freeze.copies-them-into-the-frozen-analog-inputs-of-the-same-index" "${pair}"
                check "${pair}: [freeze] copies them into the frozen analog inputs of the same index" "0 49.5" \
                    "$(client dscsystems -- read --group 31 --variation 0 --start 0 --stop 1 --host "${name}" | jq -r '[.objects[].value] | join(" ")')"
            else
                at_pair "freeze.server-start" "${pair}"
                fail "${pair}: [freeze] server did not start"
            fi
            stop_server "${name}"
            if has "${server}" freezeAtTimeServer && has "${client}" freezeAtTimeClient; then
                start "${server}" "${name}" -- --fixture /fixtures/extended/fixture.json
                if wait_ready "${name}"; then
                    doc=$(client "${client}" -- freeze --group 30 --at +1000 --host "${name}")
                    client "${client}" -- monitor --duration-ms 2000 --host "${name}" >/dev/null
                    at_pair "freeze.analog-inputs-at-a-time" "${pair}"
                    check "${pair}: [freeze] analog inputs at a time" "ok=true error=- 0 49.5" \
                        "$(outcome "${doc}") $(client dscsystems -- read --group 31 --variation 0 --start 0 --stop 1 --host "${name}" | jq -r '[.objects[].value] | join(" ")')"
                fi
                stop_server "${name}"
            fi
        else
            at_pair "skipped.analog-freeze" "${pair}"
            skip "${pair}: analog freeze (needs server:analogFreezeServer,client:analogFreezeClient)"
        fi

        # ---- several outstations (contract 1.3) ----
        if has "${server}" multipleOutstationsServer; then
            name="fs-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json --outstations 2
            if wait_ready "${name}"; then
                local ao='[.objects[]? | select(.group == 40) | .value] | join(" ")'
                doc=$(client "${client}" -- operate --type g41v1 --index 0 --value 9 --remote-addr 1025 --host "${name}")
                at_pair "outstations.control-of-the-second" "${pair}"
                check "${pair}: [outstations] a control of the second" "ok=true error=-" "$(outcome "${doc}")"
                at_pair "outstations.second-has-it" "${pair}"
                check "${pair}: [outstations] the second has it" "9" \
                    "$(client "${client}" -- read --group 40 --variation 0 --start 0 --stop 0 --remote-addr 1025 --host "${name}" | jq -r "${ao}")"
                at_pair "outstations.first-does-not" "${pair}"
                check "${pair}: [outstations] the first does not" "0" \
                    "$(client "${client}" -- read --group 40 --variation 0 --start 0 --stop 0 --remote-addr 1024 --host "${name}" | jq -r "${ao}")"
                doc=$(client "${client}" -- integrity-poll --remote-addr 1026 --timeout-ms 1500 --host "${name}")
                at_pair "outstations.no-third" "${pair}"
                check "${pair}: [outstations] no third" "ok=false error=timeout" "$(outcome "${doc}")"
            else
                at_pair "outstations.server-start" "${pair}"
                fail "${pair}: [outstations] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.several-outstations" "${pair}"
            skip "${pair}: several outstations (needs server:multipleOutstationsServer)"
        fi

        # ---- management functions (contract 1.3) ----
        if has "${client}" manageClient && has_role "${server}" server; then
            name="fm-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json
            if wait_ready "${name}"; then
                if has "${server}" manageServer; then
                    local f got=""
                    for f in initialize-data initialize-application start-application stop-application save-configuration; do
                        got+="$(outcome "$(client "${client}" -- manage --function "${f}" --host "${name}")") "
                    done
                    at_pair "manage.five-functions" "${pair}"
                    check "${pair}: [manage] the five functions" "$(printf 'ok=true error=- %.0s' 1 2 3 4 5)" "${got}"
                    wait_log "${name}" '.event == "manage"' 5
                    at_pair "manage.servers-events" "${pair}"
                    check "${pair}: [manage] the server's events" "15 16 17 18 19" \
                        "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "manage") | .function' | paste -sd' ' -)"
                else
                    doc=$(client "${client}" -- manage --function save-configuration --host "${name}")
                    at_pair "manage.outstation-without-them-refuses" "${pair}"
                    check "${pair}: [manage] an outstation without them refuses" "ok=false error=rejected" "$(outcome "${doc}")"
                fi
            else
                at_pair "manage.server-start" "${pair}"
                fail "${pair}: [manage] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.management-functions" "${pair}"
            skip "${pair}: management functions (needs client:manageClient)"
        fi

        # ---- broadcast (contract 1.3) ----
        if has "${server}" broadcastServer && has "${client}" broadcastClient; then
            name="fc-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- operate --type g41v1 --index 0 --value 77 --mode direct-no-ack --broadcast --host "${name}")
                at_pair "broadcast.control-to-0xffff" "${pair}"
                check "${pair}: [broadcast] a control to 0xFFFF" "ok=true error=-" "$(outcome "${doc}")"
                # Nothing answers a broadcast: its command event says it was carried out.
                wait_log "${name}" '.event == "command"'
                # Read by opendnp3's master, which sends nothing first: DSC go-dnp3's
                # writes IIN at start, and that response carries IIN1.0.
                doc=$(client opendnp3 -- read --group 40 --variation 0 --start 0 --stop 0 --host "${name}")
                at_pair "broadcast.is-carried-out" "${pair}"
                check "${pair}: [broadcast] is carried out" "77" "$(jq -r '[.objects[]?.value] | join(" ")' <<<"${doc}" 2>/dev/null)"
                at_pair "broadcast.iin1-0-in-the-next-response" "${pair}"
                check "${pair}: [broadcast] IIN1.0 in the next response" "true" \
                    "$(jq -r '.iin | index("BROADCAST") != null' <<<"${doc}" 2>/dev/null)"
                if has "${server}" broadcastEventServer; then
                    # A server may report it after its answers (go-dnp3
                    # v1.22.0 delivers its metrics on a goroutine of their own).
                    wait_log "${name}" '.event == "broadcast" and .function == 6'
                    at_pair "broadcast.servers-event" "${pair}"
                    check "${pair}: [broadcast] the server's event" "true" \
                        "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "broadcast" and .function == 6)')"
                fi
            else
                at_pair "broadcast.server-start" "${pair}"
                fail "${pair}: [broadcast] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.broadcast" "${pair}"
            skip "${pair}: broadcast (needs server:broadcastServer,client:broadcastClient)"
        fi

        # ---- link layer (contract 1.3) ----
        if has_role "${server}" server && { has "${client}" linkConfirmsClient || has "${server}" linkConfirmsServer \
                || has "${client}" keepAliveClient; }; then
            name="fl-${server}-${RUN_ID}"
            if has "${client}" linkConfirmsClient; then
                start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json
                if wait_ready "${name}"; then
                    doc=$(client "${client}" -- integrity-poll --link-confirms --host "${name}")
                    at_pair "link.poll-with-link-layer-confirms" "${pair}"
                    check "${pair}: [link] a poll with link-layer confirms" "ok=true error=-" "$(outcome "${doc}")"
                    doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --link-confirms --host "${name}")
                    at_pair "link.control-with-link-layer-confirms" "${pair}"
                    check "${pair}: [link] a control with link-layer confirms" "ok=true error=-" "$(outcome "${doc}")"
                fi
                stop_server "${name}"
            fi
            if has "${server}" linkConfirmsServer; then
                start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json --link-confirms
                if wait_ready "${name}"; then
                    doc=$(client "${client}" -- integrity-poll --host "${name}")
                    at_pair "link.poll-of-an-outstation-that-confirms" "${pair}"
                    check "${pair}: [link] a poll of an outstation that confirms" "ok=true error=-" "$(outcome "${doc}")"
                fi
                stop_server "${name}"
            fi
            if has "${client}" keepAliveClient; then
                start "${server}" "${name}" -- --fixture /fixtures/controls/fixture.json
                if wait_ready "${name}"; then
                    doc=$(client "${client}" -- monitor --duration-ms 3500 --keep-alive-ms 1000 --host "${name}")
                    at_pair "link.keep-alives-on-an-idle-link" "${pair}"
                    check "${pair}: [link] keep-alives on an idle link" "ok=true error=-" "$(outcome "${doc}")"
                    if has "${server}" linkStatusEventServer; then
                        wait_log "${name}" '.event == "link-status"' 2
                        at_pair "link.server-sees-them" "${pair}"
                        check "${pair}: [link] the server sees them" "true" \
                            "$(docker logs "${name}" 2>/dev/null | jq -s '[.[] | select(.event == "link-status")] | length >= 2')"
                    fi
                fi
                stop_server "${name}"
            fi
        else
            at_pair "skipped.link-layer" "${pair}"
            skip "${pair}: link layer (needs client:linkConfirmsClient|server:linkConfirmsServer|client:keepAliveClient)"
        fi

        # ---- event buffer overflow (contract 1.3) ----
        if has "${server}" eventBufferServer; then
            name="fo-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/events/fixture.json
            if wait_ready "${name}"; then
                # Ten changes of AI0 (class 2) into a buffer of three.
                local v
                for v in 10 20 30 40 50 60 70 80 90 100; do
                    client dscsystems -- operate --type g41v1 --index 0 --value "${v}" --host "${name}" >/dev/null
                done
                doc=$(client "${client}" -- event-poll --classes 1,2,3 --host "${name}")
                at_pair "events.overflowing-buffer-sets-iin2-3" "${pair}"
                check "${pair}: [events] an overflowing buffer sets IIN2.3" "true" \
                    "$(jq -r '.iin | index("EVENT_BUFFER_OVERFLOW") != null' <<<"${doc}" 2>/dev/null)"
                at_pair "events.loses-what-did-not-fit-keeps-the-latest" "${pair}"
                check "${pair}: [events] loses what did not fit, keeps the latest" "true" \
                    "$(jq -r '[.objects[]? | select(.group == 32) | .value] | length < 10 and .[-1] == 100' <<<"${doc}" 2>/dev/null)"
                doc=$(client "${client}" -- event-poll --classes 1,2,3 --host "${name}")
                at_pair "events.iin2-3-clears-once-the-events-are-confirmed" "${pair}"
                check "${pair}: [events] IIN2.3 clears once the events are confirmed" "false" \
                    "$(jq -r '.iin | index("EVENT_BUFFER_OVERFLOW") != null' <<<"${doc}" 2>/dev/null)"
            else
                at_pair "events.server-start" "${pair}"
                fail "${pair}: [events] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.event-buffer-overflow" "${pair}"
            skip "${pair}: event buffer overflow (needs server:eventBufferServer)"
        fi

        # ---- analog deadbands (contract 1.3) ----
        if has "${server}" deadbandWriteServer && has "${client}" deadbandWriteClient; then
            name="fb-${server}-${RUN_ID}"
            start "${server}" "${name}" --
            if wait_ready "${name}"; then
                # AO0 drives AI4 (class 2). One change first, so that there is a
                # last reported value to compare with.
                client dscsystems -- operate --type g41v1 --index 0 --value 1000 --host "${name}" >/dev/null
                client dscsystems -- event-poll --classes 1,2,3 --host "${name}" >/dev/null
                doc=$(client "${client}" -- deadband-write --deadbands 4:100 --host "${name}")
                at_pair "deadbands.write-a-deadband" "${pair}"
                check "${pair}: [deadbands] write a deadband" "ok=true error=-" "$(outcome "${doc}")"
                local ai4='[.objects[]? | select(.group == 32 and .index == 4) | .value] | join(" ")'
                client dscsystems -- operate --type g41v1 --index 0 --value 1050 --host "${name}" >/dev/null
                at_pair "deadbands.change-within-it-reports-no-event" "${pair}"
                check "${pair}: [deadbands] a change within it reports no event" "" \
                    "$(client dscsystems -- event-poll --classes 2 --host "${name}" | jq -r "${ai4}")"
                client dscsystems -- operate --type g41v1 --index 0 --value 1200 --host "${name}" >/dev/null
                at_pair "deadbands.change-beyond-it-does" "${pair}"
                check "${pair}: [deadbands] a change beyond it does" "1200" \
                    "$(client dscsystems -- event-poll --classes 2 --host "${name}" | jq -r "${ai4}")"
                if has "${server}" deadbandReadServer && has "${client}" deadbandReadClient; then
                    at_pair "deadbands.and-reads-back" "${pair}"
                    check "${pair}: [deadbands] and reads back" "g34v3:4=100" \
                        "$(objects "$(client "${client}" -- read --group 34 --variation 3 --start 4 --stop 4 --host "${name}")")"
                fi
            else
                at_pair "deadbands.server-start" "${pair}"
                fail "${pair}: [deadbands] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.analog-deadbands" "${pair}"
            skip "${pair}: analog deadbands (needs server:deadbandWriteServer,client:deadbandWriteClient)"
        fi

        # ---- device attributes (contract 1.3) ----
        if has "${server}" deviceAttributesServer && has "${client}" deviceAttributesClient; then
            name="fd-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/attributes/fixture.json
            if wait_ready "${name}"; then
                # By variation: the contract keeps the order the outstation sent, and
                # does not say which order that is.
                local attrs='[.attributes[]? | select(.variation != 3)] | sort_by(.variation) | map("\(.variation):\(.type):\(.value)") | join(" ")'
                doc=$(client "${client}" -- attribute-read --set 1 --host "${name}")
                at_pair "attributes.read-a-set" "${pair}"
                check "${pair}: [attributes] read a set" \
                    "1:visibleString:dnp3-interop reference outstation 2:unsignedInt:4000000000 4:float:3.5 5:octetString:00ff10 6:bitString:a5 7:time:2024-01-02T03:04:05.678Z 10:visibleString:writable text 11:unsignedInt:7 12:signedInt:-7 13:float:-0.25 14:octetString:0102 15:bitString:0f 16:time:2020-01-01T00:00:00.000Z" \
                    "$(jq -r "${attrs}" <<<"${doc}" 2>/dev/null)"
                at_pair "attributes.signed-integer" "${pair}"
                check "${pair}: [attributes] signed integer" "signedInt:-42" \
                    "$(jq -r '.attributes[]? | select(.variation == 3) | "\(.type):\(.value)"' <<<"${doc}" 2>/dev/null)"
                at_pair "attributes.read-one" "${pair}"
                check "${pair}: [attributes] read one" "2:unsignedInt:4000000000" \
                    "$(client "${client}" -- attribute-read --set 1 --variation 2 --host "${name}" | jq -r "${attrs}")"
                doc=$(client "${client}" -- attribute-write --set 1 --variation 10 --text changed --host "${name}")
                at_pair "attributes.write-a-string" "${pair}"
                check "${pair}: [attributes] write a string" "ok=true error=-" "$(outcome "${doc}")"
                doc=$(client "${client}" -- attribute-write --set 1 --variation 11 --uint 99 --host "${name}")
                at_pair "attributes.write-an-unsigned-integer" "${pair}"
                check "${pair}: [attributes] write an unsigned integer" "ok=true error=-" "$(outcome "${doc}")"
                doc=$(client "${client}" -- attribute-write --set 1 --variation 12 --int -300 --host "${name}")
                at_pair "attributes.write-a-signed-integer" "${pair}"
                check "${pair}: [attributes] write a signed integer" "ok=true error=-" "$(outcome "${doc}")"
                # Contract 1.5: float, octet string, bit string and time.
                local v f x
                for w in "13 float 1.5" "14 octets a0b1c2" "15 bits 80" "16 time 2025-06-07T08:09:10.123Z"; do
                    read -r v f x <<<"${w}"
                    doc=$(client "${client}" -- attribute-write --set 1 --variation "${v}" "--${f}" "${x}" --host "${name}")
                    at_pair "attributes.write-${f}" "${pair}"
                    check "${pair}: [attributes] write --${f}" "ok=true error=-" "$(outcome "${doc}")"
                done
                at_pair "attributes.written-values-read-back" "${pair}"
                check "${pair}: [attributes] the written values read back" "10:visibleString:changed 11:unsignedInt:99 12:signedInt:-300 13:float:1.5 14:octetString:a0b1c2 15:bitString:80 16:time:2025-06-07T08:09:10.123Z" \
                    "$(client "${client}" -- attribute-read --set 1 --host "${name}" | jq -r '[.attributes[]? | select(.variation >= 10)] | sort_by(.variation) | map("\(.variation):\(.type):\(.value)") | join(" ")')"
                doc=$(client "${client}" -- attribute-write --set 1 --variation 1 --text no --host "${name}")
                at_pair "attributes.read-only-attribute-refuses-a-write" "${pair}"
                check "${pair}: [attributes] a read-only attribute refuses a write" "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
                wait_log "${name}" '.event == "attribute-write"' 7
                at_pair "attributes.server-events" "${pair}"
                check "${pair}: [attributes] server events" "10:changed 11:99 12:-300 13:1.5 14:a0b1c2 15:80 16:2025-06-07T08:09:10.123Z" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "attribute-write") | "\(.variation):\(.value)"' | paste -sd' ' -)"
            else
                at_pair "attributes.server-start" "${pair}"
                fail "${pair}: [attributes] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.device-attributes" "${pair}"
            skip "${pair}: device attributes (needs server:deviceAttributesServer,client:deviceAttributesClient)"
        fi

        # ---- point types of the extended fixture (contract 1.2) ----
        if serves_extended "${server}"; then
            name="fp-${server}-${RUN_ID}"
            start "${server}" "${name}" -- --fixture /fixtures/extended/fixture.json
            if wait_ready "${name}"; then
                if has "${client}" frozenAnalogInputsClient; then
                    doc=$(client "${client}" -- read --group 31 --variation 0 --start 0 --stop 1 --host "${name}")
                    at_pair "points.frozen-analog-inputs" "${pair}"
                    check "${pair}: [points] frozen analog inputs" "g31v1:0=1500 g31v7:1=49.5" "$(detail "${doc}")"
                    at_pair "points.frozen-analog-flags" "${pair}"
                    check "${pair}: [points] frozen analog flags" '[["ONLINE"],["ONLINE","OVER_RANGE"]]' \
                        "$(jq -cS '[.objects[]? | .flags] | sort' <<<"${doc}" 2>/dev/null)"
                else
                    at_pair "skipped.frozen-analog-inputs" "${pair}"
                    skip "${pair}: frozen analog inputs (needs client:frozenAnalogInputsClient)"
                fi
                if has "${client}" timeAndIntervalClient; then
                    at_pair "points.time-and-interval" "${pair}"
                    check "${pair}: [points] time and interval" "g50v4:0=15/2026-01-01T00:00:00.000Z/3" \
                        "$(detail "$(client "${client}" -- read --group 50 --variation 4 --start 0 --stop 0 --host "${name}")")"
                else
                    at_pair "skipped.time-and-interval" "${pair}"
                    skip "${pair}: time and interval (needs client:timeAndIntervalClient)"
                fi
                if has "${client}" commandEventsClient; then
                    # The outstation's time is unsynchronized here: see class_poll_objects.
                    from=$(clock_ms "${name}")
                    client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" >/dev/null
                    client "${client}" -- operate --type g41v1 --index 0 --value 42 --host "${name}" >/dev/null
                    client "${client}" -- operate --type g41v1 --index 0 --value 5000000 --host "${name}" >/dev/null
                    at_pair "points.command-events-with-the-status-of-each-control" "${pair}"
                    check "${pair}: [points] command events with the status of each control" \
                        "g13v2:0=true/SUCCESS g43v3:0=42/SUCCESS g43v3:0=5000000/OUT_OF_RANGE" \
                        "$(detail "$(client "${client}" -- event-poll --classes 2 --host "${name}")")"
                    at_pair "points.outputs-own-events-are-unchanged" "${pair}"
                    check "${pair}: [points] the outputs' own events are unchanged" \
                        "g11v2:0=true g2v2:1=true g32v1:0=42 g42v1:0=42" \
                        "$(class_poll_objects "$(client "${client}" -- event-poll --classes 1 --host "${name}")" "${from}" "$(clock_ms "${name}")")"
                else
                    at_pair "skipped.command-events" "${pair}"
                    skip "${pair}: command events (needs client:commandEventsClient)"
                fi
            else
                at_pair "points.server-start" "${pair}"
                fail "${pair}: [points] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.extended-point-types" "${pair}"
            skip "${pair}: extended point types (needs a server that serves the extended fixture)"
        fi

        coverage "${client}" "${server}" "${pair}"

        # ---- secure authentication ----
        if has "${server}" secureAuthentication && has "${client}" secureAuthentication; then
            name="fa-${server}-${RUN_ID}"
            # No statistics events (contract 1.2) in the polls of these checks:
            # the highest threshold IEEE 1815-2012 7.6.1.4.2 allows. Table 7-6
            # still has the outstation report Authentication Failures at
            # every session key change, so sa_run leaves g122 out of what it
            # prints.
            if has "${server}" securityStatisticsServer; then
                start "${server}" "${name}" -- "${SA[@]}" --sa-statistics-threshold 65535
            else
                start "${server}" "${name}" -- "${SA[@]}"
            fi
            if wait_ready "${name}"; then
                sa_run() { local a="$1" h="$2"; shift 2; client "${a}" -- "$@" --host "${h}" "${SA[@]}" | without_statistic_events; }
                basics "${pair}" sa "sa_run ${client} ${name}"
                wait_log "${name}" '.event == "auth" and .user == 3 and .function == 5'
                at_pair "sa.outstation-authenticated-the-control" "${pair}"
                check "${pair}: [sa] the outstation authenticated the control" "true" \
                    "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "auth" and .user == 3 and .function == 5)')"
                # An outstation may stop sending error messages after a
                # maximum count until a session key change succeeds (cB-Sigma
                # dnp3 sends two), and a master may make a refused attempt
                # more than once. So the unknown user goes first, then an
                # authenticated read changes the session keys. The wrong
                # update key comes next: it leaves the user without valid
                # session keys, which is when cB-Sigma dnp3 answers the
                # master without authentication with an error rather than a
                # challenge.
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_OFF --host "${name}" \
                    --sa-update-key "${SA_KEY}" --sa-user 4)
                at_pair "sa.unknown-user-is-refused" "${pair}"
                check "${pair}: [sa] an unknown user is refused" "ok=false error=auth-failed" "$(outcome "${doc}")"
                sa_run "${client}" "${name}" read --group 10 --variation 2 --start 0 --stop 0 >/dev/null
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_OFF --host "${name}" \
                    --sa-update-key 0f0e0d0c0b0a09080706050403020100 --sa-user 3)
                at_pair "sa.wrong-update-key-is-refused" "${pair}"
                check "${pair}: [sa] a wrong update key is refused" "ok=false error=auth-failed" "$(outcome "${doc}")"
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_OFF --host "${name}" --timeout-ms 2000)
                at_pair "sa.master-without-authentication-cannot-operate" "${pair}"
                check "${pair}: [sa] a master without authentication cannot operate" "false" "$(jq -r '.ok' <<<"${doc}" 2>/dev/null)"
                wait_log "${name}" '.event == "auth-error" and .code == 1'
                at_pair "sa.outstation-reported-the-refusals" "${pair}"
                # The wrong update key: error 1. The unknown user may get an
                # error 11 (UNKNOWN_USER) or the key status AUTH_FAIL, which
                # IEEE 1815-2012 A.45.5 asks for when the user number of a key
                # status request is invalid and which is no error message, so
                # 11 is not required.
                check "${pair}: [sa] the outstation reported the refusals" "1" \
                    "$(docker logs "${name}" 2>/dev/null | jq -r 'select(.event == "auth-error" and .code != 11) | .code' | sort -un | paste -sd' ' -)"
                at_pair "sa.refused-controls-did-not-operate" "${pair}"
                check "${pair}: [sa] the refused controls did not operate" "g10v2:0=true" \
                    "$(sa_run "${client}" "${name}" read --group 10 --variation 2 --start 0 --stop 0 | jq -r '[.objects[] | "g\(.group)v\(.variation):\(.index)=\(.value)"] | join(" ")')"
            else
                at_pair "sa.server-start" "${pair}"
                fail "${pair}: [sa] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.secure-authentication" "${pair}"
            skip "${pair}: secure authentication (needs server:secureAuthentication,client:secureAuthentication)"
        fi

        # ---- secure authentication with an AES-256 update key (contract 1.1) ----
        if has "${server}" secureAuthentication && has "${client}" secureAuthentication \
            && key_wrap "${server}" aes-256 && key_wrap "${client}" aes-256; then
            name="fk-${server}-${RUN_ID}"
            local sa256=(--sa-update-key "${SA_KEY_256}" --sa-user 3)
            if has "${server}" securityStatisticsServer; then
                start "${server}" "${name}" -- "${sa256[@]}" --sa-statistics-threshold 65535
            else
                start "${server}" "${name}" -- "${sa256[@]}"
            fi
            if wait_ready "${name}"; then
                # shellcheck disable=SC2329 # called by basics, through its run argument
                sa256_run() { local a="$1" h="$2"; shift 2; client "${a}" -- "$@" --host "${h}" --sa-update-key "${SA_KEY_256}" --sa-user 3 | without_statistic_events; }
                basics "${pair}" sa-aes-256 "sa256_run ${client} ${name}"
                wait_log "${name}" '.event == "auth" and .user == 3 and .function == 5'
                at_pair "sa-aes-256.outstation-authenticated-the-control" "${pair}"
                check "${pair}: [sa-aes-256] the outstation authenticated the control" "true" \
                    "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "auth" and .user == 3 and .function == 5)')"
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_OFF --host "${name}" \
                    --sa-update-key "${SA_KEY}" --sa-user 3)
                at_pair "sa-aes-256.aes-128-key-is-refused" "${pair}"
                check "${pair}: [sa-aes-256] an AES-128 key is refused" "ok=false error=auth-failed" "$(outcome "${doc}")"
            else
                at_pair "sa-aes-256.server-start" "${pair}"
                fail "${pair}: [sa-aes-256] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.secure-authentication-aes-256" "${pair}"
            skip "${pair}: secure authentication with AES-256 (needs keyWrapAlgorithms aes-256 on both)"
        fi

        # ---- aggressive mode (contract 1.6, IEEE 1815-2012 7.5.3.3) ----
        # A SELECT, challenged, then its OPERATE, which the master sends in
        # aggressive mode once a challenge has been answered since the key
        # change: with the MAC in the request, no challenge.
        if has "${server}" secureAuthentication && has "${client}" secureAuthentication && aggressive "${client}"; then
            name="fg-${server}-${RUN_ID}"
            start "${server}" "${name}" -- "${SA[@]}"
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --mode sbo --host "${name}" "${SA[@]}" --sa-aggressive)
                if aggressive "${server}"; then
                    at_pair "sa-aggressive.operate-in-aggressive-mode" "${pair}"
                    check "${pair}: [sa-aggressive] a select and operate in aggressive mode" "ok=true error=-" "$(outcome "${doc}")"
                    wait_log "${name}" '.event == "auth" and .function == 4'
                    at_pair "sa-aggressive.outstation-authenticated-the-operate-in-aggressive-mode" "${pair}"
                    check "${pair}: [sa-aggressive] the outstation authenticated the operate in aggressive mode" "true" \
                        "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "auth" and .function == 4 and .aggressive == true)')"
                else
                    wait_log "${name}" '.event == "auth-error" and .code == 4'
                    at_pair "sa-aggressive.outstation-without-it-answers-error-4" "${pair}"
                    check "${pair}: [sa-aggressive] an outstation without aggressive mode answers error 4" "true" \
                        "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "auth-error" and .code == 4)')"
                fi
            else
                at_pair "sa-aggressive.server-start" "${pair}"
                fail "${pair}: [sa-aggressive] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.secure-authentication-aggressive-mode" "${pair}"
            skip "${pair}: aggressive mode (needs server:secureAuthentication,client:aggressiveMode)"
        fi

        # ---- HMAC-SHA-1 (contract 1.6, IEEE 1815-2012 7.6.1.1.1) ----
        # The outstation's challenges name HMAC-SHA-1 truncated to 10
        # octets, the algorithm the standard requires over TCP, and the
        # master's replies use it.
        if has "${server}" secureAuthentication && has "${client}" secureAuthentication \
            && mac "${server}" hmac-sha1-10 && mac "${client}" hmac-sha1-10; then
            name="fh-${server}-${RUN_ID}"
            start "${server}" "${name}" -- "${SA[@]}" --sa-mac hmac-sha1-10
            if wait_ready "${name}"; then
                doc=$(client "${client}" -- operate --type g12v1 --index 0 --code LATCH_ON --host "${name}" "${SA[@]}" --sa-mac hmac-sha1-10)
                at_pair "sa-sha1.operate" "${pair}"
                check "${pair}: [sa-sha1] a control authenticated with HMAC-SHA-1" "ok=true error=-" "$(outcome "${doc}")"
                wait_log "${name}" '.event == "auth" and .function == 5'
                at_pair "sa-sha1.outstation-authenticated-the-control" "${pair}"
                check "${pair}: [sa-sha1] the outstation authenticated the control" "true" \
                    "$(docker logs "${name}" 2>/dev/null | jq -s 'any(.[]; .event == "auth" and .function == 5)')"
            else
                at_pair "sa-sha1.server-start" "${pair}"
                fail "${pair}: [sa-sha1] server did not start"
            fi
            stop_server "${name}"
        else
            at_pair "skipped.secure-authentication-sha1" "${pair}"
            skip "${pair}: HMAC-SHA-1 (needs macAlgorithms hmac-sha1-10 on both)"
        fi
    done

    # Every master lists and describes the files the same way.
    local f reference ref_client kind
    for kind in ls info; do
        reference="" ref_client=""
        for f in "${WORK}/agree-${server}/${kind}-"*; do
            [[ -f "${f}" ]] || continue
            client="${f##*/"${kind}"-}"
            at "files.agrees-${kind}" "${client}" "${server}"
            if [[ -z "${reference}" ]]; then reference=$(cat "${f}"); ref_client="${client}"
            elif ! check "${client}->${server}: [files] file-${kind} as ${ref_client}->${server} reports it" \
                    "${reference}" "$(cat "${f}")"; then
                diff <(jq -S . <<<"${reference}") <(jq -S . "${f}") | head -20 >&2
            fi
        done
    done
    echo "${PASS} ${FAIL} ${SKIPPED} ${KNOWN}" > "${WORK}/tally-${server}"
}

log "adapters: ${ADAPTERS[*]} (${VERSION})"
[[ -n "${REPORT_DIR:-}" ]] && mkdir -p "${REPORT_DIR}"
servers=()
for adapter in "${ADAPTERS[@]}"; do
    has_role "${adapter}" server && servers+=("${adapter}")
done
k=0
for server in "${servers[@]}"; do
    suite "${server}" "${k}" &
    k=$((k + 1))
done
wait

PASS=0 FAIL=0 SKIPPED=0 KNOWN=0
for server in "${servers[@]}"; do
    if [[ ! -s "${WORK}/tally-${server}" ]]; then
        fail "the suite of ${server} did not finish"
        continue
    fi
    read -r p f s k < "${WORK}/tally-${server}"
    PASS=$((PASS + p)) FAIL=$((FAIL + f)) SKIPPED=$((SKIPPED + s)) KNOWN=$((KNOWN + k))
done
# A known bug that no longer shows is a stale entry. ONLY runs too little to say.
[[ -n "${ONLY:-}" ]] && : > "${WORK}/active"
while IFS=$'\t' read -r bug_adapter _ bug_text bug_id bug_url; do
    if grep -qxF "${bug_text}" "${WORK}/reproduced"; then
        waiver "${bug_id}" "${bug_adapter}" "${bug_url}" true
    else
        waiver "${bug_id}" "${bug_adapter}" "${bug_url}" false
        at waiver.stale
        fail "known bug of ${bug_adapter} did not reproduce: ${bug_text}"
    fi
done < "${WORK}/active"
finish
