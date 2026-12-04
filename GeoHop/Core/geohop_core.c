// GeoHop core: a tiny C layer over the idevice library
// (https://github.com/jkcoxson/idevice, MIT licence).

#include "geohop_core.h"
#include "idevice.h"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

// ---------- helpers ----------

static void write_err(char *buf, size_t len, const char *what, IdeviceFfiError *e) {
    if (buf != NULL && len > 0) {
        if (e != NULL) {
            snprintf(buf, len, "%s: %s (code %d)", what,
                     e->message != NULL ? e->message : "unknown error", (int)e->code);
        } else {
            snprintf(buf, len, "%s", what);
        }
    }
    if (e != NULL) {
        idevice_error_free(e);
    }
}

static int load_pairing(const uint8_t *data, size_t len, RpPairingFileHandle **out,
                        char *err, size_t err_len) {
    *out = NULL;
    if (data == NULL || len == 0) {
        write_err(err, err_len, "No pairing file", NULL);
        return -1;
    }
    IdeviceFfiError *e = rp_pairing_file_from_bytes(data, (uintptr_t)len, out);
    if (e != NULL || *out == NULL) {
        write_err(err, err_len, "Pairing file could not be read", e);
        return -1;
    }
    return 0;
}

void gh_free_string(char *s) {
    if (s != NULL) {
        idevice_string_free(s);
    }
}

void gh_free_bytes(uint8_t *data, size_t len) {
    if (data != NULL) {
        idevice_data_free(data, (uintptr_t)len);
    }
}

// ---------- pairing ----------

int gh_pair_prepare(const char *name, void **out_host, char **out_service_id,
                    uint8_t **out_txt, size_t *out_txt_len, char *err, size_t err_len) {
    PairableHostHandle *host = NULL;
    char *service_id = NULL;
    uint8_t *txt = NULL;
    uintptr_t txt_len = 0;
    uint8_t alt_irk[16] = {0};

    IdeviceFfiError *e = pairable_host_prepare(name, NULL, false, &host, &service_id,
                                               &txt, &txt_len, alt_irk);
    if (e != NULL || host == NULL || service_id == NULL || txt == NULL) {
        write_err(err, err_len, "Could not start pairing", e);
        if (host != NULL) pairable_host_free(host);
        if (service_id != NULL) idevice_string_free(service_id);
        if (txt != NULL) idevice_data_free(txt, txt_len);
        return -1;
    }

    *out_host = host;
    *out_service_id = service_id;
    *out_txt = txt;
    *out_txt_len = (size_t)txt_len;
    return 0;
}

int gh_pair_accept(void *host, int socket_fd, gh_pin_callback pin_callback, void *context,
                   uint8_t **out_pairing, size_t *out_pairing_len,
                   char *device_name, size_t device_name_len, char *err, size_t err_len) {
    RpPairingPeerDeviceC *peer = NULL;
    RpPairingFileHandle *pairing = NULL;

    IdeviceFfiError *e = pairable_host_accept_fd((PairableHostHandle *)host, socket_fd,
                                                 pin_callback, context, &peer, &pairing);
    if (e != NULL || pairing == NULL) {
        write_err(err, err_len, "Pairing failed", e);
        if (peer != NULL) rppairing_peer_device_free(peer);
        if (pairing != NULL) rp_pairing_file_free(pairing);
        return -1;
    }

    if (device_name != NULL && device_name_len > 0) {
        const char *name = (peer != NULL && peer->name != NULL) ? peer->name : "iPhone";
        snprintf(device_name, device_name_len, "%s", name);
    }
    if (peer != NULL) rppairing_peer_device_free(peer);

    uint8_t *bytes = NULL;
    uintptr_t bytes_len = 0;
    e = rp_pairing_file_to_bytes(pairing, &bytes, &bytes_len);
    rp_pairing_file_free(pairing);
    if (e != NULL || bytes == NULL) {
        write_err(err, err_len, "Pairing worked but the file could not be saved", e);
        return -1;
    }

    *out_pairing = bytes;
    *out_pairing_len = (size_t)bytes_len;
    return 0;
}

