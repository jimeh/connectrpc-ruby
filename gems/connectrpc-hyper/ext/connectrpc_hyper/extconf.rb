# frozen_string_literal: true

require "mkmf"
require "rb_sys/mkmf"
require "shellwords"

# Ruby's MinGW import library also exports CRT and Win32 names that ruby/win32.h
# redirects (Sleep, getenv, strerror, fclose and more) as aliases of its
# rb_w32_* wrappers. rb_sys links it before the system import libraries, so the
# linker bound those names in the CRT startup, aws-lc and winpthreads to the
# wrappers, and rb_w32_Sleep faults on a runtime thread, which has no Ruby
# execution context (#320). Linked last, as a link argument after the system
# libraries, it resolves only Ruby's own API; Cargo.toml keeps rb-sys from
# linking it earlier. scripts/cross.rb rejects a Windows build that still
# imports another name from Ruby.
if RbConfig::CONFIG["target_os"].include?("mingw")
  libruby = Shellwords.split(RbConfig.expand(RbConfig::MAKEFILE_CONFIG["LIBRUBYARG_SHARED"].dup))
  RbConfig::MAKEFILE_CONFIG["LIBRUBYARG_SHARED"] = ""
end

create_rust_makefile("connectrpc/hyper/connectrpc_hyper") do |extension|
  # Cargo.lock is part of the package; a source install builds exactly it.
  extension.extra_cargo_args += ["--locked"]
  extension.extra_rustc_args += libruby.flat_map { |arg| ["-C", "link-arg=#{arg}"] } if libruby
end
