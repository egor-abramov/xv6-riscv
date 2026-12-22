#include "kernel/types.h"
#include "kernel/stat.h"
#include "kernel/fcntl.h"
#include "user/user.h"

// Create an orphaned directory and check if test-xv6.py recovers it.

int
main(int argc, char **argv)
{
  char *s = argv[0];
  struct stat st;

  if (mkdir("dd") != 0) {
    printf("%s: mkdir dd failed\n", s);
    exit(1);
  }

  if (chdir("dd") != 0) {
    printf("%s: chdir dd failed\n", s);
    exit(1);
  }
  if (stat(".", &st) < 0) {
    printf("%s: stat failed\n", s);
    exit(1);
  }

  if (unlink("../dd") < 0) {
    printf("%s: unlink failed\n", s);
    exit(1);
  }
  sync();
  printf("wait for kill and reclaim %d\n", st.ino);
  // sit around until killed
  for (;;)
    pause(1000);
}
