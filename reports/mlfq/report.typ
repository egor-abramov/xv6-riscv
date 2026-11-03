#set document(title: "Лабораторная работа «MLFQ»", author: "Абрамов Е. Д.")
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
    #text(size: 16pt)[*«MLFQ»*] \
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

Сейчас Xv6 планирует процессы по принципу round-robin: все процессы равны, и интерактивные, и CPU-bound процессы ждут одинаково. MLFQ (multi-level feedback queue) меняет приоритет процесса в зависимости от его поведения и улучшает отклик интерактивных задач.

Требуется заменить в Xv6 политику планирования round-robin на MLFQ.

= Предыдущие изменения

Работа выполнена поверх ветки `lab-filealloc`, в которой страничный аллокатор и файловые структуры переведены на buddy-аллокатор. Структуры процессов в этой ветке по-прежнему хранятся в статическом массиве `proc[NPROC]`.

= Анализ исходного кода

Планировщик находится в функции `scheduler` в `kernel/proc.c`. В исходной версии он в бесконечном цикле перебирает массив `proc` и запускает каждый процесс в состоянии `RUNNABLE`. Приоритетов нет, поэтому процессы получают процессор по очереди.

Процесс отдает процессор в двух случаях:

- по прерыванию таймера: `usertrap` и `kerneltrap` в `kernel/trap.c` вызывают `yield`;
- добровольно, когда засыпает в `sleep` в ожидании ввода, диска или потомка.

Счетчик тиков `ticks` увеличивается в `clockintr` на нулевом процессоре.

= Ход работы

== Идея MLFQ

Процессы распределены по `NPROCQ = 3` очередям. Очередь 0 имеет самый высокий приоритет. Планировщик всегда берет процесс из самой приоритетной непустой очереди.

Правила:

- новый процесс попадает в очередь 0;
- у процесса в очереди `i` квант равен $2^i$ тикам: 1, 2 и 4 тика;
- если процесс израсходовал весь квант, он опускается на очередь ниже;
- если процесс заснул раньше, чем истек квант, он остается в своей очереди;
- раз в `BOOST = 100` тиков все процессы поднимаются в очередь 0, чтобы процессы не голодали.

== Структуры данных

В `kernel/param.h` добавлены константы:

```c
#define NPROCQ      3
#define BOOST       100
```

В `struct proc` добавлены указатель на следующий процесс в очереди, число использованных тиков `tq` и номер очереди `qi`. Очередь описана односвязным списком со своей блокировкой:

```c
struct proc {
  ...
  struct proc *next;
  int tq;
  int qi;
};

struct proc_llist {
  struct spinlock lock;

  struct proc *head;
  struct proc *tail;
};
```

Сами очереди объявлены в `kernel/proc.c` как массив `pq[NPROCQ]`, их блокировки инициализируются в `procinit`.
== Работа с очередью

`addproc` добавляет процесс в конец очереди `pq[p->qi]`, а `deleteproc` ищет процесс в очереди и удаляет его.

```c
static void
addproc(struct proc *p)
{
  struct proc_llist *q = &pq[p->qi];

  if (q->head == 0)
    q->head = p;
  else
    q->tail->next = p;

  q->tail = p;
  q->tail->next = 0;
}
```

Процесс попадает в очередь 0 в `userinit` для первого процесса и в `kfork` для потомка, в момент перевода в `RUNNABLE`. Удаляется из очереди в `kwait`, когда родитель забирает завершившегося потомка.

== Подсчет кванта

Тик кванта засчитывается в `yield`, то есть когда процесс вытеснен по таймеру:

```c
void
yield(void)
{
  struct proc *p = myproc();
  acquire(&p->lock);
  p->state = RUNNABLE;
  p->tq++;
  sched();
  release(&p->lock);
}
```

Если процесс сам заснул в `sleep`, `yield` не вызывается и `tq` не растет. Поэтому интерактивные процессы почти не тратят квант.

