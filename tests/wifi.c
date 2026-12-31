// How long a packet takes to the PC and back, by how often we send and what we say it is for. usage: wifi <address> <port> <seconds>
// The other end is an echo (tests/echo.py). Every way runs at the same time as the others of its row, on its own socket.
#include <arpa/inet.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
typedef struct { const char *ip; int port, service; double every, secs; int size; double t[40000]; int n, sent; int fd; volatile int over; } Way;
static void *hear(void *p) { Way *w = p; char b[2000]; while (!w->over) { ssize_t r = recv(w->fd, b, sizeof b, 0); if (r >= 8 && w->n < 40000) { double t; memcpy(&t, b, 8); w->t[w->n++] = now() - t; } } return 0; }
static int cmp(const void *a, const void *b) { double x = *(double *)a - *(double *)b; return x < 0 ? -1 : x > 0; }
static void run(Way *w) {
  w->fd = socket(AF_INET, SOCK_DGRAM, 0); w->n = w->sent = w->over = 0;
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(w->port)}; inet_pton(AF_INET, w->ip, &a.sin_addr); connect(w->fd, (void *)&a, sizeof a);
  if (w->service >= 0) if (setsockopt(w->fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &w->service, 4)) perror("service");
  struct timeval tv = {0, 200000}; setsockopt(w->fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  pthread_t h; pthread_create(&h, 0, hear, w); char b[1500] = {0}; double t0 = now(), at = t0;
  while (now() - t0 < w->secs * 1000) { double t = now(); memcpy(b, &t, 8); send(w->fd, b, w->size, 0); w->sent++; at += w->every; double z = at - now(); if (z > 0) usleep(z * 1000); }
  usleep(300000); w->over = 1; pthread_join(h, 0); close(w->fd);
  qsort(w->t, w->n, 8, cmp);
}
int main(int c, char **v) {
  static Way w; const char *names[] = {"", "", "", "", ""}; (void)names;
  struct { const char *name; int s; } k[] = {{"rien", -1}, {"VI ", NET_SERVICE_TYPE_VI}, {"RV ", NET_SERVICE_TYPE_RV}, {"VO ", NET_SERVICE_TYPE_VO}, {"RD ", NET_SERVICE_TYPE_RD}};
  double every[] = {50, 20, 8}; double secs = atof(v[3]);
  for (int turn = 0; turn < (c > 4 ? atoi(v[4]) : 1); turn++) for (int e = 0; e < 3; e++) for (int i = 0; i < 5; i++) {
    w = (Way){.ip = v[1], .port = atoi(v[2]), .service = k[i].s, .every = every[e], .secs = secs, .size = 64}; run(&w); if (!w.n) { printf("rien ne revient\n"); return 1; }
    printf("toutes les %2.0f ms  %s  med %5.1f  p90 %5.1f  p95 %5.1f  p99 %5.1f  max %5.1f  perdus %d/%d\n", every[e], k[i].name, w.t[w.n/2], w.t[(int)(w.n*.9)], w.t[(int)(w.n*.95)], w.t[(int)(w.n*.99)], w.t[w.n-1], w.sent - w.n, w.sent); fflush(stdout);
  }
}
