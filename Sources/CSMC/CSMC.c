#include "CSMC.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <math.h>
#include <string.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, memory; } SMCLimits;
typedef struct { uint32_t size, type; uint8_t attributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVersion version;
    SMCLimits limits;
    SMCKeyInfo info;
    uint8_t result, status, command;
    uint32_t argument;
    uint8_t bytes[32];
} SMCPacket;

_Static_assert(sizeof(SMCPacket) == 80, "AppleSMC packet ABI");

enum { SMCReadBytes = 5, SMCWriteBytes = 6, SMCReadInfo = 9 };

static uint32_t fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) | ((uint32_t)(uint8_t)s[1] << 16)
        | ((uint32_t)(uint8_t)s[2] << 8) | (uint8_t)s[3];
}

int FPSMCOpen(FPSMCConnection *connection) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, connection);
    IOObjectRelease(service);
    return result;
}

void FPSMCClose(FPSMCConnection connection) {
    if (connection) IOServiceClose(connection);
}

static int call(FPSMCConnection connection, SMCPacket *input, SMCPacket *output) {
    size_t size = sizeof(*output);
    memset(output, 0, size);
    kern_return_t result = IOConnectCallStructMethod(connection, 2, input, sizeof(*input), output, &size);
    if (result != KERN_SUCCESS) return result;
    if (size != sizeof(*output)) return kIOReturnBadArgument;
    return output->result;
}

static int transfer(FPSMCConnection connection, const char *key, const char *type,
                    void *bytes, uint32_t size, int writing) {
    SMCPacket input = { .key = fourcc(key), .command = SMCReadInfo }, output;
    int result = call(connection, &input, &output);
    if (result) return result;
    if (output.info.size != size || output.info.type != fourcc(type) || size > sizeof(input.bytes))
        return kIOReturnUnsupported;
    input.info.size = size;
    input.command = writing ? SMCWriteBytes : SMCReadBytes;
    if (writing) memcpy(input.bytes, bytes, size);
    result = call(connection, &input, &output);
    if (result == 0 && !writing) memcpy(bytes, output.bytes, size);
    return result;
}

int FPSMCReadFloat(FPSMCConnection connection, const char *key, double *value) {
    uint8_t bytes[4];
    int result = transfer(connection, key, "flt ", bytes, sizeof(bytes), 0);
    return result ? result : FPSMCDecodeFloat(bytes, sizeof(bytes), value);
}

int FPSMCDecodeFloat(const uint8_t *bytes, uint32_t length, double *value) {
    if (length != sizeof(float)) return kIOReturnBadArgument;
    uint32_t bits = (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
        ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
    float raw;
    memcpy(&raw, &bits, sizeof(raw));
    if (!isfinite(raw)) return kIOReturnBadArgument;
    *value = raw;
    return KERN_SUCCESS;
}

int FPSMCReadByte(FPSMCConnection connection, const char *key, uint8_t *value) {
    return transfer(connection, key, "ui8 ", value, sizeof(*value), 0);
}

int FPSMCWriteFanMode(FPSMCConnection connection, uint8_t mode) {
    if (mode > 1) return kIOReturnBadArgument;
    return transfer(connection, "F0Md", "ui8 ", &mode, sizeof(mode), 1);
}

int FPSMCWriteFanTarget(FPSMCConnection connection, float rpm) {
    if (!isfinite(rpm) || rpm < 1000 || rpm > 4900) return kIOReturnBadArgument;
    return transfer(connection, "F0Tg", "flt ", &rpm, sizeof(rpm), 1);
}

static io_connect_t powerConnection;
static void (*powerCallback)(void *, int);
static void *powerContext;

static void powerNotification(void *context, io_service_t service, natural_t message, void *argument) {
    (void)context;
    (void)service;
    switch (message) {
        case kIOMessageSystemWillSleep:
            powerCallback(powerContext, 0);
            IOAllowPowerChange(powerConnection, (long)argument);
            break;
        case kIOMessageCanSystemSleep:
            IOAllowPowerChange(powerConnection, (long)argument);
            break;
        case kIOMessageSystemHasPoweredOn:
            powerCallback(powerContext, 1);
            break;
    }
}

int FPObservePower(void (*callback)(void *, int), void *context) {
    IONotificationPortRef port = NULL;
    io_object_t notifier = IO_OBJECT_NULL;
    powerCallback = callback;
    powerContext = context;
    powerConnection = IORegisterForSystemPower(NULL, &port, powerNotification, &notifier);
    if (!powerConnection || !port) return 1;
    CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port), kCFRunLoopDefaultMode);
    return 0;
}
