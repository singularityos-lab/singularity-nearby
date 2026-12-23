#pragma once
#include <glib.h>

#define NEARBY_CRYPTO_ERROR (nearby_crypto_error_quark ())
GQuark nearby_crypto_error_quark (void);

GBytes *nearby_crypto_random (gsize length, GError **error);
GBytes *nearby_crypto_sha256 (GBytes *data);
GBytes *nearby_crypto_sha512 (GBytes *data);
GBytes *nearby_crypto_hmac_sha256 (GBytes *key, GBytes *data);
GBytes *nearby_crypto_hkdf_sha256 (GBytes *ikm, GBytes *salt, GBytes *info, gsize length, GError **error);
GBytes *nearby_crypto_aes_cbc_encrypt (GBytes *key, GBytes *iv, GBytes *plain, GError **error);
GBytes *nearby_crypto_aes_cbc_decrypt (GBytes *key, GBytes *iv, GBytes *sealed, GError **error);
GBytes *nearby_crypto_gcm_seal (GBytes *key, GBytes *plain, GBytes *associated, GError **error);
GBytes *nearby_crypto_gcm_open (GBytes *key, GBytes *sealed, GBytes *associated, GError **error);
gboolean nearby_crypto_p256_generate (GBytes **secret, GBytes **x, GBytes **y, GError **error);
GBytes *nearby_crypto_p256_shared (GBytes *secret, GBytes *x, GBytes *y, GBytes *peer_x, GBytes *peer_y, GError **error);
