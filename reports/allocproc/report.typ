#set document(title: "Лабораторная работа «Аллокатор RAM для структур процессов»", author: "Абрамов Е. Д.")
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
    #text(size: 16pt)[*«Аллокатор RAM для структур процессов»*] \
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
        Преподаватель: Бойко Владислав Алексеевич\
      ]
    ]
  ]

  #v(1fr)

  #align(center)[Санкт-Петербург \ 2026]
]

#set page(numbering: "1")
#counter(page).update(2)

= Задание

Сейчас структуры процессов в Xv6 хранятся в статическом массиве фиксированного размера `proc[NPROC]`. Память под все `NPROC` структур и их стеки ядра резервируется при загрузке, даже если процессов почти нет.

Требуется применить buddy-аллокатор для структур процессов, аналогично тому, как это было сделано для файловых структур в предыдущей части, и убедиться, что `usertests` проходят.

= Предыдущие изменения

Работа выполнена поверх ветки `lab-filealloc`, в которой:

- страничный аллокатор `kernel/kalloc.c` переведен на buddy-аллокатор (`bd_init`, `bd_malloc`, `bd_free`);
- файловые структуры в `kernel/file.c` выделяются через `bd_malloc` вместо статического массива `ftable`;
- в `kernel/buddy.c` применена оптимизация с одним xor-битом на пару блоков вместо флага `alloc` для каждого блока.

= Анализ исходного кода

Работа с процессами находится в `kernel/proc.c`. В исходной версии:

- `procinit` проходит по массиву `proc`, инициализирует блокировки и записывает в `p->kstack` адрес `KSTACK(i)`;
- `proc_mapstacks`, вызываемая из `kvmmake` (`kernel/vm.c`), заранее выделяет и отображает в таблицу страниц ядра по странице стека на каждый слот массива;
- `allocproc` ищет в массиве слот в состоянии `UNUSED`, а `freeproc` возвращает его в это состояние;
- `wait`, `wakeup`, `kill`, `reparent`, `scheduler` и `procdump` перебирают весь массив `proc`.

= Ход работы

== Список процессов

Вместо массива процессы хранятся в двусвязном списке. В `struct proc` добавлены поля `prev` и `next`, а в `kernel/proc.h` описана структура списка:

```c
struct proclist {
  struct spinlock lock;

  struct proc *head;
  struct proc *tail;

  int cnt;
};
```

Процесс добавляется в конец списка.

Ограничение на число процессов пришлось оставить из-за теста `forktest`: он делает 1000 `fork`, не дожидаясь потомков, и ожидает, что какой-то из вызовов вернет ошибку. Без лимита 1000 процессов-зомби помещаются в память, и тест падает. Но теперь `NPROC` - это просто число, память под процессы заранее не резервируется, поэтому лимит увеличен с 64 до 512.

```c
static int
addproc(struct proc *p)
{
  acquire(&proclist.lock);

  if (proclist.cnt == NPROC) {
    release(&proclist.lock);
    return -1;
  }
  p->pid = nextpid++;
  proclist.cnt++;

  if (proclist.head == 0) {
    proclist.head = p;
  } else {
    p->prev = proclist.tail;
    proclist.tail->next = p;
  }

  proclist.tail = p;

  release(&proclist.lock);
  return 0;
}
```

Удаление `deleteproc` вызывается при уже захваченной `proclist.lock`.

```c
static void
deleteproc(struct proc *p)
{
  proclist.cnt--;
  if (p == proclist.head) {
    proclist.head = proclist.head->next;
    if (proclist.head == 0)
      proclist.tail = 0;
    else
      proclist.head->prev = 0;
  } else if (p == proclist.tail) {
    proclist.tail = proclist.tail->prev;
    proclist.tail->next = 0;
  }
  else {
    p->next->prev = p->prev;
    p->prev->next = p->next;
  }
}
```

Список сделан двусвязным именно ради удаления за константу. По памяти это ничего не стоит, так как `proc` занимает меньше 512 байт и с полем `prev`, а buddy-аллокатор выделяет блок размером в степень двойки, то есть 512 байт.

== Выделение и освобождение процесса

`allocproc` теперь выделяет структуру через `bd_malloc`:

```c
static struct proc *
allocproc(void)
{
  struct proc *p = bd_malloc(sizeof(struct proc));

  if (!p)
    return 0;

  memset(p, 0, sizeof(struct proc));

  initlock(&p->lock, "proc");
  acquire(&p->lock);

  p->state = USED;

  void *sp = kalloc();
  if (sp == 0) {
    release(&p->lock);
    bd_free(p);
    return 0;
  }
  p->kstack = (uint64)sp;
  ...
  if (addproc(p) == -1) {
    dropproc(p);
    return 0;
  }

  return p;
}
```