void gh_pair_free(void *host) {
    if (host != NULL) {
        pairable_host_free((PairableHostHandle *)host);
    }
}

int gh_pairing_check(const uint8_t *pairing, size_t pairing_len, char *err, size_t err_len) {
    RpPairingFileHandle *file = NULL;
    if (load_pairing(pairing, pairing_len, &file, err, err_len) != 0) {
        return -1;
    }
    rp_pairing_file_free(file);
    return 0;
}

// ---------- location ----------

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static AdapterHandle *g_adapter = NULL;
static RsdHandshakeHandle *g_handshake = NULL;
static RemoteServerHandle *g_server = NULL;
static LocationSimulationHandle *g_location = NULL;

// Caller must hold g_lock.
static void teardown_locked(void) {
    if (g_location != NULL) {
        location_simulation_free(g_location);
        g_location = NULL;
    }
    if (g_server != NULL) {
        remote_server_free(g_server);
        g_server = NULL;
    }
    if (g_handshake != NULL) {
        rsd_handshake_free(g_handshake);
        g_handshake = NULL;
    }
    if (g_adapter != NULL) {
        adapter_free(g_adapter);
        g_adapter = NULL;
    }
}

int gh_loc_connect(const uint8_t *pairing, size_t pairing_len, const char *ip, uint16_t port,
                   char *err, size_t err_len) {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_len = (uint8_t)sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
        write_err(err, err_len, "Bad device address", NULL);
        return -1;
    }

    RpPairingFileHandle *file = NULL;
    if (load_pairing(pairing, pairing_len, &file, err, err_len) != 0) {
        return -1;
    }

    pthread_mutex_lock(&g_lock);
    teardown_locked();

    int result = -1;
    IdeviceFfiError *e = tunnel_create_rppairing((const idevice_sockaddr *)&addr,
                                                 (idevice_socklen_t)sizeof(addr), "GeoHop", file,
                                                 NULL, NULL, &g_adapter, &g_handshake);
    if (e != NULL || g_adapter == NULL || g_handshake == NULL) {
        write_err(err, err_len, "Could not reach the phone's developer service", e);
        goto done;
    }

    e = remote_server_connect_rsd(g_adapter, g_handshake, &g_server);
    if (e != NULL || g_server == NULL) {
        write_err(err, err_len, "Developer service refused the connection", e);
        goto done;
    }

    e = location_simulation_new(g_server, &g_location);
    if (e != NULL || g_location == NULL) {
        write_err(err, err_len, "Location service is not available", e);
        goto done;
    }

    result = 0;

done:
    if (result != 0) {
        teardown_locked();
    }
    pthread_mutex_unlock(&g_lock);
    rp_pairing_file_free(file);
    return result;
}

int gh_loc_set(double latitude, double longitude, char *err, size_t err_len) {
    pthread_mutex_lock(&g_lock);
    int result = -1;
    if (g_location == NULL) {
        write_err(err, err_len, "Not connected", NULL);
    } else {
        IdeviceFfiError *e = location_simulation_set(g_location, latitude, longitude);
        if (e != NULL) {
            write_err(err, err_len, "Could not set the location", e);
            teardown_locked();
        } else {
            result = 0;
        }
    }
    pthread_mutex_unlock(&g_lock);
    return result;
}

int gh_loc_clear(char *err, size_t err_len) {
    pthread_mutex_lock(&g_lock);
    int result = -1;
    if (g_location == NULL) {
        write_err(err, err_len, "Not connected", NULL);
    } else {
        IdeviceFfiError *e = location_simulation_clear(g_location);
        if (e != NULL) {
            write_err(err, err_len, "Could not reset the location", e);
        } else {
            result = 0;
        }
        teardown_locked();
    }
    pthread_mutex_unlock(&g_lock);
    return result;
}

int gh_loc_is_connected(void) {
    pthread_mutex_lock(&g_lock);
    int connected = g_location != NULL ? 1 : 0;
    pthread_mutex_unlock(&g_lock);
    return connected;
}

void gh_loc_disconnect(void) {
    pthread_mutex_lock(&g_lock);
    teardown_locked();
    pthread_mutex_unlock(&g_lock);
}
