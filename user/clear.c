#include "kernel/types.h"
#include "user/user.h"

int
main()
{
  printf("\033[H\033[2J\033[3J");
  return 0;
}
