# frozen_string_literal: true

# Reads the import table of a 64-bit PE image (a MinGW extension DLL) without
# platform tools, so a Linux host can check what a Windows build binds to.
module PEImports
  # Names a Windows extension may import from Ruby's DLL. Ruby's import library
  # also exports CRT and Win32 names (Sleep, getenv, strerror, fclose and more)
  # as aliases of its rb_w32_* wrappers; those must come from the system DLLs
  # (#320, ext/connectrpc_hyper/extconf.rb).
  RUBY_API = /\A(?:rb|ruby)_/

  # { "DLL name" => [imported names] }; ordinal imports appear as "#<n>".
  def self.read(bytes)
    pe = bytes.unpack1("V", offset: 0x3C)
    raise ArgumentError, "Not a PE image" unless bytes.byteslice(pe, 4) == "PE\0\0"

    sections = bytes.unpack1("v", offset: pe + 6)
    optional_size = bytes.unpack1("v", offset: pe + 20)
    optional = pe + 24
    raise ArgumentError, "Not a PE32+ image" unless bytes.unpack1("v", offset: optional) == 0x20B

    table = Array.new(sections) do |index|
      size, address, _raw_size, raw = bytes.unpack("V4", offset: optional + optional_size + (index * 40) + 8)
      [address, size, raw]
    end
    offset = lambda do |rva|
      address, _size, raw = table.find { |start, size, _| rva >= start && rva < start + size }
      raise ArgumentError, "RVA 0x#{rva.to_s(16)} is outside every section" unless address

      raw + rva - address
    end
    string = ->(rva) { bytes.unpack1("Z*", offset: offset.call(rva)) }
    imports = {}
    descriptor = offset.call(bytes.unpack1("V", offset: optional + 120))
    loop do
      lookup, _time, _chain, name, thunks = bytes.unpack("V5", offset: descriptor)
      break if name.zero?

      entry = offset.call(lookup.zero? ? thunks : lookup)
      names = imports[string.call(name)] = []
      while (thunk = bytes.unpack1("Q<", offset: entry)) != 0
        names << (thunk[63] == 1 ? "##{thunk & 0xFFFF}" : string.call((thunk & 0x7FFFFFFF) + 2))
        entry += 8
      end
      descriptor += 20
    end
    imports
  end

  # Names imported from Ruby's DLL that are not Ruby's own API.
  def self.ruby_aliases(bytes)
    read(bytes).select { |dll, _| dll.match?(/ruby\d+\.dll\z/i) }.values.flatten.grep_v(RUBY_API)
  end
end

if $PROGRAM_NAME == __FILE__
  ARGV.each do |path|
    aliases = PEImports.ruby_aliases(File.binread(path))
    puts "#{path}: #{aliases.empty? ? 'no Ruby aliases' : aliases.join(', ')}"
  end
end