Стек выделяется через `kalloc` вместе с процессом. Процесс добавляется в список только в самом конце, когда все ресурсы уже выделены. Поэтому при ошибке на промежуточном шаге его не нужно удалять из списка.

== Освобождение в wait и fork

Освобождение процесса происходит в `kwait`, когда родитель забирает завершившегося потомка. Процесс удаляется из списка под `proclist.lock`, а освобождение памяти выполняется уже после отпускания всех блокировок:

```c
pp->parent = 0;

deleteproc(pp);
release(&pp->lock);
release(&proclist.lock);
release(&wait_lock);

freeproc(pp);
bd_free(pp);
return pid;
```

После `deleteproc` на процесс больше никто не ссылается: его нет в списке, а родитель сбросил указатель. Поэтому освобождать его без блокировок безопасно.

== Перебор процессов

Во всех функциях, которые раньше перебирали массив, цикл заменен на проход по списку под `proclist.lock`:

```c
acquire(&proclist.lock);
for (p = proclist.head; p != 0; p = p->next) {
  ...
}
release(&proclist.lock);
```

== Планировщик

В исходной версии планировщик в цикле перебирает массив `proc` и запускает первый найденный процесс в состоянии `RUNNABLE`. Когда процесс отдает процессор, перебор продолжается со следующего элемента массива. Так все процессы запускаются по очереди.

Со списком так сделать не получается. Чтобы безопасно ходить по списку, нужно держать `proclist.lock`, но во время `swtch` ее нужно отпустить. Запущенный процесс сам может вызвать `fork`, `exit` или `wakeup`, а они захватывают `proclist.lock`. Если планировщик не отпустит ее перед переключением, процесс попытается захватить блокировку, которую держит этот же процессор, и система зависнет.

Но пока блокировка отпущена, список может измениться: другой процессор может удалить из него процесс, на который указывает `p->next`, и освободить его память. Поэтому после возврата из `swtch` продолжать перебор с `p->next` нельзя, его нужно начинать заново с головы списка.

Если просто начинать каждый раз с головы, планировщик всегда будет запускать первый готовый процесс в списке, а остальные не получат процессорного времени. Чтобы этого не было, планировщик запоминает pid последнего запущенного процесса в переменной `prev_pid` и при следующем проходе пропускает все процессы с pid не больше него. Список упорядочен по pid, поэтому `prev_pid` работает как позиция в списке, с которой нужно продолжить:

```c
acquire(&proclist.lock);
for (p = proclist.head; p != 0; p = p->next) {
  if (p->pid <= prev_pid)
    continue;

  acquire(&p->lock);
  if (p->state == RUNNABLE) {
    p->state = RUNNING;
    c->proc = p;

    prev_pid = p->pid;
    release(&proclist.lock);
    swtch(&c->context, &p->context);

    c->proc = 0;
    found = 1;
    release(&p->lock);
    break;
  }
  release(&p->lock);
}
if (found == 0) {
  release(&proclist.lock);
  if (prev_pid == -1)
    asm volatile("wfi");
  prev_pid = -1;
}
```

Если после `prev_pid` готовых процессов не нашлось, есть два случая:

- `prev_pid != -1`: проверена только часть списка после `prev_pid`. Процессы в начале списка еще могут быть готовы, поэтому `prev_pid` сбрасывается в `-1`, и на следующей итерации список проверяется целиком;
- `prev_pid == -1`: проверен весь список, и запускать нечего.

= Тестирование

== Тест аллокатора

Тесты на аллокаицю

```
$ alloctest
filetest: start
filetest: OK
memtest: start
memtest: OK
```

== Стандартные тесты

Был запущен стандартный набор тестов Xv6:

```
$ usertests
usertests starting
...
ALL TESTS PASSED
```

= Вывод

В ходе лабораторной работы я перевел структуры процессов Xv6 со статического массива на динамическое выделение через buddy-аллокатор. Процессы хранятся в связном списке, стек ядра выделяется вместе с процессом, а память под структуру освобождается, когда родитель забирает завершившийся процесс. Планировщик и все функции, перебиравшие массив процессов, переписаны под работу со списком.

Изменения находятся в файлах `kernel/proc.c`, `kernel/proc.h`, `kernel/vm.c`, `kernel/defs.h` и `kernel/param.h`.
