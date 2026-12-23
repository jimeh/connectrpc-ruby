# frozen_string_literal: true

RSpec.describe ConnectRPC::HTTP2 do
  describe ConnectRPC::HTTP2::Settings do
    it "defaults to the RFC's initial values, and DEFAULT to ours" do
      initial = { header_table_size: 4_096, enable_push: true, max_concurrent_streams: nil,
                  initial_window_size: 65_535, max_frame_size: 16_384, max_header_list_size: nil }
      expect(described_class.new.to_h).to eq(initial)
      expect(described_class::DEFAULT.to_h)
        .to eq(initial.merge(enable_push: false, max_concurrent_streams: 100, max_header_list_size: 65_536))
    end

    {
      header_table_size: [[0, 0xffff_ffff], [-1, 0x1_0000_0000, nil, 1.0]],
      enable_push: [[true, false], [nil, 1]],
      max_concurrent_streams: [[nil, 0, 0xffff_ffff], [-1, 0x1_0000_0000, "1"]],
      initial_window_size: [[0, 0x7fff_ffff], [-1, 0x8000_0000, nil]],
      max_frame_size: [[16_384, 16_777_215], [16_383, 16_777_216, nil]],
      max_header_list_size: [[nil, 0, 0xffff_ffff], [-1, 0x1_0000_0000]]
    }.each do |name, (valid, invalid)|
      it "accepts #{name} from #{valid.first.inspect} to #{valid.last.inspect} only, in new and with" do
        valid.each { |value| expect(described_class.new(name => value).public_send(name)).to eq(value) }
        invalid.each do |value|
          expect { described_class.new(name => value) }.to raise_error(ArgumentError, /#{name}/)
          expect { described_class::DEFAULT.with(name => value) }.to raise_error(ArgumentError, /#{name}/)
        end
      end
    end
  end

  describe ConnectRPC::HTTP2::Limits do
    it "defaults to the initial window, 1,024 control frames and stream errors and 60 seconds, and checks its ranges" do
      expect(described_class.new.to_h)
        .to eq(connection_window: 65_535, control_frames: 1_024, stream_errors: 1_024, frame_write_timeout: 60,
               control_timeout: 60, control_write_timeout: 60, receive_window_limit: nil)
      expect(described_class.new(connection_window: 0x7fff_ffff, control_frames: 1).control_frames).to eq(1)
      [65_534, 0x8000_0000, nil].each do |value|
        expect { described_class.new(connection_window: value) }.to raise_error(ArgumentError, /connection_window/)
      end
      %i[control_frames stream_errors].each do |name|
        [0, -1, 1.0, nil].each do |value|
          expect { described_class.new(name => value) }.to raise_error(ArgumentError, /#{name}/)
          expect { described_class.new.with(name => value) }.to raise_error(ArgumentError, /#{name}/)
        end
        expect(described_class.new.with(name => 1).public_send(name)).to eq(1)
      end
      [nil, 1, 0x7fff_ffff].each do |value|
        expect(described_class.new(receive_window_limit: value).receive_window_limit).to eq(value)
      end
      [0, 0x8000_0000, 1.0].each do |value|
        expect { described_class.new(receive_window_limit: value) }.to raise_error(ArgumentError, /window_limit/)
      end
      %i[frame_write_timeout control_timeout control_write_timeout].each do |name|
        [0, 1.5, nil].each { |value| expect(described_class.new(name => value).public_send(name)).to eq(value) }
        [-1, Float::INFINITY, Float::NAN, "1"].each do |value|
          expect { described_class.new(name => value) }.to raise_error(ArgumentError, /#{name}/)
        end
      end
    end

    it "takes the control timeouts from frame_write_timeout in new, and keeps them in with" do
      timeouts = ->(limits) { [limits.frame_write_timeout, limits.control_timeout, limits.control_write_timeout] }
      expect(timeouts[described_class.new(frame_write_timeout: nil)]).to eq([nil, nil, nil])
      limits = described_class.new(frame_write_timeout: 5, control_write_timeout: nil)
      expect([timeouts[limits], timeouts[limits.with(frame_write_timeout: 7)]]).to eq([[5, 5, nil], [7, 5, nil]])
    end
  end

  it "has the error codes of RFC 9113 section 7 and nothing else" do
    codes = described_class::ErrorCode
    expect(codes.constants.to_h { |name| [name, codes.const_get(name)] }).to eq(
      NO_ERROR: 0, PROTOCOL_ERROR: 1, INTERNAL_ERROR: 2, FLOW_CONTROL_ERROR: 3, SETTINGS_TIMEOUT: 4, STREAM_CLOSED: 5,
      FRAME_SIZE_ERROR: 6, REFUSED_STREAM: 7, CANCEL: 8, COMPRESSION_ERROR: 9, CONNECT_ERROR: 10,
      ENHANCE_YOUR_CALM: 11, INADEQUATE_SECURITY: 12, HTTP_1_1_REQUIRED: 13
    )
  end

  describe "errors" do
    it "gives ConnectionError and StreamError a code and a side" do
      [described_class::ConnectionError, described_class::StreamError].each do |error|
        expect(error.new("x")).to have_attributes(message: "x", code: nil, remote?: false, cause: nil)
        expect(error.new("x", code: 8, remote: true)).to have_attributes(code: 8, remote?: true)
      end
    end

    it "rescues every error as Error, but none of the others as coded ones" do
      names = %i[ConnectionError StreamError ContentLengthError UnavailableError StateError TimeoutError]
      errors = names.map { |name| described_class.const_get(name) }
      expect(errors).to all(be < described_class::Error)
      expect(errors.map { |error| error.method_defined?(:code) }).to eq([true, true, false, false, false, false])
      expect(described_class::Error.superclass).to eq(StandardError)
    end
  end

  describe ConnectRPC::HTTP2::Outcome do
    def outcome(result, headers: false)
      described_class.new(result: result, code: nil, error: nil, early?: false, headers_received?: headers,
                          end_written?: false, reset_written?: false)
    end

    it "is unprocessed only if refused or unsent, without any response HEADERS" do
      results = [nil, :complete, :peer_reset, :local_reset, :refused, :unsent, :connection_lost]
      expect(results.select { |result| outcome(result).unprocessed? }).to eq(%i[refused unsent])
      expect(results.select { |result| outcome(result, headers: true).unprocessed? }).to eq([])
    end
  end
end
