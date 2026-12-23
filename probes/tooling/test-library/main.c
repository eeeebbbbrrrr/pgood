/* Stands in for a backend: is the process still there after the call? */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
extern void t_plain(int), t_ours(int), t_recorded(int);
extern int t_property(int), blood_last_trap_code(void);
extern const char *blood_last_trap_msg(void);
void note(int ok) { printf("our layer saw %d\n", ok); fflush(stdout); }
void say(const char *s, size_t n) { printf("%.*s\n", (int) n, s); }
int main(int argc, char **argv) {
  const char *what = argv[1]; int n = atoi(argv[2]);
  if (!strcmp(what, "plain")) t_plain(n);
  if (!strcmp(what, "ours")) t_ours(n);
  if (!strcmp(what, "recorded")) t_recorded(n);
  if (!strcmp(what, "property")) printf("holds: %d\n", t_property(n));
  if (blood_last_trap_code()) printf("trapped: %s\n", blood_last_trap_msg());
  puts("still running");
  return 0;
}
