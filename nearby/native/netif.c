#define _GNU_SOURCE
#include "netif.h"

#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <arpa/inet.h>

char *
nearby_netif_list (void)
{
  NearbyBuffer *list = nearby_buffer_new ();
  char *lines;
  struct ifaddrs *addrs = NULL;
  struct ifaddrs *it;

  if (getifaddrs (&addrs) != 0)
    addrs = NULL;
  for (it = addrs; it != NULL; it = it->ifa_next) {
    char address[INET_ADDRSTRLEN] = "";
    char broadcast[INET_ADDRSTRLEN] = "";

    if (it->ifa_addr == NULL || it->ifa_addr->sa_family != AF_INET)
      continue;
    if (!(it->ifa_flags & IFF_UP) || (it->ifa_flags & IFF_LOOPBACK))
      continue;
    inet_ntop (AF_INET, &((struct sockaddr_in *) it->ifa_addr)->sin_addr, address, sizeof address);
    if ((it->ifa_flags & IFF_BROADCAST) && it->ifa_broadaddr != NULL)
      inet_ntop (AF_INET, &((struct sockaddr_in *) it->ifa_broadaddr)->sin_addr, broadcast, sizeof broadcast);
    lines = nearby_printf ("%s\t%s\t%s\n", it->ifa_name, address, broadcast);
    nearby_buffer_append (list, lines, strlen (lines));
    free (lines);
  }
  if (addrs != NULL)
    freeifaddrs (addrs);
  lines = nearby_strndup (list->data != NULL ? (const char *) list->data : "", list->len);
  nearby_buffer_free (list);
  return lines;
}
