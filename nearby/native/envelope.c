#define _GNU_SOURCE
#include "envelope.h"

#include <endian.h>
#include <string.h>
#include <gnutls/gnutls.h>
#include <gnutls/abstract.h>
#include <gnutls/crypto.h>
#include <gnutls/x509.h>

#define MAGIC "SNE1"
#define MAGIC_LEN 4
#define COORD 32
#define POINT (1 + COORD * 2)
#define NONCE 12
#define TAG 16
#define KEY 32

static bool
fail (char **error, const char *what, int ret)
{
  if (error != NULL)
    *error = nearby_printf ("%s: %s", what, ret < 0 ? gnutls_strerror (ret) : "invalid");
  return false;
}

static bool
put_coord (uint8_t *out, const gnutls_datum_t *d)
{
  const uint8_t *p = d->data;
  unsigned n = d->size;
  while (n > COORD && *p == 0) {
    p++;
    n--;
  }
  if (n > COORD)
    return false;
  memset (out, 0, COORD - n);
  memcpy (out + COORD - n, p, n);
  return true;
}

static bool
import_peer (const char *cert_pem, gnutls_pubkey_t *out, char **error)
{
  gnutls_x509_crt_t crt;
  gnutls_datum_t data = { (unsigned char *) cert_pem, strlen (cert_pem) };
  int ret;

  *out = NULL;
  if ((ret = gnutls_x509_crt_init (&crt)) < 0)
    return fail (error, "certificate", ret);
  if ((ret = gnutls_x509_crt_import (crt, &data, GNUTLS_X509_FMT_PEM)) < 0) {
    gnutls_x509_crt_deinit (crt);
    return fail (error, "certificate", ret);
  }
  if ((ret = gnutls_pubkey_init (out)) < 0 || (ret = gnutls_pubkey_import_x509 (*out, crt, 0)) < 0) {
    gnutls_x509_crt_deinit (crt);
    if (*out)
      gnutls_pubkey_deinit (*out);
    *out = NULL;
    return fail (error, "certificate key", ret);
  }
  gnutls_x509_crt_deinit (crt);
  if (gnutls_pubkey_get_pk_algorithm (*out, NULL) != GNUTLS_PK_EC) {
    gnutls_pubkey_deinit (*out);
    *out = NULL;
    return fail (error, "certificate key is not an elliptic curve key", 0);
  }
  return true;
}

static bool
import_own (const char *key_pem, gnutls_privkey_t *out, char **error)
{
  gnutls_datum_t data = { (unsigned char *) key_pem, strlen (key_pem) };
  int ret;

  *out = NULL;
  if ((ret = gnutls_privkey_init (out)) < 0 ||
      (ret = gnutls_privkey_import_x509_raw (*out, &data, GNUTLS_X509_FMT_PEM, NULL, 0)) < 0) {
    if (*out)
      gnutls_privkey_deinit (*out);
    *out = NULL;
    return fail (error, "device key", ret);
  }
  return true;
}

static bool
derive (gnutls_privkey_t priv, gnutls_pubkey_t pub, const uint8_t *point, const char *context,
        uint8_t key[KEY], char **error)
{
  gnutls_datum_t secret = { NULL, 0 };
  gnutls_datum_t salt = { (unsigned char *) point, POINT };
  gnutls_datum_t info = { (unsigned char *) context, strlen (context) };
  uint8_t prk[32];
  gnutls_datum_t prk_d = { prk, sizeof prk };
  int ret;

  if ((ret = gnutls_privkey_derive_secret (priv, pub, NULL, &secret, 0)) < 0)
    return fail (error, "key agreement", ret);
  ret = gnutls_hkdf_extract (GNUTLS_MAC_SHA256, &secret, &salt, prk);
  gnutls_memset (secret.data, 0, secret.size);
  gnutls_free (secret.data);
  if (ret < 0)
    return fail (error, "key derivation", ret);
  ret = gnutls_hkdf_expand (GNUTLS_MAC_SHA256, &prk_d, &info, key, KEY);
  gnutls_memset (prk, 0, sizeof prk);
  if (ret < 0)
    return fail (error, "key derivation", ret);
  return true;
}

