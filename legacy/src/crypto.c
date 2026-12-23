#include "crypto.h"

#include <string.h>
#include <gnutls/gnutls.h>
#include <gnutls/abstract.h>
#include <gnutls/crypto.h>

#define COORD 32
#define BLOCK 16
#define NONCE 12
#define TAG 16

G_DEFINE_QUARK (nearby-crypto-error-quark, nearby_crypto_error)

static gpointer
fail (GError **error, const gchar *what, int ret)
{
  g_set_error (error, NEARBY_CRYPTO_ERROR, 0, "%s: %s", what, ret < 0 ? gnutls_strerror (ret) : "invalid");
  return NULL;
}

static gnutls_datum_t
datum (GBytes *b)
{
  gsize n = 0;
  gconstpointer p = b != NULL ? g_bytes_get_data (b, &n) : NULL;
  gnutls_datum_t d = { (unsigned char *) p, (unsigned int) n };
  return d;
}

static GBytes *
padded (const gnutls_datum_t *d)
{
  const guint8 *p = d->data;
  guint n = d->size;
  guint8 out[COORD];

  while (n > COORD && *p == 0) {
    p++;
    n--;
  }
  if (n > COORD)
    return NULL;
  memset (out, 0, COORD - n);
  memcpy (out + COORD - n, p, n);
  return g_bytes_new (out, COORD);
}

GBytes *
nearby_crypto_random (gsize length, GError **error)
{
  guint8 *buf = g_malloc (length > 0 ? length : 1);
  int ret = gnutls_rnd (GNUTLS_RND_RANDOM, buf, length);

  if (ret < 0) {
    g_free (buf);
    return fail (error, "random", ret);
  }
  return g_bytes_new_take (buf, length);
}

static GBytes *
digest (gnutls_digest_algorithm_t algo, GBytes *data)
{
  gnutls_datum_t d = datum (data);
  gsize len = gnutls_hash_get_len (algo);
  guint8 *out = g_malloc (len);

  gnutls_hash_fast (algo, d.data, d.size, out);
  return g_bytes_new_take (out, len);
}

GBytes *
nearby_crypto_sha256 (GBytes *data)
{
  return digest (GNUTLS_DIG_SHA256, data);
}

GBytes *
nearby_crypto_sha512 (GBytes *data)
{
  return digest (GNUTLS_DIG_SHA512, data);
}

GBytes *
nearby_crypto_hmac_sha256 (GBytes *key, GBytes *data)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t d = datum (data);
  guint8 *out = g_malloc (32);

  gnutls_hmac_fast (GNUTLS_MAC_SHA256, k.data, k.size, d.data, d.size, out);
  return g_bytes_new_take (out, 32);
}

GBytes *
nearby_crypto_hkdf_sha256 (GBytes *ikm, GBytes *salt, GBytes *info, gsize length, GError **error)
{
  gnutls_datum_t k = datum (ikm);
  gnutls_datum_t s = datum (salt);
  gnutls_datum_t i = datum (info);
  guint8 prk[32];
  gnutls_datum_t prk_d = { prk, sizeof prk };
  guint8 *out;
  int ret;

  if ((ret = gnutls_hkdf_extract (GNUTLS_MAC_SHA256, &k, &s, prk)) < 0)
    return fail (error, "key derivation", ret);
  out = g_malloc (length);
  ret = gnutls_hkdf_expand (GNUTLS_MAC_SHA256, &prk_d, &i, out, length);
  gnutls_memset (prk, 0, sizeof prk);
  if (ret < 0) {
    g_free (out);
    return fail (error, "key derivation", ret);
  }
  return g_bytes_new_take (out, length);
}

static GBytes *
cbc (gboolean encrypt, GBytes *key, GBytes *iv, GBytes *input, GError **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t v = datum (iv);
  gnutls_datum_t in = datum (input);
  gnutls_cipher_hd_t h;
  guint8 *buf;
  gsize len;
  int ret;

  if (k.size != 32 || v.size != BLOCK)
    return fail (error, "cipher key", 0);
  if (encrypt) {
    guint pad = BLOCK - in.size % BLOCK;
    len = in.size + pad;
    buf = g_malloc (len);
    memcpy (buf, in.data, in.size);
    memset (buf + in.size, pad, pad);
  } else {
    if (in.size == 0 || in.size % BLOCK != 0)
      return fail (error, "ciphertext length", 0);
    len = in.size;
    buf = g_memdup2 (in.data, len);
  }
  if ((ret = gnutls_cipher_init (&h, GNUTLS_CIPHER_AES_256_CBC, &k, &v)) < 0) {
    g_free (buf);
    return fail (error, "cipher", ret);
  }
  ret = encrypt ? gnutls_cipher_encrypt (h, buf, len) : gnutls_cipher_decrypt (h, buf, len);
  gnutls_cipher_deinit (h);
  if (ret < 0) {
    g_free (buf);
    return fail (error, "cipher", ret);
  }
  if (!encrypt) {
    guint pad = buf[len - 1];
    if (pad == 0 || pad > BLOCK) {
      g_free (buf);
      return fail (error, "padding", 0);
    }
    for (guint i = 0; i < pad; i++) {
      if (buf[len - 1 - i] != pad) {
        g_free (buf);
        return fail (error, "padding", 0);
      }
    }
    len -= pad;
  }
  return g_bytes_new_take (buf, len);
}

