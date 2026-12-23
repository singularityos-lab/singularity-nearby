#pragma once

#include "base.h"

NearbyBytes *nearby_envelope_seal (const char *own_key_pem, const char *peer_cert_pem, const char *context,
                              int64_t timestamp, NearbyBytes *plain, char **error);
NearbyBytes *nearby_envelope_open (const char *own_key_pem, const char *peer_cert_pem, const char *context,
                              NearbyBytes *sealed, int64_t *timestamp, char **error);
