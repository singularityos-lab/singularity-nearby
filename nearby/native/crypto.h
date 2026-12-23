#pragma once

#include "base.h"

NearbyBytes *nearby_crypto_random (size_t length, char **error);
NearbyBytes *nearby_crypto_sha256 (NearbyBytes *data);
NearbyBytes *nearby_crypto_sha512 (NearbyBytes *data);
NearbyBytes *nearby_crypto_hmac_sha256 (NearbyBytes *key, NearbyBytes *data);
NearbyBytes *nearby_crypto_hkdf_sha256 (NearbyBytes *ikm, NearbyBytes *salt, NearbyBytes *info, size_t length, char **error);
NearbyBytes *nearby_crypto_aes_cbc_encrypt (NearbyBytes *key, NearbyBytes *iv, NearbyBytes *plain, char **error);
NearbyBytes *nearby_crypto_aes_cbc_decrypt (NearbyBytes *key, NearbyBytes *iv, NearbyBytes *sealed, char **error);
NearbyBytes *nearby_crypto_gcm_seal (NearbyBytes *key, NearbyBytes *plain, NearbyBytes *associated, char **error);
NearbyBytes *nearby_crypto_gcm_open (NearbyBytes *key, NearbyBytes *sealed, NearbyBytes *associated, char **error);
bool nearby_crypto_p256_generate (NearbyBytes **secret, NearbyBytes **x, NearbyBytes **y, char **error);
NearbyBytes *nearby_crypto_p256_shared (NearbyBytes *secret, NearbyBytes *x, NearbyBytes *y, NearbyBytes *peer_x, NearbyBytes *peer_y, char **error);
