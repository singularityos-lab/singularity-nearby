#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Bytes that are never changed once they are made. */
typedef struct {
  size_t size;
  uint8_t data[];
} NearbyBytes;

/* Bytes that grow. */
typedef struct {
  uint8_t *data;
  size_t len;
  size_t room;
} NearbyBuffer;

void *nearby_alloc (size_t size);
char *nearby_strndup (const char *text, size_t length);
char *nearby_printf (const char *format, ...) __attribute__ ((format (printf, 1, 2)));

NearbyBytes *nearby_bytes_new (const void *data, size_t size);
/* Copies the memory, wipes it and releases it. */
NearbyBytes *nearby_bytes_take (void *data, size_t size);
size_t nearby_bytes_size (const NearbyBytes *bytes);
void nearby_bytes_copy (const NearbyBytes *bytes, uint8_t *out);
void nearby_bytes_free (NearbyBytes *bytes);

NearbyBuffer *nearby_buffer_new (void);
void nearby_buffer_append (NearbyBuffer *buffer, const void *data, size_t size);
void nearby_buffer_free (NearbyBuffer *buffer);
