// SPDX-License-Identifier: MIT
//
// Shared declarations of the opendnp3 adapter. See docs/CONTAINER_CONTRACT.md.

#pragma once

#include <nlohmann/json.hpp>

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace adapter
{

using json = nlohmann::ordered_json;

constexpr const char* kAdapter = "opendnp3";
constexpr const char* kSchemaVersion = "1.0";
constexpr const char* kDefaultFixture = "/fixtures/baseline/fixture.json";
constexpr const char* kDefaultReadyFile = "/run/dnp3-interop/ready";
constexpr const char* kDefaultControlSocket = "/run/dnp3-interop/control.sock";

enum Exit : int
{
    kExitOK = 0,
    kExitFailed = 1,
    kExitUsage = 2,
    kExitConnectFailed = 3,
    kExitFixtureInvalid = 4,
};

// Thrown by argument parsing: exit 2 with the message on stderr.
struct UsageError
{
    std::string message;
};

// Prints one JSON document on one line of stdout (thread-safe).
// Prints one JSON document on a line of stdout; false, printing nothing, when
// a value is NaN or infinite, which JSON cannot carry.
bool emit(const json& doc);
// Diagnostics on stderr.
void logf(const char* format, ...) __attribute__((format(printf, 1, 2)));

uint64_t now_ms();
std::string format_time(uint64_t ms); // YYYY-MM-DDTHH:MM:SS.mmmZ

// Names of the contract.
json iin_names(uint8_t lsb, uint8_t msb);
json flag_names(uint8_t group, uint8_t flags);
// Bit of a flag name for a point type of the fixture; -1 when unknown.
int flag_bit(const std::string& pointType, const std::string& name);
std::string command_status_name(uint8_t status);
std::string to_hex(const uint8_t* data, size_t length);

// Command line: "--name value" flags and bare "--name" switches.
class Args
{
public:
    Args(const std::vector<std::string>& argv, const std::set<std::string>& flags, const std::set<std::string>& switches);

    bool has(const std::string& name) const;
    std::string str(const std::string& name, const std::string& def) const;
    std::string required(const std::string& name) const;
    int64_t integer(const std::string& name, int64_t def, int64_t min, int64_t max) const;
    double number(const std::string& name) const;
    std::vector<int> classes(const std::string& name, const std::string& def, int min) const;

private:
    std::map<std::string, std::string> values;
};

// ---- fixture ----

struct Point
{
    uint16_t index = 0;
    double value = 0;               // numeric types; booleans as 0/1; double-bit state
    std::vector<uint8_t> octets;    // octet strings
    uint8_t flags = 0x01;
    int clazz = 0;
    int svar = 0;
    int evar = 0;
    std::optional<uint16_t> target;
    bool selectRequired = false;
    bool pulse = false; // binary outputs: PULSE_ON and PULSE_OFF succeed and change nothing
    std::optional<double> min, max;
};

// A time and interval object, g50v4 (contract 1.2): static only.
struct TimeAndIntervalPoint
{
    uint16_t index = 0;
    uint64_t timeMs = 0; // since the epoch
    uint32_t interval = 0;
    uint8_t units = 0;
};

struct Fixture
{
    std::string name;
    std::string text; // the file, byte for byte
    uint16_t address = 0;
    uint16_t masterAddress = 0;
    bool unsolicited = false;
    bool needTime = false;
    std::optional<uint16_t> coldRestartDelayMs, warmRestartDelayMs;
    std::optional<uint16_t> maxControlsPerRequest; // contract 1.3
    std::optional<uint16_t> eventBufferSize;       // contract 1.3
    std::map<std::string, std::vector<Point>> points; // by array name
    std::vector<TimeAndIntervalPoint> timeAndIntervals;

    const Point* find(const std::string& type, uint16_t index) const;
};

// Loads and validates a fixture with the rules of docs/FIXTURES.md. Returns
// an error message, empty on success.
std::string load_fixture(const std::string& path, Fixture& out);

int run_server(const std::vector<std::string>& args);
int run_client(const std::vector<std::string>& args);
int run_counter_increment(const std::vector<std::string>& args);

// The control socket of a running server (contract 1.4): adds to a counter,
// sets the counter's new value, or returns an error message.
using CounterIncrement = std::function<std::string(uint16_t index, uint32_t by, uint32_t& value)>;
class ControlSocket
{
public:
    ControlSocket(std::string path, CounterIncrement increment);
    ~ControlSocket();
    // An error message, empty on success.
    std::string open();

private:
    void serve();
    std::string path;
    CounterIncrement increment;
    int listener = -1;
    std::thread thread;
};

} // namespace adapter
