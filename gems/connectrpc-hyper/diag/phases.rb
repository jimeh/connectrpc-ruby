# frozen_string_literal: true

# DIAGNOSTIC ONLY (#320): records how far direct_sender.rb gets, with one
# unbuffered write per phase to PHASE_FILE, so a crash cannot lose it.
PHASE_FILE = File.open(ENV.fetch("PHASE_FILE"), "w")
PHASE_START = Process.clock_gettime(Process::CLOCK_MONOTONIC)

def diag_phase(name)
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - PHASE_START
  PHASE_FILE.syswrite(format("%.4f t%-6d %s\n", elapsed, Thread.current.native_thread_id || 0, name))
end

diag_phase("required phases")
require "connectrpc/hyper"
diag_phase("required connectrpc/hyper")

module DiagTransportPhases
  def initialize(...)
    diag_phase("transport new")
    super.tap { diag_phase("transport built") }
  end

  def call(request)
    diag_phase("call #{request.url}")
    result = super
    diag_phase("call returned #{request.url}")
    result
  rescue Exception => e # rubocop:disable Lint/RescueException
    diag_phase("call raised #{request.url} #{e.class}: #{e.message}")
    raise
  end

  def close(...)
    diag_phase("close")
    super.tap { diag_phase("closed") }
  end
end
ConnectRPC::Hyper::Transport.prepend(DiagTransportPhases)
at_exit { diag_phase("at_exit") }
