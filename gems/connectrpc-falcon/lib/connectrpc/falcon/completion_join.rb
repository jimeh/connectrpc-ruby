# frozen_string_literal: true

module ConnectRPC
  module Falcon
    # Falcon joins tasks with connectrpc-async's settled-task join.
    CompletionJoin = ConnectRPC::Async.const_get(:Internal).const_get(:CompletionJoin)
    # Falcon passes on the cancels of its HTTP/1.1 retirement as connectrpc-async does.
    CancelRelay = ConnectRPC::Async.const_get(:Internal).const_get(:CancelRelay)
    # Falcon teardown reports its failures as connectrpc-async's does.
    Teardown = ConnectRPC::Async.const_get(:Internal).const_get(:Teardown)
    # The HTTP/1.1 disconnect watcher reads ahead with connectrpc-async's
    # helper, which owns the io-stream coupling and its patch pin.
    ReadAhead = ConnectRPC::Async.const_get(:Internal).const_get(:ReadAhead)
    # Falcon's HTTP/1.1 bodies fail as connectrpc-async's HTTP/2 ones do.
    RequestBodyTimeout = ConnectRPC::Async.const_get(:Internal).const_get(:RequestBodyTimeout)
    ResponseBodyTimeout = ConnectRPC::Async.const_get(:Internal).const_get(:ResponseBodyTimeout)
    # HTTP/1.1 writes sample the client's progress as HTTP/2's watchdog does.
    WriteWatchdog = ConnectRPC::Async.const_get(:Internal).const_get(:WriteWatchdog)
    private_constant :CompletionJoin, :CancelRelay, :Teardown, :ReadAhead, :RequestBodyTimeout, :ResponseBodyTimeout,
                     :WriteWatchdog
  end
end
