#define _GNU_SOURCE
#include "datagram.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

static int32_t
outcome (int result)
{
  return result < 0 ? errno : 0;
}

static bool
fill (struct sockaddr_in *place, const char *address, uint16_t port)
{
  memset (place, 0, sizeof *place);
  place->sin_family = AF_INET;
  place->sin_port = htons (port);
  if (address[0] == '\0') {
    place->sin_addr.s_addr = htonl (INADDR_ANY);
    return true;
  }
  return inet_pton (AF_INET, address, &place->sin_addr) == 1;
}

int32_t
nearby_datagram_open (int32_t *descriptor)
{
  *descriptor = socket (AF_INET, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, IPPROTO_UDP);
  return outcome (*descriptor);
}

int32_t
nearby_datagram_bind (int32_t descriptor, const char *address, uint16_t port, int32_t reuse)
{
  struct sockaddr_in place;
  int on = reuse != 0;

  if (!fill (&place, address, port))
    return EINVAL;
  setsockopt (descriptor, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
  if (on)
    setsockopt (descriptor, SOL_SOCKET, SO_REUSEPORT, &on, sizeof on);
  return outcome (bind (descriptor, (struct sockaddr *) &place, sizeof place));
}

int32_t
nearby_datagram_option (int32_t descriptor, int32_t level, int32_t option, int32_t value)
{
  int number = value;

  return outcome (setsockopt (descriptor, level, option, &number, sizeof number));
}

int32_t
nearby_datagram_broadcast (int32_t descriptor, int32_t on)
{
  return nearby_datagram_option (descriptor, SOL_SOCKET, SO_BROADCAST, on);
}

int32_t
nearby_datagram_multicast (int32_t descriptor, int32_t loopback, int32_t ttl)
{
  int32_t code = nearby_datagram_option (descriptor, IPPROTO_IP, IP_MULTICAST_LOOP, loopback);

  return code != 0 ? code : nearby_datagram_option (descriptor, IPPROTO_IP, IP_MULTICAST_TTL, ttl);
}

int32_t
nearby_datagram_join (int32_t descriptor, const char *group, const char *interface)
{
  struct ip_mreqn request;

  memset (&request, 0, sizeof request);
  if (inet_pton (AF_INET, group, &request.imr_multiaddr) != 1)
    return EINVAL;
  if (interface[0] != '\0') {
    request.imr_ifindex = (int) if_nametoindex (interface);
    if (request.imr_ifindex == 0)
      return errno;
  }
  return outcome (setsockopt (descriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP, &request, sizeof request));
}

int32_t
nearby_datagram_send (int32_t descriptor, const char *address, uint16_t port, const uint8_t *data, uint64_t size)
{
  struct sockaddr_in place;

  if (!fill (&place, address, port))
    return EINVAL;
  return outcome (sendto (descriptor, data, size, MSG_NOSIGNAL, (struct sockaddr *) &place, sizeof place) < 0 ? -1 : 0);
}

int64_t
nearby_datagram_receive (int32_t descriptor, uint8_t *data, uint64_t room, char **sender)
{
  struct sockaddr_in from;
  socklen_t length = sizeof from;
  char text[INET_ADDRSTRLEN] = "";
  ssize_t count = recvfrom (descriptor, data, room, 0, (struct sockaddr *) &from, &length);

  *sender = NULL;
  if (count < 0)
    return -1;
  if (length >= sizeof from && from.sin_family == AF_INET)
    inet_ntop (AF_INET, &from.sin_addr, text, sizeof text);
  *sender = nearby_strndup (text, sizeof text);
  return count;
}

int32_t
nearby_socket_pair (int32_t *first, int32_t *second)
{
  int pair[2] = { -1, -1 };
  int32_t code = outcome (socketpair (AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, pair));

  if (code == 0)
    fcntl (pair[0], F_SETFL, fcntl (pair[0], F_GETFL) | O_NONBLOCK);
  *first = pair[0];
  *second = pair[1];
  return code;
}

int64_t
nearby_socket_read (int32_t descriptor, uint8_t *data, uint64_t room)
{
  ssize_t count = recv (descriptor, data, room, MSG_DONTWAIT);

  if (count >= 0)
    return count;
  return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? -1 : -2;
}

int64_t
nearby_socket_write (int32_t descriptor, const uint8_t *data, uint64_t size)
{
  ssize_t count = send (descriptor, data, size, MSG_DONTWAIT | MSG_NOSIGNAL);

  if (count >= 0)
    return count;
  return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ? -1 : -2;
}

void
nearby_socket_close (int32_t descriptor)
{
  if (descriptor >= 0)
    close (descriptor);
}

char *
nearby_error_text (int32_t code)
{
  const char *text = strerror (code);

  return nearby_strndup (text, strlen (text));
}

char *
nearby_address_text (const char *address)
{
  uint8_t bytes[16];
  char text[INET6_ADDRSTRLEN] = "";
  int32_t size = nearby_address_bytes (address, bytes);

  if (size > 0)
    inet_ntop (size == 4 ? AF_INET : AF_INET6, bytes, text, sizeof text);
  return nearby_strndup (text, sizeof text);
}

int32_t
nearby_address_bytes (const char *address, uint8_t *out)
{
  if (inet_pton (AF_INET, address, out) == 1)
    return 4;
  return inet_pton (AF_INET6, address, out) == 1 ? 16 : 0;
}

char *
nearby_resolve_host (const char *name)
{
  struct addrinfo wanted = { .ai_family = AF_INET, .ai_socktype = SOCK_DGRAM };
  struct addrinfo *found = NULL;
  char text[INET_ADDRSTRLEN];
  char *answer = NULL;
  if (getaddrinfo (name, NULL, &wanted, &found) != 0) return NULL;
  if (found != NULL) {
    const struct sockaddr_in *place = (const struct sockaddr_in *) found->ai_addr;
    if (inet_ntop (AF_INET, &place->sin_addr, text, sizeof text) != NULL) answer = nearby_strndup (text, strlen (text));
  }
  freeaddrinfo (found);
  return answer;
}

int32_t
nearby_private_file (const char *path)
{
  int file;
  if (unlink (path) != 0 && errno != ENOENT) return errno;
  file = open (path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
  if (file < 0) return errno;
  return close (file) == 0 ? 0 : errno;
}
