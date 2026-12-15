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
  def self.read(bytes) = Image.new(bytes).imports

  # Names imported from Ruby's DLL that are not Ruby's own API.
  def self.ruby_aliases(bytes)
    read(bytes).select { |dll, _| dll.match?(/ruby\d+\.dll\z/i) }.values.flatten.grep_v(RUBY_API)
  end

  # A PE32+ image's sections and import descriptors.
  class Image
    def initialize(bytes)
      @bytes = bytes
      pe = u32(0x3C)
      raise ArgumentError, "Not a PE image" unless bytes.byteslice(pe, 4) == "PE\0\0"

      @optional = pe + 24
      raise ArgumentError, "Not a PE32+ image" unless u16(@optional) == 0x20B

      headers = @optional + u16(pe + 20)
      # [virtual address, virtual size, file offset] per section.
      @sections = Array.new(u16(pe + 6)) do |index|
        bytes.unpack("V4", offset: headers + (index * 40) + 8).values_at(1, 0, 3)
      end
    end

    def imports
      imports = {}
      # The import directory is the second data directory entry.
      descriptor = offset(u32(@optional + 120))
      until (name = u32(descriptor + 12)).zero?
        lookup = u32(descriptor)
        # A DLL may have several descriptors.
        (imports[string(name)] ||= []).concat(names(offset(lookup.zero? ? u32(descriptor + 16) : lookup)))
        descriptor += 20
      end
      imports
    end

    private

    def names(entry)
      names = []
      while (thunk = @bytes.unpack1("Q<", offset: entry)) != 0
        # Bit 63 marks an ordinal; otherwise the RVA of a hint and a name.
        names << (thunk[63] == 1 ? "##{thunk & 0xFFFF}" : string((thunk & 0x7FFFFFFF) + 2))
        entry += 8
      end
      names
    end

    def offset(rva)
      address, _size, raw = @sections.find { |start, size, _| rva >= start && rva < start + size }
      raise ArgumentError, "RVA 0x#{rva.to_s(16)} is outside every section" unless address

      raw + rva - address
    end

    def string(rva) = @bytes.unpack1("Z*", offset: offset(rva))
    def u16(at) = @bytes.unpack1("v", offset: at)
    def u32(at) = @bytes.unpack1("V", offset: at)
  end
end

if $PROGRAM_NAME == __FILE__
  ARGV.each do |path|
    aliases = PEImports.ruby_aliases(File.binread(path))
    puts "#{path}: #{aliases.empty? ? 'no Ruby aliases' : aliases.join(', ')}"
  end
end
