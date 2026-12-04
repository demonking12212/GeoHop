// GeoHop core: a tiny C layer over the idevice library.
// Swift only sees the plain functions below, never idevice's own types.

#ifndef GEOHOP_CORE_H
#define GEOHOP_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ---------- Pairing (iOS 27+: the phone pairs with this app) ----------

/// Called when the six-digit code that must be typed into Settings is ready.
typedef void (*gh_pin_callback)(const char *pin, void *context);

/// Creates a pairing host. On success returns 0 and fills:
///  - *out_host: pass to gh_pair_accept, then free with gh_pair_free
///  - *out_service_id: Bonjour service name (free with gh_free_string)
///  - *out_txt / *out_txt_len: XML plist of TXT records (free with gh_free_bytes)
int gh_pair_prepare(const char *name,
                    void **out_host,
                    char **out_service_id,
                    uint8_t **out_txt,
                    size_t *out_txt_len,
                    char *err, size_t err_len);

/// Runs the pairing on an accepted TCP socket. Blocks until done.
/// On success returns 0 and gives the new pairing file as plist bytes
/// (free with gh_free_bytes). The socket is not closed here.
int gh_pair_accept(void *host,
                   int socket_fd,
                   gh_pin_callback pin_callback,
                   void *context,
                   uint8_t **out_pairing,
                   size_t *out_pairing_len,
                   char *device_name, size_t device_name_len,
                   char *err, size_t err_len);

void gh_pair_free(void *host);
void gh_free_string(char *s);
void gh_free_bytes(uint8_t *data, size_t len);

/// Returns 0 if the bytes are a pairing file this app can use.
int gh_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len);

// ---------- Location ----------

/// Opens the developer tunnel to ip:port (through LocalDevVPN) and starts the
/// location service. Safe to call again; it reconnects.
int gh_loc_connect(const uint8_t *pairing, size_t pairing_len,
                   const char *ip, uint16_t port,
                   char *err, size_t err_len);

int gh_loc_set(double latitude, double longitude, char *err, size_t err_len);
int gh_loc_clear(char *err, size_t err_len);
int gh_loc_is_connected(void);
void gh_loc_disconnect(void);

#ifdef __cplusplus
}
#endif

#endif
