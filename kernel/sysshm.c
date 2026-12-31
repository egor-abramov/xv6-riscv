#include "types.h"
#include "riscv.h"
#include "defs.h"

uint64
sys_shmget(void)
{
  int key;
  uint64 sz;
  int perm;

  argint(0, &key);
  argaddr(1, &sz);
  argint(2, &perm);
  return shmget(key, sz, perm);
}

uint64
sys_shmat(void)
{
  int shmid;
  uint64 addr;
  int perm;

  argint(0, &shmid);
  argaddr(1, &addr);
  argint(2, &perm);
  return (uint64)shmat(shmid, (void *)addr, perm);
}

uint64
sys_shmdt(void)
{
  uint64 addr;
  argaddr(0, &addr);
  shmdt((void *)addr);
  return 0;
}

uint64
sys_shmctl(void)
{
  int shmid;
  argint(0, &shmid);
  shmctl(shmid);
  return 0;
}
