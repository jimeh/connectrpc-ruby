# frozen_string_literal: true

# Stub sides for spec/bench_hardening_spec.rb: `ruby bench/stubs/hardening.rb
# host|driver`. The host opens no socket and the driver sends nothing; it
# answers with the report in its config. Config "plant" is hang (ignores TERM
# and never answers prepare), worker (forks a child that ignores TERM and names
# it as the server process) or escape (the same, outside the process group).
require_relative "../lib/control"

control = Bench::Control.attach
control.each_command do |command|
  config = command["config"] || {}
  if config["plant"] == "hang"
    trap("TERM", "IGNORE")
    File.write(config.fetch("started"), Process.pid.to_s)
    sleep
  end
  case [ARGV.fetch(0), command.fetch("cmd")]
  in ["host", "prepare"]
    pid = Process.pid
    if config["plant"]
      reader, writer = IO.pipe
      pid = fork do
        trap("TERM", "IGNORE")
        Process.setsid if config["plant"] == "escape"
        writer.close
        sleep
      end
      writer.close
      reader.read # ends once the child has its trap
    end
    File.write(File.join(config.fetch("stats_dir"), "#{pid}.json"), JSON.generate("control_queue_max" => 1))
    control.emit("event" => "prepared", "address" => "127.0.0.1:1", "pids" => [pid], "options" => {},
                 "unsupported_options" => config.fetch("options"),
                 "environment" => { "h2_engine" => { "client" => "upstream", "server" => "upstream" } })
  in ["driver", "prepare"]
    @report = config.fetch("report")
    control.emit("event" => "prepared", "environment" => {})
  in ["driver", "run"] then control.emit("event" => "report", **@report)
  end
end
