[CCode (cheader_filename = "crypto.h")]
namespace NearbyCrypto {
    [CCode (cname = "nearby_crypto_random")]
    public GLib.Bytes random(size_t length) throws GLib.Error;
    [CCode (cname = "nearby_crypto_sha256")]
    public GLib.Bytes sha256(GLib.Bytes data);
    [CCode (cname = "nearby_crypto_sha512")]
    public GLib.Bytes sha512(GLib.Bytes data);
    [CCode (cname = "nearby_crypto_hmac_sha256")]
    public GLib.Bytes hmac_sha256(GLib.Bytes key, GLib.Bytes data);
    [CCode (cname = "nearby_crypto_hkdf_sha256")]
    public GLib.Bytes hkdf_sha256(GLib.Bytes ikm, GLib.Bytes salt, GLib.Bytes info, size_t length) throws GLib.Error;
    [CCode (cname = "nearby_crypto_aes_cbc_encrypt")]
    public GLib.Bytes aes_cbc_encrypt(GLib.Bytes key, GLib.Bytes iv, GLib.Bytes plain) throws GLib.Error;
    [CCode (cname = "nearby_crypto_aes_cbc_decrypt")]
    public GLib.Bytes aes_cbc_decrypt(GLib.Bytes key, GLib.Bytes iv, GLib.Bytes sealed) throws GLib.Error;
    [CCode (cname = "nearby_crypto_gcm_seal")]
    public GLib.Bytes gcm_seal(GLib.Bytes key, GLib.Bytes plain, GLib.Bytes associated) throws GLib.Error;
    [CCode (cname = "nearby_crypto_gcm_open")]
    public GLib.Bytes gcm_open(GLib.Bytes key, GLib.Bytes sealed, GLib.Bytes associated) throws GLib.Error;
    [CCode (cname = "nearby_crypto_p256_generate")]
    public bool p256_generate(out GLib.Bytes secret, out GLib.Bytes x, out GLib.Bytes y) throws GLib.Error;
    [CCode (cname = "nearby_crypto_p256_shared")]
    public GLib.Bytes p256_shared(GLib.Bytes secret, GLib.Bytes x, GLib.Bytes y, GLib.Bytes peer_x, GLib.Bytes peer_y) throws GLib.Error;
}
