# frozen_string_literal: true

# Ruby's MinGW import library exports CRT and Win32 names as aliases of its
# rb_w32_* wrappers. An extension that bound Sleep to rb_w32_Sleep crashed its
# process when aws-lc waited for a lock on a runtime thread (#320). The child
# keeps a crash from ending this process.
RSpec.describe "connectrpc-hyper Windows linking" do
  it "lets a thread Ruby did not create call the Win32 Sleep the extension links" do
    skip "Windows only" unless Gem.win_platform?

    output, status = ruby_child(<<~RUBY, timeout: 30)
      p ConnectRPC::Hyper.const_get(:Native).win32_sleep_on_native_thread
    RUBY
    expect([output.chomp, status.success?]).to eq(["true", true]), status.inspect
  end
end
