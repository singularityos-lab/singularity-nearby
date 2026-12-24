#define _GNU_SOURCE
#include "crypto.h"

#include <string.h>
#include <gnutls/gnutls.h>
#include <gnutls/abstract.h>
#include <gnutls/crypto.h>

#define COORD 32
#define BLOCK 16
#define NONCE 12
#define TAG 16

static void *
fail (char **error, const char *what, int ret)
{
  if (error != NULL)
    *error = nearby_printf ("%s: %s", what, ret < 0 ? gnutls_strerror (ret) : "invalid");
  return NULL;
}

static gnutls_datum_t
datum (NearbyBytes *b)
{
  gnutls_datum_t d = { b != NULL ? (unsigned char *) b->data : NULL, b != NULL ? (unsigned int) b->size : 0 };
  return d;
}

static NearbyBytes *
padded (const gnutls_datum_t *d)
{
  const uint8_t *p = d->data;
  unsigned n = d->size;
  uint8_t out[COORD];

  while (n > COORD && *p == 0) {
    p++;
    n--;
  }
  if (n > COORD)
    return NULL;
  memset (out, 0, COORD - n);
  memcpy (out + COORD - n, p, n);
  return nearby_bytes_new (out, COORD);
}

NearbyBytes *
nearby_crypto_random (size_t length, char **error)
{
  uint8_t *buf = nearby_alloc (length > 0 ? length : 1);
  int ret = gnutls_rnd (GNUTLS_RND_RANDOM, buf, length);

  if (ret < 0) {
    free (buf);
    return fail (error, "random", ret);
  }
  return nearby_bytes_take (buf, length);
}

static NearbyBytes *
digest (gnutls_digest_algorithm_t algo, NearbyBytes *data)
{
  gnutls_datum_t d = datum (data);
  size_t len = gnutls_hash_get_len (algo);
  uint8_t *out = nearby_alloc (len);

  gnutls_hash_fast (algo, d.data, d.size, out);
  return nearby_bytes_take (out, len);
}

NearbyBytes *
nearby_crypto_sha256 (NearbyBytes *data)
{
  return digest (GNUTLS_DIG_SHA256, data);
}

NearbyBytes *
nearby_crypto_sha512 (NearbyBytes *data)
{
  return digest (GNUTLS_DIG_SHA512, data);
}

NearbyBytes *
nearby_crypto_hmac_sha256 (NearbyBytes *key, NearbyBytes *data)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t d = datum (data);
  uint8_t *out = nearby_alloc (32);

  gnutls_hmac_fast (GNUTLS_MAC_SHA256, k.data, k.size, d.data, d.size, out);
  return nearby_bytes_take (out, 32);
}

NearbyBytes *
nearby_crypto_hkdf_sha256 (NearbyBytes *ikm, NearbyBytes *salt, NearbyBytes *info, size_t length, char **error)
{
  gnutls_datum_t k = datum (ikm);
  gnutls_datum_t s = datum (salt);
  gnutls_datum_t i = datum (info);
  uint8_t prk[32];
  gnutls_datum_t prk_d = { prk, sizeof prk };
  uint8_t *out;
  int ret;

  if ((ret = gnutls_hkdf_extract (GNUTLS_MAC_SHA256, &k, &s, prk)) < 0)
    return fail (error, "key derivation", ret);
  out = nearby_alloc (length);
  ret = gnutls_hkdf_expand (GNUTLS_MAC_SHA256, &prk_d, &i, out, length);
  gnutls_memset (prk, 0, sizeof prk);
  if (ret < 0) {
    free (out);
    return fail (error, "key derivation", ret);
  }
  return nearby_bytes_take (out, length);
}

