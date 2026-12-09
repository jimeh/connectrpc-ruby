# frozen_string_literal: true

require "connectrpc"
require_relative "rack/version"

begin
  gem "rack", ">= 3.2.7", "< 4"
  require "rack"
rescue LoadError => e
  raise LoadError, "ConnectRPC Rack integration requires rack >= 3.2.7, < 4: #{e.message}"
end

require_relative "rack/puma_disconnect"

module ConnectRPC
  class Rack
    def initialize(app = nil, server:)
      @app = app || ->(_env) { [404, { "content-type" => "text/plain" }, ["Not found"]] }
      @server = server
    end

    def call(env) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      transferred = false
      error = nil
      path = env.fetch("PATH_INFO", "")
      return @app.call(env) unless @server.handles?(path)

      headers = request_headers(env)
      early = @server.cors_response(path: path, http_method: env.fetch("REQUEST_METHOD"), headers: headers)
      return [early.status, early.headers, [early.body]] if early

      lifecycle = @server.start_call(path: path, headers: headers, http_method: env.fetch("REQUEST_METHOD"))
      # A host that can see its client leave supplies the request's token.
      response = @server.call(path: path, http_method: env.fetch("REQUEST_METHOD"), headers: headers,
                              input: env["rack.input"], query: env.fetch("QUERY_STRING", ""), lifecycle: lifecycle,
                              cancellation: env["connectrpc.cancellation"], on_error: error_log(env, path))
      # An explicit length keeps framing identical when Body hides the Array from to_ary-based middleware.
      response_headers = response.headers.merge("content-length" => response.body.bytesize.to_s)
      body = [response.body]
      if lifecycle
        callbacks = env["rack.response_finished"]
        if callbacks
          callbacks << lambda do |_env, status, _headers, error|
            lifecycle.finish(delivery: error ? :aborted : :response_finished, error: error, http_status: status)
          end
        else
          body = Body.new(body, lifecycle)
        end
      end
      result = [response.status, response_headers, body]
      transferred = true
      result
    rescue Exception => e # rubocop:disable Lint/RescueException -- observe cancellation, then preserve it
      error = e
      raise
    ensure
      lifecycle&.finish(delivery: :aborted, error: error) unless transferred
    end

    class Body
      def initialize(body, lifecycle)
        @body = body
        @lifecycle = lifecycle
      end

      def each(&) = @body.each(&)

      def close
        @lifecycle.finish(delivery: :body_closed)
      end

      def discard(error)
        @lifecycle.finish(delivery: :aborted, error: error)
      end
    end
    private_constant :Body

    # Framework adapter SPI: runs call(env) and yields the Rack triple and
    # whether core's CORS policy decorated it, then returns the block's value.
    # The adapter has not accepted ownership until its own response merge in
    # the block returns. If the block raises or exits early, a lifecycle-owning
    # Body in the response, including one from a nested ConnectRPC::Rack
    # fallback, finishes its call as aborted with that error, or with none for
    # a throw. Callbacks registered on rack.response_finished remain
    # host-owned and are not run.
    def transfer_response(env) # rubocop:disable Metrics/AbcSize, Metrics/MethodLength
      transferred = false
      error = nil
      result = call(env)
      status, headers, body = result
      response = TransportResponse.new(status: status, headers: headers, body: "")
      decorated = @server.cors_response(path: env.fetch("PATH_INFO", ""), http_method: env.fetch("REQUEST_METHOD"),
                                        headers: request_headers(env), response: response)
      value = yield result, !decorated.equal?(response)
      transferred = true
      value
    rescue Exception => e # rubocop:disable Lint/RescueException -- preserve the original transfer failure
      error = e
      raise
    ensure
      body.discard(error) if !transferred && body.is_a?(Body)
    end

    private

    # The host's error stream records exceptions that become a generic internal
    # error. Server on_error remains the application's reporter.
    def error_log(env, path)
      errors = env["rack.errors"]
      return unless errors

      ->(error) { errors.puts("[connectrpc.rack] #{path}: #{error.full_message(highlight: false)}") }
    end

    def request_headers(env)
      env.each_with_object({}) do |(key, value), result|
        if key.start_with?("HTTP_")
          result[key.delete_prefix("HTTP_").tr("_", "-").downcase] = [value]
        elsif %w[CONTENT_TYPE CONTENT_LENGTH].include?(key)
          result[key.tr("_", "-").downcase] = [value]
        end
      end
    end
  end
end
