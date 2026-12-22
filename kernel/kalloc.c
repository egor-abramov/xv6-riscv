// Physical memory allocator, for user processes,
// kernel stacks, page-table pages,
// and pipe buffers. Allocates whole 4096-byte pages.

#include "types.h"
#include "param.h"
#include "memlayout.h"
#include "spinlock.h"
#include "riscv.h"
#include "defs.h"

extern char end[]; // first address after kernel.
                   // defined by kernel.ld.

static struct spinlock page_links_lock;
static int page_links[(PHYSTOP - KERNBASE) / PGSIZE];

static int
page_links_idx(uint64 pa)
{
  return (pa - KERNBASE) / PGSIZE;
}

int
page_links_get(uint64 pa)
{
  acquire(&page_links_lock);
  int count = page_links[page_links_idx(pa)];
  release(&page_links_lock);
  return count;
}

void
page_links_inc(uint64 pa)
{
  acquire(&page_links_lock);
  page_links[page_links_idx(pa)]++;
  release(&page_links_lock);
}

void
page_links_dec(uint64 pa)
{
  acquire(&page_links_lock);
  page_links[page_links_idx(pa)]--;
  release(&page_links_lock);
}

void
kinit()
{
  initlock(&page_links_lock, "page_links");
  bd_init((void *)PGROUNDUP((uint64)end), (void *)PHYSTOP);
}

// Free a page allocated by kalloc() after its last reference is removed.
void
kfree(void *pa)
{
  if (((uint64)pa % PGSIZE) != 0 || (char *)pa < end || (uint64)pa >= PHYSTOP)
    panic("kfree");

  acquire(&page_links_lock);
  int *count = &page_links[page_links_idx((uint64)pa)];
  if (*count < 1)
    panic("kfree refcount");
  int lcnt = --*count;
  release(&page_links_lock);

  if (lcnt == 0) {
    memset(pa, 1, PGSIZE);
    bd_free(pa);
  }
}

// Allocate one 4096-byte page of physical memory.
// Returns a pointer that the kernel can use.
// Returns 0 if the memory cannot be allocated.
void *
kalloc(void)
{
  void *p = bd_malloc(PGSIZE);
  if (p) {
    acquire(&page_links_lock);
    page_links[page_links_idx((uint64)p)] = 1;
    release(&page_links_lock);
    memset(p, 5, PGSIZE);
  }
  return p;
}
