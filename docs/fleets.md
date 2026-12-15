# Pushing messages to many servers

A central service often has to push messages to hundreds of separate servers,
such as appliances, agents or edge nodes. This guide describes the two ways to
do that with ConnectRPC for Ruby, what decides between them, the settings that
matter at that scale and what your application has to add. It calls each
receiving server an appliance.

- **Direct calls.** The central service is a client of every appliance and
  makes one unary call to each.
- **Held streams.** Each appliance opens one server-streaming call to the
  central service and keeps it open. The service pushes messages down it.

The figures below come from one benchmark of both designs with up to 1,000
appliances (see [Measured figures](#measured-figures)). It ran on one machine
over loopback, so it shows the cost of the software and leaves out the network.

## Choosing a design

Start with the network, because it can settle the question:

| Your situation | Design |
| --- | --- |
| The service cannot open connections to the appliances: they sit behind NAT, a firewall or a dynamic address | Held streams. The appliance makes the connection, so it only needs outbound access. |
| The appliances may not reach the service, or may hold no standing connection | Direct calls |
| Both directions work | Either; the rest of this section separates them |

When both work, these differences decide:

- **Who runs a server.** With direct calls every appliance runs a server with
  an address, a certificate and an open port that the service must know and
  you must protect. With held streams only the service has those, and the
  appliances are clients.
- **What tells you that a message arrived.** A direct call returns the
  appliance's answer or an error, per message. A stream only accepts the
  message for sending, so an acknowledgement is a separate call you define.
- **What an offline appliance looks like.** A direct call to it fails or runs
  into its deadline, and occupies a thread until then. A held stream that is
  gone is known before you push, and the appliance comes back on its own.
- **What the service has to run.** Direct calls work from any Ruby process,
  including Puma and Sidekiq. Held streams need a process that runs the Async
  `Host` or Falcon and holds one open stream per appliance.
- **How often you push.** A few messages a day can open a connection per call
  and leave nothing running in between. A steady flow benefits from
  connections that stay open, in either design.

A service can use both, for example held streams for appliances behind NAT and
direct calls for the rest, with the same message IDs.

## Direct calls

[`examples/push/direct_sender.rb`](../examples/push/direct_sender.rb) sends one
command to every URL it is given, from a fixed number of threads that share one
connectrpc-hyper `Transport`:

```ruby
workers = Array.new([threads, clients.size].min) do
  Thread.new do
    while (url, client = work.pop)
      begin
        # The deadline covers the whole call, so a stuck appliance cannot hold a
        # thread for longer.
        client.deliver(command, timeout: timeout)
        $stdout.write("ok      #{url}\n") # One write keeps lines whole.
      rescue ConnectRPC::Error => e
        failed << url
        $stdout.write("failed  #{url} (#{e.code}: #{e.message})\n")
      end
    end
  end
end
```

Run it against two appliances on your machine. The `example:push` tasks need
the Async and hyper bundles, which `mise run async:setup` and
`mise run hyper:setup` install:

```sh
# Terminals 1 and 2
PORT=8081 mise run example:push -- direct-appliance
PORT=8082 mise run example:push -- direct-appliance

# Terminal 3
mise run example:push -- direct "reload config" http://127.0.0.1:8081 http://127.0.0.1:8082
```

Stop one appliance and send again to see the sender name it, with the command
to repeat under the same ID.

### Connections

One `Transport` serves every appliance. It pools by origin, so the default
`connections: :pooled` keeps one HTTP/2 connection per appliance and sends every
call to that appliance over it. `connections: :per_call` opens a connection for
each call and closes it afterwards, which leaves nothing open between pushes
and costs a TLS handshake each time. Async's
[`PerCallTransport`](../gems/connectrpc-async/README.md#one-off-calls) does the
same without a Rust extension.

The pool belongs to one process. With eight Puma or Sidekiq processes that all
push, each appliance can have eight connections. Send from one process, or use
`:per_call`, when that matters.

Each open connection costs the sender one file descriptor and, in the runs,
about 43 kB of memory. On loopback, a broadcast to 1,000 appliances over open
connections took about 143 ms, and with a new connection for each call about
370 ms. On a network each new connection also waits for its handshake's round
trips.

### Threads and deadlines

A healthy appliance on a fast network answers in a few milliseconds, so a
handful of threads is enough. On a real network each call waits for a round
trip, and the threads decide how many wait at the same time: expect about
`appliances / threads * round trip` on top of the figures below.

Appliances that do not answer need more threads than healthy ones. Each call to
one holds its thread until the deadline, or until `connect_timeout` when that
is shorter and the dial gets no answer. A broadcast then takes about
`ceil(unanswering appliances / threads)` times that wait. A call that joins a
dial another call started can end sooner. In the runs, 50 silent appliances
among 1,000 and a 1 s deadline made a broadcast take 7.1 s with 8 threads,
2.1 s with 32 and 1.2 s with 64. Set a short deadline, use enough
threads, and stop calling an appliance that has failed several times until it
recovers. A refused connection fails at once and costs almost nothing.

The transport has no backoff: after a failed dial, or once a connection has
closed, the next call dials again. A pooled dial is shared by the calls to that
origin and outlives their deadlines, so calls to one dead appliance do not pile
up connections, and it ends at `connect_timeout`.

An appliance that vanishes while its connection is open, because it lost power
or its network, is a different case. A call that reaches its deadline ends only
itself, and the pooled connection stays. Later calls go out on it and fail the
same way, until a keepalive PING goes unanswered, the other side closes it or
TCP gives up, which can take many minutes. A process that keeps a pool between
pushes should therefore use `:per_call`, or set
[`keepalive:`](../gems/connectrpc-hyper/README.md#keepalive) with
`permit_without_calls: true`. Keepalive then closes a dead connection after
`time` plus `timeout`, even between pushes. The next push dials a new one, so
its deadline has to leave room for that.

The runs with faulty servers cover servers that refuse a connection or never
answer the dial. They do not cover this case.

### Settings

| Setting | Default | In the runs | What to consider |
| --- | --- | --- | --- |
| call `timeout:` | 30 s | 30 s; 1 s with faulty servers | It bounds how long an unanswering appliance holds a thread, so choose the shortest that a healthy appliance meets. |
| `connect_timeout` | 10 s | 10 s | Ends a dial that gets no answer. Set it below the call's deadline to free the thread sooner and to learn that connecting was the problem, as the example does. |
| `idle_timeout` | 1,800 s | 1,800 s | How long an unused pooled connection stays open on your side. The shorter of both sides wins: the Async `Host` and Falcon close an idle connection after 60 s by default, and other servers have their own limit. Raise both, or expect the next push to open new connections. |
| `keepalive` | off | off, and 10 s in one idle group | Set it for a pool that lives between pushes, as described above. Without `permit_without_calls: true` it sends no PING while no call is running, so the first push after an appliance vanished still fails. Choose an interval the appliance's server allows: the Async `Host` accepts a PING every 5 s, grpc-go by default one every 5 minutes and none without calls. |
| open files | 1,024 in many shells | 1,048,576 | One descriptor per pooled connection in the service's process. Check `ulimit -n` or systemd's `LimitNOFILE`. |

## Held streams

The service runs [`examples/push/stream_hub.rb`](../examples/push/stream_hub.rb),
and each appliance runs
[`examples/push/stream_appliance.rb`](../examples/push/stream_appliance.rb).
The hub keeps a log of commands and, for each stream's handler, a condition
that a new command signals. Each handler has its own position in that log,
sends what follows it and then waits to be woken:

```ruby
def subscribe(request, writer, context)
  cursor = request.after_id.zero? ? oldest_id - 1 : request.after_id
  following(cursor) # Refuses a bad position before the headers accept the call.
  # Without this, the headers would wait for the first command, and the
  # appliance could not tell a quiet hub from one that never answered. They
  # carry the position, so that an appliance knows one before its first command.
  context.send_headers(metadata: { "push-position" => cursor.to_s })
  # The host stops this handler when the connection is lost. A client that ends
  # only the call and keeps its connection just cancels the context, so without
  # this a waiting handler would hold its request slot until the next command.
  # A condition of its own wakes only this handler: when a whole fleet drops,
  # one shared condition would wake every remaining handler for each loss.
  changed = Async::Condition.new
  context.on_cancel { changed.signal }
  @handlers << changed
  follow(cursor, writer, context, changed)
ensure
  @handlers.delete(changed)
end
```

`follow` sends each command after the cursor and waits whenever it has caught
up:

```ruby
def follow(cursor, writer, context, changed)
  until context.cancelled?
    command = following(cursor)
    next changed.wait unless command

    writer.send_message(command) # Waits while the appliance reads too slowly.
    cursor = command.id
  end
end
```

A new command and a replay after a reconnect take the same path, and an
appliance that reads slowly falls behind in the log rather than filling a queue
in memory.

```sh
# Terminal 1: each line you type goes to every appliance.
mise run example:push -- hub

# Terminals 2 and 3
mise run example:push -- appliance kitchen
mise run example:push -- appliance garage
```

Restart the hub to see the appliances come back and find that they have to
resynchronize.

### The host

Two hosts can hold the streams: the Async `Host`
([connectrpc-async](../gems/connectrpc-async/README.md)) in a process of its
own, or Falcon's native listener
([connectrpc-falcon](../gems/connectrpc-falcon/README.md)), which can serve a
Rack or Rails application from the same process. Both use the same HTTP/2
server and take the same limits. In the runs, Falcon took about 1.4-1.5 times as
long as the Async `Host` to take back 1,000 appliances that reconnected at once,
and about 1.1 times as long for 100.

Falcon also serves Connect server streaming over HTTP/1.1, for appliances or
proxies that cannot use HTTP/2. HTTP/1.1 has no PING, so `keepalive` does not
apply there: send a message of your own at intervals, and have the appliance end
the call when none arrives for a few intervals. Otherwise an appliance whose
service vanished waits for ever. The runs and the settings below are about
HTTP/2.

Handlers run as fibers in one reactor. A handler that computes for long, or
calls something that blocks without yielding to the reactor, delays every
stream of the process.

### Settings

| Setting | Default | In the runs | What to consider |
| --- | --- | --- | --- |
| `max_requests` | 128 | 4,096 | Every held stream counts for as long as it is open, so the default stops at 128 appliances and refuses the next one with `REFUSED_STREAM`. Allow twice the fleet plus your other calls: after a network failure an old stream can still be counted while its replacement opens. |
| `max_connections` | 1,024 | 4,096 | Each appliance has its own connection. At the cap, further appliances wait in the listen queue. Use the same rule of twice the fleet. |
| `keepalive` (`ServerKeepalive`) | `time` 7,200 s, `timeout` 20 s | `time` 10 s in the idle group, default elsewhere | Decides how soon the host notices an appliance that vanished without closing its connection, and it keeps NAT and firewall entries alive. 30 to 60 s suits most networks; many NAT devices forget an idle TCP connection after some minutes. The runs used 10 s so that PINGs fell inside the measurement. |
| client keepalive | off | off | Set it on the appliance's transport too, so that the appliance notices a dead service. Keep `time` above the host's `min_time` of 5 s. |
| `idle_timeout` | 60 s | 60 s | Does not affect a held stream: it counts from a connection's last open stream. |
| call `timeout:` on the appliance | 30 s | none (a Go client) | The Ruby client's default also applies to streams and would end a held one after 30 s. Pass `timeout: nil`, as the example does, and let keepalive find a dead service. |
| open files | 1,024 in many shells | 1,048,576 | One descriptor per appliance, and up to twice that during a mass reconnect. |
| `net.core.somaxconn` | 4,096 on current Linux | 4,096 | The listen queue that a mass reconnect fills while the host is busy with TLS handshakes. Containers and older systems can have 128. |

Plan memory by the number of streams. In the runs, each idle stream added
about 280-285 kB to the Async `Host` process and 300 kB to Falcon's, so 1,000
appliances took about 300 MB.

### When everyone reconnects

A restart of the service or a network failure drops every stream at once, and
every appliance comes back at the same time. In the runs, 1,000 appliances that
came back at once, without jitter, all had their streams again after about
3.1-3.2 s on the Async `Host` and 4.5-4.6 s on Falcon. The host's one thread was
busy throughout, which comes to about 3.1-3.2 ms for each returning appliance on
the Async `Host` and 4.5-4.6 ms on Falcon. With 100 appliances it came to about
2.3-2.4 and 2.5-2.6 ms. During that time the process does little else. Two
things keep it short:

- The appliances wait a random time before they reconnect, and wait longer
  after each failure. The example waits a random time of up to 5 s first, and
  doubles that limit after each failure, up to 60 s. Choose the first limit
  from the size of the fleet: 1,000 appliances over 5 s are 200 handshakes a
  second. At the cost per appliance measured with 1,000, that would keep the
  host about 60% busy on the Async `Host` and 90% on Falcon. The runs did not
  measure reconnects spread out over time.
- Split a large fleet over several processes, so each restart drops a part.

## Puma, Rails and Sidekiq

Puma applications can do all of the direct design. A connectrpc-hyper
`Transport` is made for ordinary threads: create one when the process starts,
share it, and push from a job rather than from a web request, because a
broadcast can take as long as its deadline allows.

Puma cannot hold the streams. The Rack and Rails adapters serve unary calls and
reject streaming ones. Run the hub as a separate process, with the Async `Host`
or Falcon, and let the Puma application tell it what to push through your
message broker or database. Alternatively, serve the whole application from
Falcon, with the hub on its native listener and Rails behind it.

On the receiving side of the direct design, an appliance may serve its unary
RPC from Puma.

## What your application provides

The library delivers calls and streams. Delivery to a fleet needs more, and the
examples show the first steps of each.

**Message IDs, acknowledgement and replay.** Both designs can lose an answer
after the message arrived: a call reaches its deadline while the appliance is
still working, or a stream breaks after the last send. Give every message an ID
that stays the same when you send it again, and have the appliance ignore an ID
it has already applied. With direct calls the response is the acknowledgement:
keep the appliances that failed and send to them again. With streams, the
appliance names the last ID it applied when it subscribes, and the service
sends what came after it. If the service must know about progress while a
stream is up, add a unary `Ack` RPC.

**Durable storage.** An appliance can be offline for longer than a process
lives. Keep undelivered messages in a database or a log that survives a
restart, with each appliance's last acknowledged ID, and decide how long to keep
them. The example hub keeps the last commands in memory only. When an appliance
asks for more than it has, it answers `out_of_range`, and the appliance has to
fetch the full state instead of missing messages silently. A real service needs
that path too, and its order matters: open the stream, wait until the service
accepts it, fetch the state, then apply what the stream delivers. Messages
published between a fetch and a later subscription could already have left the
log. For the same reason the hub tells an appliance its position when
it accepts the stream, because an appliance that kept asking from the beginning
would never be refused.

**Routing between processes.** A stream lives in one process. With several hub
processes, or a web application that decides what to push, a message has to
reach the process that holds the appliance's stream. The simple way is to
publish every message to all hub processes, through Redis, NATS or PostgreSQL
`LISTEN`, and let each one ignore appliances it does not hold. Recording which
process holds which appliance saves traffic and has to be corrected whenever an
appliance moves. Treat the broker as a wake-up and read the messages from the
durable store, so that a lost notification delays a message and does not lose
it.

**Reconnecting with jitter.** A transport reconnects for the next call, but a
broken stream ends, and opening it again is the appliance's loop to write. Add
random jitter from the first attempt, as described above.

**Identity.** Authenticate the appliance on the held stream, with a client
certificate or a token, and use that identity rather than an ID from the
request to choose what it may receive. The examples leave this out.

## Measured figures

The benchmark ran on one 6-vCPU Linux virtual machine over loopback, with TLS,
Connect, protobuf and 1 KiB messages, one Ruby process on two CPUs and a Go peer
for the whole fleet on two others. The handlers did no application work. The
tables give medians on Ruby 3.4.12, and Ruby 4.0.9's were close. Every run
checked that each appliance received each message exactly once.
[`bench/results/2026-12-14-fleet/`](../bench/results/2026-12-14-fleet/findings.md)
has every figure, both Rubies, the spread across rounds and what the runs do not
cover. The two designs ran different workloads on different sides, so their
figures do not compare with each other.

Direct calls, one hyper `Transport`, 32 threads:

| Appliances | Broadcast over open connections | With a connection per call |
| --- | --- | --- |
| 100 | 14 ms | 37 ms |
| 500 | 69 ms | 183 ms |
| 1,000 | 143 ms | 372 ms |

Each open connection added about 43 kB to the sender's memory. Idle, with a PING
every 10 s, the 1,000 open connections used 0.4% of one CPU.

With 5% of 1,000 appliances refusing connections, a broadcast over open
connections took 153 ms on Ruby 3.4.12 and 145 ms on 4.0.9, close to a healthy
fleet. With 5% not answering and a 1 s deadline, it took 7.1 s from 8 threads,
2.1 s from 32 and 1.2 s from 64. With 8 or 64 threads and every appliance
healthy, it took 148 and 153 ms: on loopback, more threads did not help.

Held streams, Async `Host` and Falcon, one reactor each:

| Appliances | Broadcast to every stream | One message to one stream (p50) | Every stream back after all reconnect at once |
| --- | --- | --- | --- |
| 100 | 12 ms | 0.3 ms | 0.24 s (Async), 0.26 s (Falcon) |
| 500 | 59 ms | 0.3 ms | 1.5 s (Async), 1.8 s (Falcon) |
| 1,000 | 124 ms | 0.3 ms | 3.2 s (Async), 4.6 s (Falcon) |

Each idle stream added about 285 kB to the Async `Host` process and 304 kB to
Falcon's.

The two hosts were close for broadcasts and single messages. Idle, with a PING
every 10 s, 1,000 streams used about 3% of one CPU in the host.
