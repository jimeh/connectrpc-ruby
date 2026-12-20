# frozen_string_literal: true

# Refuses a check that asks for an HTTP/2 engine that no role of
# connectrpc-async has (docs/plans/http2-engine.md, D2), and names each role's
# engine otherwise. The gem itself only warns, and conformance and h2spec send
# their stderr to a file, so their passing runs would not show it. The Async
# and Falcon scripts/run.rb start this in their bundle when
# CONNECTRPC_ASYNC_H2_ENGINE is set.
require "connectrpc/async"
require_relative "../bench/lib/engine"

requested = ENV.fetch(Bench::Engine::VARIABLE)
engines = Bench::Engine.observed
abort "Refused: no HTTP/2 role has the requested #{requested} engine" unless engines.value?(requested)

warn "HTTP/2 engines: #{engines.map { |role, engine| "#{role} #{engine}" }.join(', ')}"
