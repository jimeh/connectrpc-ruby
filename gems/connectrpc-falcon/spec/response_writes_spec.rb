# frozen_string_literal: true

require_relative "../../connectrpc-async/spec/support/response_write_examples"

RSpec.describe "Falcon response writes on the owned HTTP/2 engine" do
  def with_writes_host(server) = falcon(server: server) { |_, origin| yield URI(origin).port }

  include_examples "HTTP/2 response writes"
end
