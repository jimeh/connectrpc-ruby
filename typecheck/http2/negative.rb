# frozen_string_literal: true

connection = ConnectRPC::HTTP2::ServerConnection.new(nil)
connection.accept&.write_headers({ ":status" => "200" })
