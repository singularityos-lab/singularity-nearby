#pragma once

#include "base.h"

/* Every call returns 0, or the error number of the system. */
int32_t nearby_datagram_open (int32_t *descriptor);
int32_t nearby_datagram_bind (int32_t descriptor, const char *address, uint16_t port, int32_t reuse);
int32_t nearby_datagram_option (int32_t descriptor, int32_t level, int32_t option, int32_t value);
int32_t nearby_datagram_broadcast (int32_t descriptor, int32_t on);
int32_t nearby_datagram_multicast (int32_t descriptor, int32_t loopback, int32_t ttl);
int32_t nearby_datagram_join (int32_t descriptor, const char *group, const char *interface);
int32_t nearby_datagram_send (int32_t descriptor, const char *address, uint16_t port, const uint8_t *data, uint64_t size);
/* Returns the size of the datagram and who sent it, or -1. */
int64_t nearby_datagram_receive (int32_t descriptor, uint8_t *data, uint64_t room, char **sender);
/* Makes two connected local sockets. */
int32_t nearby_socket_pair (int32_t *first, int32_t *second);
/* Reads without waiting: the size, 0 at the end, -1 when there is nothing yet, -2 on an error. */
int64_t nearby_socket_read (int32_t descriptor, uint8_t *data, uint64_t room);
/* Writes without waiting: the size written, -1 when there is no room, -2 on an error. */
int64_t nearby_socket_write (int32_t descriptor, const uint8_t *data, uint64_t size);
void nearby_socket_close (int32_t descriptor);
char *nearby_error_text (int32_t code);
/* Returns the address in its shortest form, or an empty text when it is not one. */
char *nearby_address_text (const char *address);
/* Returns the first IPv4 address of a computer name, or nothing. */
char *nearby_resolve_host (const char *name);
/* Makes an empty file that only its owner may read, in place of the one that was there. */
int32_t nearby_private_file (const char *path);
/* Writes the bytes of an address and returns how many there are. */
int32_t nearby_address_bytes (const char *address, uint8_t *out);
