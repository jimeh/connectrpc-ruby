# frozen_string_literal: true

# Calls a push example server for example_verify.rb, in the Async bundle, and
# prints one line per id with what the server did:
#   example_push_probe.rb subscribe URL AFTER_ID...
#   example_push_probe.rb deliver URL COMMAND_ID...
require "async"
require "connectrpc/async"
$LOAD_PATH.unshift(File.expand_path("../examples/gen", __dir__))
require "push/v1/push_connect"

def subscribe(client, after_id)
  request = Push::V1::SubscribeRequest.new(appliance_id: "probe", after_id: after_id)
  Push::V1::Hub::Client.new(client: client).subscribe(request, timeout: 10) do |commands|
    accepted = commands.headers["push-newest-id"]
    first = commands.receive # Raises the error of a refused call.
    return "#{accepted ? 'accepted' : 'no push-newest-id'}, first command #{first&.id}" # Leaving abandons the call.
  end
end

def deliver(client, id)
  Push::V1::Appliance::Client.new(client: client).deliver(Push::V1::Command.new(id: id, body: "probe"), timeout: 10)
  "ok"
end

action, url, *ids = ARGV
$stdout.sync = true
Sync do
  transport = ConnectRPC::Async::Transport.new(origin: url)
  client = ConnectRPC::Client.new(base_url: url, transport: transport)
  ids.each do |id|
    result = begin
      action == "subscribe" ? subscribe(client, Integer(id)) : deliver(client, Integer(id))
    rescue ConnectRPC::Error => e
      e.code
    end
    puts "#{action} #{id}: #{result}"
  end
ensure
  transport&.close(grace: 0)
end