GBytes *
nearby_crypto_aes_cbc_encrypt (GBytes *key, GBytes *iv, GBytes *plain, GError **error)
{
  return cbc (TRUE, key, iv, plain, error);
}

GBytes *
nearby_crypto_aes_cbc_decrypt (GBytes *key, GBytes *iv, GBytes *sealed, GError **error)
{
  return cbc (FALSE, key, iv, sealed, error);
}

GBytes *
nearby_crypto_gcm_seal (GBytes *key, GBytes *plain, GBytes *associated, GError **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t p = datum (plain);
  gnutls_datum_t a = datum (associated);
  gnutls_aead_cipher_hd_t h;
  gsize out_len = p.size + TAG;
  guint8 *buf;
  int ret;

  if (k.size != 32)
    return fail (error, "cipher key", 0);
  buf = g_malloc (NONCE + out_len);
  if ((ret = gnutls_rnd (GNUTLS_RND_NONCE, buf, NONCE)) < 0) {
    g_free (buf);
    return fail (error, "nonce", ret);
  }
  if ((ret = gnutls_aead_cipher_init (&h, GNUTLS_CIPHER_AES_256_GCM, &k)) < 0) {
    g_free (buf);
    return fail (error, "cipher", ret);
  }
  ret = gnutls_aead_cipher_encrypt (h, buf, NONCE, a.data, a.size, TAG, p.data, p.size, buf + NONCE, &out_len);
  gnutls_aead_cipher_deinit (h);
  if (ret < 0) {
    g_free (buf);
    return fail (error, "seal", ret);
  }
  return g_bytes_new_take (buf, NONCE + out_len);
}

GBytes *
nearby_crypto_gcm_open (GBytes *key, GBytes *sealed, GBytes *associated, GError **error)
{
  gnutls_datum_t k = datum (key);
  gnutls_datum_t s = datum (sealed);
  gnutls_datum_t a = datum (associated);
  gnutls_aead_cipher_hd_t h;
  gsize out_len;
  guint8 *buf;
  int ret;

  if (k.size != 32)
    return fail (error, "cipher key", 0);
  if (s.size < NONCE + TAG)
    return fail (error, "sealed data", 0);
  out_len = s.size - NONCE - TAG;
  buf = g_malloc (out_len > 0 ? out_len : 1);
  if ((ret = gnutls_aead_cipher_init (&h, GNUTLS_CIPHER_AES_256_GCM, &k)) < 0) {
    g_free (buf);
    return fail (error, "cipher", ret);
  }
  ret = gnutls_aead_cipher_decrypt (h, s.data, NONCE, a.data, a.size, TAG, s.data + NONCE, s.size - NONCE, buf, &out_len);
  gnutls_aead_cipher_deinit (h);
  if (ret < 0) {
    g_free (buf);
    return fail (error, "open", ret);
  }
  return g_bytes_new_take (buf, out_len);
}

gboolean
nearby_crypto_p256_generate (GBytes **secret, GBytes **x, GBytes **y, GError **error)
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
    g_clear_pointer (x, g_bytes_unref);
    g_clear_pointer (y, g_bytes_unref);
    g_clear_pointer (secret, g_bytes_unref);
    return fail (error, "key generation", 0) != NULL;
  }
  return TRUE;
}

GBytes *
nearby_crypto_p256_shared (GBytes *secret, GBytes *x, GBytes *y, GBytes *peer_x, GBytes *peer_y, GError **error)
{
  gnutls_datum_t k = datum (secret), dx = datum (x), dy = datum (y);
  gnutls_datum_t px = datum (peer_x), py = datum (peer_y);
  gnutls_privkey_t priv = NULL;
  gnutls_pubkey_t pub = NULL;
  gnutls_datum_t shared = { NULL, 0 };
  GBytes *out;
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