Квант проверяет функция `is_time_exp`:

```c
static int
is_time_exp(struct proc *p)
{
  if (p->tq >= 1 << p->qi) {
    return 1;
  }
  return 0;
}
```

== Планировщик

Планировщик проходит очереди и запускает первый готовый процесс. Перед запуском процесс переставляется в конец очереди, поэтому процессы одной очереди выполняются по кругу. Если квант процесса истек, он вместо этого переносится в следующую очередь, а `tq` обнуляется:

```c
for (q = pq; q < &pq[NPROCQ]; q++) {
  acquire(&q->lock);

  for (p = q->head; p != 0; p = p->next) {
    acquire(&p->lock);
    if (p->state == RUNNABLE) {
      p->state = RUNNING;
      c->proc = p;

      deleteproc(p);
      if (is_time_exp(p)) {
        if (p->qi + 1 < NPROCQ) {
          p->qi++;

          acquire(&pq[p->qi].lock);
          addproc(p);
          release(&pq[p->qi].lock);
        } else
          addproc(p);
        p->tq = 0;
      } else
        addproc(p);

      release(&q->lock);
      swtch(&c->context, &p->context);
      ...
      found = 1;
      release(&p->lock);
      break;
    }
    release(&p->lock);
  }
  if (found == 0)
    release(&q->lock);
  else
    break;
}
```

== Boost

Каждые `BOOST` тиков `clockintr` вызывает `boost`. Вызов делается уже после отпускания `tickslock`, чтобы не держать ее вместе с блокировками очередей:

```c
if (cpuid() == 0) {
  acquire(&tickslock);
  ticks++;
  if (ticks % BOOST == 0) {
    doboost = 1;
  }
  wakeup(&ticks);
  release(&tickslock);

  if (doboost)
    boost();
}
```

`boost` захватывает очереди по порядку, обнуляет `qi` и `tq` у всех процессов и приклеивает очереди 1 и 2 в конец очереди 0.

== Удаление процесса в wait

В `kwait` перед проверкой потомка нужно захватить блокировку очереди, в которой он лежит. Но номер очереди `pp->qi` может поменять планировщик на другом процессоре, пока мы ждем блокировку. Поэтому после захвата номер проверяется еще раз, и если он изменился, блокировка отпускается и попытка повторяется:

```c
int pqi = pp->qi;
for (;;) {
  acquire(&pq[pqi].lock);
  if (pp->qi == pqi)
    break;
  release(&pq[pqi].lock);
  pqi = pp->qi;
}
```

Если потомок оказался зомби, он удаляется из очереди через `deleteproc` и освобождается через `freeproc`.

= Тестирование

== Распределение по очередям

В фоне была запущена программа `grind`, после чего нажато `Ctrl-P`. Третья колонка показывает номер очереди:

```
$ grind &
$
1 sleep  0 init
2 sleep  0 sh
5 sleep  1 grind
4 sleep  0 grind
6 sleep  2 grind
7 run    2 grind
```

Процессы `init` и `sh` почти все время спят и остаются в очереди 0. Рабочие процессы `grind`, которые постоянно выполняются, опустились в очереди 1 и 2.

== Стандартные тесты

Был запущен стандартный набор тестов Xv6:

```
$ usertests
usertests starting
...
usertests slow tests starting
ALL TESTS PASSED
```

= Вывод

В ходе лабораторной работы я заменил в Xv6 планировщик round-robin на MLFQ с тремя очередями. Квант в очереди `i` равен $2^i$ тикам, процесс, израсходовавший квант, опускается на очередь ниже, а раз в 100 тиков все процессы поднимаются в очередь 0. В результате интерактивные процессы остаются в приоритетной очереди и быстрее получают процессор, а CPU-bound процессы не голодают благодаря boost.

Изменения находятся в файлах `kernel/proc.c`, `kernel/proc.h`, `kernel/trap.c`, `kernel/defs.h` и `kernel/param.h`.
