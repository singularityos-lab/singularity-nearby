#pragma once

#include "base.h"


bool nearby_certs_generate (const char *common_name, char **cert_pem, char **key_pem, char **error);
NearbyBytes *nearby_certs_public_key_der (const char *cert_pem, char **error);
char *nearby_certs_common_name (const char *cert_pem, char **error);
