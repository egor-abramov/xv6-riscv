#include "types.h"
#include "param.h"
#include "spinlock.h"
#include "riscv.h"
#include "defs.h"
#include "memlayout.h"
#include "proc.h"

struct shme {
  int shmid;
  int key;
  int used;
  int to_delete;
  uint64 nprocs;
  uint64 sz;
  uint64 npages;
  uint64 pgs[SHMMAX];
};

struct shm_table {
  struct spinlock lock;
  int cur_shmid;
  struct shme ent[SHMSEG];
};

static struct shm_table shm_table;

void
shminit(void)
{
  initlock(&shm_table.lock, "table_lock");
}

static struct shme *
find_segment(int shmid)
{
  for (int i = 0; i < SHMSEG; i++) {
    struct shme *shm = &shm_table.ent[i];
    if (shm->shmid == shmid && shm->used) {
      return &shm_table.ent[i];
    }
  }
  return 0;
}

int
shmget(int key, uint64 sz, int perm)
{
  int idx = -1;
  acquire(&shm_table.lock);
  for (int i = 0; i < SHMSEG; i++) {
    if (idx == -1 && !shm_table.ent[i].used)
      idx = i;

    if (shm_table.ent[i].key == key && shm_table.ent[i].used &&
        !shm_table.ent[i].to_delete) {
      idx = i;
      break;
    }
  }
  if (idx == -1)
    goto fail;

  int shmid;
  struct shme *shm = &shm_table.ent[idx];
  if (perm & IPC_CREAT) {
    if (shm->used) {
      if (sz > shm->sz)
        goto fail;
      shmid = shm->shmid;
    } else {
      uint64 npgs = sz / PGSIZE;
      if (sz % PGSIZE) {
        npgs++;
      }
      if (npgs > SHMMAX || npgs == 0)
        goto fail;

      for (int i = 0; i < npgs; i++) {
        void *pt = kalloc();
        if (pt == 0) {
          for (int j = 0; j < i; j++) {
            kfree((void *)shm->pgs[j]);
          }
          goto fail;
        }
        memset(pt, 0, PGSIZE);
        shm->pgs[i] = (uint64)pt;
      }
      shm->used = 1;
      shm->shmid = shm_table.cur_shmid++;
      shm->sz = sz;
      shm->key = key;
      shm->npages = npgs;
      shm->to_delete = 0;
      shmid = shm->shmid;
    }
  } else {
    if (!shm->used)
      goto fail;

    if (sz > shm->sz)
      goto fail;
    shmid = shm->shmid;
  }

  release(&shm_table.lock);
  return shmid;

fail:
  release(&shm_table.lock);
  return -1;
}

void *
shmat(int shmid, void *shmaddr, int shmflg)
{
  acquire(&shm_table.lock);
  struct shme *shm = find_segment(shmid);
  if (shm == 0) {
    release(&shm_table.lock);
    return 0;
  }

  struct proc *p = myproc();
  pagetable_t pagetable = p->pagetable;

  uint64 base = SHARED;
  uint64 end = SHARED;
  int found = 0;
  for (; end < TRAPFRAME; end += PGSIZE) {
    if (ismapped(pagetable, end)) {
      base = end + PGSIZE;
    } else {
      if ((end - base) / PGSIZE + 1 == shm->npages) {
        found = 1;
        break;
      }
    }
  }
  if (!found) {
    release(&shm_table.lock);
    return 0;
  }

  if (p->attachment_cnt == SHMMAX) {
    release(&shm_table.lock);
    return 0;
  }
  for (int i = 0; i < shm->npages; i++) {
    if (mappages(pagetable, base + i * PGSIZE, PGSIZE, shm->pgs[i],
                 PTE_U | PTE_R | PTE_W | PTE_S) < 0) {
      uvmunmap(pagetable, base, i, 0);
      release(&shm_table.lock);
      return 0;
    }
  }
  shm->nprocs++;
  release(&shm_table.lock);

  p->attachments[p->attachment_cnt++] = (struct shm_attachment){shmid, base};
  return (void *)base;
}

void
shmdt(void *ptr)
{
  struct proc *p = myproc();
  if (p == 0)
    return;

  int shmid = -1;
  int shm_idx = -1;
  for (int i = 0; i < p->attachment_cnt; i++) {
    struct shm_attachment *at = &p->attachments[i];
    if (at->va == (uint64)ptr) {
      shmid = at->shmid;
      shm_idx = i;
    }
  }
  if (shmid == -1)
    return;

  struct shme *shm = find_segment(shmid);
  if (shm == 0)
    return;

  uvmunmap(p->pagetable, (uint64)ptr, shm->npages, 0);

  acquire(&shm_table.lock);
  shm->nprocs--;
  if (shm->to_delete && shm->nprocs == 0) {
    shm->used = 0;
    for (int i = 0; i < shm->npages; i++) {
      kfree((void *)shm->pgs[i]);
    }
  }
  release(&shm_table.lock);

  for (int i = shm_idx + 1; i < p->attachment_cnt; i++) {
    p->attachments[i - 1] = p->attachments[i];
  }
  p->attachment_cnt--;
}

void
shmctl(int shmid)
{
  acquire(&shm_table.lock);
  struct shme *shm = find_segment(shmid);
  if (shm == 0) {
    release(&shm_table.lock);
    return;
  }

  shm->to_delete = 1;
  if (shm->nprocs != 0) {
    release(&shm_table.lock);
    return;
  }
  shm->used = 0;
  for (int i = 0; i < shm->npages; i++) {
    kfree((void *)shm->pgs[i]);
  }
  release(&shm_table.lock);
}

int
shm_inherit(struct proc *parent, struct proc *child)
{
  for (int i = 0; i < parent->attachment_cnt; i++) {
    struct shm_attachment *at = &parent->attachments[i];
    struct shme *shm = find_segment(at->shmid);
    if (shm == 0)
      goto fail;

    for (int j = 0; j < shm->npages; j++) {
      pte_t *pte = walk(parent->pagetable, at->va + j * PGSIZE, 0);
      if (pte == 0 || (*pte & PTE_V) == 0) {
        uvmunmap(child->pagetable, at->va, j, 0);
        goto fail;
      }

      if (mappages(child->pagetable, at->va + j * PGSIZE, PGSIZE, shm->pgs[j],
                   PTE_FLAGS(*pte) | PTE_S) == -1) {
        uvmunmap(child->pagetable, at->va, j, 0);
        goto fail;
      }
    }
    acquire(&shm_table.lock);
    shm->nprocs++;
    release(&shm_table.lock);
    child->attachments[child->attachment_cnt++] = *at;
  }
  return 0;

fail:
  for (int k = 0; k < child->attachment_cnt; k++) {
    struct shm_attachment *atc = &child->attachments[k];
    struct shme *shmc = find_segment(atc->shmid);
    uvmunmap(child->pagetable, atc->va, shmc->npages, 0);
    acquire(&shm_table.lock);
    shmc->nprocs--;
    release(&shm_table.lock);
  }
  child->attachment_cnt = 0;
  return -1;
}
