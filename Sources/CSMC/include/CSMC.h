#pragma once

#include <stdint.h>

typedef uint32_t FPSMCConnection;

int FPSMCOpen(FPSMCConnection *connection);
void FPSMCClose(FPSMCConnection connection);
int FPSMCReadFloat(FPSMCConnection connection, const char *key, double *value);
int FPSMCDecodeFloat(const uint8_t *bytes, uint32_t length, double *value);
int FPSMCReadByte(FPSMCConnection connection, const char *key, uint8_t *value);
int FPSMCWriteFanMode(FPSMCConnection connection, uint8_t mode);
int FPSMCWriteFanTarget(FPSMCConnection connection, float rpm);

/// Subscribe on the main run loop. The callback runs before sleep is acknowledged
/// and after wake, respectively. Returns nonzero when registration fails.
int FPObservePower(void (*callback)(void *, int waking), void *context);
