# frozen_string_literal: true

require "json"

module Bench
  module Stubs
    # Wraps a side's Control to plant control-protocol faults for the
    # self-test. The prepare command's config "fault" names one:
    # premature_eof (exit instead of answering prepare), malformed (a
    # non-JSON scheduled ack), delayed_ack (the ack after the warm-up
    # started), unexpected_output (an event during the window), truncated (a
    # record without its newline, then exit), hang (a child in the side's
    # process group, and no record) or nonzero_exit (exit 3 after a valid
    # record).
    class FaultyControl
      def initialize(control)
        @control = control
        @fault = nil
      end

      def each_command
        @control.each_command do |command|
          @fault = command.dig("config", "fault") if command["cmd"] == "prepare"
          yield command
        end
      end

      def output_raw(text) = @control.output_raw(text)

      def emit(event)
        return unless planted?(event["event"], event)

        @control.emit(event)
        after(event["event"])
      end

      private

      # Applies any fault due before the event; false when the fault replaced
      # it.
      def planted?(name, event)
        case [name, @fault]
        in ["prepared" | "first_call", "premature_eof"]
          warn("planted: output ends before #{name}")
          exit!(0)
        in ["scheduled", "malformed"]
          output_raw("this is not json\n")
          return false
        in ["scheduled", "delayed_ack"] then sleep(2)
        in ["record", "hang"]
          Process.spawn("sleep", "1000")
          sleep
        in ["record", "truncated"]
          output_raw(JSON.generate(event)[0, 40])
          exit!(0)
        else nil
        end
        true
      end

      def after(name)
        case [name, @fault]
        in ["scheduled", "unexpected_output"]
          Thread.new do
            sleep(0.1)
            @control.emit("event" => "stray")
          end
        in ["record", "nonzero_exit"] then exit!(3)
        else nil
        end
      end
    end
  end
end