static NearbyBuffer *
signed_part (const char *context, int64_t timestamp, const uint8_t *point, const uint8_t *nonce,
             const uint8_t *body, size_t body_len)
{
  NearbyBuffer *a = nearby_buffer_new ();
  uint32_t clen = htobe32 ((uint32_t) strlen (context));
  int64_t ts = (int64_t) htobe64 (timestamp);
  nearby_buffer_append (a, (const uint8_t *) MAGIC, MAGIC_LEN);
  nearby_buffer_append (a, (const uint8_t *) &clen, 4);
  nearby_buffer_append (a, (const uint8_t *) context, strlen (context));
  nearby_buffer_append (a, (const uint8_t *) &ts, 8);
  nearby_buffer_append (a, point, POINT);
  nearby_buffer_append (a, nonce, NONCE);
  nearby_buffer_append (a, body, body_len);
  return a;
}

NearbyBytes *
nearby_envelope_seal (const char *own_key_pem, const char *peer_cert_pem, const char *context,
                      int64_t timestamp, NearbyBytes *plain, char **error)
{
  gnutls_privkey_t eph = NULL, own = NULL;
  gnutls_pubkey_t peer = NULL;
  gnutls_datum_t x = { NULL, 0 }, y = { NULL, 0 }, sig = { NULL, 0 };
  gnutls_aead_cipher_hd_t aead = NULL;
  uint8_t point[POINT], nonce[NONCE], key[KEY];
  gnutls_datum_t key_d = { key, KEY };
  NearbyBuffer *aad = NULL, *out = NULL;
  size_t plain_len = plain->size;
  const uint8_t *plain_data = plain->data;
  uint8_t *body = NULL;
  size_t body_len;
  NearbyBytes *result = NULL;
  int ret;

  if (!import_peer (peer_cert_pem, &peer, error) || !import_own (own_key_pem, &own, error))
    goto out;
  if ((ret = gnutls_privkey_init (&eph)) < 0 ||
      (ret = gnutls_privkey_generate2 (eph, GNUTLS_PK_EC, GNUTLS_CURVE_TO_BITS (GNUTLS_ECC_CURVE_SECP256R1), 0, NULL, 0)) < 0) {
    fail (error, "ephemeral key", ret);
    goto out;
  }
  if ((ret = gnutls_privkey_export_ecc_raw2 (eph, NULL, &x, &y, NULL, 0)) < 0) {
    fail (error, "ephemeral key", ret);
    goto out;
  }
  point[0] = 4;
  if (!put_coord (point + 1, &x) || !put_coord (point + 1 + COORD, &y)) {
    fail (error, "ephemeral key", 0);
    goto out;
  }
  if (!derive (eph, peer, point, context, key, error))
    goto out;
  if ((ret = gnutls_rnd (GNUTLS_RND_NONCE, nonce, NONCE)) < 0) {
    fail (error, "nonce", ret);
    goto out;
  }
  aad = signed_part (context, timestamp, point, nonce, NULL, 0);
  body_len = plain_len + TAG;
  body = nearby_alloc (body_len);
  if ((ret = gnutls_aead_cipher_init (&aead, GNUTLS_CIPHER_AES_256_GCM, &key_d)) < 0 ||
      (ret = gnutls_aead_cipher_encrypt (aead, nonce, NONCE, aad->data, aad->len, TAG,
                                         plain_data, plain_len, body, &body_len)) < 0) {
    fail (error, "encryption", ret);
    goto out;
  }
  nearby_buffer_append (aad, body, body_len);
  {
    gnutls_datum_t data = { aad->data, aad->len };
    if ((ret = gnutls_privkey_sign_data2 (own, GNUTLS_SIGN_ECDSA_SHA256, 0, &data, &sig)) < 0) {
      fail (error, "signature", ret);
      goto out;
    }
  }
  {
    uint16_t slen = htobe16 ((uint16_t) sig.size);
    int64_t ts = (int64_t) htobe64 (timestamp);
    out = nearby_buffer_new ();
    nearby_buffer_append (out, (const uint8_t *) MAGIC, MAGIC_LEN);
    nearby_buffer_append (out, (const uint8_t *) &ts, 8);
    nearby_buffer_append (out, point, POINT);
    nearby_buffer_append (out, nonce, NONCE);
    nearby_buffer_append (out, (const uint8_t *) &slen, 2);
    nearby_buffer_append (out, sig.data, sig.size);
    nearby_buffer_append (out, body, body_len);
    result = nearby_bytes_new (out->data, out->len);
    nearby_buffer_free (out);
  }

out:
  gnutls_memset (key, 0, sizeof key);
  if (aead)
    gnutls_aead_cipher_deinit (aead);
  if (aad)
    nearby_buffer_free (aad);
  free (body);
  gnutls_free (x.data);
  gnutls_free (y.data);
  gnutls_free (sig.data);
  if (eph)
    gnutls_privkey_deinit (eph);
  if (own)
    gnutls_privkey_deinit (own);
  if (peer)
    gnutls_pubkey_deinit (peer);
  return result;
}

