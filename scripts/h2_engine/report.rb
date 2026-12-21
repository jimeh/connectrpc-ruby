# frozen_string_literal: true

# Loaded with -r into each Ruby process of a tool run (scripts/h2_engine.rb).
# Once connectrpc-async's engine selector is complete, writes the engine of
# each role to the run's report directory. It requires nothing, so it never
# activates a gem before the process's bundle does.
if (directory = ENV.fetch("CONNECTRPC_H2_ENGINE_REPORTS", nil))
  trace = TracePoint.new(:end) do |point|
    selector = point.self
    next unless selector.is_a?(Module) && selector.name == "ConnectRPC::Async::Internal::H2" &&
                selector.respond_to?(:engine)

    trace.disable
    engines = %i[client server].map { |role| "#{role}=#{selector.engine(role)}" }.join(" ")
    File.write(File.join(directory, "#{Process.pid}.engines"), "#{engines}\n")
  end
  trace.enable
end
