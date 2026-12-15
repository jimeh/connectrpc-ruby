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
# libraries, it resolves only Ruby's own API; rb-sys's no-link-ruby feature
# keeps its build script from linking it earlier. A static Ruby, which rb_sys
# selects with RUBY_STATIC or ENABLE_SHARED=no, keeps rb_sys's own linking.
# scripts/cross.rb rejects a Windows build that still imports another name from
# Ruby.
if RbConfig::CONFIG["target_os"].include?("mingw") &&
   !%w[1 true].include?(ENV.fetch("RUBY_STATIC", nil)) && RbConfig::CONFIG["ENABLE_SHARED"] != "no"
  libruby = Shellwords.split(RbConfig.expand(RbConfig::MAKEFILE_CONFIG["LIBRUBYARG_SHARED"].dup))
  RbConfig::MAKEFILE_CONFIG["LIBRUBYARG_SHARED"] = ""
end

create_rust_makefile("connectrpc/hyper/connectrpc_hyper") do |extension|
  # Cargo.lock is part of the package; a source install builds exactly it.
  extension.extra_cargo_args += ["--locked"]
  extension.extra_rustc_args += libruby.flat_map { |arg| ["-C", "link-arg=#{arg}"] } if libruby
end

# The generated Makefile lets the environment or make's command line replace
# RB_SYS_CARGO_FEATURES and RB_SYS_EXTRA_CARGO_ARGS, which would drop the
# feature and bring back the early Ruby link; an override append survives both.
File.write("Makefile", "\noverride RB_SYS_EXTRA_CARGO_ARGS += --features=rb-sys/no-link-ruby\n", mode: "a") if libruby
