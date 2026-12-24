#define _GNU_SOURCE
#include "base.h"

#include <stdarg.h>
#include <stdio.h>

void *
nearby_alloc (size_t size)
{
  void *memory = malloc (size > 0 ? size : 1);

  if (memory == NULL)
    abort ();
  return memory;
}

char *
nearby_strndup (const char *text, size_t length)
{
  size_t used = strnlen (text, length);
  char *copy = nearby_alloc (used + 1);

  memcpy (copy, text, used);
  copy[used] = '\0';
  return copy;
}

char *
nearby_printf (const char *format, ...)
{
  va_list args, again;
  int length;
  char *text;

  va_start (args, format);
  va_copy (again, args);
  length = vsnprintf (NULL, 0, format, args);
  va_end (args);
  text = nearby_alloc ((size_t) (length < 0 ? 0 : length) + 1);
  text[0] = '\0';
  if (length > 0)
    vsnprintf (text, (size_t) length + 1, format, again);
  va_end (again);
  return text;
}

NearbyBytes *
nearby_bytes_new (const void *data, size_t size)
{
  NearbyBytes *bytes = nearby_alloc (sizeof *bytes + size);

  bytes->size = size;
  if (size > 0)
    memcpy (bytes->data, data, size);
  return bytes;
}

static void
wipe (void *data, size_t size)
{
  volatile uint8_t *p = data;

  while (size-- > 0)
    *p++ = 0;
}

NearbyBytes *
nearby_bytes_take (void *data, size_t size)
{
  NearbyBytes *bytes = nearby_bytes_new (data, size);

  wipe (data, size);
  free (data);
  return bytes;
}

size_t
nearby_bytes_size (const NearbyBytes *bytes)
{
  return bytes != NULL ? bytes->size : 0;
}

void
nearby_bytes_copy (const NearbyBytes *bytes, uint8_t *out)
{
  if (bytes != NULL && bytes->size > 0)
    memcpy (out, bytes->data, bytes->size);
}

void
nearby_bytes_free (NearbyBytes *bytes)
{
  if (bytes == NULL)
    return;
  wipe (bytes->data, bytes->size);
  free (bytes);
}

NearbyBuffer *
nearby_buffer_new (void)
{
  NearbyBuffer *buffer = nearby_alloc (sizeof *buffer);

  memset (buffer, 0, sizeof *buffer);
  return buffer;
}

void
nearby_buffer_append (NearbyBuffer *buffer, const void *data, size_t size)
{
  if (size == 0)
    return;
  if (buffer->len + size > buffer->room) {
    size_t room = (buffer->len + size) * 2;
    uint8_t *grown = realloc (buffer->data, room);

    if (grown == NULL)
      abort ();
    buffer->data = grown;
    buffer->room = room;
  }
  memcpy (buffer->data + buffer->len, data, size);
  buffer->len += size;
}

void
nearby_buffer_free (NearbyBuffer *buffer)
{
  if (buffer == NULL)
    return;
  free (buffer->data);
  free (buffer);
}