static NearbyBytes *
cbc (bool encrypt, NearbyBytes *key, NearbyBytes *iv, NearbyBytes *input, char **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t v = datum (iv);
  gnutls_datum_t in = datum (input);
  gnutls_cipher_hd_t h;
  uint8_t *buf;
  size_t len;
  int ret;

  if (k.size != 32 || v.size != BLOCK)
    return fail (error, "cipher key", 0);
  if (encrypt) {
    unsigned pad = BLOCK - in.size % BLOCK;
    len = in.size + pad;
    buf = nearby_alloc (len);
    memcpy (buf, in.data, in.size);
    memset (buf + in.size, pad, pad);
  } else {
    if (in.size == 0 || in.size % BLOCK != 0)
      return fail (error, "ciphertext length", 0);
    len = in.size;
    buf = nearby_alloc (len);
    memcpy (buf, in.data, len);
  }
  if ((ret = gnutls_cipher_init (&h, GNUTLS_CIPHER_AES_256_CBC, &k, &v)) < 0) {
    free (buf);
    return fail (error, "cipher", ret);
  }
  ret = encrypt ? gnutls_cipher_encrypt (h, buf, len) : gnutls_cipher_decrypt (h, buf, len);
  gnutls_cipher_deinit (h);
  if (ret < 0) {
    free (buf);
    return fail (error, "cipher", ret);
  }
  if (!encrypt) {
    unsigned pad = buf[len - 1];
    if (pad == 0 || pad > BLOCK) {
      free (buf);
      return fail (error, "padding", 0);
    }
    for (unsigned i = 0; i < pad; i++) {
      if (buf[len - 1 - i] != pad) {
        free (buf);
        return fail (error, "padding", 0);
      }
    }
    len -= pad;
  }
  return nearby_bytes_take (buf, len);
}

NearbyBytes *
nearby_crypto_aes_cbc_encrypt (NearbyBytes *key, NearbyBytes *iv, NearbyBytes *plain, char **error)
{
  return cbc (true, key, iv, plain, error);
}

NearbyBytes *
nearby_crypto_aes_cbc_decrypt (NearbyBytes *key, NearbyBytes *iv, NearbyBytes *sealed, char **error)
{
  return cbc (false, key, iv, sealed, error);
}

NearbyBytes *
nearby_crypto_gcm_seal (NearbyBytes *key, NearbyBytes *plain, NearbyBytes *associated, char **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t p = datum (plain);
  gnutls_datum_t a = datum (associated);
  gnutls_aead_cipher_hd_t h;
  size_t out_len = p.size + TAG;
  uint8_t *buf;
  int ret;

  if (k.size != 32)
    return fail (error, "cipher key", 0);
  buf = nearby_alloc (NONCE + out_len);
  if ((ret = gnutls_rnd (GNUTLS_RND_NONCE, buf, NONCE)) < 0) {
    free (buf);
    return fail (error, "nonce", ret);
  }
  if ((ret = gnutls_aead_cipher_init (&h, GNUTLS_CIPHER_AES_256_GCM, &k)) < 0) {
    free (buf);
    return fail (error, "cipher", ret);
  }
  ret = gnutls_aead_cipher_encrypt (h, buf, NONCE, a.data, a.size, TAG, p.data, p.size, buf + NONCE, &out_len);
  gnutls_aead_cipher_deinit (h);
  if (ret < 0) {
    free (buf);
    return fail (error, "seal", ret);
  }
  return nearby_bytes_take (buf, NONCE + out_len);
}

NearbyBytes *
nearby_crypto_gcm_open (NearbyBytes *key, NearbyBytes *sealed, NearbyBytes *associated, char **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t s = datum (sealed);
  gnutls_datum_t a = datum (associated);
  gnutls_aead_cipher_hd_t h;
  size_t out_len;
  uint8_t *buf;
  int ret;

  if (k.size != 32)
    return fail (error, "cipher key", 0);
  if (s.size < NONCE + TAG)
    return fail (error, "sealed data", 0);
  out_len = s.size - NONCE - TAG;
  buf = nearby_alloc (out_len > 0 ? out_len : 1);
  if ((ret = gnutls_aead_cipher_init (&h, GNUTLS_CIPHER_AES_256_GCM, &k)) < 0) {
    free (buf);
    return fail (error, "cipher", ret);
  }
  ret = gnutls_aead_cipher_decrypt (h, s.data, NONCE, a.data, a.size, TAG, s.data + NONCE, s.size - NONCE, buf, &out_len);
  gnutls_aead_cipher_deinit (h);
  if (ret < 0) {
    free (buf);
    return fail (error, "open", ret);
  }
  return nearby_bytes_take (buf, out_len);
}

