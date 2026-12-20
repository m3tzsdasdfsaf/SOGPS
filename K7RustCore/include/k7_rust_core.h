#ifndef K7_RUST_CORE_H
#define K7_RUST_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Validates that `pairing_path` points to a real iOS pairing plist readable by `idevice`.
/// Returns 0 on success, non-zero on error (details available via `k7_idevice_copy_last_error`).
int32_t k7_idevice_validate_pairing(const char *pairing_path);

/// Opens a live CoreDeviceProxy -> Software Tunnel -> RSD -> DVT RemoteServer -> LocationSimulation
/// session against `host_ip` (e.g. "10.7.0.3" over K7Tunnel loopback) using `pairing_path`.
/// Returns 0 and writes an opaque handle into `*out_handle` on success.
int32_t k7_idevice_session_open(
    const char *pairing_path,
    const char *host_ip,
    void **out_handle
);

/// Injects simulated GPS coordinates (WGS-84 decimal degrees) into the active iOS session.
/// Returns 0 on success.
int32_t k7_idevice_set_location(
    void *handle,
    double latitude,
    double longitude
);

/// Clears simulated GPS coordinates so iOS returns to live hardware GPS.
/// Returns 0 on success.
int32_t k7_idevice_clear_location(void *handle);

/// Clears simulated location, shuts down the RSD/CoreDeviceProxy actor, and frees `handle`.
void k7_idevice_session_close(void *handle);

/// Copies the latest UTF-8 error message into `buffer` (null-terminated) and returns byte count.
size_t k7_idevice_copy_last_error(char *buffer, size_t buffer_len);

#ifdef __cplusplus
}
#endif

#endif /* K7_RUST_CORE_H */
