# Draft upstream report: removed list nodes keep their successor

Status: draft only. Filing it against socketry/async needs Jim's go-ahead.
Nothing has been filed.

## Title

A finished task that is still referenced keeps every sibling task removed after it, with their results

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
it was removed. When the children of one parent finish roughly in creation
order, each finished task's `tail` points at the next sibling, which finishes
and is removed in turn with its own `tail` pointing at the one after it. A
finished task also keeps its result in its promise. So if an application
holds any one finished task, every sibling removed after it stays reachable
with its result, and the chain keeps growing while the parent has children.

Reproduction (`async_list_repro.rb` beside this file, async 2.46.0, Ruby
3.4.12 and 4.0.9): 1,000 children of one parent each return a 64 KiB string,
and the script keeps a reference to the first one only.

```text
$ ruby async_list_repro.rb 1000
async 2.46.0, 1000 tasks: 1000 finished tasks reachable after a full GC, 1000 on the held task's tail chain, holding 64000 KiB of results
$ ruby async_list_repro.rb 1000 --unlink
async 2.46.0, 1000 tasks: 1 finished tasks reachable after a full GC, 1 on the held task's tail chain, holding 64 KiB of results
```

In a server this happens without the application doing anything unusual.
Request handler tasks are children of a long-lived server task, and a block
created while a handler runs, such as a request task's or a response body's,
captures the handler as a local. While any such block is reachable, every
handler removed after its own stays reachable with its response. In
[connectrpc-ruby's benchmark](https://github.com/jimeh/connectrpc-ruby/issues/316)
on Falcon over HTTP/1.1, RSS rose by 159-7,231 MiB in 15 of 16 runs of
240 s with 64 KiB and 1 MiB responses, on Ruby 3.4.12 and 4.0.9. A heap
dump after a full GC found chains of up to 44,656 finished tasks holding
up to 3.2 GiB. With the change below applied, all 16 matching runs grew by
less than 50 MiB and no chain was longer than one task.

`--unlink` clears `tail` as well as `head` in `remove!`. `List#each` iterates
with an inserted `Iterator` node rather than through removed nodes' `tail`, so
removal during iteration does not appear to need the old link, and no file
in async 2.46.0's `lib` other than `list.rb` reads a node's `tail`. We have
not checked gems that use `Async::List` directly. If the link is
kept on purpose, clearing a finished task's result or its links in
`Task#finish!` would also break the chain.

---
_Written on behalf of jimeh by `claude-opus-5-5` using `Claude Code` via `T3 Code`._