bool
nearby_crypto_p256_generate (NearbyBytes **secret, NearbyBytes **x, NearbyBytes **y, char **error)
{
  gnutls_privkey_t key;
  gnutls_ecc_curve_t curve;
  gnutls_datum_t dx = { NULL, 0 }, dy = { NULL, 0 }, dk = { NULL, 0 };
  int ret;

  *secret = *x = *y = NULL;
  if ((ret = gnutls_privkey_init (&key)) < 0)
    return fail (error, "key", ret) != NULL;
  if ((ret = gnutls_privkey_generate (key, GNUTLS_PK_EC, GNUTLS_CURVE_TO_BITS (GNUTLS_ECC_CURVE_SECP256R1), 0)) < 0 ||
      (ret = gnutls_privkey_export_ecc_raw2 (key, &curve, &dx, &dy, &dk, GNUTLS_EXPORT_FLAG_NO_LZ)) < 0) {
    gnutls_privkey_deinit (key);
    return fail (error, "key generation", ret) != NULL;
  }
  gnutls_privkey_deinit (key);
  *x = padded (&dx);
  *y = padded (&dy);
  *secret = padded (&dk);
  gnutls_free (dx.data);
  gnutls_free (dy.data);
  gnutls_memset (dk.data, 0, dk.size);
  gnutls_free (dk.data);
  if (*x == NULL || *y == NULL || *secret == NULL) {
    nearby_bytes_free (*x);
    *x = NULL;
    nearby_bytes_free (*y);
    *y = NULL;
    nearby_bytes_free (*secret);
    *secret = NULL;
    return fail (error, "key generation", 0) != NULL;
  }
  return true;
}

NearbyBytes *
nearby_crypto_p256_shared (NearbyBytes *secret, NearbyBytes *x, NearbyBytes *y, NearbyBytes *peer_x, NearbyBytes *peer_y, char **error)
{
  gnutls_datum_t k = datum (secret), dx = datum (x), dy = datum (y);
  gnutls_datum_t px = datum (peer_x), py = datum (peer_y);
  gnutls_privkey_t priv = NULL;
  gnutls_pubkey_t pub = NULL;
  gnutls_datum_t shared = { NULL, 0 };
  NearbyBytes *out;
  int ret;

  if ((ret = gnutls_privkey_init (&priv)) < 0 ||
      (ret = gnutls_privkey_import_ecc_raw (priv, GNUTLS_ECC_CURVE_SECP256R1, &dx, &dy, &k)) < 0) {
    if (priv)
      gnutls_privkey_deinit (priv);
    return fail (error, "own key", ret);
  }
  if ((ret = gnutls_pubkey_init (&pub)) < 0 ||
      (ret = gnutls_pubkey_import_ecc_raw (pub, GNUTLS_ECC_CURVE_SECP256R1, &px, &py)) < 0) {
    gnutls_privkey_deinit (priv);
    if (pub)
      gnutls_pubkey_deinit (pub);
    return fail (error, "peer key", ret);
  }
  ret = gnutls_privkey_derive_secret (priv, pub, NULL, &shared, 0);
  gnutls_privkey_deinit (priv);
  gnutls_pubkey_deinit (pub);
  if (ret < 0)
    return fail (error, "key agreement", ret);
  out = padded (&shared);
  gnutls_memset (shared.data, 0, shared.size);
  gnutls_free (shared.data);
  if (out == NULL)
    return fail (error, "key agreement", 0);
  return out;
}