NearbyBytes *
nearby_envelope_open (const char *own_key_pem, const char *peer_cert_pem, const char *context,
                      NearbyBytes *sealed, int64_t *timestamp, char **error)
{
  gnutls_privkey_t own = NULL;
  gnutls_pubkey_t peer = NULL, eph = NULL;
  gnutls_aead_cipher_hd_t aead = NULL;
  size_t len = sealed->size;
  const uint8_t *p = sealed->data;
  const uint8_t *point, *nonce, *sig, *body;
  uint16_t slen;
  int64_t ts;
  size_t body_len, header = MAGIC_LEN + 8 + POINT + NONCE + 2;
  uint8_t key[KEY];
  gnutls_datum_t key_d = { key, KEY };
  NearbyBuffer *aad = NULL;
  uint8_t *plain = NULL;
  size_t plain_len;
  NearbyBytes *result = NULL;
  int ret;

  if (len < header || memcmp (p, MAGIC, MAGIC_LEN) != 0) {
    fail (error, "not a sealed package", 0);
    return NULL;
  }
  memcpy (&ts, p + MAGIC_LEN, 8);
  ts = (int64_t) be64toh (ts);
  point = p + MAGIC_LEN + 8;
  nonce = point + POINT;
  memcpy (&slen, nonce + NONCE, 2);
  slen = be16toh (slen);
  if (point[0] != 4 || len < header + slen + TAG) {
    fail (error, "truncated package", 0);
    return NULL;
  }
  sig = nonce + NONCE + 2;
  body = sig + slen;
  body_len = len - header - slen;

  if (!import_peer (peer_cert_pem, &peer, error) || !import_own (own_key_pem, &own, error))
    goto out;
  aad = signed_part (context, ts, point, nonce, body, body_len);
  {
    gnutls_datum_t data = { aad->data, aad->len };
    gnutls_datum_t sig_d = { (unsigned char *) sig, slen };
    if ((ret = gnutls_pubkey_verify_data2 (peer, GNUTLS_SIGN_ECDSA_SHA256, 0, &data, &sig_d)) < 0) {
      fail (error, "the package was not signed by the paired device", ret);
      goto out;
    }
  }
  {
    gnutls_datum_t x = { (unsigned char *) point + 1, COORD }, y = { (unsigned char *) point + 1 + COORD, COORD };
    if ((ret = gnutls_pubkey_init (&eph)) < 0 ||
        (ret = gnutls_pubkey_import_ecc_raw (eph, GNUTLS_ECC_CURVE_SECP256R1, &x, &y)) < 0) {
      fail (error, "ephemeral key", ret);
      goto out;
    }
  }
  if (!derive (own, eph, point, context, key, error))
    goto out;
  aad->len -= body_len;
  plain_len = body_len;
  plain = nearby_alloc (body_len);
  if ((ret = gnutls_aead_cipher_init (&aead, GNUTLS_CIPHER_AES_256_GCM, &key_d)) < 0 ||
      (ret = gnutls_aead_cipher_decrypt (aead, nonce, NONCE, aad->data, aad->len, TAG,
                                         body, body_len, plain, &plain_len)) < 0) {
    fail (error, "the package cannot be opened on this device", ret);
    goto out;
  }
  if (timestamp)
    *timestamp = ts;
  result = nearby_bytes_new (plain, plain_len);

out:
  gnutls_memset (key, 0, sizeof key);
  if (aead)
    gnutls_aead_cipher_deinit (aead);
  if (aad)
    nearby_buffer_free (aad);
  if (plain) {
    gnutls_memset (plain, 0, body_len);
    free (plain);
  }
  if (eph)
    gnutls_pubkey_deinit (eph);
  if (own)
    gnutls_privkey_deinit (own);
  if (peer)
    gnutls_pubkey_deinit (peer);
  return result;
}
