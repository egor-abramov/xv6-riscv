#set document(title: "Лабораторная работа «Copy-on-write Fork»", author: "Абрамов Е. Д.")
#set page(paper: "a4", margin: (left: 30mm, right: 15mm, top: 20mm, bottom: 20mm))
#set text(font: "Liberation Serif", size: 14pt, lang: "ru")
#set par(justify: true, first-line-indent: (amount: 1.25cm, all: true), leading: 0.8em)
#show raw: set text(font: "DejaVu Sans Mono", size: 10pt)
#show raw.where(block: true): it => block(
  width: 100%,
  inset: 8pt,
  stroke: 0.5pt + gray,
  it,
)
#show heading: set text(size: 14pt)
#show heading: it => block(above: 1.4em, below: 0.9em, it)
#set heading(numbering: "1.")

#page(numbering: none)[
  #set par(first-line-indent: 0pt, justify: false)
  #align(center)[
    Федеральное государственное автономное образовательное учреждение высшего образования \
    «Национальный исследовательский университет ИТМО»

    #v(0.5em)
    Факультет программной инженерии и компьютерной техники
  ]

  #v(1fr)

  #align(center)[
    #text(size: 16pt)[*Лабораторная работа*] \
    #text(size: 16pt)[*«Copy-on-write Fork»*] \
    #v(0.3em)
    по дисциплине «Операционные системы»
  ]

  #v(1fr)

  #align(right)[
    #block(width: 8cm)[
      #align(left)[
        Выполнил: \
        студент группы P3319 \
        Абрамов Егор Денисович

        #v(0.5em)
        Преподаватель: Бойко Владислав Алексеевич
      ]
    ]
  ]

  #v(1fr)

  #align(center)[Санкт-Петербург \ 2026]
]

#set page(numbering: "1")
#counter(page).update(2)

= Задание

Реализовать в Xv6 копирование при записи для системного вызова `fork`.
После создания дочернего процесса его таблица страниц должна ссылаться на те же физические страницы, что и таблица родителя.
При первой записи в общую страницу процесс получает отдельную копию.

Физическая страница должна освобождаться после удаления последней ссылки на неё.
Механизм должен работать и при записи из ядра в память процесса через `copyout`.
Для проверки использованы `cowtest` и `usertests`.

= Анализ исходного кода

Системный вызов `fork` приводит к вызову `kfork` в `kernel/proc.c`.
После создания процесса `kfork` вызывает `uvmcopy` из `kernel/vm.c`.
Исходная реализация проходит по отображённым страницам родителя, для каждой страницы она выделяет память через `kalloc`, копирует через `memmove` и создаёт отображение в таблице потомка через `mappages`.
При освобождении адресного пространства `uvmunmap` возвращает пользовательские страницы аллокатору.

= Ход работы

== Общие страницы после fork

При `fork` функция `uvmcopy` отображает в таблицу потомка те же физические страницы, которые использует родитель.
Теперь оба процесса могут читать общие страницы,.

Для страниц с правом записи `uvmcopy` сбрасывает `PTE_W` и ставит `PTE_B`.
По этой метке ядро определяет, можно ли восстановить право записи при обработке COW.
После каждого успешного отображения страницы в таблицу потомка `uvmcopy` увеличивает её счётчик ссылок.

```c
flags = PTE_FLAGS(*pte);
if (flags & PTE_W)
  flags |= PTE_B;
flags &= ~PTE_W;

*pte = PA2PTE(pa) | flags;
if (mappages(new, i, PGSIZE, pa, flags) != 0)
  goto err;
page_links_inc(pa);
```

== Учёт ссылок

Счётчики ссылок хранятся в массиве `page_links` в `kernel/kalloc.c`.
`kalloc` выдаёт страницу со счётчиком 1, а `page_links_inc` учитывает дополнительную ссылку при `fork`.

```c
acquire(&kmem.lock);
r = kmem.freelist;
if (r) {
  page_links[page_links_idx((uint64)r)]++;
  kmem.freelist = r->next;
}
release(&kmem.lock);
```

При снятии пользовательского отображения `uvmunmap` вызывает `kfree`.
Эта функция уменьшает счётчик и возвращает страницу в список свободных при переходе к нулю.

```c
int lcnt = 0;
acquire(&kmem.lock);
page_links[page_links_idx((uint64)pa)]--;
lcnt = page_links_get((uint64)pa);
release(&kmem.lock);

if (lcnt == 0) {
  // Fill with junk to catch dangling refs.
  memset(pa, 1, PGSIZE);

  r = (struct run *)pa;

  acquire(&kmem.lock);
  r->next = kmem.freelist;
  kmem.freelist = r;
  release(&kmem.lock);
}
```

== Обработка отказа страницы

При отказе записи мы попадаем в `usertrap` в `kernel/trap.c`.
Тут вызывается функция `copy_on_write`.

#block(breakable: false)[
```c
} else if (r_scause() == 15 || r_scause() == 13) {
  uint64 va = PGROUNDDOWN(r_stval());

  if (copy_on_write(p->pagetable, va) == -1)
    goto err;
}
```
]

При одной ссылке функция выставляет `PTE_W` в существующей записи.
При нескольких ссылках она выделяет новую страницу, копирует байты и обновляет отображение.
Затем она снимает ссылку на старую страницу через `kfree`.

```c
uint64 pa = PTE2PA(*pte);
if (page_links_get(pa) == 1)
  *pte |= PTE_W;
else {
  char *mem = kalloc();
  if (mem == 0)
    return -1;

  uint flags = PTE_FLAGS(*pte);
  flags |= PTE_W;
  *pte &= ~PTE_V;

  memmove(mem, (void *)pa, PGSIZE);
  if (mappages(pagetable, va, PGSIZE, (uint64)mem, flags)) {
    kfree(mem);
    return -1;
  }
  kfree((void *)pa);
}
```

== Запись из ядра

`copyout` записывает данные по физическому адресу и проверяет права пользовательского отображения перед копированием.
Если `PTE_W` сброшен, функция вызывает `copy_on_write`.
После обработки она заново извлекает физический адрес из записи таблицы страниц и копирует данные в страницу получателя.

#block(breakable: false)[
```c
pte = walk(pagetable, va0, 0);
// forbid copyout over read-only user text pages.
if ((*pte & PTE_W) == 0) {
  if (copy_on_write(pagetable, va0) == -1)
    return -1;
  pa0 = PTE2PA(*pte);
}

n = PGSIZE - (dstva - va0);
if (n > len)
  n = len;
memmove((void *)(pa0 + (dstva - va0)), src, n);
```
]

= Тестирование

```
$ cowtest
simple: ok
simple: ok
three: ok
three: ok
three: ok
file: ok
ALL COW TESTS PASSED
```

```
$ usertests
...
ALL TESTS PASSED
```

= Вывод

В ходе лабораторной работы реализованы общие отображения страниц после `fork`, копирование при пользовательской записи и обработка COW в `copyout`.
Учёт ссылок в аллокаторе позволяет освобождать физическую страницу после снятия последней ссылки. `cowtest` подтвердил работу `fork` при занятой большей части физической памяти, изоляцию при записи из нескольких процессов и копирование при записи из ядра в буфер получателя.

Изменения реализации находятся в `kernel/kalloc.c`, `kernel/vm.c`, `kernel/trap.c`, `kernel/riscv.h` и `kernel/defs.h`.
