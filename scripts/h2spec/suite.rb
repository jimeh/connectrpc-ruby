# frozen_string_literal: true

# Runs h2spec against a listener in this process, whose reactor goes on
# meanwhile.
module H2SpecSuite
  def self.run(port, mode, directory)
    args = %W[h2spec --strict --timeout 2 -h 127.0.0.1 -p #{port} -P / -j #{directory}/junit.xml]
    args.push("-t", "-k") if mode == "tls"
    pid = Process.spawn(*args, out: "#{directory}/h2spec.log")
    Process.wait2(pid).last
  end

  def self.report(status)
    abort "h2spec: #{status}" unless [0, 1].include?(status.exitstatus)
    puts status.exitstatus
  end
end
