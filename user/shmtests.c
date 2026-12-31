#include "kernel/types.h"
#include "kernel/riscv.h"
#include "user/user.h"

void
test0()
{
  int key = 0;

  int shmid = shmget(key, 4096, IPC_CREAT | 0600);

  int v1 = 0;
  int *ptr1 = &v1;
  int *ptr2 = shmat(shmid, 0, 0);
  shmctl(shmid);
  if (ptr2 == 0) {
    printf("shmat error\n");
    exit(1);
  }
  *ptr2 = 0;

  int pid = fork();
  if (pid < 0) {
    printf("fork error\n");
    shmdt(ptr2);
    exit(1);
  }

  if (pid == 0) {
    *ptr1 = 1;
    *ptr2 = 1;
    exit(0);
  } else {
    int xstatus;
    wait(&xstatus);
    if (xstatus != 0) {
      printf("shmget: FAILED\n");
      shmdt(ptr2);
      exit(1);
    }

    if (*ptr1 != 0) {
      printf("shmget: expected %d, got %d\n", 0, *ptr1);
      shmdt(ptr2);
      exit(1);
    }

    if (*ptr2 != 1) {
      printf("shmget: expexted %d, got %d\n", 1, *ptr2);
      shmdt(ptr2);
      exit(1);
    }

    shmdt(ptr2);
  }
}

void
test1()
{
  int key = 1;

  int shmid = shmget(key, 4097, IPC_CREAT | 0600);

  char *ptr = shmat(shmid, 0, 0);
  shmctl(shmid);
  if (ptr == 0) {
    printf("shmat error\n");
    exit(1);
  }
  *ptr = 0;

  int pid = fork();
  if (pid < 0) {
    printf("fork error\n");
    shmdt(ptr);
    exit(1);
  }

  if (pid == 0) {
    *ptr = 1;
    *(ptr + 4096) = 2;
    exit(0);
  } else {
    int xstatus;
    wait(&xstatus);
    if (xstatus != 0) {
      printf("shmget: FAILED\n");
      shmdt(ptr);
      exit(1);
    }

    if (*ptr != 1) {
      printf("shmget: expexted %d, got %d\n", 1, *ptr);
      shmdt(ptr);
      exit(1);
    }

    if (*(ptr + 4096) != 2) {
      printf("shmget: expexted %d, got %d\n", 1, *(ptr + 4096));
      shmdt(ptr);
      exit(1);
    }

    shmdt(ptr);
  }
}

void
test2()
{
  int key = 2;
  int shmid = shmget(key, 4096, IPC_CREAT | 0600);

  int pid = fork();
  if (pid < 0) {
    printf("fork error\n");
    exit(1);
  }

  if (pid == 0) {
    char *ptr = shmat(shmid, 0, 0);
    if (ptr == 0) {
      printf("shmat error\n");
      exit(1);
    }
    *ptr = 1;
    exit(0);
  } else {
    int xstatus;
    wait(&xstatus);
    if (xstatus != 0) {
      printf("shmget: FAILED\n");
      exit(1);
    }

    char *ptr = shmat(shmid, 0, 0);
    shmctl(shmid);
    if (ptr == 0) {
      printf("shmat error\n");
      exit(1);
    }

    if (*ptr != 1) {
      printf("shmget: expexted %d, got %d\n", 1, *ptr);
      exit(1);
    }

    shmdt(ptr);
  }
}

void
test3()
{
  int key = 3;
  int shmid = shmget(key, 4096, IPC_CREAT | 0600);

  char *ptr1 = shmat(shmid, 0, 0);
  char *ptr2 = shmat(shmid, 0, 0);
  shmctl(shmid);

  *ptr1 = 1;
  if (*ptr2 != *ptr1) {
    printf("shmget: expected %d, got %d\n", *ptr1, *ptr2);
    exit(1);
  }

  shmdt(ptr1);
  *ptr2 = 2;
  shmdt(ptr2);
}

void
test4()
{
  int key = 4;
  int shmid = shmget(key, 4096, IPC_CREAT | 0600);

  char *ptr = shmat(shmid, 0, 0);
  if (ptr == 0) {
    printf("shmat error\n");
    exit(1);
  }
  shmctl(shmid);

  if (shmget(key, 0, 0) != -1) {
    printf("shmget: expected -1, got %d\n", shmget(key, 0, 0));
    exit(1);
  }

  *ptr = 1;
  shmdt(ptr);

  if (shmat(shmid, 0, 0) != 0) {
    printf("shmat: expected 0, got %p\n", shmat(shmid, 0, 0));
    exit(1);
  }
}

void
test5()
{
  int key = 5;

  int shmid1 = shmget(key, 4096, IPC_CREAT | 0600);
  if (shmid1 == -1) {
    printf("shmget error\n");
    exit(1);
  }
  int shmid2 = shmget(key + 1, 4096, IPC_CREAT | 0600);
  if (shmid2 == -1) {
    printf("shmget error\n");
    exit(1);
  }

  int pid = fork();
  if (pid < 0) {
    printf("fork error\n");
    exit(1);
  }

  if (pid == 0) {
    if (shmat(shmid1, 0, 0) == 0) {
      printf("shmat error\n");
      exit(1);
    }

    if (shmat(shmid2, 0, 0) == 0) {
      printf("shmat error\n");
      exit(1);
    }

    shmctl(shmid1);
    shmctl(shmid2);

    exit(0);
  } else {
    int xstatus;
    wait(&xstatus);
    if (xstatus != 0) {
      printf("shmget: FAILED\n");
      exit(1);
    }

    if (shmat(shmid1, 0, 0) != 0) {
      printf("shmat error\n");
      exit(1);
    }

    if (shmat(shmid2, 0, 0) != 0) {
      printf("shmat error\n");
      exit(1);
    }
  }
}

void
test6()
{
  int key = 6;
  int shmid = shmget(key, 4096, IPC_CREAT | 0600);

  int pid = fork();
  if (pid < 0) {
    printf("fork error\n");
    exit(1);
  }

  if (pid == 0) {
    char *ptr = shmat(shmid, 0, 0);
    if (ptr == 0) {
      printf("shmat error\n");
      exit(1);
    }
    *ptr = 1;
    shmctl(shmid);

    char *args1[] = {0};
    exec("null", args1);
    if (shmat(shmid, 0, 0) == 0) {
      printf("shmat error\n");
      exit(1);
    }

    char *args2[] = {"hello", 0};
    exec("echo", args2);
    exit(1);
  } else {
    int xstatus;
    wait(&xstatus);
    if (xstatus != 0) {
      printf("shmget: FAILED\n");
      exit(1);
    }

    if (shmat(shmid, 0, 0) != 0) {
      printf("shmat error\n");
      exit(1);
    }
  }
}

int
main(int argc, char **argv)
{
  test0();
  test1();
  test2();
  test3();
  test4();
  test5();
  test6();
  printf("ALL TEST PASSED\n");
  exit(0);
}
