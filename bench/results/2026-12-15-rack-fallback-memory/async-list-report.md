# Draft upstream report: removed list nodes keep their successor

Status: draft only. Filing it against socketry/async needs Jim's go-ahead.
Nothing has been filed.

## Title

A removed task keeps its successor sibling alive, so one held finished task can keep many later siblings and their results

## Body

`Async::List#remove!` clears the removed node's `head` but not its `tail`
(`lib/async/list.rb`, async 2.46.0):

```ruby
private def remove!(node)
  node.head.tail = node.tail
  node.tail.head = node.head

  # This marks the node as being removed, and causes remove to fail if called a 2nd time.
  node.head = nil
  # node.tail = nil

  return removed(node)
end
```

A removed node therefore keeps a reference to whichever node followed it when
it was removed, and that node, once removed, keeps its own successor. A
finished task also keeps its result in its promise. So if an application
holds a finished task, the chain of successors from it stays reachable with
their results. When the children of one parent finish in creation order,
that chain is every sibling removed after the held task, and it keeps
growing while the parent has children. Siblings that finish out of order
drop out of it: holding the first of 1,000 tasks keeps 1,000 when they
finish in creation order, 4 in one shuffled order and 1 in reverse order.

Reproduction (`async_list_repro.rb`, attached; async 2.46.0, Ruby 3.4.12
and 4.0.9): 1,000 children of one parent finish in creation order, each
returning a 64 KiB string, and the script keeps a reference to the first
one only.

```text
$ ruby async_list_repro.rb 1000
async 2.46.0, 1000 tasks: 1000 finished tasks reachable after a full GC, 1000 on the held task's tail chain, holding 64000 KiB of results
$ ruby async_list_repro.rb 1000 --unlink
async 2.46.0, 1000 tasks: 1 finished tasks reachable after a full GC, 1 on the held task's tail chain, holding 64 KiB of results
```

We hit this in a server. connectrpc-ruby runs each request handler as a
child of one long-lived session task, so handlers are siblings that mostly
finish in order, and a block created while a handler runs (a request
task's, for example) captures the handler as a local. While such a block is
reachable, the handler's successor at removal stays reachable, and that
task's successor, and so on, with their responses. We have not checked
whether async-http or Falcon parent their
own request tasks the same way. In
[connectrpc-ruby's benchmark](https://github.com/jimeh/connectrpc-ruby/issues/316)
on Falcon over HTTP/1.1, RSS rose by 159-7,231 MiB in 15 of 16 runs of
240 s with 64 KiB and 1 MiB responses, on Ruby 3.4.12 and 4.0.9. One heap
dump taken after a full GC held a 44,656-task chain, in a heap of 3.2 GiB.
With the change below applied, all 16 matching runs grew by less than
50 MiB and no chain was longer than one task.

`--unlink` clears `tail` as well as `head` in `remove!`. `List#each` iterates
with an inserted `Iterator` node rather than through removed nodes' `tail`, so
removal during iteration does not appear to need the old link, and no file
in async 2.46.0's `lib` other than `list.rb` reads a node's `tail`. We have
not checked gems that use `Async::List` directly. The change clears the
link only after the node is out of the list. Clearing a finished task's
result instead would break `Task#wait` and leave the links, and clearing
links when a task finishes would be unsafe while its children keep it in
its parent's list.

---
_Written on behalf of jimeh by `claude-opus-5-5` using `Claude Code` via `T3 Code`._
