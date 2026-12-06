# frozen_string_literal: true

require "connectrpc/rack"
require "rack/mock"
require_relative "../../../examples/echo_schema"

RSpec.describe "Rack lifecycle ownership on nonlocal exits" do
  let(:processing) { [] }
  let(:completions) { [] }
  let(:bus) do
    observer = Object.new
    outcomes = processing
    finished = completions
    observer.define_singleton_method(:start) { |_| observer }
    observer.define_singleton_method(:processing_finished) { |value| outcomes << value }
    observer.define_singleton_method(:finished) { |value| finished << value }
    ConnectRPC::Instrumentation.new(subscribers: [observer])
  end

  def middleware(fallback = nil, **, &handler)
    target = ConnectRPC::Server.new(services: [EchoExample::SERVICE], binding: EchoExample::BINDING,
                                    instrumentation: bus, handlers: { EchoExample::ECHO.path => handler }, **)
    ConnectRPC::Rack.new(fallback, server: target)
  end

  def environment(callbacks: false)
    env = Rack::MockRequest.env_for(EchoExample::ECHO.path, method: "POST", "CONTENT_TYPE" => "application/proto",
                                                            input: EchoExample::Message.new(name: "hello").to_proto)
    env["rack.response_finished"] = [] if callbacks
    env
  end

  [false, true].each do |callbacks|
    it "completes a handler throw exactly once before response ownership transfers, callbacks=#{callbacks}" do
      value = Object.new
      app = middleware { throw :escape, value }
      env = environment(callbacks: callbacks)
      result = begin
        raise "ambient error"
      rescue RuntimeError
        catch(:escape) { app.call(env) }
      end
      expect(result).to equal(value)
      expect(completions).to contain_exactly(have_attributes(delivery: :aborted, error: nil))
      expect(processing).to contain_exactly(have_attributes(code: nil, error: nil))
      expect(env["rack.response_finished"]).to be_empty if callbacks
    end

    it "keeps normal completion at the returned owner boundary, callbacks=#{callbacks}" do
      app = middleware { |request, _| request }
      env = environment(callbacks: callbacks)
      status, headers, body = app.call(env)
      expect(processing).to contain_exactly(have_attributes(code: "OK", error: nil))
      expect(completions).to be_empty
      body.each { |_| nil }
      expect(completions).to be_empty
      if callbacks
        body.close if body.respond_to?(:close)
        expect(completions).to be_empty
        2.times { env["rack.response_finished"].each { |callback| callback.call(env, status, headers, nil) } }
      else
        2.times { body.close }
      end
      expect(completions).to contain_exactly(have_attributes(delivery: callbacks ? :response_finished : :body_closed))
    end

    it "disposes an untransferred response on assembly throw while preserving host callbacks, callbacks=#{callbacks}" do
      app = middleware { |request, _| request }
      env = environment(callbacks: callbacks)
      value = Object.new
      returned = nil
      result = catch(:escape) do
        app.transfer_response(env) do |response, _|
          returned = response
          expect(completions).to be_empty
          throw :escape, value
        end
      end
      expect(result).to equal(value)
      expect(processing).to contain_exactly(have_attributes(code: "OK", error: nil))
      status, headers, body = returned
      if callbacks
        expect(completions).to be_empty
        env["rack.response_finished"].each { |callback| callback.call(env, status, headers, nil) }
      else
        expect(completions).to contain_exactly(have_attributes(delivery: :aborted, error: nil))
        body.close
      end
      expect(completions.size).to eq(1)
    end
  end

  it "returns the transfer block's value and leaves completion to the delivered body" do
    app = middleware { |request, _| request }
    env = environment
    yielded = nil
    value = Object.new
    result = app.transfer_response(env) do |response, cors_owned|
      yielded = [response, cors_owned]
      value
    end
    expect(result).to equal(value)
    (status, _headers, body), cors_owned = yielded
    expect([status, cors_owned]).to eq([200, false])
    expect(completions).to be_empty
    body.close
    expect(completions).to contain_exactly(have_attributes(delivery: :body_closed))
  end

  it "reports a response decorated by core's CORS policy as CORS-owned" do
    origin = "https://allowed.example"
    app = middleware(protocol: %i[connect grpc_web], cors: ConnectRPC::GRPCWebCORS.new(origins: [origin])) do |r, _|
      r
    end
    env = Rack::MockRequest.env_for(EchoExample::ECHO.path, method: "POST", input: [0, 0].pack("CN"),
                                                            "CONTENT_TYPE" => "application/grpc-web",
                                                            "HTTP_ORIGIN" => origin)
    status, headers, cors_owned = app.transfer_response(env) do |(code, fields, body), owned|
      body.close
      [code, fields, owned]
    end
    expect([status, cors_owned]).to eq([200, true])
    expect(headers).to include("access-control-allow-origin" => [origin])
  end

  it "yields the fallback response for a mount-root request without PATH_INFO" do
    fallback = middleware(->(_env) { [204, {}, []] })
    env = Rack::MockRequest.env_for("/", method: "GET").merge("SCRIPT_NAME" => "/mount")
    env.delete("PATH_INFO")
    yielded = fallback.transfer_response(env) { |(status, _headers, _body), cors_owned| [status, cors_owned] }
    expect(yielded).to eq([204, false])
    expect(completions).to be_empty
  end

  it "discards the body with a transfer block's exception and re-raises it" do
    app = middleware { |request, _| request }
    failure = RuntimeError.new("merge failed")
    expect { app.transfer_response(environment) { raise failure } }
      .to(raise_error { |error| expect(error).to equal(failure) })
    expect(completions).to contain_exactly(have_attributes(delivery: :aborted, error: failure))
  end

  it "preserves an original fatal exception and completes it once" do
    original = Class.new(Exception).new("fatal") # rubocop:disable Lint/InheritException -- fatal Rack escape
    app = middleware { raise original }
    expect { app.call(environment) }.to(raise_error { |error| expect(error).to equal(original) })
    expect(completions).to contain_exactly(have_attributes(delivery: :aborted, error: original))
    expect(processing).to contain_exactly(have_attributes(error: original))
  end
end
