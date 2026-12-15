# frozen_string_literal: true

require "mkmf"
require "rb_sys/mkmf"

# Ruby's MinGW import library also exports CRT and Win32 names that ruby/win32.h
# redirects (Sleep, getenv, strerror, fclose and more) as aliases of its
# rb_w32_* wrappers, and rb_sys lists it before the system import libraries.
# The linker then binds those names in the CRT startup, aws-lc and winpthreads
# to the wrappers, and rb_w32_Sleep faults on a runtime thread, which has no
# Ruby execution context (#320). The system libraries listed first win.
# scripts/cross.rb rejects a Windows build that still imports such a name from
# Ruby.
RbConfig::CONFIG["LIBS"] = "-lkernel32 -lucrt #{RbConfig::CONFIG['LIBS']}" if RbConfig::CONFIG["target_os"].include?("mingw")

create_rust_makefile("connectrpc/hyper/connectrpc_hyper") do |extension|
  # Cargo.lock is part of the package; a source install builds exactly it.
  extension.extra_cargo_args += ["--locked"]
end
