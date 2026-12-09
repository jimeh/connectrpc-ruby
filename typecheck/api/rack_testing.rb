# frozen_string_literal: true

server = ConnectRPC::Server.new(services: [], binding: APIBinding.new)
app = ConnectRPC::Rack.new(APIApp.new, server: server)
status, headers, _body = app.call("PATH_INFO" => "/ordinary", "REQUEST_METHOD" => "GET")
status.succ
headers.each_key(&:size)
app.transfer_response("PATH_INFO" => "/ordinary", "REQUEST_METHOD" => "GET") do |response, cors_owned|
  cors_owned ? 0 : response.first
end.succ
ConnectRPC::Rack.new(->(env) { [404, {}, [env.fetch("PATH_INFO").to_s]] }, server: server)
transport = ConnectRPC::Testing::Transport.new(server: server)
client = ConnectRPC::Client.new(base_url: "https://in-process.invalid", binding: APIBinding.new, transport: transport)
# @type var method: ConnectRPC::Method[String, String]
method = ConnectRPC::Method.new(service: "demo.Service", name: "Call", request_type: String, response_type: String)
client.call(method, "message").message.size

ConnectRPC::Rack.new(->(_env) { [200, {}, APICallableBody.new] }, server: server)
# @type var ordinary_io: ConnectRPC::Rack::_Stream
ordinary_io = $stdout
ordinary_io.closed?

puma = ConnectRPC::Rack::PumaDisconnect.new(app, interval: 0.05)
puma_status, = puma.call("PATH_INFO" => "/ordinary", "REQUEST_METHOD" => "GET")
puma_status.succ
ConnectRPC::Rack::PumaDisconnect.new(->(env) { [204, {}, [env.fetch("PATH_INFO").to_s]] })
ConnectRPC::Rack::PumaDisconnect.new(APIApp.new, interval: 1)
