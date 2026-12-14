# frozen_string_literal: true

# Runs one runnable example server or client in the bundle that owns it:
#   ruby scripts/example.rb server NAME [--mtls]
#   ruby scripts/example.rb client NAME [RPC [ARGS...]] [options]
#   ruby scripts/example.rb push hub|appliance|direct-appliance|direct [ARGS...]
#   ruby scripts/example.rb --list
require "rbconfig"
require_relative "../examples/demo/support"

root = DemoExample::ROOT
ruby = RbConfig.ruby
lane = ENV.fetch("RAILS_LANE", "8.1")
bundles = {
  root: { setup: "mise run setup", command: [ruby, "-S", "bundle", "_4.0.23_", "exec"] },
  rack: { setup: "mise run rack:setup", runner: "gems/connectrpc-rack/scripts/run.rb" },
  rails: { setup: "RAILS_LANE=#{lane} mise run setup:rails", runner: "scripts/rails.rb" },
  async: { setup: "mise run async:setup", runner: "gems/connectrpc-async/scripts/run.rb" },
  falcon: { setup: "mise run falcon:setup", runner: "gems/connectrpc-falcon/scripts/run.rb" },
  hyper: { setup: "mise run hyper:setup", runner: "gems/connectrpc-hyper/scripts/run.rb" }
}
# Each owning runner's `exec` reuses its bundle environment.
bundles.each_value { |bundle| bundle[:command] ||= [ruby, File.join(root, bundle[:runner]), "exec"] }
examples = {
  "server" => { "rack" => [:rack, "rack.rb"], "rails" => [:rails, "rails.rb"], "async" => [:async, "async.rb"],
                "falcon" => [:falcon, "falcon.rb"] },
  "client" => { "nethttp" => [:root, "nethttp.rb"], "async-h2" => [:async, "async_h2.rb"],
                "async-http1" => [:async, "async_http1.rb"],
                "async-threaded" => [:async, "async_threaded.rb"] },
  "push" => { "hub" => [:async, "stream_hub.rb"], "appliance" => [:async, "stream_appliance.rb"],
              "direct-appliance" => [:async, "direct_appliance.rb"], "direct" => [:hyper, "direct_sender.rb"] }
}
directories = { "server" => "servers", "client" => "clients", "push" => "push" }
unless examples.fetch("server").keys == DemoExample::SERVERS.keys &&
       examples.fetch("client").keys == DemoExample::CLIENTS.keys
  abort "Launcher names differ from examples/demo/support.rb"
end

if ARGV.include?("--list")
  width = [*DemoExample::SERVERS.keys, *DemoExample::CLIENTS.keys].map(&:length).max + 1
  puts "Servers (mise run example:server -- NAME [--mtls]; PORT overrides #{DemoExample::DEFAULT_PORT}):"
  DemoExample::SERVERS.each do |name, served|
    puts "  #{name.ljust(width)} #{served.map { |http, protocols| "#{http} #{protocols.keys.join('+')}" }.join(', ')}"
  end
  puts "  --mtls: serve TLS and require a client certificate (#{DemoExample::MTLS_SERVERS.join(', ')})"
  puts "Clients (mise run example:client -- NAME [RPC [ARGS...]] [options]):"
  DemoExample::CLIENTS.each do |name, speaks|
    puts "  #{name.ljust(width)} #{speaks[:http]} #{speaks[:protocols].keys.join('+')}"
  end
  puts "RPCs: #{DemoExample::RPCS.map { |rpc, shape| "#{rpc} (#{DemoExample::SHAPES[shape]})" }.join(', ')}"
  puts "Options: --server NAME --url URL --codec proto|json --get --gzip --protocol connect|grpc"
  puts "mTLS clients (for an https:// server): #{DemoExample::MTLS_CLIENTS.join(', ')}"
  puts "Push to a fleet (mise run example:push -- NAME [ARGS...]; " \
       "PORT overrides #{DemoExample::DEFAULT_PORT} for hub and direct-appliance):"
  puts "  hub                        send each line of standard input to every connected appliance"
  puts "  appliance ID [URL]         hold a stream open to the hub and print each command"
  puts "  direct-appliance           serve direct calls and print each command"
  puts "  direct MESSAGE URL...      call every appliance (THREADS, TIMEOUT, COMMAND_ID, CA_FILE)"
  puts "See #{DemoExample::README}."
  exit
end

role, name, *arguments = ARGV
choices = examples[role]
abort "Usage: ruby scripts/example.rb server|client|push NAME [arguments] (or --list)" unless choices
unless choices.key?(name)
  abort "Unknown #{role} #{name.inspect}; choose one of: #{choices.keys.join(', ')} (see --list)"
end

bundle, file = choices.fetch(name)
command = bundles.fetch(bundle).fetch(:command)
# Loading bundler/setup fails when the owning bundle is missing or out of date.
unless system(*command, "ruby", "-e", "", out: File::NULL, err: File::NULL, chdir: root)
  abort "The #{bundle} bundle for the #{name} #{role} is not installed. Run: #{bundles.fetch(bundle).fetch(:setup)}"
end

if role == "push"
  # Without a URL, an appliance calls the hub at PORT on this machine.
  if name == "appliance" && arguments.size == 1
    value = ENV.fetch("PORT", DemoExample::DEFAULT_PORT.to_s)
    port = DemoExample.port(value, 1..65_535) || abort("PORT=#{value} is not a port number from 1 to 65535.")
    arguments << "http://127.0.0.1:#{port}"
  end
  # The bundle runners change directory, so a relative path needs its root now.
  ENV["CA_FILE"] = File.expand_path(ENV.fetch("CA_FILE"), root) if ENV.key?("CA_FILE")
end
exec(*command, "ruby", File.join(root, "examples", directories.fetch(role), file), *arguments, chdir: root)
