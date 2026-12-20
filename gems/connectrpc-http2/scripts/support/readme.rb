# frozen_string_literal: true

require "rbconfig"

# Runs the README's server example, unchanged, in a process of its own.
module ReadmeServer
  PACKAGE = File.expand_path("../..", __dir__)

  def self.source
    examples = File.read(File.join(PACKAGE, "README.md"), encoding: "UTF-8").scan(/^```ruby\n(.*?)^```$/m).flatten
    examples.find { |example| example.include?("TCPServer") } or raise "The README has no server example"
  end

  # Yields the port that the example prints.
  def self.run(directory)
    file = File.join(directory, "server.rb")
    File.write(file, source)
    command = [RbConfig.ruby, "-I", File.join(PACKAGE, "lib"), file, "0"]
    IO.popen(command) do |output|
      port = output.wait_readable(20) && output.gets.to_s[/\d+$/]
      raise "The README's server did not start" unless port

      yield Integer(port)
    ensure
      Process.kill("KILL", output.pid)
    end
  end
end
